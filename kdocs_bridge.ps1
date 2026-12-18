$ErrorActionPreference = 'Stop'
$BridgeVersion = '2.5.0'
$ListenUrl = 'http://127.0.0.1:18421/'
$HealthUrl = 'http://127.0.0.1:18421/health'

try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor 12288
} catch {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$LogsDir = Join-Path $AppRoot 'logs'
$LogFile = Join-Path $LogsDir 'bridge.log'
New-Item -ItemType Directory -Force -Path $LogsDir | Out-Null

function Write-BridgeLog {
  param([string]$Message)
  $line = "[{0}] {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  try {
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    if (Test-Path $LogFile) {
      $lines = Get-Content -Path $LogFile -Encoding UTF8
      if ($lines.Count -gt 200) {
        $lines | Select-Object -Last 200 | Set-Content -Path $LogFile -Encoding UTF8
      }
    }
  } catch {}
}

# Check if healthy bridge instance is already running
try {
  $probe = [System.Net.HttpWebRequest]::Create($HealthUrl)
  $probe.Method = 'GET'
  $probe.Timeout = 700
  $probeResp = $probe.GetResponse()
  $probeCode = [int]$probeResp.StatusCode
  $probeResp.Close()
  if ($probeCode -eq 200) {
    exit 0
  }
} catch {}

