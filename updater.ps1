param([switch]$SkipSelfUpdate)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$LocalUpdaterVersion = '2.1.1'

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

$script:SplashForm = $null
$script:SplashLabel = $null

function Show-Splash {
  param([string]$Text)
  try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $form = New-Object System.Windows.Forms.Form
    $form.Text = '双表核对'
    $form.Size = New-Object System.Drawing.Size(360, 96)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedToolWindow'
    $form.ControlBox = $false
    $form.TopMost = $true
    $form.BackColor = [System.Drawing.Color]::White

    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Text
    $label.AutoSize = $false
    $label.Dock = 'Fill'
    $label.TextAlign = 'MiddleCenter'
    $label.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10)
    $label.ForeColor = [System.Drawing.Color]::FromArgb(20, 37, 59)
    $form.Controls.Add($label)

    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    $script:SplashForm = $form
    $script:SplashLabel = $label
  } catch {
    $script:SplashForm = $null
    $script:SplashLabel = $null
  }
}

function Update-Splash {
  param([string]$Text)
  try {
    if ($script:SplashForm -and $script:SplashLabel) {
      $script:SplashLabel.Text = $Text
      $script:SplashLabel.Refresh()
      [System.Windows.Forms.Application]::DoEvents()
    }
  } catch {}
}

function Close-Splash {
  try {
    if ($script:SplashForm) {
      $script:SplashForm.Close()
      $script:SplashForm.Dispose()
      $script:SplashForm = $null
      $script:SplashLabel = $null
    }
  } catch {}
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

function Invoke-FastJson {
  param([string]$Url, [int]$TimeoutSec)
  $req = New-HttpRequest -Url $Url -TimeoutSec $TimeoutSec
  $resp = $null
  $stream = $null
  $reader = $null
  try {
    $resp = $req.GetResponse()
    $stream = $resp.GetResponseStream()
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
    $raw = $reader.ReadToEnd()
    return ($raw | ConvertFrom-Json)
  } finally {
    if ($reader) { $reader.Dispose() }
    if ($stream) { $stream.Dispose() }
    if ($resp) { $resp.Close() }
  }
}

function Invoke-FastDownload {
  param([string]$Url, [string]$OutFile, [int]$TimeoutSec, [string]$LabelPrefix)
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
      if (($now - $lastTick) -ge 200) {
        $lastTick = $now
        $mb = [Math]::Round($done / 1MB, 1)
        if ($total -gt 0) {
          $pct = [Math]::Min(100, [int](($done * 100) / $total))
          Update-Splash "$LabelPrefix ($pct% · ${mb} MB)"
        } else {
          Update-Splash "$LabelPrefix (${mb} MB)"
        }
      }
    }
  } finally {
    if ($outStream) { $outStream.Dispose() }
    if ($inStream) { $inStream.Dispose() }
    if ($resp) { $resp.Close() }
  }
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

