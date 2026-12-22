param([switch]$CheckUpdate, [switch]$SkipSelfUpdate)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$LocalUpdaterVersion = '2.10.5'

try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor 12288
} catch {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$AppRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$SelfPath = $MyInvocation.MyCommand.Path
$ConfigPath = Join-Path $AppRoot 'config.json'
$CurrentPath = Join-Path $AppRoot 'current.json'
$VersionsDir = Join-Path $AppRoot 'versions'
$LogsDir = Join-Path $AppRoot 'logs'
$LogFile = Join-Path $LogsDir 'updater.log'

New-Item -ItemType Directory -Force -Path $VersionsDir, $LogsDir | Out-Null

function Write-Log {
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

function Save-JsonNoBom {
  param([string]$Path, $Object)
  $json = $Object | ConvertTo-Json -Depth 6
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($Path, $json, $utf8NoBom)
}

function Compare-SemVer {
  param([string]$A, [string]$B)
  if ([string]::IsNullOrWhiteSpace($A) -and [string]::IsNullOrWhiteSpace($B)) { return 0 }
  if ([string]::IsNullOrWhiteSpace($A)) { return -1 }
  if ([string]::IsNullOrWhiteSpace($B)) { return 1 }
  $pa = ($A -replace '[^0-9.]', '').Split('.') | ForEach-Object { [int]($_ -as [int]) }
  $pb = ($B -replace '[^0-9.]', '').Split('.') | ForEach-Object { [int]($_ -as [int]) }
  $len = [Math]::Max($pa.Count, $pb.Count)
  for ($i = 0; $i -lt $len; $i++) {
    $va = if ($i -lt $pa.Count) { $pa[$i] } else { 0 }
    $vb = if ($i -lt $pb.Count) { $pb[$i] } else { 0 }
    if ($va -gt $vb) { return 1 }
    if ($va -lt $vb) { return -1 }
  }
  return 0
}

function Ensure-SilentLaunchers {
  param([string]$AppName = '双表核对')
  try {
    $vbsPath = Join-Path $AppRoot 'launch.vbs'
    $wscriptExe = "$env:WINDIR\System32\wscript.exe"
    $psExe = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $hasVbs = Test-Path $vbsPath

    $baseKey = 'HKCU:\Software\Classes\xlsxpaircheck'
    $cmdKey = "$baseKey\shell\open\command"
    $expectedCmd = if ($hasVbs) {
      "`"$wscriptExe`" `"$vbsPath`" -CheckUpdate"
    } else {
      "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$SelfPath`" -CheckUpdate"
    }
    $curCmd = if (Test-Path $cmdKey) { (Get-ItemProperty -Path $cmdKey -Name '(default)' -ErrorAction SilentlyContinue).'(default)' } else { '' }
    if ($curCmd -ne $expectedCmd) {
      New-Item -Path $cmdKey -Force | Out-Null
      Set-ItemProperty -Path $baseKey -Name '(default)' -Value 'URL:XlsxPairCheck Protocol'
      New-ItemProperty -Path $baseKey -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
      Set-ItemProperty -Path $cmdKey -Name '(default)' -Value $expectedCmd
    }

    if ($hasVbs) {
      $shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$AppName.lnk"
      if (Test-Path $shortcutPath) {
        $wsh = New-Object -ComObject WScript.Shell
        $sc = $wsh.CreateShortcut($shortcutPath)
        $wantArgs = "`"$vbsPath`""
        if ($sc.TargetPath -ne $wscriptExe -or $sc.Arguments -ne $wantArgs) {
          $sc.TargetPath = $wscriptExe
          $sc.Arguments = $wantArgs
          $sc.Save()
          Write-Log '桌面快捷方式已切换为无黑框静默启动'
        }
      }
    }
  } catch {}
}

function Load-UpdaterConfig {
  $fallback = [PSCustomObject]@{
    appName = '双表核对'
    installDirName = 'XlsxPairCheck'
    configVersion = '2.2.0'
    timeoutSec = 12
    downloadTimeoutSec = 75
    keepVersions = 3
    mirrors = @(
      'https://hk.gh-proxy.org/https://raw.githubusercontent.com/Gashen0/xlsx-pair-check/main',
      'https://gh-proxy.com/https://raw.githubusercontent.com/Gashen0/xlsx-pair-check/main',
      'https://gh-proxy.org/https://raw.githubusercontent.com/Gashen0/xlsx-pair-check/main',
      'https://cdn.jsdelivr.net/gh/Gashen0/xlsx-pair-check@main',
      'https://jsdelivr.b-cdn.net/gh/Gashen0/xlsx-pair-check@main',
      'https://fastly.jsdelivr.net/gh/Gashen0/xlsx-pair-check@main',
      'https://testingcf.jsdelivr.net/gh/Gashen0/xlsx-pair-check@main',
      'https://gcore.jsdelivr.net/gh/Gashen0/xlsx-pair-check@main',
      'https://gashen0.github.io/xlsx-pair-check'
    )
  }
  try {
    if (Test-Path $ConfigPath) {
      $loaded = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
      if ($loaded -and $loaded.mirrors -and $loaded.mirrors.Count -gt 0) {
        return $loaded
      }
    }
  } catch {
    Write-Log "读取 config.json 失败，使用内置兜底源: $($_.Exception.Message)"
  }
  return $fallback
}

function Find-Browser {
  $candidates = @(
    "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
    "$env:LOCALAPPDATA\Microsoft\Edge\Application\msedge.exe",
    "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
    "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe",
    "$env:LOCALAPPDATA\Google\Chrome\Application\chrome.exe"
  )
  foreach ($p in $candidates) {
    if ($p -and (Test-Path $p)) { return $p }
  }
  return $null
}

function Ensure-KdocsBridge {
  $bridgePath = Join-Path $AppRoot 'kdocs_bridge.ps1'
  if (-not (Test-Path $bridgePath)) { return }
  $healthUrl = 'http://127.0.0.1:18421/health'
  $diskVer = ''
  try {
    $head = Get-Content -Path $bridgePath -TotalCount 10 -Encoding UTF8 -ErrorAction SilentlyContinue | Out-String
    if ($head -match '\$BridgeVersion\s*=\s*''([^'']+)''') { $diskVer = $Matches[1] }
  } catch {}
  $getRunningVer = {
    try {
      $r = [System.Net.HttpWebRequest]::Create($healthUrl)
      $r.Method = 'GET'
      $r.Timeout = 450
      $resp = $r.GetResponse()
      $code = [int]$resp.StatusCode
      $body = ''
      if ($code -eq 200) {
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
        $body = $sr.ReadToEnd()
        $sr.Close()
      }
      $resp.Close()
      if ($code -eq 200) {
        try {
          $obj = $body | ConvertFrom-Json
          if ($obj -and $obj.version) { return [string]$obj.version }
        } catch {}
        return 'unknown'
      }
      return $null
    } catch { return $null }
  }
  $runVer = & $getRunningVer
  if ($null -ne $runVer) {
    if (-not $diskVer -or $runVer -eq $diskVer) { return }
    Write-Log "检测到旧版桥接服务 (运行中: $runVer, 磁盘: $diskVer)，正在自动重启更新"
    try {
      Get-CimInstance Win32_Process -Filter 'Name="powershell.exe"' -ErrorAction SilentlyContinue |
        Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'kdocs_bridge\.ps1' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
      Start-Sleep -Milliseconds 300
    } catch {}
  }
  try {
    $vbsPath = Join-Path $AppRoot 'launch.vbs'
    $wscriptExe = "$env:WINDIR\System32\wscript.exe"
    if ((Test-Path $vbsPath) -and (Test-Path $wscriptExe)) {
      Start-Process -FilePath $wscriptExe -ArgumentList "`"$vbsPath`" -Bridge" | Out-Null
    } else {
      $psExe = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
      Start-Process -FilePath $psExe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$bridgePath`"" | Out-Null
    }
    for ($i = 0; $i -lt 12; $i++) {
      Start-Sleep -Milliseconds 150
      if ($null -ne (& $getRunningVer)) {
        Write-Log "金山云端本地桥接服务已启动 (127.0.0.1:18421, v$diskVer)"
        return
      }
    }
    Write-Log '已触发金山云端本地桥接服务后台启动'
  } catch {
    Write-Log "启动金山云端桥接失败: $($_.Exception.Message)"
  }
}

function Close-OldAppWindows {
  try {
    if (-not ('XpcWinCloser' -as [type])) {
      Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
public class XpcWinCloser {
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);

  public static int CloseByTitlePrefix(string titlePrefix, string titleContains) {
    int closed = 0;
    EnumWindows((hWnd, lParam) => {
      try {
        if (!IsWindowVisible(hWnd)) return true;
        var sb = new StringBuilder(256);
        int len = GetWindowText(hWnd, sb, sb.Capacity);
        if (len <= 0) return true;
        string title = sb.ToString();
        bool match = (!string.IsNullOrEmpty(titlePrefix) && title.StartsWith(titlePrefix, StringComparison.Ordinal))
                  || (!string.IsNullOrEmpty(titleContains) && title.Contains(titleContains));
        if (!match) return true;
        uint pid = 0;
        GetWindowThreadProcessId(hWnd, out pid);
        if (pid == 0) return true;
        string pname = Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant();
        if (pname == "msedge" || pname == "chrome" || pname == "brave") {
          if (PostMessage(hWnd, 0x0010, IntPtr.Zero, IntPtr.Zero)) closed++;
        }
      } catch {}
      return true;
    }, IntPtr.Zero);
    return closed;
  }
}
'@ -ErrorAction Stop
    }
    $closed = [XpcWinCloser]::CloseByTitlePrefix('双表核对', '双表核对 · v')
    if ($closed -gt 0) {
      Write-Log "已自动关闭 $closed 个旧版本应用窗口"
      Start-Sleep -Milliseconds 250
    }
  } catch {
    Write-Log "关闭旧版本窗口时跳过: $($_.Exception.Message)"
  }
}

function Launch-AppHtml {
  param([string]$HtmlPath)
  Ensure-KdocsBridge
  $uri = ([System.Uri]$HtmlPath).AbsoluteUri
  $browser = Find-Browser
  if ($browser) {
    Write-Log "启动应用窗口 ($browser): $uri"
    Start-Process -FilePath $browser -ArgumentList "--app=$uri"
  } else {
    Write-Log "未检测到 Edge/Chrome，使用默认浏览器打开: $HtmlPath"
    Start-Process -FilePath $HtmlPath
  }
}

function New-HttpRequest {
  param([string]$Url, [int]$TimeoutSec, [switch]$NoProxy)
  $req = [System.Net.HttpWebRequest]::Create($Url)
  $req.Method = 'GET'
  $req.Timeout = $TimeoutSec * 1000
  $req.ReadWriteTimeout = $TimeoutSec * 1000
  $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
  $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36'
  $req.Headers.Add('Cache-Control', 'no-cache')
  $req.Headers.Add('Pragma', 'no-cache')
  if ($NoProxy) {
    $req.Proxy = $null
  } else {
    try {
      $proxy = [System.Net.WebRequest]::GetSystemWebProxy()
      if ($proxy) {
        $proxy.Credentials = [System.Net.CredentialCache]::DefaultNetworkCredentials
        $req.Proxy = $proxy
      }
    } catch {}
  }
  return $req
}

function Resolve-AssetUrl {
  param([string]$BaseUrl, [string]$Tag, [string]$RelFile, [long]$Ts)
  $cleanBase = $BaseUrl.TrimEnd('/')
  if ($cleanBase -match '(jsdelivr\.net|jsdelivr\.b-cdn\.net|jsd\.onmicrosoft\.cn)' -and -not [string]::IsNullOrWhiteSpace($Tag)) {
    $taggedBase = $cleanBase -replace '@[^/]+$', "@$Tag"
    return "$taggedBase/$RelFile"
  }
  if ($cleanBase -match 'raw\.githubusercontent\.com' -and -not [string]::IsNullOrWhiteSpace($Tag)) {
    $taggedBase = $cleanBase -replace '/main$', "/$Tag"
    return "$taggedBase/$RelFile"
  }
  return "$cleanBase/${RelFile}?t=$Ts"
}

function Wait-UiTask {
  param([System.Threading.Tasks.Task]$Task, [int]$TimeoutMs, [scriptblock]$ShouldAbort)
  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $disp = $null
  if ([System.Type]::GetType('System.Windows.Threading.Dispatcher, WindowsBase')) {
    try { $disp = [System.Windows.Threading.Dispatcher]::FromThread([System.Threading.Thread]::CurrentThread) } catch { $disp = $null }
  }
  if ($disp) {
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $timer = New-Object System.Windows.Threading.DispatcherTimer([System.Windows.Threading.DispatcherPriority]::Background, $disp)
    $timer.Interval = [TimeSpan]::FromMilliseconds(25)
    $timer.Tag = [PSCustomObject]@{
      Task = $Task
      Frame = $frame
      Sw = $sw
      TimeoutMs = $TimeoutMs
      ShouldAbort = $ShouldAbort
    }
    $timer.Add_Tick({
      param($sender, $e)
      $st = $sender.Tag
      if ($st.Task.IsCompleted -or ($st.TimeoutMs -gt 0 -and $st.Sw.ElapsedMilliseconds -ge $st.TimeoutMs)) {
        $sender.Stop()
        $st.Frame.Continue = $false
        return
      }
      if ($st.ShouldAbort -and (& $st.ShouldAbort)) {
        $sender.Stop()
        $st.Frame.Continue = $false
      }
    })
    $timer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    $timer.Stop()
  } else {
    while (-not $Task.IsCompleted -and ($TimeoutMs -le 0 -or $sw.ElapsedMilliseconds -lt $TimeoutMs)) {
      if ($ShouldAbort -and (& $ShouldAbort)) { break }
      Start-Sleep -Milliseconds 30
    }
  }
  return $Task.IsCompleted
}

function Wait-UiDecision {
  param([scriptblock]$IsDone)
  $frame = New-Object System.Windows.Threading.DispatcherFrame
  $script:DecisionFrame = $frame
  try {
    if (-not (& $IsDone)) {
      [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    }
  } finally {
    $script:DecisionFrame = $null
  }
}

function Pause-UiNonBlocking {
  param([int]$Milliseconds)
  $disp = $null
  if ([System.Type]::GetType('System.Windows.Threading.Dispatcher, WindowsBase')) {
    try { $disp = [System.Windows.Threading.Dispatcher]::FromThread([System.Threading.Thread]::CurrentThread) } catch { $disp = $null }
  }
  if (-not $disp) { Start-Sleep -Milliseconds $Milliseconds; return }
  $frame = New-Object System.Windows.Threading.DispatcherFrame
  $timer = New-Object System.Windows.Threading.DispatcherTimer([System.Windows.Threading.DispatcherPriority]::Background, $disp)
  $timer.Interval = [TimeSpan]::FromMilliseconds($Milliseconds)
  $timer.Tag = $frame
  $timer.Add_Tick({
    param($sender, $e)
    $sender.Stop()
    $sender.Tag.Continue = $false
  })
  $timer.Start()
  [System.Windows.Threading.Dispatcher]::PushFrame($frame)
  $timer.Stop()
}

function Invoke-FastDownload {
  param([string]$Url, [string]$OutFile, [int]$TimeoutSec, [long]$ExpectedSize = 0, [scriptblock]$OnProgress = $null, [switch]$NoProxy, [scriptblock]$ShouldAbort = $null)
  $connectMs = [Math]::Min(8000, [Math]::Max(4000, $TimeoutSec * 1000))
  $readMs = [Math]::Min(15000, [Math]::Max(8000, $TimeoutSec * 1000))
  $req = New-HttpRequest -Url $Url -TimeoutSec ([Math]::Max(8, [int]($connectMs / 1000))) -NoProxy:$NoProxy
  $req.ReadWriteTimeout = $readMs
  $resp = $null
  $inStream = $null
  $outStream = $null
  try {
    $respTask = $req.GetResponseAsync()
    $okConn = Wait-UiTask -Task $respTask -TimeoutMs $connectMs -ShouldAbort $ShouldAbort
    if (-not $okConn) {
      try { $req.Abort() } catch {}
      if ($ShouldAbort -and (& $ShouldAbort)) { throw 'USER_CANCELLED' }
      throw "连接更新源超时 ($([int]($connectMs / 1000))s)"
    }
    if ($respTask.IsFaulted) {
      throw $respTask.Exception.GetBaseException()
    }
    $resp = $respTask.Result
    $total = [long]$resp.ContentLength
    $effectiveTotal = if ($total -gt 0) { $total } elseif ($ExpectedSize -gt 0) { $ExpectedSize } else { 0 }
    $inStream = $resp.GetResponseStream()
    $outStream = [System.IO.File]::Create($OutFile)
    $buf = New-Object byte[] 65536
    $done = [long]0
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $lastMs = [long]0
    $lastDone = [long]0
    $speedBps = [double]0
    while ($true) {
      if ($ShouldAbort -and (& $ShouldAbort)) {
        try { $req.Abort() } catch {}
        throw 'USER_CANCELLED'
      }
      $readTask = $inStream.ReadAsync($buf, 0, $buf.Length)
      $okRead = Wait-UiTask -Task $readTask -TimeoutMs $readMs -ShouldAbort $ShouldAbort
      if (-not $okRead) {
        try { $req.Abort() } catch {}
        if ($ShouldAbort -and (& $ShouldAbort)) { throw 'USER_CANCELLED' }
        throw "下载数据流超时 ($([int]($readMs / 1000))s)"
      }
      if ($readTask.IsFaulted) {
        throw $readTask.Exception.GetBaseException()
      }
      $read = [int]$readTask.Result
      if ($read -le 0) { break }
      $outStream.Write($buf, 0, $read)
      $done += $read
      $nowMs = $sw.ElapsedMilliseconds
      if (($nowMs - $lastMs) -ge 100) {
        $dtSec = [Math]::Max(0.05, ($nowMs - $lastMs) / 1000.0)
        $instBps = ($done - $lastDone) / $dtSec
        $speedBps = if ($speedBps -gt 0) { ($speedBps * 0.65) + ($instBps * 0.35) } else { $instBps }
        $lastMs = $nowMs
        $lastDone = $done
        if ($OnProgress) { & $OnProgress $done $effectiveTotal ([long]$speedBps) }
      }
    }
    $avgBps = if ($sw.Elapsed.TotalSeconds -gt 0.05) { [long]($done / $sw.Elapsed.TotalSeconds) } else { [long]$speedBps }
    if ($OnProgress) { & $OnProgress $done $effectiveTotal $avgBps }
  } finally {
    if ($outStream) { $outStream.Dispose() }
    if ($inStream) { $inStream.Dispose() }
    if ($resp) { $resp.Close() }
  }
}

function Download-VerifiedAsset {
  param([string[]]$Mirrors, [string]$Tag, [string]$RelFile, [string]$ExpectedSha, [string]$DestPath, [int]$TimeoutSec, [scriptblock]$OnProgress, [long]$ExpectedSize = 0, [scriptblock]$OnStatus = $null, [bool]$PreferNoProxy = $false, [scriptblock]$ShouldAbort = $null)
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $expected = ([string]$ExpectedSha).ToLowerInvariant()
  $totalMirrors = $Mirrors.Count
  $passes = if ($PreferNoProxy) { @($true, $false) } else { @($false, $true) }
  foreach ($useNoProxy in $passes) {
    $idx = 0
    $modeLabel = if ($useNoProxy) { '直连' } else { '默认' }
    foreach ($m in $Mirrors) {
      if ($ShouldAbort -and (& $ShouldAbort)) { return $null }
      $idx++
      if ($OnStatus) { & $OnStatus $idx $totalMirrors $m }
      $url = Resolve-AssetUrl -BaseUrl $m -Tag $Tag -RelFile $RelFile -Ts $ts
      $tmpFile = Join-Path $env:TEMP ("xlsx_pair_check_" + [Guid]::NewGuid().ToString('N') + ".tmp")
      Write-Log "尝试下载 ${RelFile} ($modeLabel): $url"
      try {
        Invoke-FastDownload -Url $url -OutFile $tmpFile -TimeoutSec $TimeoutSec -ExpectedSize $ExpectedSize -OnProgress $OnProgress -NoProxy:$useNoProxy -ShouldAbort $ShouldAbort
        $actual = (Get-FileHash -Path $tmpFile -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actual -ne $expected) {
          throw "SHA-256 校验失败 (expected=$expected, actual=$actual)"
        }
        $parent = Split-Path -Parent $DestPath
        if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
        Move-Item -Force -Path $tmpFile -Destination $DestPath
        return $m
      } catch {
        if ($_.Exception.Message -eq 'USER_CANCELLED') {
          if (Test-Path $tmpFile) { Remove-Item -Force -ErrorAction SilentlyContinue $tmpFile }
          return $null
        }
        Write-Log "下载/校验失败 ($modeLabel, $url): $($_.Exception.Message)"
        if (Test-Path $tmpFile) { Remove-Item -Force -ErrorAction SilentlyContinue $tmpFile }
      }
    }
  }
  return $null
}

function Pump-Ui {
  try {
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke(
      [Action]{},
      [System.Windows.Threading.DispatcherPriority]::Background
    )
  } catch {}
}

function Check-MirrorsParallel {
  param($Config, [int]$TimeoutSec, [scriptblock]$OnTick, [switch]$NoProxy)
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $jobs = @()
  foreach ($mirror in $Config.mirrors) {
    $baseUrl = $mirror.TrimEnd('/')
    $manifestUrl = "$baseUrl/manifest.json?t=$ts"
    try {
      $req = New-HttpRequest -Url $manifestUrl -TimeoutSec $TimeoutSec -NoProxy:$NoProxy
      $task = $req.GetResponseAsync()
      $jobs += [PSCustomObject]@{ baseUrl = $baseUrl; req = $req; task = $task; doneMs = -1 }
    } catch {
      Write-Log "并发请求创建失败 ($baseUrl): $($_.Exception.Message)"
    }
  }

  $sw = [System.Diagnostics.Stopwatch]::StartNew()
  $limitMs = ($TimeoutSec * 1000) + 600
  $aborted = $false
  $disp = $null
  if ($OnTick -and [System.Type]::GetType('System.Windows.Threading.Dispatcher, WindowsBase')) {
    try { $disp = [System.Windows.Threading.Dispatcher]::FromThread([System.Threading.Thread]::CurrentThread) } catch { $disp = $null }
  }
  if ($disp) {
    $frame = New-Object System.Windows.Threading.DispatcherFrame
    $timer = New-Object System.Windows.Threading.DispatcherTimer([System.Windows.Threading.DispatcherPriority]::Background, $disp)
    $timer.Interval = [TimeSpan]::FromMilliseconds(25)
    $timer.Tag = [PSCustomObject]@{
      Jobs = $jobs
      Frame = $frame
      Sw = $sw
      LimitMs = $limitMs
      OnTick = $OnTick
      Aborted = $false
    }
    $timer.Add_Tick({
      param($sender, $e)
      $st = $sender.Tag
      if ($st.OnTick) {
        $keepGoing = & $st.OnTick
        if ($keepGoing -eq $false) {
          $st.Aborted = $true
          $sender.Stop()
          $st.Frame.Continue = $false
          return
        }
      }
      $nowMs = [long]$st.Sw.ElapsedMilliseconds
      foreach ($j in $st.Jobs) {
        if ($j.doneMs -lt 0 -and $j.task.IsCompleted) { $j.doneMs = $nowMs }
      }
      $pendingCount = @($st.Jobs | Where-Object { -not $_.task.IsCompleted }).Count
      if ($pendingCount -eq 0 -or $nowMs -ge $st.LimitMs) {
        $sender.Stop()
        $st.Frame.Continue = $false
      }
    })
    $timer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    $timer.Stop()
    $aborted = [bool]$timer.Tag.Aborted
  } else {
    while ($sw.ElapsedMilliseconds -lt $limitMs) {
      $nowMs = [long]$sw.ElapsedMilliseconds
      foreach ($j in $jobs) {
        if ($j.doneMs -lt 0 -and $j.task.IsCompleted) { $j.doneMs = $nowMs }
      }
      if ($OnTick) {
        $keepGoing = & $OnTick
        if ($keepGoing -eq $false) { $aborted = $true; break }
      }
      $pendingCount = @($jobs | Where-Object { -not $_.task.IsCompleted }).Count
      if ($pendingCount -eq 0) { break }
      Start-Sleep -Milliseconds 35
    }
  }
  if ($aborted) {
    foreach ($j in $jobs) { try { $j.req.Abort() } catch {} }
    return $null
  }

  $candidates = @()
  foreach ($j in $jobs) {
    if ($j.task.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion) {
      $resp = $null; $stream = $null; $reader = $null
      try {
        $resp = $j.task.Result
        $stream = $resp.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $m = ($reader.ReadToEnd() | ConvertFrom-Json)
        if ($m.version -and $m.sha256) {
          $ver = [string]$m.version
          $ms = if ($j.doneMs -ge 0) { [long]$j.doneMs } else { [long]$sw.ElapsedMilliseconds }
          Write-Log "镜像返回 v${ver} (${ms}ms): $($j.baseUrl)"
          $candidates += [PSCustomObject]@{ baseUrl = $j.baseUrl; version = $ver; manifest = $m; elapsedMs = $ms }
        }
      } catch {
        Write-Log "解析镜像清单失败 ($($j.baseUrl)): $($_.Exception.Message)"
      } finally {
        if ($reader) { $reader.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($resp) { $resp.Close() }
      }
    } else {
      try { $j.req.Abort() } catch {}
      $errMsg = if ($j.task.Exception) { $j.task.Exception.GetBaseException().Message } else { '请求超时' }
      Write-Log "镜像检查失败 ($($j.baseUrl)): $errMsg"
    }
  }
  return @($candidates | Sort-Object elapsedMs)
}

function Build-DownloadMirrors {
  param($Candidates, $Config, [string]$BestVer, [string]$BestTag)
  $mirrorsWithBest = @($Candidates | Where-Object { $_.version -eq $BestVer } | ForEach-Object { $_.baseUrl })
  if (-not [string]::IsNullOrWhiteSpace($BestTag)) {
    $otherTagMirrors = @($Config.mirrors | Where-Object { ($_ -match '(jsdelivr\.net|jsdelivr\.b-cdn\.net|jsd\.onmicrosoft\.cn|raw\.githubusercontent\.com)') -and ($mirrorsWithBest -notcontains $_.TrimEnd('/')) })
    return @($mirrorsWithBest + $otherTagMirrors)
  }
  return $mirrorsWithBest
}

function Sync-ConfigAndUpdater {
  param($BestManifest, [string[]]$DownloadMirrors, [string]$BestTag, $ConfigRef, [int]$DownloadTimeoutSec, [bool]$SkipSelf)
  $cfg = $ConfigRef.Value
  if ($BestManifest.config_version -and $BestManifest.config_sha256) {
    $localCfgVer = if ($cfg.configVersion) { [string]$cfg.configVersion } else { '0.0.0' }
    if ((Compare-SemVer ([string]$BestManifest.config_version) $localCfgVer) -gt 0) {
      $cfgFile = if ($BestManifest.config_file) { [string]$BestManifest.config_file } else { 'config.json' }
      $cfgUsed = Download-VerifiedAsset -Mirrors $DownloadMirrors -Tag $BestTag -RelFile $cfgFile `
        -ExpectedSha $BestManifest.config_sha256 -DestPath $ConfigPath -TimeoutSec $DownloadTimeoutSec -OnProgress $null
      if ($cfgUsed) {
        Write-Log "镜像配置已自动同步到 v$($BestManifest.config_version) ($cfgUsed)"
        $ConfigRef.Value = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
      }
    }
  }

  if (-not $SkipSelf -and $BestManifest.updater_version -and $BestManifest.updater_sha256) {
    $expUpdSha = ([string]$BestManifest.updater_sha256).ToLowerInvariant()
    $curUpdSha = if (Test-Path $SelfPath) { (Get-FileHash -Path $SelfPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
    if (($curUpdSha -ne $expUpdSha) -and ((Compare-SemVer ([string]$BestManifest.updater_version) $LocalUpdaterVersion) -gt 0)) {
      $updFile = if ($BestManifest.updater_file) { [string]$BestManifest.updater_file } else { 'updater.ps1' }
      $tmpUpd = Join-Path $AppRoot 'updater.ps1.new'
      $updUsed = Download-VerifiedAsset -Mirrors $DownloadMirrors -Tag $BestTag -RelFile $updFile `
        -ExpectedSha $expUpdSha -DestPath $tmpUpd -TimeoutSec $DownloadTimeoutSec -OnProgress $null
      if ($updUsed -and (Test-Path $tmpUpd)) {
        Move-Item -Force $tmpUpd $SelfPath
        $bakPath = Join-Path $AppRoot 'updater.ps1.bak'
        if (Test-Path $bakPath) { Remove-Item -Force -ErrorAction SilentlyContinue $bakPath }
        Write-Log "更新器已自动升级到 v$($BestManifest.updater_version)"
      }
    }
  }

  if ($BestManifest.launcher_sha256 -and $BestManifest.launcher_file) {
    $vbsPath = Join-Path $AppRoot 'launch.vbs'
    $expVbsSha = ([string]$BestManifest.launcher_sha256).ToLowerInvariant()
    $curVbsSha = if (Test-Path $vbsPath) { (Get-FileHash -Path $vbsPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
    if ($curVbsSha -ne $expVbsSha) {
      $vbsUsed = Download-VerifiedAsset -Mirrors $DownloadMirrors -Tag $BestTag -RelFile ([string]$BestManifest.launcher_file) `
        -ExpectedSha $expVbsSha -DestPath $vbsPath -TimeoutSec $DownloadTimeoutSec -OnProgress $null
      if ($vbsUsed) {
        Write-Log "静默启动器 launch.vbs 已同步 ($vbsUsed)"
      }
    }
  }
  if ($BestManifest.bridge_sha256 -and $BestManifest.bridge_file) {
    $bridgePath = Join-Path $AppRoot 'kdocs_bridge.ps1'
    $expBridgeSha = ([string]$BestManifest.bridge_sha256).ToLowerInvariant()
    $curBridgeSha = if (Test-Path $bridgePath) { (Get-FileHash -Path $bridgePath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
    if ($curBridgeSha -ne $expBridgeSha) {
      $bridgeUsed = Download-VerifiedAsset -Mirrors $DownloadMirrors -Tag $BestTag -RelFile ([string]$BestManifest.bridge_file) `
        -ExpectedSha $expBridgeSha -DestPath $bridgePath -TimeoutSec $DownloadTimeoutSec -OnProgress $null
      if ($bridgeUsed) {
        Write-Log "金山云端桥接 kdocs_bridge.ps1 已同步 ($bridgeUsed)"
        try {
          Get-CimInstance Win32_Process -Filter 'Name="powershell.exe"' -ErrorAction SilentlyContinue |
            Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match 'kdocs_bridge\.ps1' } |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        } catch {}
      }
    }
  }
  $appNm = if ($ConfigRef.Value.appName) { [string]$ConfigRef.Value.appName } else { '双表核对' }
  Ensure-SilentLaunchers -AppName $appNm
}

function Create-UpdateDialog {
  Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

  [xml]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="双表核对 · 检查更新" Width="500" SizeToContent="Height"
        WindowStartupLocation="CenterScreen" WindowStyle="None"
        AllowsTransparency="True" Background="Transparent" Topmost="True"
        FontFamily="Microsoft YaHei UI, PingFang SC, Segoe UI">
  <Window.Resources>
    <Style x:Key="ModernProgress" TargetType="ProgressBar">
      <Setter Property="Height" Value="8"/>
      <Setter Property="Background" Value="#E2E8F0"/>
      <Setter Property="Foreground">
        <Setter.Value>
          <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
            <GradientStop Color="#F59E0B" Offset="0"/>
            <GradientStop Color="#D97706" Offset="1"/>
          </LinearGradientBrush>
        </Setter.Value>
      </Setter>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid x:Name="TemplateRoot" SnapsToDevicePixels="True">
              <Border Background="{TemplateBinding Background}" CornerRadius="4"/>
              <Border CornerRadius="4" ClipToBounds="True">
                <Grid x:Name="PART_Track">
                  <Border x:Name="PART_Indicator" HorizontalAlignment="Left" CornerRadius="4" Background="{TemplateBinding Foreground}"/>
                </Grid>
              </Border>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsIndeterminate" Value="True">
                <Setter TargetName="PART_Indicator" Property="Width" Value="130"/>
                <Trigger.EnterActions>
                  <BeginStoryboard x:Name="IndetAnim">
                    <Storyboard RepeatBehavior="Forever" AutoReverse="True">
                      <ThicknessAnimation Storyboard.TargetName="PART_Indicator"
                        Storyboard.TargetProperty="Margin"
                        From="-30,0,0,0" To="330,0,0,0" Duration="0:0:0.9"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <StopStoryboard BeginStoryboardName="IndetAnim"/>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryBtn" TargetType="Button">
      <Setter Property="Background" Value="#0F172A"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="18,0"/>
      <Setter Property="Height" Value="36"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="9" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#1E293B"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Background" Value="#CBD5E1"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="GhostBtn" TargetType="Button">
      <Setter Property="Background" Value="#FFFFFF"/>
      <Setter Property="Foreground" Value="#475569"/>
      <Setter Property="BorderBrush" Value="#CBD5E1"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="FontWeight" Value="Medium"/>
      <Setter Property="Padding" Value="16,0"/>
      <Setter Property="Height" Value="36"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="9" SnapsToDevicePixels="True">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#F8FAFC"/>
                <Setter TargetName="Bd" Property="BorderBrush" Value="#94A3B8"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CloseBtn" TargetType="Button">
      <Setter Property="Width" Value="28"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="#64748B"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}" CornerRadius="14">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="#F1F5F9"/>
                <Setter Property="Foreground" Value="#0F172A"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Border Margin="18" Background="#FFFFFF" CornerRadius="16" BorderBrush="#E2E8F0" BorderThickness="1">
    <Border.Effect>
      <DropShadowEffect BlurRadius="22" ShadowDepth="6" Direction="270" Opacity="0.18" Color="#0F172A"/>
    </Border.Effect>
    <StackPanel>
      <!-- Draggable Header -->
      <Border x:Name="DragBar" Background="#FAFBFC" CornerRadius="16,16,0,0" BorderBrush="#F1F5F9" BorderThickness="0,0,0,1" Padding="20,15">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>

          <!-- Option 1 Amber Dual-Sheet Brand Icon -->
          <Border Grid.Column="0" Width="36" Height="36" CornerRadius="10" Margin="0,0,12,0">
            <Border.Background>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                <GradientStop Color="#F59E0B" Offset="0"/>
                <GradientStop Color="#D97706" Offset="1"/>
              </LinearGradientBrush>
            </Border.Background>
            <Canvas Width="24" Height="24">
              <Rectangle Canvas.Left="3" Canvas.Top="4" Width="8" Height="16" RadiusX="1.6" RadiusY="1.6" Stroke="#FFFFFF" StrokeThickness="1.8"/>
              <Rectangle Canvas.Left="13" Canvas.Top="4" Width="8" Height="16" RadiusX="1.6" RadiusY="1.6" Stroke="#FFFFFF" StrokeThickness="1.8"/>
              <Rectangle Canvas.Left="4.6" Canvas.Top="10.2" Width="4.8" Height="2.6" RadiusX="0.6" RadiusY="0.6" Fill="#FEF08A"/>
              <Rectangle Canvas.Left="14.6" Canvas.Top="10.2" Width="4.8" Height="2.6" RadiusX="0.6" RadiusY="0.6" Fill="#FEF08A"/>
              <Line X1="5" Y1="7.5" X2="9" Y2="7.5" Stroke="#FFFFFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="15" Y1="7.5" X2="19" Y2="7.5" Stroke="#FFFFFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="5" Y1="16" X2="9" Y2="16" Stroke="#FFFFFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
              <Line X1="15" Y1="16" X2="19" Y2="16" Stroke="#FFFFFF" StrokeThickness="1.6" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
            </Canvas>
          </Border>

          <StackPanel Grid.Column="1" VerticalAlignment="Center">
            <TextBlock x:Name="TxtTitle" Text="双表核对 · 软件更新" FontSize="15" FontWeight="Bold" Foreground="#0F172A"/>
            <TextBlock x:Name="TxtSub" Text="智能比对与一键标黄工具" FontSize="11.5" Foreground="#64748B" Margin="0,2,0,0"/>
          </StackPanel>

          <Border Grid.Column="2" Background="#FFFBEB" BorderBrush="#FDE68A" BorderThickness="1" CornerRadius="12" Padding="10,4" VerticalAlignment="Center" Margin="0,0,8,0">
            <TextBlock x:Name="TxtVerPill" Text="检查中" FontSize="11.5" FontWeight="SemiBold" Foreground="#B45309"/>
          </Border>

          <Button x:Name="BtnClose" Grid.Column="3" Style="{StaticResource CloseBtn}" Content="×" VerticalAlignment="Center"/>
        </Grid>
      </Border>

      <!-- Body -->
      <StackPanel Margin="22,18,22,20">
        <Grid Margin="0,0,0,10">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="TxtStatus" Grid.Column="0" Text="正在并发检测更新源…" FontSize="13.5" FontWeight="SemiBold" Foreground="#1E293B" TextTrimming="CharacterEllipsis"/>
          <TextBlock x:Name="TxtPct" Grid.Column="1" Text="" FontSize="12.5" FontWeight="SemiBold" Foreground="#D97706" Margin="10,0,0,0"/>
        </Grid>

        <ProgressBar x:Name="Prog" Style="{StaticResource ModernProgress}" Minimum="0" Maximum="100" Value="0" Margin="0,0,0,14"/>

        <Border Background="#F8FAFC" BorderBrush="#E2E8F0" BorderThickness="1" CornerRadius="10" Padding="14,12" Height="116" Margin="0,0,0,16">
          <ScrollViewer VerticalScrollBarVisibility="Auto">
            <TextBlock x:Name="TxtNotes" Text="正在对比远程版本清单，请稍候…" FontSize="12.5" Foreground="#334155" TextWrapping="Wrap" LineHeight="20"/>
          </ScrollViewer>
        </Border>

        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="TxtHint" Grid.Column="0" Text="本地数据不上传服务器" FontSize="11.5" Foreground="#94A3B8" VerticalAlignment="Center"/>
          <Button x:Name="BtnCancel" Grid.Column="1" Style="{StaticResource GhostBtn}" Content="取消" Margin="0,0,10,0"/>
          <Button x:Name="BtnUpdate" Grid.Column="2" Style="{StaticResource PrimaryBtn}" Content="立即更新" Visibility="Collapsed"/>
        </Grid>
      </StackPanel>
    </StackPanel>
  </Border>
</Window>
"@

  $reader = New-Object System.Xml.XmlNodeReader $xaml
  $win = [System.Windows.Markup.XamlReader]::Load($reader)
  $icoLocal = Join-Path $AppRoot 'app.ico'
  if (Test-Path $icoLocal) {
    try { $win.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]::new($icoLocal)) } catch {}
  }

  $dragBar = $win.FindName('DragBar')
  if ($dragBar) {
    $dragBar.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch {} })
  }

  return @{
    Window = $win
    Title = $win.FindName('TxtTitle')
    Sub = $win.FindName('TxtSub')
    VerPill = $win.FindName('TxtVerPill')
    Status = $win.FindName('TxtStatus')
    Pct = $win.FindName('TxtPct')
    Notes = $win.FindName('TxtNotes')
    Hint = $win.FindName('TxtHint')
    Prog = $win.FindName('Prog')
    BtnUpdate = $win.FindName('BtnUpdate')
    BtnCancel = $win.FindName('BtnCancel')
    BtnClose = $win.FindName('BtnClose')
  }
}

Ensure-SilentLaunchers

$state = if (Test-Path $CurrentPath) {
  Get-Content -Raw -Encoding UTF8 $CurrentPath | ConvertFrom-Json
} else {
  [PSCustomObject]@{ current = ''; previous = ''; updated_at = ''; source_mirror = '' }
}

$localHtml = if ($state.current) { Join-Path (Join-Path $VersionsDir $state.current) 'index.html' } else { '' }
if (-not $localHtml -or -not (Test-Path $localHtml)) {
  $fallback = Get-ChildItem -Path $VersionsDir -Filter 'index.html' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($fallback) {
    $localHtml = $fallback.FullName
  }
}

# Instant launch on normal startup: open local app right away, then quietly check for updates in background
if (-not $CheckUpdate -and $localHtml -and (Test-Path $localHtml)) {
  Launch-AppHtml -HtmlPath $localHtml
}

$mutexCreated = $false
$mutex = New-Object System.Threading.Mutex($false, 'Local\XlsxPairCheck_Updater_Mutex', [ref]$mutexCreated)
$hasLock = $false
$ui = $null
try {
  $waitMs = if ($CheckUpdate) { 1500 } else { 0 }
  try {
    $hasLock = $mutex.WaitOne($waitMs)
  } catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
  }
  if (-not $hasLock) {
    Write-Log "已有检查更新窗口正在运行，本次退出"
    exit 0
  }

  $config = Load-UpdaterConfig
  $timeoutSec = if ($config.timeoutSec) { [int]$config.timeoutSec } else { 6 }
  $downloadTimeoutSec = if ($config.downloadTimeoutSec) { [int]$config.downloadTimeoutSec } else { 60 }

  $script:WantUpdate = $false
  $script:Cancelled = $false
  $script:IsDownloading = $false
  $script:UseNoProxy = $false
  $script:DecisionFrame = $null

  $wireDialogEvents = {
    param($dlg)
    $dlg.BtnUpdate.Add_Click({
      $script:WantUpdate = $true
      if ($script:DecisionFrame) { $script:DecisionFrame.Continue = $false }
    })
    $closeHandler = {
      $script:Cancelled = $true
      if ($script:IsDownloading) {
        try {
          $dlg.Status.Text = '正在取消下载…'
          $dlg.BtnCancel.IsEnabled = $false
          $dlg.BtnClose.IsEnabled = $false
        } catch {}
        return
      }
      if ($script:DecisionFrame) { $script:DecisionFrame.Continue = $false }
      $dlg.Window.Close()
    }
    $dlg.BtnCancel.Add_Click($closeHandler)
    $dlg.BtnClose.Add_Click($closeHandler)
    $dlg.Window.Add_Closing({
      if ($script:IsDownloading) {
        $script:Cancelled = $true
        $_.Cancel = $true
        try {
          $dlg.Status.Text = '正在取消下载…'
          $dlg.BtnCancel.IsEnabled = $false
          $dlg.BtnClose.IsEnabled = $false
        } catch {}
        return
      }
      if (-not $script:WantUpdate) { $script:Cancelled = $true }
      if ($script:DecisionFrame) { $script:DecisionFrame.Continue = $false }
    })
    $dlg.Window.Add_Closed({
      if ($script:DecisionFrame) { $script:DecisionFrame.Continue = $false }
    })
  }

  if ($CheckUpdate -or -not $localHtml -or -not (Test-Path $localHtml)) {
    $ui = Create-UpdateDialog
    & $wireDialogEvents $ui
    $ui.VerPill.Text = if ($state.current) { "当前 v$($state.current)" } else { '首次拉取' }
    $ui.Status.Text = "正在并发检测 $($config.mirrors.Count) 个国内更新源…"
    $ui.Notes.Text = "当前本地版本：v$($state.current)`n正在对比远程版本清单，请稍候…"
    $ui.Prog.IsIndeterminate = $true
    $ui.Pct.Text = '检测中…'
    $ui.Window.Show()
    Pump-Ui

    Write-Log "手动检查更新，当前本地版本: v$($state.current)"
    $candidates = Check-MirrorsParallel -Config $config -TimeoutSec $timeoutSec -OnTick {
      return (-not $script:Cancelled -and $ui.Window.IsVisible)
    }
    if ($null -eq $candidates) { exit 0 }
    if (-not $candidates -or $candidates.Count -eq 0) {
      Write-Log '系统代理通道未连通，自动切换直连模式重试…'
      $ui.Status.Text = '系统代理未连通，正在切换直连模式重试…'
      $ui.Pct.Text = '重试中…'
      Pump-Ui
      $candidates = Check-MirrorsParallel -Config $config -TimeoutSec $timeoutSec -NoProxy -OnTick {
        return (-not $script:Cancelled -and $ui.Window.IsVisible)
      }
      if ($null -eq $candidates) { exit 0 }
      if ($candidates.Count -gt 0) { $script:UseNoProxy = $true }
    }
    $ui.Prog.IsIndeterminate = $false
    $ui.Pct.Text = ''
  } else {
    Write-Log "启动后台静默检查更新，当前本地版本: v$($state.current)"
    $candidates = Check-MirrorsParallel -Config $config -TimeoutSec $timeoutSec -OnTick $null
    if (-not $candidates -or $candidates.Count -eq 0) {
      Write-Log '系统代理通道未连通，后台自动切换直连模式重试…'
      $candidates = Check-MirrorsParallel -Config $config -TimeoutSec $timeoutSec -NoProxy -OnTick $null
      if ($candidates -and $candidates.Count -gt 0) { $script:UseNoProxy = $true }
    }
  }

  if (-not $candidates -or $candidates.Count -eq 0) {
    if ($ui) {
      $ui.Prog.IsIndeterminate = $false
      $ui.Prog.Value = 0
      $ui.VerPill.Text = '离线模式'
      $ui.Status.Text = "暂时连不上更新服务器（本地 v$($state.current) 可继续使用）"
      $ui.Notes.Text = '请确认网络连接后重试，或点击「关闭」继续使用当前本地版本。'
      $ui.BtnCancel.Content = '关闭'
      Wait-UiDecision { -not $ui.Window.IsVisible -or $script:Cancelled }
    }
    exit 0
  }

  $best = $candidates[0]
  foreach ($c in $candidates) {
    if ((Compare-SemVer $c.version $best.version) -gt 0) { $best = $c }
  }
  $bestVer = $best.version
  $bestManifest = $best.manifest
  $bestTag = if ($bestManifest.tag) { [string]$bestManifest.tag } else { '' }
  $downloadMirrors = Build-DownloadMirrors -Candidates $candidates -Config $config -BestVer $bestVer -BestTag $bestTag

  if ($ui) {
    $ui.Status.Text = '正在同步更新组件…'
    $ui.Prog.IsIndeterminate = $true
    Pump-Ui
  }
  Sync-ConfigAndUpdater -BestManifest $bestManifest -DownloadMirrors $downloadMirrors -BestTag $bestTag `
    -ConfigRef ([ref]$config) -DownloadTimeoutSec $downloadTimeoutSec -SkipSelf ([bool]$SkipSelfUpdate)
  if ($ui) { $ui.Prog.IsIndeterminate = $false }

  $needUpdate = [string]::IsNullOrWhiteSpace($state.current) -or ((Compare-SemVer $bestVer $state.current) -gt 0) -or (-not $localHtml) -or (-not (Test-Path $localHtml))

  if (-not $needUpdate) {
    Write-Log "检查完成：当前已是最新版本 v$($state.current)"
    if ($ui) {
      $ui.Prog.IsIndeterminate = $false
      $ui.Prog.Value = 100
      $ui.Pct.Text = '已是最新'
      $ui.VerPill.Text = "v$($state.current)"
      $ui.Status.Text = "当前已是最新版本 v$($state.current)"
      $noteStr = if ($bestManifest.notes) { [string]$bestManifest.notes } else { '当前版本为最新稳定版。' }
      $ui.Notes.Text = "当前版本：v$($state.current)`n`n版本说明：`n$noteStr"
      $ui.BtnCancel.Content = '关闭'
      Wait-UiDecision { -not $ui.Window.IsVisible -or $script:Cancelled }
    }
    exit 0
  }

  if (-not $ui) {
    Start-Sleep -Milliseconds 800
    $ui = Create-UpdateDialog
    & $wireDialogEvents $ui
    $ui.Window.Show()
    $ui.Window.Activate() | Out-Null
    Pump-Ui
  }

  $ui.Prog.IsIndeterminate = $false
  $ui.Prog.Value = 0
  $ui.Pct.Text = ''
  $expectedHtmlSize = if ($bestManifest.size) { [long]$bestManifest.size } else { 0 }
  $sizeMb = if ($expectedHtmlSize -gt 0) { [Math]::Round(([double]$expectedHtmlSize) / 1MB, 1) } else { 9.5 }
  $noteStr = if ($bestManifest.notes) { [string]$bestManifest.notes } else { '性能优化与体验改进' }
  $ui.VerPill.Text = if ($state.current) { "v$($state.current) -> v$bestVer" } else { "v$bestVer" }
  $ui.Status.Text = "发现新版本 v$bestVer（约 ${sizeMb} MB）"
  $ui.Notes.Text = "本次更新内容：`n$noteStr`n`n更新完成后会自动清理老版本；如需继续使用当前版本，可点击「暂不更新」。"
  $ui.BtnUpdate.Visibility = [System.Windows.Visibility]::Visible
  $ui.BtnUpdate.IsEnabled = $true
  $ui.BtnCancel.Content = '暂不更新'

  Wait-UiDecision { -not $ui.Window.IsVisible -or $script:WantUpdate -or $script:Cancelled }

  if ($script:Cancelled -or -not $script:WantUpdate -or -not $ui.Window.IsVisible) {
    Write-Log "用户选择暂不更新，保留本地 v$($state.current)"
    exit 0
  }

  $script:IsDownloading = $true
  $script:Cancelled = $false
  $ui.BtnUpdate.IsEnabled = $false
  $ui.BtnCancel.IsEnabled = $true
  $ui.BtnCancel.Content = '取消下载'
  $ui.BtnClose.IsEnabled = $true
  $ui.Prog.IsIndeterminate = $true
  $ui.Status.Text = "正在连接国内加速源准备下载 v$bestVer…"
  $ui.Pct.Text = '连接中…'
  Pump-Ui

  $relFile = if ($bestManifest.file) { [string]$bestManifest.file } else { 'index.html' }
  $targetDir = Join-Path $VersionsDir $bestVer
  $targetHtml = Join-Path $targetDir 'index.html'
  $statusCb = {
    param($idx, $totalMirrors, $mirrorUrl)
    try {
      $mirrorHost = try { ([Uri]$mirrorUrl).Host } catch { '' }
      $hostSuffix = if ($mirrorHost) { " · $mirrorHost" } else { '' }
      $ui.Prog.IsIndeterminate = $true
      $ui.Status.Text = "正在连接加速源 ($idx/$totalMirrors$hostSuffix)…"
      $ui.Pct.Text = '连接中…'
      Pump-Ui
    } catch {}
  }
  $progressCb = {
    param($done, $total, $speedBps)
    try {
      if ($ui.Prog.IsIndeterminate) { $ui.Prog.IsIndeterminate = $false }
      $mb = [Math]::Round($done / 1MB, 1)
      $speedStr = if ($speedBps -ge 1048576) {
        "{0:N1} MB/s" -f ($speedBps / 1MB)
      } elseif ($speedBps -gt 0) {
        "{0} KB/s" -f [Math]::Max(1, [int]($speedBps / 1024))
      } else { '' }
      if ($total -gt 0) {
        $pct = [Math]::Min(100, [int](($done * 100) / $total))
        $totalMb = [Math]::Round($total / 1MB, 1)
        $ui.Prog.Value = $pct
        $ui.Pct.Text = if ($speedStr) { "$pct% · ${mb}/${totalMb} MB · $speedStr" } else { "$pct% · ${mb}/${totalMb} MB" }
        $ui.Status.Text = "正在下载新版本 v$bestVer…"
      } else {
        $ui.Pct.Text = if ($speedStr) { "${mb} MB · $speedStr" } else { "${mb} MB" }
        $ui.Status.Text = "正在下载新版本 v$bestVer…"
      }
      Pump-Ui
    } catch {}
  }

  $usedMirror = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $relFile `
    -ExpectedSha $bestManifest.sha256 -DestPath $targetHtml -TimeoutSec $downloadTimeoutSec -OnProgress $progressCb `
    -ExpectedSize $expectedHtmlSize -OnStatus $statusCb -PreferNoProxy:$script:UseNoProxy `
    -ShouldAbort { return [bool]$script:Cancelled }
  $script:IsDownloading = $false

  if ($script:Cancelled) {
    Write-Log "用户取消了下载 v$bestVer，保留本地 v$($state.current)"
    try { $ui.Window.Close() } catch {}
    exit 0
  }

  if (-not $usedMirror) {
    $ui.Prog.IsIndeterminate = $false
    $ui.Prog.Value = 0
    $ui.Pct.Text = '失败'
    $ui.Status.Text = '下载失败，原版本不受影响，仍可继续使用'
    $ui.BtnCancel.IsEnabled = $true
    $ui.BtnClose.IsEnabled = $true
    $ui.BtnCancel.Content = '关闭'
    Wait-UiDecision { -not $ui.Window.IsVisible -or $script:Cancelled }
    exit 1
  }

  Save-JsonNoBom -Path (Join-Path $targetDir 'manifest.json') -Object $bestManifest

  if ($bestManifest.icon_sha256 -and $bestManifest.icon_file) {
    $icoPath = Join-Path $AppRoot 'app.ico'
    $expectedIcoSha = ([string]$bestManifest.icon_sha256).ToLowerInvariant()
    $curIcoSha = if (Test-Path $icoPath) { (Get-FileHash -Path $icoPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
    if ($curIcoSha -ne $expectedIcoSha) {
      $icoUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile ([string]$bestManifest.icon_file) `
        -ExpectedSha $expectedIcoSha -DestPath $icoPath -TimeoutSec $downloadTimeoutSec -OnProgress $null
      if ($icoUsed) {
        Write-Log "桌面图标已更新 ($icoUsed)"
        try {
          $shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$($config.appName).lnk"
          if (Test-Path $shortcutPath) {
            $wsh = New-Object -ComObject WScript.Shell
            $sc = $wsh.CreateShortcut($shortcutPath)
            $sc.IconLocation = "$icoPath,0"
            $sc.Save()
          }
          Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public class XpcShell { [DllImport("shell32.dll")] public static extern void SHChangeNotify(uint wEventId, uint uFlags, IntPtr dwItem1, IntPtr dwItem2); }' -ErrorAction SilentlyContinue
          [XpcShell]::SHChangeNotify(0x08000000, 0, [IntPtr]::Zero, [IntPtr]::Zero)
        } catch {}
      }
    }
  }

  $oldVer = $state.current
  $state = [PSCustomObject]@{
    current = $bestVer
    version = $bestVer
    previous = ''
    hold_update = $false
    updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    source_mirror = $usedMirror
  }
  Save-JsonNoBom -Path $CurrentPath -Object $state

  $ui.Status.Text = "正在强制清理老版本 v$oldVer（仅保留唯一最新版本）…"
  Pump-Ui
  Get-ChildItem -Path $VersionsDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -ne $bestVer) {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $_.FullName
      Write-Log "已清理卸载老版本: v$($_.Name)"
    }
  }
  foreach ($legacy in @('Open-XiaoJing.vbs', 'updater.ps1.bak', 'shortcut-last-launch.txt', 'backups')) {
    $lp = Join-Path $AppRoot $legacy
    if (Test-Path $lp) {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $lp
      Write-Log "已清理旧版残留: $legacy"
    }
  }
  try {
    $vbsPath = Join-Path $AppRoot 'launch.vbs'
    $icoFile = Join-Path $AppRoot 'app.ico'
    $shortcutPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$($config.appName).lnk"
    if (Test-Path $vbsPath) {
      $wsh = New-Object -ComObject WScript.Shell
      $sc = $wsh.CreateShortcut($shortcutPath)
      $sc.TargetPath = "$env:WINDIR\System32\wscript.exe"
      $sc.Arguments = "`"$vbsPath`""
      $sc.WorkingDirectory = $AppRoot
      if (Test-Path $icoFile) { $sc.IconLocation = "$icoFile,0" }
      $sc.Save()
      Write-Log "已校验桌面快捷方式指向 launch.vbs"
    }
  } catch {}

  Write-Log "更新完成：v$oldVer -> v$bestVer (来源: $usedMirror)"
  $ui.Prog.Value = 100
  $ui.Pct.Text = '100%'
  $ui.Status.Text = "更新完成！老版本已清理，正在打开 v$bestVer…"
  Pause-UiNonBlocking -Milliseconds 550
  $ui.Window.Close()

  Close-OldAppWindows
  Launch-AppHtml -HtmlPath $targetHtml
} finally {
  if ($ui -and $ui.Window) {
    try { $ui.Window.Close() } catch {}
  }
  if ($hasLock) {
    try { $mutex.ReleaseMutex() } catch {}
  }
  $mutex.Dispose()
}
