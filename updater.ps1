param([switch]$CheckUpdate, [switch]$SkipSelfUpdate)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$LocalUpdaterVersion = '2.2.0'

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

function Ensure-ProtocolRegistered {
  try {
    $baseKey = 'HKCU:\Software\Classes\xlsxpaircheck'
    $cmdKey = "$baseKey\shell\open\command"
    $psExe = "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe"
    $expectedCmd = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$SelfPath`" -CheckUpdate"
    $curCmd = if (Test-Path $cmdKey) { (Get-ItemProperty -Path $cmdKey -Name '(default)' -ErrorAction SilentlyContinue).'(default)' } else { '' }
    if ($curCmd -ne $expectedCmd) {
      New-Item -Path $cmdKey -Force | Out-Null
      Set-ItemProperty -Path $baseKey -Name '(default)' -Value 'URL:XlsxPairCheck Protocol'
      New-ItemProperty -Path $baseKey -Name 'URL Protocol' -Value '' -PropertyType String -Force | Out-Null
      Set-ItemProperty -Path $cmdKey -Name '(default)' -Value $expectedCmd
    }
  } catch {}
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

function Launch-AppHtml {
  param([string]$HtmlPath)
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
  param([string]$Url, [int]$TimeoutSec)
  $req = [System.Net.HttpWebRequest]::Create($Url)
  $req.Method = 'GET'
  $req.Timeout = $TimeoutSec * 1000
  $req.ReadWriteTimeout = $TimeoutSec * 1000
  $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
  $req.UserAgent = "XlsxPairCheck-Updater/$LocalUpdaterVersion"
  $req.Headers.Add('Cache-Control', 'no-cache')
  $req.Headers.Add('Pragma', 'no-cache')
  try {
    $proxy = [System.Net.WebRequest]::GetSystemWebProxy()
    if ($proxy) {
      $proxy.Credentials = [System.Net.CredentialCache]::DefaultNetworkCredentials
      $req.Proxy = $proxy
    }
  } catch {}
  return $req
}

function Resolve-AssetUrl {
  param([string]$BaseUrl, [string]$Tag, [string]$RelFile, [long]$Ts)
  $cleanBase = $BaseUrl.TrimEnd('/')
  if ($cleanBase -match '(jsdelivr\.net|jsd\.onmicrosoft\.cn)' -and -not [string]::IsNullOrWhiteSpace($Tag)) {
    $taggedBase = $cleanBase -replace '@[^/]+$', "@$Tag"
    return "$taggedBase/$RelFile"
  }
  if ($cleanBase -match 'raw\.githubusercontent\.com' -and -not [string]::IsNullOrWhiteSpace($Tag)) {
    $taggedBase = $cleanBase -replace '/main$', "/$Tag"
    return "$taggedBase/$RelFile"
  }
  return "$cleanBase/$RelFile?t=$Ts"
}

function Invoke-FastDownload {
  param([string]$Url, [string]$OutFile, [int]$TimeoutSec, [scriptblock]$OnProgress)
  $req = New-HttpRequest -Url $Url -TimeoutSec $TimeoutSec
  $resp = $null
  $inStream = $null
  $outStream = $null
  try {
    $resp = $req.GetResponse()
    $total = [long]$resp.ContentLength
    $inStream = $resp.GetResponseStream()
    $outStream = [System.IO.File]::Create($OutFile)
    $buf = New-Object byte[] 65536
    $done = [long]0
    $lastTick = [Environment]::TickCount
    while (($read = $inStream.Read($buf, 0, $buf.Length)) -gt 0) {
      $outStream.Write($buf, 0, $read)
      $done += $read
      $now = [Environment]::TickCount
      if (($now - $lastTick) -ge 120) {
        $lastTick = $now
        if ($OnProgress) { & $OnProgress $done $total }
      }
    }
    if ($OnProgress) { & $OnProgress $done $total }
  } finally {
    if ($outStream) { $outStream.Dispose() }
    if ($inStream) { $inStream.Dispose() }
    if ($resp) { $resp.Close() }
  }
}

function Download-VerifiedAsset {
  param([string[]]$Mirrors, [string]$Tag, [string]$RelFile, [string]$ExpectedSha, [string]$DestPath, [int]$TimeoutSec, [scriptblock]$OnProgress)
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $expected = ([string]$ExpectedSha).ToLowerInvariant()
  foreach ($m in $Mirrors) {
    $url = Resolve-AssetUrl -BaseUrl $m -Tag $Tag -RelFile $RelFile -Ts $ts
    $tmpFile = Join-Path $env:TEMP ("xlsx_pair_check_" + [Guid]::NewGuid().ToString('N') + ".tmp")
    Write-Log "尝试下载 ${RelFile}: $url"
    try {
      Invoke-FastDownload -Url $url -OutFile $tmpFile -TimeoutSec $TimeoutSec -OnProgress $OnProgress
      $actual = (Get-FileHash -Path $tmpFile -Algorithm SHA256).Hash.ToLowerInvariant()
      if ($actual -ne $expected) {
        throw "SHA-256 校验失败 (expected=$expected, actual=$actual)"
      }
      $parent = Split-Path -Parent $DestPath
      if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
      Move-Item -Force -Path $tmpFile -Destination $DestPath
      return $m
    } catch {
      Write-Log "下载/校验失败 ($url): $($_.Exception.Message)"
    } finally {
      if (Test-Path $tmpFile) { Remove-Item -Force -ErrorAction SilentlyContinue $tmpFile }
    }
  }
  return $null
}

Ensure-ProtocolRegistered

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

# Fast path: normal launch opens local version immediately with zero network wait
if (-not $CheckUpdate -and $localHtml -and (Test-Path $localHtml)) {
  Launch-AppHtml -HtmlPath $localHtml
  exit 0
}

# Update-check path: show UI, query all mirrors in parallel, show release notes & progress bar
$mutexCreated = $false
$mutex = New-Object System.Threading.Mutex($false, 'Local\XlsxPairCheck_Updater_Mutex', [ref]$mutexCreated)
$hasLock = $false
$form = $null
try {
  try {
    $hasLock = $mutex.WaitOne(1500)
  } catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
  }
  if (-not $hasLock) {
    Write-Log "已有检查更新窗口正在运行，本次退出"
    exit 0
  }

  $config = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
  $timeoutSec = if ($config.timeoutSec) { [int]$config.timeoutSec } else { 4 }
  $downloadTimeoutSec = if ($config.downloadTimeoutSec) { [int]$config.downloadTimeoutSec } else { 60 }

  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  [System.Windows.Forms.Application]::EnableVisualStyles()

  $form = New-Object System.Windows.Forms.Form
  $form.Text = '双表核对 · 检查更新'
  $form.Size = New-Object System.Drawing.Size(470, 320)
  $form.StartPosition = 'CenterScreen'
  $form.FormBorderStyle = 'FixedDialog'
  $form.MaximizeBox = $false
  $form.MinimizeBox = $false
  $form.TopMost = $true
  $form.BackColor = [System.Drawing.Color]::White
  $form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9.5)
  $icoLocal = Join-Path $AppRoot 'app.ico'
  if (Test-Path $icoLocal) {
    try { $form.Icon = New-Object System.Drawing.Icon($icoLocal) } catch {}
  }

  $lblTitle = New-Object System.Windows.Forms.Label
  $lblTitle.Text = '双表核对 · 版本更新'
  $lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
  $lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(20, 37, 59)
  $lblTitle.Location = New-Object System.Drawing.Point(20, 16)
  $lblTitle.Size = New-Object System.Drawing.Size(420, 26)
  $form.Controls.Add($lblTitle)

  $lblStatus = New-Object System.Windows.Forms.Label
  $lblStatus.Text = "正在并发检测 $($config.mirrors.Count) 个国内更新源…"
  $lblStatus.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
  $lblStatus.Location = New-Object System.Drawing.Point(20, 48)
  $lblStatus.Size = New-Object System.Drawing.Size(420, 22)
  $form.Controls.Add($lblStatus)

  $txtNotes = New-Object System.Windows.Forms.TextBox
  $txtNotes.Multiline = $true
  $txtNotes.ReadOnly = $true
  $txtNotes.ScrollBars = 'Vertical'
  $txtNotes.BackColor = [System.Drawing.Color]::FromArgb(247, 249, 252)
  $txtNotes.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
  $txtNotes.BorderStyle = 'FixedSingle'
  $txtNotes.Location = New-Object System.Drawing.Point(20, 78)
  $txtNotes.Size = New-Object System.Drawing.Size(416, 114)
  $txtNotes.Text = "当前本地版本：v$($state.current)`r`n正在对比远程版本清单，请稍候…"
  $form.Controls.Add($txtNotes)

  $prog = New-Object System.Windows.Forms.ProgressBar
  $prog.Location = New-Object System.Drawing.Point(20, 204)
  $prog.Size = New-Object System.Drawing.Size(416, 20)
  $prog.Style = 'Marquee'
  $prog.MarqueeAnimationSpeed = 25
  $form.Controls.Add($prog)

  $btnUpdate = New-Object System.Windows.Forms.Button
  $btnUpdate.Text = '立即更新'
  $btnUpdate.Location = New-Object System.Drawing.Point(236, 236)
  $btnUpdate.Size = New-Object System.Drawing.Size(96, 32)
  $btnUpdate.BackColor = [System.Drawing.Color]::FromArgb(23, 88, 196)
  $btnUpdate.ForeColor = [System.Drawing.Color]::White
  $btnUpdate.FlatStyle = 'Flat'
  $btnUpdate.Visible = $false
  $form.Controls.Add($btnUpdate)

  $btnCancel = New-Object System.Windows.Forms.Button
  $btnCancel.Text = '取消'
  $btnCancel.Location = New-Object System.Drawing.Point(340, 236)
  $btnCancel.Size = New-Object System.Drawing.Size(96, 32)
  $btnCancel.FlatStyle = 'Flat'
  $form.Controls.Add($btnCancel)

  $script:WantUpdate = $false
  $script:Cancelled = $false
  $btnUpdate.Add_Click({ $script:WantUpdate = $true })
  $btnCancel.Add_Click({ $script:Cancelled = $true; $form.Close() })
  $form.Add_FormClosing({ if (-not $script:WantUpdate) { $script:Cancelled = $true } })

  $form.Show()
  [System.Windows.Forms.Application]::DoEvents()

  Write-Log "开始并发检查更新，当前本地版本: v$($state.current)"

  # Fire all mirror checks concurrently so check finishes in ~1-2 seconds
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $jobs = @()
  foreach ($mirror in $config.mirrors) {
    $baseUrl = $mirror.TrimEnd('/')
    $manifestUrl = "$baseUrl/manifest.json?t=$ts"
    try {
      $req = New-HttpRequest -Url $manifestUrl -TimeoutSec $timeoutSec
      $task = $req.GetResponseAsync()
      $jobs += [PSCustomObject]@{ baseUrl = $baseUrl; req = $req; task = $task }
    } catch {
      Write-Log "并发请求创建失败 ($baseUrl): $($_.Exception.Message)"
    }
  }

  $deadline = [Environment]::TickCount + ($timeoutSec * 1000) + 600
  while ([Environment]::TickCount -lt $deadline -and -not $script:Cancelled -and $form.Visible) {
    [System.Windows.Forms.Application]::DoEvents()
    $pendingCount = @($jobs | Where-Object { -not $_.task.IsCompleted }).Count
    if ($pendingCount -eq 0) { break }
    Start-Sleep -Milliseconds 35
  }

  if ($script:Cancelled -or -not $form.Visible) {
    foreach ($j in $jobs) { try { $j.req.Abort() } catch {} }
    exit 0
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
          Write-Log "镜像返回 v${ver}: $($j.baseUrl)"
          $candidates += [PSCustomObject]@{ baseUrl = $j.baseUrl; version = $ver; manifest = $m }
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

  $prog.Style = 'Continuous'
  if ($candidates.Count -eq 0) {
    $prog.Value = 0
    $lblStatus.Text = "暂时连不上更新服务器（本地 v$($state.current) 仍可正常使用）"
    $txtNotes.Text = "请确认网络连接后重试，或直接关闭此窗口继续使用当前本地版本。"
    $btnCancel.Text = '关闭'
    while ($form.Visible -and -not $script:Cancelled) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 40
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
  $needUpdate = [string]::IsNullOrWhiteSpace($state.current) -or ((Compare-SemVer $bestVer $state.current) -gt 0) -or (-not $localHtml) -or (-not (Test-Path $localHtml))

  if (-not $needUpdate) {
    $prog.Value = 100
    $lblStatus.Text = "当前已是最新版本 v$($state.current)"
    $noteStr = if ($bestManifest.notes) { [string]$bestManifest.notes } else { '当前版本为最新稳定版。' }
    $txtNotes.Text = "当前版本：v$($state.current)`r`n最新说明：$noteStr"
    $btnCancel.Text = '关闭'
    Write-Log "检查完成：当前已是最新版本 v$($state.current)"
    while ($form.Visible -and -not $script:Cancelled) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 40
    }
    exit 0
  }

  $prog.Value = 0
  $sizeMb = if ($bestManifest.size) { [Math]::Round(([double]$bestManifest.size) / 1MB, 1) } else { 9.5 }
  $noteStr = if ($bestManifest.notes) { [string]$bestManifest.notes } else { '性能优化与体验改进' }
  $lblStatus.Text = "发现新版本 v$bestVer（当前 v$($state.current) · 约 ${sizeMb} MB）"
  $txtNotes.Text = "【更新内容】`r`n$noteStr`r`n`r`n更新完成后会自动清理并卸载老版本；如暂时不想更新，可点「暂不更新」继续使用旧版。"
  $btnUpdate.Visible = $true
  $btnUpdate.Enabled = $true
  $btnCancel.Text = '暂不更新'

  while ($form.Visible -and -not $script:WantUpdate -and -not $script:Cancelled) {
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 40
  }

  if ($script:Cancelled -or -not $script:WantUpdate -or -not $form.Visible) {
    Write-Log "用户选择暂不更新，保留本地 v$($state.current)"
    exit 0
  }

  # Perform actual download + verification + old version cleanup
  $btnUpdate.Enabled = $false
  $btnCancel.Enabled = $false
  $lblStatus.Text = "正在准备下载 v$bestVer…"
  [System.Windows.Forms.Application]::DoEvents()

  $mirrorsWithBest = @($candidates | Where-Object { $_.version -eq $bestVer } | ForEach-Object { $_.baseUrl })
  if (-not [string]::IsNullOrWhiteSpace($bestTag)) {
    $otherTagMirrors = @($config.mirrors | Where-Object { ($_ -match '(jsdelivr\.net|jsd\.onmicrosoft\.cn|raw\.githubusercontent\.com)') -and ($mirrorsWithBest -notcontains $_.TrimEnd('/')) })
    $downloadMirrors = @($mirrorsWithBest + $otherTagMirrors)
  } else {
    $downloadMirrors = $mirrorsWithBest
  }

  # Self-update config.json if newer
  if ($bestManifest.config_version -and $bestManifest.config_sha256) {
    $localCfgVer = if ($config.configVersion) { [string]$config.configVersion } else { '0.0.0' }
    if ((Compare-SemVer ([string]$bestManifest.config_version) $localCfgVer) -gt 0) {
      $cfgFile = if ($bestManifest.config_file) { [string]$bestManifest.config_file } else { 'config.json' }
      $cfgUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $cfgFile `
        -ExpectedSha $bestManifest.config_sha256 -DestPath $ConfigPath -TimeoutSec $downloadTimeoutSec -OnProgress $null
      if ($cfgUsed) {
        Write-Log "镜像配置已自更新到 v$($bestManifest.config_version)"
        $config = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
      }
    }
  }

  # Download new index.html with real progress bar
  $relFile = if ($bestManifest.file) { [string]$bestManifest.file } else { 'index.html' }
  $targetDir = Join-Path $VersionsDir $bestVer
  $targetHtml = Join-Path $targetDir 'index.html'
  $progressCb = {
    param($done, $total)
    $mb = [Math]::Round($done / 1MB, 1)
    if ($total -gt 0) {
      $pct = [Math]::Min(100, [int](($done * 100) / $total))
      $prog.Value = $pct
      $lblStatus.Text = "正在下载新版本 v$bestVer... $pct%（${mb} / ${sizeMb} MB）"
    } else {
      $lblStatus.Text = "正在下载新版本 v$bestVer... 已下载 ${mb} MB"
    }
    [System.Windows.Forms.Application]::DoEvents()
  }

  $usedMirror = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $relFile `
    -ExpectedSha $bestManifest.sha256 -DestPath $targetHtml -TimeoutSec $downloadTimeoutSec -OnProgress $progressCb

  if (-not $usedMirror) {
    $prog.Value = 0
    $lblStatus.Text = '下载失败，原版本不受影响，仍可继续使用'
    $btnCancel.Enabled = $true
    $btnCancel.Text = '关闭'
    while ($form.Visible -and -not $script:Cancelled) {
      [System.Windows.Forms.Application]::DoEvents()
      Start-Sleep -Milliseconds 40
    }
    exit 1
  }

  Save-JsonNoBom -Path (Join-Path $targetDir 'manifest.json') -Object $bestManifest

  # Sync desktop shortcut icon if changed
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

  # Save current state & uninstall all older cached versions
  $oldVer = $state.current
  $state = [PSCustomObject]@{
    current = $bestVer
    previous = ''
    updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    source_mirror = $usedMirror
  }
  Save-JsonNoBom -Path $CurrentPath -Object $state

  $lblStatus.Text = "正在清理老版本 v$oldVer…"
  [System.Windows.Forms.Application]::DoEvents()
  Get-ChildItem -Path $VersionsDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    if ($_.Name -ne $bestVer) {
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $_.FullName
      Write-Log "已清理卸载老版本: v$($_.Name)"
    }
  }

  # Self-update updater.ps1 at the end so next run uses newest updater
  if (-not $SkipSelfUpdate -and $bestManifest.updater_version -and $bestManifest.updater_sha256) {
    if ((Compare-SemVer ([string]$bestManifest.updater_version) $LocalUpdaterVersion) -gt 0) {
      $updFile = if ($bestManifest.updater_file) { [string]$bestManifest.updater_file } else { 'updater.ps1' }
      $tmpUpd = Join-Path $AppRoot 'updater.ps1.new'
      $updUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $updFile `
        -ExpectedSha $bestManifest.updater_sha256 -DestPath $tmpUpd -TimeoutSec $downloadTimeoutSec -OnProgress $null
      if ($updUsed -and (Test-Path $tmpUpd)) {
        Copy-Item -Force $SelfPath (Join-Path $AppRoot 'updater.ps1.bak')
        Move-Item -Force $tmpUpd $SelfPath
        Write-Log "更新器已同步升级到 v$($bestManifest.updater_version)"
      }
    }
  }

  Write-Log "更新完成：v$oldVer -> v$bestVer (来源: $usedMirror)"
  $prog.Value = 100
  $lblStatus.Text = "更新成功！已清理老版本，正在打开 v$bestVer…"
  [System.Windows.Forms.Application]::DoEvents()
  Start-Sleep -Milliseconds 900
  $form.Close()

  Launch-AppHtml -HtmlPath $targetHtml
} finally {
  if ($form) {
    try { $form.Close(); $form.Dispose() } catch {}
  }
  if ($hasLock) {
    try { $mutex.ReleaseMutex() } catch {}
  }
  $mutex.Dispose()
}