function Download-VerifiedAsset {
  param([string[]]$Mirrors, [string]$Tag, [string]$RelFile, [string]$ExpectedSha, [string]$DestPath, [int]$TimeoutSec, [string]$LabelPrefix)
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  $expected = ([string]$ExpectedSha).ToLowerInvariant()
  foreach ($m in $Mirrors) {
    $url = Resolve-AssetUrl -BaseUrl $m -Tag $Tag -RelFile $RelFile -Ts $ts
    $tmpFile = Join-Path $env:TEMP ("xlsx_pair_check_" + [Guid]::NewGuid().ToString('N') + ".tmp")
    Write-Log "尝试下载 ${RelFile}: $url"
    try {
      Invoke-FastDownload -Url $url -OutFile $tmpFile -TimeoutSec $TimeoutSec -LabelPrefix $LabelPrefix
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

$mutexCreated = $false
$mutex = New-Object System.Threading.Mutex($false, 'Local\XlsxPairCheck_Updater_Mutex', [ref]$mutexCreated)
$hasLock = $false
try {
  try {
    $hasLock = $mutex.WaitOne(1500)
  } catch [System.Threading.AbandonedMutexException] {
    $hasLock = $true
  }
  if (-not $hasLock) {
    Write-Log "已有另一个启动实例正在运行，本次退出"
    exit 0
  }

  $config = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
  $state = if (Test-Path $CurrentPath) {
    Get-Content -Raw -Encoding UTF8 $CurrentPath | ConvertFrom-Json
  } else {
    [PSCustomObject]@{ current = ''; previous = ''; updated_at = ''; source_mirror = '' }
  }

  $timeoutSec = if ($config.timeoutSec) { [int]$config.timeoutSec } else { 4 }
  $downloadTimeoutSec = if ($config.downloadTimeoutSec) { [int]$config.downloadTimeoutSec } else { 60 }
  $keepVersions = if ($config.keepVersions) { [int]$config.keepVersions } else { 3 }

  Show-Splash "正在检查更新…"
  Write-Log "启动检查更新，当前本地版本: v$($state.current)，更新器版本: v$LocalUpdaterVersion"

  $candidates = @()
  $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  foreach ($mirror in $config.mirrors) {
    $baseUrl = $mirror.TrimEnd('/')
    $manifestUrl = "$baseUrl/manifest.json?t=$ts"
    try {
      $remoteManifest = Invoke-FastJson -Url $manifestUrl -TimeoutSec $timeoutSec
      if (-not $remoteManifest.version -or -not $remoteManifest.sha256) {
        Write-Log "镜像返回 manifest 不完整: $baseUrl"
        continue
      }
      $remoteVer = [string]$remoteManifest.version
      Write-Log "镜像返回 v${remoteVer}: $baseUrl"
      $candidates += [PSCustomObject]@{
        baseUrl = $baseUrl
        version = $remoteVer
        manifest = $remoteManifest
      }
    } catch {
      Write-Log "镜像检查失败 ($baseUrl): $($_.Exception.Message)"
    }
  }

  if ($candidates.Count -gt 0) {
    $best = $candidates[0]
    foreach ($c in $candidates) {
      if ((Compare-SemVer $c.version $best.version) -gt 0) {
        $best = $c
      }
    }
    $bestVer = $best.version
    $bestManifest = $best.manifest
    $bestTag = if ($bestManifest.tag) { [string]$bestManifest.tag } else { '' }

    $mirrorsWithBest = @($candidates | Where-Object { $_.version -eq $bestVer } | ForEach-Object { $_.baseUrl })
    if (-not [string]::IsNullOrWhiteSpace($bestTag)) {
      $otherTagMirrors = @($config.mirrors | Where-Object { ($_ -match '(jsdelivr\.net|jsd\.onmicrosoft\.cn|raw\.githubusercontent\.com)') -and ($mirrorsWithBest -notcontains $_.TrimEnd('/')) })
      $downloadMirrors = @($mirrorsWithBest + $otherTagMirrors)
    } else {
      $downloadMirrors = $mirrorsWithBest
    }

    # 1. Self-update config.json if newer
    if ($bestManifest.config_version -and $bestManifest.config_sha256) {
      $localCfgVer = if ($config.configVersion) { [string]$config.configVersion } else { '0.0.0' }
      if ((Compare-SemVer ([string]$bestManifest.config_version) $localCfgVer) -gt 0) {
        $cfgFile = if ($bestManifest.config_file) { [string]$bestManifest.config_file } else { 'config.json' }
        $cfgUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $cfgFile `
          -ExpectedSha $bestManifest.config_sha256 -DestPath $ConfigPath -TimeoutSec $downloadTimeoutSec -LabelPrefix "更新镜像配置"
        if ($cfgUsed) {
          Write-Log "镜像配置已自更新到 v$($bestManifest.config_version) ($cfgUsed)"
          $config = Get-Content -Raw -Encoding UTF8 $ConfigPath | ConvertFrom-Json
        }
      }
    }

    # 2. Self-update updater.ps1 if newer, then re-exec once with -SkipSelfUpdate
    if (-not $SkipSelfUpdate -and $bestManifest.updater_version -and $bestManifest.updater_sha256) {
      if ((Compare-SemVer ([string]$bestManifest.updater_version) $LocalUpdaterVersion) -gt 0) {
        $updFile = if ($bestManifest.updater_file) { [string]$bestManifest.updater_file } else { 'updater.ps1' }
        $tmpUpd = Join-Path $AppRoot 'updater.ps1.new'
        $updUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $updFile `
          -ExpectedSha $bestManifest.updater_sha256 -DestPath $tmpUpd -TimeoutSec $downloadTimeoutSec -LabelPrefix "升级更新器 v$($bestManifest.updater_version)"
        if ($updUsed -and (Test-Path $tmpUpd)) {
          Copy-Item -Force $SelfPath (Join-Path $AppRoot 'updater.ps1.bak')
          Move-Item -Force $tmpUpd $SelfPath
          Write-Log "更新器已自升级到 v$($bestManifest.updater_version)，正在重新拉起…"
          Close-Splash
          if ($hasLock) {
            try { $mutex.ReleaseMutex() } catch {}
            $hasLock = $false
          }
          & "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File $SelfPath -SkipSelfUpdate
          exit 0
        }
      }
    }

    # 3. Update index.html if newer version available or local file missing
    $localHtml = if ($state.current) { Join-Path (Join-Path $VersionsDir $state.current) 'index.html' } else { '' }
    $needUpdate = [string]::IsNullOrWhiteSpace($state.current) -or ((Compare-SemVer $bestVer $state.current) -gt 0) -or (-not (Test-Path $localHtml))

    if ($needUpdate) {
      Update-Splash "发现新版本 v$bestVer，正在下载…"
      $relFile = if ($bestManifest.file) { [string]$bestManifest.file } else { 'index.html' }
      $targetDir = Join-Path $VersionsDir $bestVer
      $targetHtml = Join-Path $targetDir 'index.html'
      $usedMirror = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile $relFile `
        -ExpectedSha $bestManifest.sha256 -DestPath $targetHtml -TimeoutSec $downloadTimeoutSec -LabelPrefix "正在下载 v$bestVer"
      if ($usedMirror) {
        Save-JsonNoBom -Path (Join-Path $targetDir 'manifest.json') -Object $bestManifest
        $prevVer = if ($state.current -and ($state.current -ne $bestVer)) { $state.current } else { $state.previous }
        $state = [PSCustomObject]@{
          current = $bestVer
          previous = $prevVer
          updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
          source_mirror = $usedMirror
        }
        Save-JsonNoBom -Path $CurrentPath -Object $state
        Write-Log "更新成功，已切换到 v$bestVer (来源: $usedMirror, 上一版本: $prevVer)"
      } else {
        Write-Log "新版本 v$bestVer 下载失败，回退使用本地版本 v$($state.current)"
      }
    } else {
      Write-Log "当前已是最新版本 v$($state.current)"
    }

    # 4. Sync desktop shortcut icon (app.ico) if updated remotely
    if ($bestManifest.icon_sha256 -and $bestManifest.icon_file) {
      $icoPath = Join-Path $AppRoot 'app.ico'
      $expectedIcoSha = ([string]$bestManifest.icon_sha256).ToLowerInvariant()
      $curIcoSha = if (Test-Path $icoPath) { (Get-FileHash -Path $icoPath -Algorithm SHA256).Hash.ToLowerInvariant() } else { '' }
      if ($curIcoSha -ne $expectedIcoSha) {
        $icoUsed = Download-VerifiedAsset -Mirrors $downloadMirrors -Tag $bestTag -RelFile ([string]$bestManifest.icon_file) `
          -ExpectedSha $expectedIcoSha -DestPath $icoPath -TimeoutSec $downloadTimeoutSec -LabelPrefix "更新桌面图标"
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
  }

  # Prune old versions while keeping current and previous
  try {
    $dirs = Get-ChildItem -Path $VersionsDir -Directory | Sort-Object LastWriteTime -Descending
    $protected = @($state.current, $state.previous) | Where-Object { $_ }
    $kept = 0
    foreach ($d in $dirs) {
      if ($protected -contains $d.Name) {
        $kept++
        continue
      }
      if ($kept -lt $keepVersions) {
        $kept++
        continue
      }
      Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $d.FullName
      Write-Log "清理旧版本缓存: $($d.Name)"
    }
  } catch {
    Write-Log "清理旧版本时出现警告: $($_.Exception.Message)"
  }

  $launchHtml = if ($state.current) { Join-Path (Join-Path $VersionsDir $state.current) 'index.html' } else { '' }
  if (-not $launchHtml -or -not (Test-Path $launchHtml)) {
    $fallback = Get-ChildItem -Path $VersionsDir -Filter 'index.html' -Recurse | Select-Object -First 1
    if ($fallback) {
      $launchHtml = $fallback.FullName
    } else {
      Close-Splash
      Write-Log "未找到任何可用的本地版本"
      Add-Type -AssemblyName System.Windows.Forms
      [System.Windows.Forms.MessageBox]::Show('未找到本地程序缓存，请检查网络连接或重新运行安装脚本。', '双表核对') | Out-Null
      exit 1
    }
  }

  Update-Splash "正在打开 v$($state.current)…"
  $uri = ([System.Uri]$launchHtml).AbsoluteUri
  $browser = Find-Browser
  if ($browser) {
    Write-Log "使用独立窗口模式启动 ($browser): $uri"
    Start-Process -FilePath $browser -ArgumentList "--app=$uri"
  } else {
    Write-Log "未检测到 Edge/Chrome，使用默认浏览器打开: $launchHtml"
    Start-Process -FilePath $launchHtml
  }
} finally {
  Close-Splash
  if ($hasLock) {
    try { $mutex.ReleaseMutex() } catch {}
  }
  $mutex.Dispose()
}