$mutexCreated = $false
$mutex = New-Object System.Threading.Mutex($false, 'Local\XlsxPairCheck_KdocsBridge_Mutex', [ref]$mutexCreated)
$hasLock = $false
try {
  try {
    $hasLock = $mutex.WaitOne(300)
  } catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
  }
  if (-not $hasLock) {
    exit 0
  }

  function Send-JsonResponse {
    param($Resp, [int]$StatusCode, $Object)
    $Resp.StatusCode = $StatusCode
    $Resp.ContentType = 'application/json; charset=utf-8'
    $Resp.Headers.Add('Access-Control-Allow-Origin', '*')
    $Resp.Headers.Add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
    $Resp.Headers.Add('Access-Control-Allow-Headers', 'Content-Type')
    $Resp.Headers.Add('Cache-Control', 'no-store')
    $json = $Object | ConvertTo-Json -Depth 12 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $Resp.ContentLength64 = $bytes.Length
    $Resp.OutputStream.Write($bytes, 0, $bytes.Length)
    $Resp.OutputStream.Close()
  }

  function Invoke-KdocsAirScript {
    param([string]$Webhook, [string]$Token, $Argv)
    if ([string]::IsNullOrWhiteSpace($Webhook) -or [string]::IsNullOrWhiteSpace($Token)) {
      return @{ ok = $false; error = '请先填写 Webhook 地址和脚本令牌 (AirScript-Token)' }
    }
    $Webhook = $Webhook.Trim()
    $Token = $Token.Trim()
    if ($Webhook -notmatch '^https://(www\.)?kdocs\.cn/api/v3/ide/file/') {
      return @{ ok = $false; error = 'Webhook 地址格式不正确，必须以 https://www.kdocs.cn/api/v3/ide/file/ 开头' }
    }
    if ($Token -match '[^\x20-\x7E]') {
      return @{ ok = $false; error = '脚本令牌里包含非英文字符，请重新纯文本复制一次' }
    }

    $payloadObj = @{ Context = @{ argv = $Argv } }
    $bodyStr = $payloadObj | ConvertTo-Json -Depth 12 -Compress
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyStr)

    $req = [System.Net.HttpWebRequest]::Create($Webhook)
    $req.Method = 'POST'
    $req.Timeout = 45000
    $req.ReadWriteTimeout = 45000
    $req.ContentType = 'application/json; charset=utf-8'
    $req.Headers.Add('AirScript-Token', $Token)
    $req.ContentLength = $bodyBytes.Length

    $reqStream = $req.GetRequestStream()
    $reqStream.Write($bodyBytes, 0, $bodyBytes.Length)
    $reqStream.Close()

    $raw = ''
    try {
      $resp = $req.GetResponse()
      try {
        $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $raw = $reader.ReadToEnd()
        $reader.Dispose()
      } finally {
        $resp.Close()
      }
    } catch [System.Net.WebException] {
      $errResp = $_.Exception.Response
      if ($errResp) {
        $code = [int]$errResp.StatusCode
        $errReader = New-Object System.IO.StreamReader($errResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $detail = $errReader.ReadToEnd()
        $errReader.Dispose()
        $errResp.Close()
        if ($code -eq 403) {
          return @{ ok = $false; error = "金山文档拒绝请求 (403)：请检查 Webhook 地址和脚本令牌是否匹配且未过期 ($detail)" }
        }
        return @{ ok = $false; error = "金山文档返回 HTTP ${code}：$detail" }
      }
      return @{ ok = $false; error = "连不上金山文档：$($_.Exception.Message)" }
    }

    try {
      $parsed = $raw | ConvertFrom-Json
    } catch {
      return @{ ok = $false; error = "金山文档返回的不是合法 JSON：$($raw.Substring(0, [Math]::Min(200, $raw.Length)))" }
    }

    if ($parsed.error) {
      return @{ ok = $false; error = [string]$parsed.error }
    }

    $head = $null
    $parts = @{}
    $logs = @()
    if ($parsed.data -and $parsed.data.logs) {
      $logs = $parsed.data.logs
    }

    foreach ($entry in $logs) {
      $argsText = ''
      if ($entry.args) {
        $argsText = ($entry.args | ForEach-Object { [string]$_ }) -join ' '
      }
      if (-not $argsText.StartsWith('OE:')) { continue }
      $jsonPart = $argsText.Substring(3)
      $obj = $jsonPart | ConvertFrom-Json
      if ($null -ne $obj.PSObject.Properties['part']) {
        $parts[[int]$obj.part] = @($obj.rows)
      } else {
        $head = $obj
      }
    }

    if ($null -eq $head -and $parts.Count -eq 0) {
      return @{ ok = $false; error = 'AirScript 脚本没有返回 OE: 数据，请确认已完整粘贴模板并包含末尾 main()' }
    }
    if ($null -eq $head) {
      $head = [PSCustomObject]@{ ok = $true }
    }

    if ($parts.Count -gt 0) {
      $merged = New-Object System.Collections.ArrayList
      foreach ($k in ($parts.Keys | Sort-Object)) {
        foreach ($rowItem in $parts[$k]) {
          [void]$merged.Add($rowItem)
        }
      }
      if ($null -ne $head.PSObject.Properties['rows']) {
        $head.rows = @($merged)
      } else {
        $head | Add-Member -NotePropertyName 'rows' -NotePropertyValue @($merged)
      }
    }

    return $head
  }

  $listener = New-Object System.Net.HttpListener
  $listener.Prefixes.Add($ListenUrl)
  $listener.Start()
  Write-BridgeLog "Kdocs bridge v$BridgeVersion started at $ListenUrl"

  try {
    while ($listener.IsListening) {
      $ctx = $listener.GetContext()
      $req = $ctx.Request
      $resp = $ctx.Response
      try {
        $method = $req.HttpMethod.ToUpperInvariant()
        $path = $req.Url.AbsolutePath

        if ($method -eq 'OPTIONS') {
          $resp.StatusCode = 204
          $resp.Headers.Add('Access-Control-Allow-Origin', '*')
          $resp.Headers.Add('Access-Control-Allow-Methods', 'GET, POST, OPTIONS')
          $resp.Headers.Add('Access-Control-Allow-Headers', 'Content-Type')
          $resp.Headers.Add('Access-Control-Max-Age', '86400')
          $resp.OutputStream.Close()
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/health') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object @{ ok = $true; version = $BridgeVersion }
          continue
        }

        if ($method -eq 'POST' -and $path -eq '/kdocs') {
          $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
          $bodyText = $reader.ReadToEnd()
          $reader.Dispose()

          $payload = $bodyText | ConvertFrom-Json
          $argv = if ($null -ne $payload.argv) { $payload.argv } else { @{} }
          $result = Invoke-KdocsAirScript -Webhook ([string]$payload.webhook) -Token ([string]$payload.token) -Argv $argv
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object $result
          continue
        }

        Send-JsonResponse -Resp $resp -StatusCode 404 -Object @{ ok = $false; error = 'Not Found' }
      } catch {
        Write-BridgeLog "Request error: $($_.Exception.Message)"
        try {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object @{ ok = $false; error = $_.Exception.Message }
        } catch {}
      }
    }
  } finally {
    try { $listener.Stop() } catch {}
    try { $listener.Close() } catch {}
  }
} catch {
  Write-BridgeLog "Fatal bridge error: $($_.Exception.Message)"
  exit 1
} finally {
  if ($hasLock) {
    try { $mutex.ReleaseMutex() } catch {}
  }
  $mutex.Dispose()
}
