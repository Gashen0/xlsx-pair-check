$ErrorActionPreference = 'Stop'
$BridgeVersion = '2.13.5'
$ListenUrl = 'http://127.0.0.1:18421/'
$HealthUrl = 'http://127.0.0.1:18421/health'

try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor 12288
} catch {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

Add-Type -AssemblyName System.Windows.Forms

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

[ComImport, Guid("30CBE57D-D9D0-452A-AB13-7AC5AC4825EE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IXpcUIA {
  void m0(); void m1();
  [return: MarshalAs(UnmanagedType.Interface)] object GetRootElement();
  [return: MarshalAs(UnmanagedType.Interface)] object ElementFromHandle(IntPtr hwnd);
  void m4(); void m5(); void m6(); void m7(); void m8(); void m9(); void m10();
  [return: MarshalAs(UnmanagedType.Interface)] object get_ControlViewWalker();
}

[ComImport, Guid("4042c624-389c-4afc-a630-9df854a541fc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IXpcWalker {
  [return: MarshalAs(UnmanagedType.Interface)] object GetParentElement([MarshalAs(UnmanagedType.Interface)] object el);
  [return: MarshalAs(UnmanagedType.Interface)] object GetFirstChildElement([MarshalAs(UnmanagedType.Interface)] object el);
  [return: MarshalAs(UnmanagedType.Interface)] object GetLastChildElement([MarshalAs(UnmanagedType.Interface)] object el);
  [return: MarshalAs(UnmanagedType.Interface)] object GetNextSiblingElement([MarshalAs(UnmanagedType.Interface)] object el);
}

[ComImport, Guid("D22108AA-8AC5-49A5-837B-37BBB3D7591E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IXpcEl {
  void SetFocus(); void GetRuntimeId(); void FindFirst(); void FindAll(); void m4(); void m5(); void m6();
  object GetCurrentPropertyValue(int id);
}

public class XpcNodeInfo {
  public int ControlType;
  public string Name;
  public string Value;
  public int Left;
  public int Top;
  public int Width;
  public int Height;
  public long Handle;
}

public class XpcWinAuto {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern IntPtr SetProcessDpiAwarenessContext(IntPtr value);
  public delegate bool EnumChildProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumChildProc cb, IntPtr lParam);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int maxCount);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);

  public static bool HasChildClass(long parentHwnd, string className) {
    if (parentHwnd <= 0 || string.IsNullOrEmpty(className)) return false;
    bool found = false;
    try {
      EnumChildWindows((IntPtr)parentHwnd, (h, l) => {
        if (!IsWindowVisible(h)) return true;
        var sb = new StringBuilder(128);
        if (GetClassName(h, sb, 128) > 0 && sb.ToString() == className) {
          found = true;
          return false;
        }
        return true;
      }, IntPtr.Zero);
    } catch {}
    return found;
  }

  static IXpcUIA _uia;
  static IXpcWalker _walker;
  static bool _dpiInit;

  public static void EnsureDpi() {
    if (_dpiInit) return;
    _dpiInit = true;
    try {
      // Per-Monitor Aware v2 (-4) aligns UIA rects and SetCursorPos 1:1 with physical pixels
      if (SetProcessDpiAwarenessContext(new IntPtr(-4)) == IntPtr.Zero) {
        SetProcessDPIAware();
      }
    } catch {
      try { SetProcessDPIAware(); } catch {}
    }
  }

  static void EnsureUia() {
    EnsureDpi();
    if (_uia == null) {
      var t = Type.GetTypeFromCLSID(new Guid("FF48DBA4-60EF-4201-AA87-54103EEF594E"));
      _uia = (IXpcUIA)Activator.CreateInstance(t);
      _walker = (IXpcWalker)_uia.get_ControlViewWalker();
    }
  }

  public static long GetForegroundHandle() {
    try { return GetForegroundWindow().ToInt64(); } catch { return 0L; }
  }

  public static double GetWindowDpiScale(long hwnd) {
    try {
      uint dpi = GetDpiForWindow((IntPtr)hwnd);
      if (dpi >= 96) return dpi / 96.0;
    } catch {}
    return 1.0;
  }

  public static void FocusWindow(long hwnd) {
    if (hwnd <= 0) return;
    IntPtr h = (IntPtr)hwnd;
    IntPtr fg = GetForegroundWindow();
    if (fg == h) {
      if (IsIconic(h)) ShowWindow(h, 9);
      return;
    }
    uint dummy;
    uint curTid = GetCurrentThreadId();
    uint fgTid = fg != IntPtr.Zero ? GetWindowThreadProcessId(fg, out dummy) : 0;
    uint tgtTid = GetWindowThreadProcessId(h, out dummy);
    bool attFg = false, attTgt = false;
    try {
      if (fgTid != 0 && fgTid != curTid) attFg = AttachThreadInput(curTid, fgTid, true);
      if (tgtTid != 0 && tgtTid != curTid && tgtTid != fgTid) attTgt = AttachThreadInput(curTid, tgtTid, true);
      if (IsIconic(h)) ShowWindow(h, 9);
      else ShowWindow(h, 5);
      BringWindowToTop(h);
      SetForegroundWindow(h);
    } finally {
      if (attTgt) AttachThreadInput(curTid, tgtTid, false);
      if (attFg) AttachThreadInput(curTid, fgTid, false);
    }
  }

  public static void ClickAt(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(50);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    System.Threading.Thread.Sleep(35);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }

  public static void MoveCursor(int x, int y) {
    SetCursorPos(x, y);
  }

  public static bool IsWindowMinimized(long hwnd) {
    if (hwnd <= 0) return false;
    try { return IsIconic((IntPtr)hwnd); } catch { return false; }
  }

  public static string GetWindowProcessName(long hwnd) {
    if (hwnd <= 0) return "";
    try {
      uint pid = 0;
      GetWindowThreadProcessId((IntPtr)hwnd, out pid);
      if (pid == 0) return "";
      return System.Diagnostics.Process.GetProcessById((int)pid).ProcessName;
    } catch {
      return "";
    }
  }

  public static void SendKeysText(string keys) {
    SendKeys.SendWait(keys);
  }

  static XpcNodeInfo ToInfo(IXpcEl el) {
    var info = new XpcNodeInfo();
    try { info.ControlType = Convert.ToInt32(el.GetCurrentPropertyValue(30003)); } catch {}
    try { var n = el.GetCurrentPropertyValue(30005); info.Name = n == null ? "" : n.ToString(); } catch { info.Name = ""; }
    try { var v = el.GetCurrentPropertyValue(30045); info.Value = v == null ? "" : v.ToString(); } catch { info.Value = ""; }
    try { var h = el.GetCurrentPropertyValue(30020); info.Handle = h == null ? 0L : Convert.ToInt64(h); } catch {}
    try {
      var r = el.GetCurrentPropertyValue(30001) as double[];
      if (r != null && r.Length >= 4) {
        info.Left = (int)Math.Round(r[0]);
        info.Top = (int)Math.Round(r[1]);
        info.Width = (int)Math.Round(r[2]);
        info.Height = (int)Math.Round(r[3]);
      }
    } catch {}
    return info;
  }

  public static List<XpcNodeInfo> ListTopWindows() {
    EnsureUia();
    var list = new List<XpcNodeInfo>();
    var root = (IXpcEl)_uia.GetRootElement();
    var c = _walker.GetFirstChildElement(root);
    while (c != null) {
      var info = ToInfo((IXpcEl)c);
      if (info.Handle != 0 && !string.IsNullOrEmpty(info.Name)) list.Add(info);
      c = _walker.GetNextSiblingElement(c);
    }
    return list;
  }

  public static List<XpcNodeInfo> WalkWindow(long hwnd, int maxNodes, int maxDepth) {
    EnsureUia();
    var list = new List<XpcNodeInfo>();
    object rootObj = null;
    try { rootObj = _uia.ElementFromHandle((IntPtr)hwnd); } catch { return list; }
    if (rootObj == null) return list;
    WalkRec((IXpcEl)rootObj, 0, maxDepth, maxNodes, list);
    return list;
  }

  public static string GetWindowTitle(long hwnd) {
    if (hwnd <= 0) return "";
    try {
      EnsureUia();
      object obj = _uia.ElementFromHandle((IntPtr)hwnd);
      if (obj == null) return "";
      object n = ((IXpcEl)obj).GetCurrentPropertyValue(30005);
      return n == null ? "" : n.ToString();
    } catch { return ""; }
  }

  public static XpcNodeInfo FindNodeFast(long hwnd, string name, int controlType, string prefix, int maxNodes, int maxDepth) {
    EnsureUia();
    object rootObj = null;
    try { rootObj = _uia.ElementFromHandle((IntPtr)hwnd); } catch { return null; }
    if (rootObj == null) return null;
    int visited = 0;
    return FindNodeRec((IXpcEl)rootObj, 0, maxDepth, maxNodes, ref visited, name, controlType, prefix);
  }

  static XpcNodeInfo FindNodeRec(IXpcEl el, int depth, int maxDepth, int maxNodes, ref int visited, string name, int controlType, string prefix) {
    if (visited >= maxNodes || depth > maxDepth) return null;
    object c = null;
    try { c = _walker.GetFirstChildElement(el); } catch { return null; }
    while (c != null && visited < maxNodes) {
      visited++;
      var ce = (IXpcEl)c;
      int ct = 0;
      try { ct = Convert.ToInt32(ce.GetCurrentPropertyValue(30003)); } catch {}
      bool ctOk = (controlType < 0) || (ct == controlType);
      if (ctOk) {
        string n = "";
        try { var nv = ce.GetCurrentPropertyValue(30005); n = nv == null ? "" : nv.ToString(); } catch {}
        bool match = false;
        if (!string.IsNullOrEmpty(name)) {
          if (n == name) match = true;
          else if (controlType == -2) {
            try { var vv = ce.GetCurrentPropertyValue(30045); if (vv != null && vv.ToString() == name) match = true; } catch {}
          }
        } else if (!string.IsNullOrEmpty(prefix)) {
          if (n.StartsWith(prefix)) match = true;
        }
        if (match) {
          var info = ToInfo(ce);
          if (info.Width > 0 && info.Height > 0) return info;
        }
      }
      var found = FindNodeRec(ce, depth + 1, maxDepth, maxNodes, ref visited, name, controlType, prefix);
      if (found != null) return found;
      try { c = _walker.GetNextSiblingElement(c); } catch { break; }
    }
    return null;
  }

  static void WalkRec(IXpcEl el, int depth, int maxDepth, int maxNodes, List<XpcNodeInfo> list) {
    if (list.Count >= maxNodes || depth > maxDepth) return;
    object c = null;
    try { c = _walker.GetFirstChildElement(el); } catch { return; }
    while (c != null && list.Count < maxNodes) {
      var ce = (IXpcEl)c;
      var info = ToInfo(ce);
      list.Add(info);
      WalkRec(ce, depth + 1, maxDepth, maxNodes, list);
      try { c = _walker.GetNextSiblingElement(c); } catch { break; }
    }
  }
}
'@ -ReferencedAssemblies System.Windows.Forms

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

  function Get-OcrDir {
  return Join-Path $env:LOCALAPPDATA 'XlsxPairCheck\ocr'
}

function Get-RapidOcrExePath {
  $dir = Get-OcrDir
  $direct = Join-Path $dir 'RapidOCR-json.exe'
  if (Test-Path $direct) { return $direct }
  if (Test-Path $dir) {
    $found = Get-ChildItem -Path $dir -Recurse -Filter 'RapidOCR-json.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.FullName }
  }
  return ''
}

function Test-WinOcrAvailable {
  try {
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $langs = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages
    foreach ($lg in $langs) {
      if ($lg.LanguageTag -like 'zh*') { return $true }
    }
    $fallback = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    return ($null -ne $fallback)
  } catch {
    return $false
  }
}

function Get-OcrStatus {
  $rapidExe = Get-RapidOcrExePath
  $rapidReady = ($rapidExe -ne '' -and (Test-Path $rapidExe))
  $winReady = Test-WinOcrAvailable
  $active = if ($rapidReady) { 'rapidocr' } elseif ($winReady) { 'win_ocr' } else { 'none' }
  return @{
    ok = $true
    rapidocr_installed = $rapidReady
    rapidocr_path = $rapidExe
    win_ocr_available = $winReady
    active_engine = $active
    vlm_supported = $true
    ocr_dir = (Get-OcrDir)
  }
}

function Get-VlmConfigPath {
  return Join-Path $env:LOCALAPPDATA 'XlsxPairCheck\vlm_config.json'
}

function Get-SavedVlmConfig {
  $p = Get-VlmConfigPath
  if (-not (Test-Path -LiteralPath $p)) {
    return @{ ok = $true; base_url = ''; api_key = ''; model = ''; ocr_mode = '' }
  }
  try {
    $raw = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    return @{
      ok = $true
      base_url = if ($obj.base_url) { [string]$obj.base_url } else { '' }
      api_key = if ($obj.api_key) { [string]$obj.api_key } else { '' }
      model = if ($obj.model) { [string]$obj.model } else { '' }
      ocr_mode = if ($obj.ocr_mode) { [string]$obj.ocr_mode } else { '' }
    }
  } catch {
    return @{ ok = $true; base_url = ''; api_key = ''; model = ''; ocr_mode = '' }
  }
}

function Save-VlmConfig {
  param($Payload)
  $p = Get-VlmConfigPath
  $dir = Split-Path -Parent $p
  if (-not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
  if ($Payload.clear -eq $true) {
    if (Test-Path -LiteralPath $p) {
      Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
    }
    return @{ ok = $true; cleared = $true }
  }
  $obj = @{
    base_url = if ($Payload.base_url) { ([string]$Payload.base_url).Trim() } else { '' }
    api_key = if ($Payload.api_key) { ([string]$Payload.api_key).Trim() } else { '' }
    model = if ($Payload.model) { ([string]$Payload.model).Trim() } else { '' }
    ocr_mode = if ($Payload.ocr_mode) { ([string]$Payload.ocr_mode).Trim() } else { '' }
  }
  $json = $obj | ConvertTo-Json -Depth 4
  [System.IO.File]::WriteAllText($p, $json, (New-Object System.Text.UTF8Encoding($false)))
  return @{ ok = $true }
}

function Invoke-Utf8JsonRequest {
  param(
    [string]$Uri,
    [string]$Method = 'GET',
    [hashtable]$Headers = @{},
    [string]$BodyJson = $null,
    [int]$TimeoutSec = 90
  )
  $req = [System.Net.HttpWebRequest]::Create($Uri)
  $req.Method = $Method
  $req.Timeout = $TimeoutSec * 1000
  $req.ReadWriteTimeout = $TimeoutSec * 1000
  $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
  foreach ($k in $Headers.Keys) {
    $req.Headers[$k] = [string]$Headers[$k]
  }
  if ($null -ne $BodyJson) {
    $req.ContentType = 'application/json; charset=utf-8'
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($BodyJson)
    $req.ContentLength = $bytes.Length
    $reqStream = $req.GetRequestStream()
    try {
      $reqStream.Write($bytes, 0, $bytes.Length)
    } finally {
      $reqStream.Dispose()
    }
  }
  try {
    $resp = $req.GetResponse()
    try {
      $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
      try {
        $text = $sr.ReadToEnd()
      } finally {
        $sr.Dispose()
      }
    } finally {
      $resp.Close()
    }
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return ($text | ConvertFrom-Json)
  } catch [System.Net.WebException] {
    $errResp = $_.Exception.Response
    if ($errResp) {
      $code = [int]$errResp.StatusCode
      $detail = ''
      try {
        $sr = New-Object System.IO.StreamReader($errResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
        $detail = $sr.ReadToEnd()
        $sr.Dispose()
      } catch {}
      try { $errResp.Close() } catch {}
      if ($detail.Length -gt 400) { $detail = $detail.Substring(0, 400) }
      throw ("HTTP ${code}: ${detail}")
    }
    throw
  }
}

function Invoke-OcrVlm {
  param($Payload)
  $baseUrl = [string]$Payload.base_url
  if ([string]::IsNullOrWhiteSpace($baseUrl)) {
    throw '请先填写 Base URL'
  }
  $base = $baseUrl.Trim().TrimEnd('/')
  if ($base.EndsWith('/chat/completions')) {
    $base = $base.Substring(0, $base.Length - '/chat/completions'.Length).TrimEnd('/')
  }
  $apiKey = ([string]$Payload.api_key).Trim()
  if ([string]::IsNullOrWhiteSpace($apiKey)) {
    throw '请先填写 API Key'
  }
  $headers = @{
    Authorization = ('Bearer ' + $apiKey)
  }
  if ($Payload.test_only -eq $true) {
    $resp = Invoke-Utf8JsonRequest -Uri ($base + '/models') -Method 'GET' -Headers $headers -TimeoutSec 20
    $cnt = 0
    if ($resp -and $resp.data) { $cnt = @($resp.data).Count }
    return @{
      ok = $true
      model_count = $cnt
      message = ('接口连通成功（检测到 ' + $cnt + ' 个模型）')
    }
  }
  $model = ([string]$Payload.model).Trim()
  if ([string]::IsNullOrWhiteSpace($model)) {
    throw '请先填写模型名称'
  }
  $img = ([string]$Payload.image_base64).Trim()
  if ([string]::IsNullOrWhiteSpace($img)) {
    throw '缺少图片数据'
  }
  if (-not $img.StartsWith('data:')) {
    $img = 'data:image/jpeg;base64,' + $img
  }
  $prompt = [string]$Payload.prompt
  $bodyObj = @{
    model = $model
    temperature = 0
    messages = @(
      @{
        role = 'user'
        content = @(
          @{ type = 'image_url'; image_url = @{ url = $img } },
          @{ type = 'text'; text = $prompt }
        )
      }
    )
  }
  $bodyJson = $bodyObj | ConvertTo-Json -Depth 10 -Compress
  $res = Invoke-Utf8JsonRequest -Uri ($base + '/chat/completions') -Method 'POST' -Headers $headers -BodyJson $bodyJson -TimeoutSec 90
  $content = $res.choices[0].message.content
  if ($content -is [System.Array]) {
    $content = (($content | ForEach-Object { [string]$_.text }) -join '')
  }
  return @{
    ok = $true
    content = [string]$content
    usage = $res.usage
    model = if ($res.model) { [string]$res.model } else { $model }
  }
}

function Invoke-RapidOcrFile {
  param([string]$ImagePath, [string]$ExePath)
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $ExePath
  $psi.WorkingDirectory = (Split-Path -Parent $ExePath)
  $psi.Arguments = '--image_path=' + $ImagePath + ' --ensureAscii=1'
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
  $proc = [System.Diagnostics.Process]::Start($psi)
  # Read stdout BEFORE WaitForExit to avoid pipe buffer deadlock!
  $stdout = $proc.StandardOutput.ReadToEnd()
  $stderr = $proc.StandardError.ReadToEnd()
  if (-not $proc.WaitForExit(30000)) {
    try { $proc.Kill() } catch {}
    throw 'RapidOCR 识别超时（超过30秒）'
  }
  if ([string]::IsNullOrWhiteSpace($stdout)) {
    throw ('RapidOCR 未返回输出: ' + $stderr)
  }
  $jsonLine = $null
  foreach ($ln in ($stdout -split "`r?`n")) {
    $t = $ln.Trim()
    if ($t.StartsWith('{') -and $t.Contains('"code"')) {
      $jsonLine = $t
    }
  }
  if (-not $jsonLine) {
    throw ('RapidOCR 返回格式异常: ' + $stdout.Substring(0, [Math]::Min(200, $stdout.Length)))
  }
  $parsed = $jsonLine | ConvertFrom-Json
  if ($parsed.code -eq 101) {
    return @()
  }
  if ($parsed.code -ne 100) {
    throw ('RapidOCR 识别失败 code=' + $parsed.code + ' ' + [string]$parsed.data)
  }
  $lines = @()
  foreach ($item in $parsed.data) {
    $box = $item.box
    $xs = @([double]$box[0][0], [double]$box[1][0], [double]$box[2][0], [double]$box[3][0])
    $ys = @([double]$box[0][1], [double]$box[1][1], [double]$box[2][1], [double]$box[3][1])
    $minX = ($xs | Measure-Object -Minimum).Minimum
    $maxX = ($xs | Measure-Object -Maximum).Maximum
    $minY = ($ys | Measure-Object -Minimum).Minimum
    $maxY = ($ys | Measure-Object -Maximum).Maximum
    $lines += @{
      text = [string]$item.text
      conf = [Math]::Round([double]$item.score, 4)
      x = [Math]::Round($minX, 1)
      y = [Math]::Round($minY, 1)
      w = [Math]::Round(($maxX - $minX), 1)
      h = [Math]::Round(($maxY - $minY), 1)
    }
  }
  return $lines
}

function Await-WinRtTask {
  param($WinRtTask, [Type]$ResultType)
  $asTaskMethod = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.IsGenericMethod
  } | Select-Object -First 1).MakeGenericMethod($ResultType)
  $netTask = $asTaskMethod.Invoke($null, @($WinRtTask))
  $netTask.Wait() | Out-Null
  return $netTask.Result
}

function Invoke-WinMediaOcrFile {
  param([string]$ImagePath)
  Add-Type -AssemblyName System.Runtime.WindowsRuntime
  Add-Type -AssemblyName System.Drawing
  $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
  $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
  $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime]
  $null = [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]

  $engine = $null
  foreach ($tag in @('zh-Hans-CN', 'zh-Hans', 'zh-CN')) {
    try {
      $lang = [Windows.Globalization.Language]::new($tag)
      $cand = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
      if ($null -ne $cand) { $engine = $cand; break }
    } catch {}
  }
  if ($null -eq $engine) {
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
  }
  if ($null -eq $engine) {
    throw '系统未安装 Windows 中文 OCR 语言包。可点击上方「一键下载 RapidOCR 高精度包」或在 Windows 设置→时间和语言→语言中添加中文光学字符识别。'
  }

  $srcImg = $null
  $scaledPath = $null
  $scale = 1.0
  $origW = 0
  $origH = 0
  try {
    $srcImg = [System.Drawing.Image]::FromFile($ImagePath)
    $origW = $srcImg.Width
    $origH = $srcImg.Height
    $targetPath = $ImagePath
    if ($origW -gt 0 -and $origW -lt 1000) {
      $scale = [Math]::Min(2.0, 1400.0 / [double]$origW)
      $nw = [int][Math]::Round($origW * $scale)
      $nh = [int][Math]::Round($origH * $scale)
      $bmp = New-Object System.Drawing.Bitmap($nw, $nh)
      $g = [System.Drawing.Graphics]::FromImage($bmp)
      try {
        $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $g.DrawImage($srcImg, 0, 0, $nw, $nh)
      } finally {
        $g.Dispose()
      }
      $scaledPath = $ImagePath + '.scaled.png'
      $bmp.Save($scaledPath, [System.Drawing.Imaging.ImageFormat]::Png)
      $bmp.Dispose()
      $targetPath = $scaledPath
    }
    $srcImg.Dispose()
    $srcImg = $null

    $storageFile = Await-WinRtTask ([Windows.Storage.StorageFile]::GetFileFromPathAsync($targetPath)) ([Windows.Storage.StorageFile])
    $stream = Await-WinRtTask ($storageFile.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
    try {
      $decoder = Await-WinRtTask ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
      $softBmp = Await-WinRtTask ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
      $ocrRes = Await-WinRtTask ($engine.RecognizeAsync($softBmp)) ([Windows.Media.Ocr.OcrResult])
    } finally {
      $stream.Dispose()
    }

    $lines = @()
    foreach ($ln in $ocrRes.Lines) {
      $minX = [double]::MaxValue
      $minY = [double]::MaxValue
      $maxX = 0.0
      $maxY = 0.0
      foreach ($wd in $ln.Words) {
        $br = $wd.BoundingRect
        if ($br.X -lt $minX) { $minX = $br.X }
        if ($br.Y -lt $minY) { $minY = $br.Y }
        if (($br.X + $br.Width) -gt $maxX) { $maxX = ($br.X + $br.Width) }
        if (($br.Y + $br.Height) -gt $maxY) { $maxY = ($br.Y + $br.Height) }
      }
      if ($minX -eq [double]::MaxValue) { continue }
      $txt = [string]$ln.Text
      # Normalize Windows.Media.Ocr fullwidth punctuation & CJK/digit spacing
      $txt = $txt -replace '：', ':' -replace '，', ',' -replace '（', '(' -replace '）', ')' -replace '＞', '>' -replace '〉', '>' -replace '＜', '<' -replace '〈', '<' -replace '￥', '¥'
      $txt = [regex]::Replace($txt, '(\d)\s*[·•.]\s*(\d)', '$1.$2')
      $txt = [regex]::Replace($txt, '(\d)\s*[一–—-]\s*(\d)', '$1-$2')
      $txt = [regex]::Replace($txt, '(\*)\s+(?=\*)', '$1')
      $txt = [regex]::Replace($txt, '(\d)\s*:\s*(\d)', '$1:$2')
      $txt = [regex]::Replace($txt, '(\d{4}-\d{2}-\d{2})(\d{2}:\d{2})', '$1 $2')
      $txt = [regex]::Replace($txt, '(\d)\s+(?=\*)', '$1')
      $txt = [regex]::Replace($txt, '(\*)\s+(?=\d)', '$1')
      $txt = [regex]::Replace($txt, '(\d)\s+(?=\d)', '$1')
      $txt = [regex]::Replace($txt, '(\d{4}-\d{2}-\d{2})(\d{2}:\d{2})', '$1 $2')
      $txt = [regex]::Replace($txt, '(?<=[\u4e00-\u9fff])\s+(?=[\u4e00-\u9fff])', '')
      $txt = [regex]::Replace($txt, '(?<=[\u4e00-\u9fff])\s+(?=[:：,，。！？、)）>＞])', '')
      $txt = [regex]::Replace($txt, '(?<=[(（:：¥])\s+(?=[\u4e00-\u9fff\d])', '')
      $txt = [regex]::Replace($txt, '(?<=¥)\s+(?=\d)', '')
      $txt = $txt.Trim()
      if ($txt -eq '') { continue }
      $lines += @{
        text = $txt
        conf = 0.9
        x = [Math]::Round($minX / $scale, 1)
        y = [Math]::Round($minY / $scale, 1)
        w = [Math]::Round(($maxX - $minX) / $scale, 1)
        h = [Math]::Round(($maxY - $minY) / $scale, 1)
      }
    }
    return @{
      width = $origW
      height = $origH
      lines = $lines
    }
  } finally {
    if ($null -ne $srcImg) { try { $srcImg.Dispose() } catch {} }
    if ($scaledPath -and (Test-Path $scaledPath)) { try { Remove-Item -LiteralPath $scaledPath -Force } catch {} }
  }
}

function Invoke-OcrRecognize {
  param($Payload)
  $b64 = [string]$Payload.image_base64
  if ([string]::IsNullOrWhiteSpace($b64)) {
    throw '缺少图片数据 (image_base64)'
  }
  $commaIdx = $b64.IndexOf(',')
  if ($commaIdx -ge 0 -and $b64.StartsWith('data:')) {
    $b64 = $b64.Substring($commaIdx + 1)
  }
  $bytes = [Convert]::FromBase64String($b64)
  $ext = '.png'
  $fn = [string]$Payload.filename
  if ($fn) {
    $candExt = [System.IO.Path]::GetExtension($fn).ToLowerInvariant()
    if ($candExt -in @('.png', '.jpg', '.jpeg', '.webp', '.bmp')) { $ext = $candExt }
  }
  $tmpDir = Join-Path $env:TEMP 'XlsxPairCheckOcr'
  New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
  $tmpFile = Join-Path $tmpDir (([guid]::NewGuid().ToString('N')) + $ext)
  try {
    [System.IO.File]::WriteAllBytes($tmpFile, $bytes)
    $rapidExe = Get-RapidOcrExePath
    $usedEngine = 'win_ocr'
    $width = 0
    $height = 0
    $lines = @()
    if ($rapidExe -and (Test-Path $rapidExe)) {
      try {
        $usedEngine = 'rapidocr'
        $lines = Invoke-RapidOcrFile -ImagePath $tmpFile -ExePath $rapidExe
      } catch {
        Write-BridgeLog "RapidOCR failed, falling back to win_ocr: $($_.Exception.Message)"
        $usedEngine = 'win_ocr'
        $wres = Invoke-WinMediaOcrFile -ImagePath $tmpFile
        $width = $wres.width
        $height = $wres.height
        $lines = $wres.lines
      }
    } else {
      $wres = Invoke-WinMediaOcrFile -ImagePath $tmpFile
      $width = $wres.width
      $height = $wres.height
      $lines = $wres.lines
    }
    return @{
      ok = $true
      engine = $usedEngine
      width = $width
      height = $height
      lines = $lines
    }
  } finally {
    if (Test-Path $tmpFile) { try { Remove-Item -LiteralPath $tmpFile -Force } catch {} }
  }
}

function Get-OcrProgressPath {
  return Join-Path (Get-OcrDir) 'install_progress.json'
}

function Write-OcrProgress {
  param($Obj)
  try {
    $dir = Get-OcrDir
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $p = Get-OcrProgressPath
    $tmp = $p + '.tmp'
    $json = $Obj | ConvertTo-Json -Compress
    [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $p -Force
  } catch {}
}

function Get-OcrInstallProgress {
  $existing = Get-RapidOcrExePath
  $progPath = Get-OcrProgressPath
  if (-not (Test-Path $progPath)) {
    if ($existing -and (Test-Path $existing)) {
      return @{ ok = $true; state = 'done'; percent = 100; path = $existing; message = 'RapidOCR 高精度离线包已就绪' }
    }
    return @{ ok = $true; state = 'idle'; percent = 0; message = '' }
  }
  try {
    $raw = Get-Content -LiteralPath $progPath -Raw -Encoding UTF8
    $st = $raw | ConvertFrom-Json
    $state = [string]$st.state
    if (($state -eq 'downloading' -or $state -eq 'extracting' -or $state -eq 'starting') -and $st.pid) {
      $alive = Get-Process -Id ([int]$st.pid) -ErrorAction SilentlyContinue
      if (-not $alive) {
        if ($existing -and (Test-Path $existing)) {
          $doneObj = @{ ok = $true; state = 'done'; percent = 100; path = $existing; message = 'RapidOCR 高精度离线包已就绪' }
          Write-OcrProgress $doneObj
          return $doneObj
        }
        $errObj = @{ ok = $true; state = 'error'; percent = [int]($st.percent); error = '下载进程意外中断，请重试。'; message = '下载进程意外中断' }
        Write-OcrProgress $errObj
        return $errObj
      }
    }
    return @{
      ok = $true
      state = $state
      mirror = [string]$st.mirror
      received_bytes = [long]$st.received_bytes
      total_bytes = [long]$st.total_bytes
      percent = [int]$st.percent
      speed_kbps = [double]$st.speed_kbps
      message = [string]$st.message
      error = [string]$st.error
      pid = if ($st.pid) { [int]$st.pid } else { 0 }
    }
  } catch {
    return @{ ok = $true; state = 'idle'; percent = 0; message = '' }
  }
}

function Stop-RapidOcrInstall {
  $progPath = Get-OcrProgressPath
  $ocrDir = Get-OcrDir
  if (Test-Path $progPath) {
    try {
      $st = Get-Content -LiteralPath $progPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if ($st.pid) {
        Stop-Process -Id ([int]$st.pid) -Force -ErrorAction SilentlyContinue
      }
    } catch {}
  }
  foreach ($fn in @('RapidOCR-json_v0.2.0.7z', 'RapidOCR-json_v0.2.0.7z.part')) {
    $fp = Join-Path $ocrDir $fn
    if (Test-Path $fp) { try { Remove-Item -LiteralPath $fp -Force -ErrorAction SilentlyContinue } catch {} }
  }
  Write-OcrProgress @{
    state = 'cancelled'
    percent = 0
    received_bytes = 0
    total_bytes = 0
    speed_kbps = 0
    message = '已取消下载'
    error = ''
    pid = 0
    updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
  }
  return @{ ok = $true; state = 'cancelled'; message = '已取消下载' }
}

function Install-RapidOcrPackage {
  $ocrDir = Get-OcrDir
  New-Item -ItemType Directory -Force -Path $ocrDir | Out-Null
  $existing = Get-RapidOcrExePath
  if ($existing -and (Test-Path $existing)) {
    return @{ ok = $true; already_installed = $true; state = 'done'; percent = 100; path = $existing; message = 'RapidOCR 高精度离线包已就绪（升级软件无需重下）' }
  }
  $cur = Get-OcrInstallProgress
  if ($cur.state -in @('starting', 'downloading', 'extracting')) {
    return @{ ok = $true; running = $true; state = $cur.state; percent = $cur.percent; message = $cur.message }
  }

  $workerPath = Join-Path $ocrDir 'install_worker.ps1'
  $workerCode = @'
param([string]$OcrDir)
$ErrorActionPreference = 'Stop'
try {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor 12288
} catch {
  [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}
$progPath = Join-Path $OcrDir 'install_progress.json'
function Set-Prog {
  param([string]$State, [string]$Mirror, [long]$Recv, [long]$Total, [int]$Pct, [double]$SpeedKbps, [string]$Msg, [string]$Err)
  $obj = @{
    state = $State
    mirror = $Mirror
    received_bytes = $Recv
    total_bytes = $Total
    percent = $Pct
    speed_kbps = [Math]::Round($SpeedKbps, 1)
    message = $Msg
    error = $Err
    pid = $PID
    updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
  }
  $tmp = $progPath + '.tmp'
  [System.IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Compress), (New-Object System.Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $progPath -Force
}

function Find-RapidExe {
  $direct = Join-Path $OcrDir 'RapidOCR-json.exe'
  if (Test-Path $direct) { return $direct }
  $found = Get-ChildItem -Path $OcrDir -Recurse -Filter 'RapidOCR-json.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($found) { return $found.FullName }
  return ''
}

try {
  $tarCmd = Get-Command 'tar.exe' -ErrorAction SilentlyContinue
  $sevenZip = @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe') | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $sevenZip -and -not $tarCmd) {
    Set-Prog 'error' '' 0 0 0 0 '缺少解压工具' '当前系统缺少 7z/tar 解压工具，可继续使用 Windows 原生离线 OCR。'
    exit 1
  }

  $rawUrl = 'https://github.com/hiroi-sora/RapidOCR-json/releases/download/v0.2.0/RapidOCR-json_v0.2.0.7z'
  $sources = @(
    @{ name = 'gh-proxy.org'; url = ('https://gh-proxy.org/' + $rawUrl) },
    @{ name = 'ghfast.top'; url = ('https://ghfast.top/' + $rawUrl) },
    @{ name = 'github.com'; url = $rawUrl }
  )
  $partFile = Join-Path $OcrDir 'RapidOCR-json_v0.2.0.7z.part'
  $archive = Join-Path $OcrDir 'RapidOCR-json_v0.2.0.7z'
  $downloaded = $false
  $lastErr = ''

  foreach ($src in $sources) {
    if (Test-Path $partFile) { try { Remove-Item -LiteralPath $partFile -Force -ErrorAction SilentlyContinue } catch {} }
    Set-Prog 'downloading' $src.name 0 73500000 0 0 ('正在连接下载源 ' + $src.name + '…') ''
    $resp = $null; $inStream = $null; $outStream = $null
    try {
      $req = [System.Net.HttpWebRequest]::Create($src.url)
      $req.Timeout = 15000
      $req.ReadWriteTimeout = 20000
      $req.AllowAutoRedirect = $true
      $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/130.0.0.0 Safari/537.36'
      $resp = $req.GetResponse()
      $total = [long]$resp.ContentLength
      if ($total -le 0) { $total = 73500000 }
      $inStream = $resp.GetResponseStream()
      $outStream = [System.IO.File]::Create($partFile)
      $buf = New-Object byte[] 65536
      $received = [long]0
      $sw = [System.Diagnostics.Stopwatch]::StartNew()
      $lastEmit = [long]0
      while ($true) {
        $read = $inStream.Read($buf, 0, $buf.Length)
        if ($read -le 0) { break }
        $outStream.Write($buf, 0, $read)
        $received += $read
        $ms = $sw.ElapsedMilliseconds
        if (($ms - $lastEmit) -ge 350) {
          $lastEmit = $ms
          $pct = [Math]::Min(94, [int][Math]::Floor(($received * 94.0) / $total))
          $kbps = if ($ms -gt 0) { ($received / 1024.0) / ($ms / 1000.0) } else { 0 }
          $mbDone = [Math]::Round($received / 1048576.0, 1)
          $mbTotal = [Math]::Round($total / 1048576.0, 1)
          $spdTxt = if ($kbps -ge 1024) { ([Math]::Round($kbps / 1024.0, 1).ToString() + ' MB/s') } else { ([Math]::Round($kbps, 0).ToString() + ' KB/s') }
          Set-Prog 'downloading' $src.name $received $total $pct $kbps ('正在从 ' + $src.name + ' 下载：' + $mbDone + ' / ' + $mbTotal + ' MB · ' + $spdTxt) ''
        }
      }
      $outStream.Close(); $outStream = $null
      $inStream.Close(); $inStream = $null
      $resp.Close(); $resp = $null
      if ((Test-Path $partFile) -and ((Get-Item $partFile).Length -gt 10000000)) {
        Move-Item -LiteralPath $partFile -Destination $archive -Force
        $downloaded = $true
        break
      } else {
        $lastErr = '文件大小异常'
      }
    } catch {
      $lastErr = $_.Exception.Message
    } finally {
      if ($outStream) { try { $outStream.Dispose() } catch {} }
      if ($inStream) { try { $inStream.Dispose() } catch {} }
      if ($resp) { try { $resp.Close() } catch {} }
    }
  }

  if (-not $downloaded) {
    Set-Prog 'error' '' 0 0 0 0 '下载失败' ('各下载源均失败，可稍后重试或继续使用 Windows 原生离线 OCR。原因: ' + $lastErr)
    exit 1
  }

  $archLen = (Get-Item $archive).Length
  Set-Prog 'extracting' '' $archLen $archLen 95 0 '下载完成，正在解压 RapidOCR 引擎（约需 5-15 秒）…' ''
  $extracted = $false
  if ($sevenZip) {
    $p = Start-Process -FilePath $sevenZip -ArgumentList @('x', ('"' + $archive + '"'), ('-o"' + $OcrDir + '"'), '-y') -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -eq 0 -and (Find-RapidExe)) { $extracted = $true }
  }
  if (-not $extracted -and $tarCmd) {
    $p = Start-Process -FilePath $tarCmd.Source -ArgumentList @('-xf', ('"' + $archive + '"'), '-C', ('"' + $OcrDir + '"')) -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -eq 0 -and (Find-RapidExe)) { $extracted = $true }
  }
  try { Remove-Item -LiteralPath $archive -Force -ErrorAction SilentlyContinue } catch {}
  $finalExe = Find-RapidExe
  if (-not $extracted -or -not $finalExe) {
    Set-Prog 'error' '' 0 0 0 0 '解压失败' '当前系统无法解压 .7z 文件，可安装 7-Zip 后重试，或直接使用 Windows 原生离线 OCR。'
    exit 1
  }
  Set-Prog 'done' '' $archLen $archLen 100 0 'RapidOCR 高精度离线包安装完成（以后升级软件无需重下）！' ''
} catch {
  Set-Prog 'error' '' 0 0 0 0 '安装异常' $_.Exception.Message
  exit 1
}
'@
  [System.IO.File]::WriteAllText($workerPath, $workerCode, (New-Object System.Text.UTF8Encoding($true)))
  $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', $workerPath, '-OcrDir', $ocrDir) -PassThru
  Write-OcrProgress @{
    state = 'starting'
    mirror = ''
    received_bytes = 0
    total_bytes = 73500000
    percent = 1
    speed_kbps = 0
    message = '正在启动后台下载…'
    error = ''
    pid = $proc.Id
    updated_at = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
  }
  return @{ ok = $true; started = $true; state = 'starting'; pid = $proc.Id; message = '已开始后台下载 RapidOCR 高精度离线包' }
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
      return @{ ok = $false; code = 'MISSING_CRED'; error = '请先填写 Webhook 地址和脚本令牌 (AirScript-Token)' }
    }
    $Webhook = $Webhook.Trim()
    $Token = $Token.Trim()
    if ($Webhook -notmatch '^https://(www\.|365\.)?(kdocs\.cn|docs\.wps\.cn)/api/v3/ide/file/') {
      return @{ ok = $false; code = 'BAD_WEBHOOK'; error = 'Webhook 地址格式不正确，必须以 https://www.kdocs.cn/api/v3/ide/file/ 开头' }
    }
    if ($Token -match '[^\x20-\x7E]') {
      return @{ ok = $false; code = 'BAD_TOKEN'; error = '脚本令牌里包含非英文字符，请重新纯文本复制一次' }
    }

    $payloadObj = @{ Context = @{ argv = $Argv } }
    $bodyStr = $payloadObj | ConvertTo-Json -Depth 12 -Compress
    $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($bodyStr)

    $raw = ''
    $retryDelays = @(600, 1500)
    $maxAttempts = 3
    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
      $req = [System.Net.HttpWebRequest]::Create($Webhook)
      $req.Method = 'POST'
      $req.Timeout = 45000
      $req.ReadWriteTimeout = 45000
      $req.ServicePoint.Expect100Continue = $false
      $req.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate
      $req.ContentType = 'application/json; charset=utf-8'
      $req.Headers.Add('AirScript-Token', $Token)
      $req.ContentLength = $bodyBytes.Length

      $retryWaitMs = 0
      $terminalResult = $null
      try {
        $reqStream = $req.GetRequestStream()
        $reqStream.Write($bodyBytes, 0, $bodyBytes.Length)
        $reqStream.Close()

        $resp = $req.GetResponse()
        try {
          $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
          $raw = $reader.ReadToEnd()
          $reader.Dispose()
        } finally {
          $resp.Close()
        }
        break
      } catch [System.Net.WebException] {
        $errResp = $_.Exception.Response
        if ($errResp) {
          $code = [int]$errResp.StatusCode
          $errReader = New-Object System.IO.StreamReader($errResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
          $detail = $errReader.ReadToEnd()
          $errReader.Dispose()
          $errResp.Close()
          if ($code -eq 429) {
            if ($attempt -lt $maxAttempts) {
              $retryWaitMs = $retryDelays[$attempt - 1]
            } else {
              $terminalResult = @{ ok = $false; code = 'RATE_LIMIT'; error = "金山文档限流 (429)：请稍等几秒再试 ($detail)" }
            }
          } elseif ($code -ge 500 -and $code -le 599) {
            if ($attempt -lt $maxAttempts) {
              $retryWaitMs = $retryDelays[$attempt - 1]
            } else {
              $terminalResult = @{ ok = $false; code = 'SERVER_5XX'; error = "金山文档服务端异常 (HTTP ${code})：$detail" }
            }
          } elseif ($code -eq 403) {
            $terminalResult = @{ ok = $false; code = 'AUTH_403'; error = "金山文档拒绝请求 (403)：请检查 Webhook 地址和脚本令牌是否匹配且未过期 ($detail)" }
          } else {
            $terminalResult = @{ ok = $false; code = "HTTP_${code}"; error = "金山文档返回 HTTP ${code}：$detail" }
          }
        } else {
          if ($attempt -lt $maxAttempts) {
            $retryWaitMs = $retryDelays[$attempt - 1]
          } else {
            $terminalResult = @{ ok = $false; code = 'NETWORK'; error = "连不上金山文档：$($_.Exception.Message)" }
          }
        }
      } catch {
        if ($attempt -lt $maxAttempts) {
          $retryWaitMs = $retryDelays[$attempt - 1]
        } else {
          $terminalResult = @{ ok = $false; code = 'NETWORK'; error = "调用金山文档失败：$($_.Exception.Message)" }
        }
      }

      if ($null -ne $terminalResult) {
        return $terminalResult
      }
      if ($retryWaitMs -gt 0) {
        Write-BridgeLog "Invoke-KdocsAirScript retry attempt=$($attempt + 1) wait=${retryWaitMs}ms"
        Start-Sleep -Milliseconds $retryWaitMs
      }
    }

    try {
      $parsed = $raw | ConvertFrom-Json
    } catch {
      return @{ ok = $false; code = 'BAD_JSON'; error = "金山文档返回的不是合法 JSON：$($raw.Substring(0, [Math]::Min(200, $raw.Length)))" }
    }

    if ($parsed.error) {
      return @{ ok = $false; code = 'SCRIPT_ERROR'; error = [string]$parsed.error }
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
      try {
        $obj = $jsonPart | ConvertFrom-Json
        if ($null -ne $obj.PSObject.Properties['part']) {
          $parts[[int]$obj.part] = @($obj.rows)
        } else {
          $head = $obj
        }
      } catch {
        Write-BridgeLog "Malformed OE log skipped: $($_.Exception.Message)"
      }
    }

    if ($null -eq $head -and $parts.Count -eq 0) {
      return @{ ok = $false; code = 'NO_OE_DATA'; error = 'AirScript 脚本没有返回 OE: 数据，请确认已完整粘贴模板并包含末尾 main()' }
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

  # ---- 方案二：WPS Office / Excel COM 直读与实时标黄 ----
  function Get-OfficeApps {
    $found = @()
    foreach ($progId in @('Ket.Application', 'Excel.Application', 'ET.Application')) {
      try {
        $app = [Runtime.InteropServices.Marshal]::GetActiveObject($progId)
        if ($null -ne $app -and $app.Workbooks -and $app.Workbooks.Count -gt 0) {
          $label = if ($progId -eq 'Excel.Application') { 'Microsoft Excel' } else { 'WPS 表格' }
          $found += [PSCustomObject]@{ progId = $progId; label = $label; app = $app }
        }
      } catch {}
    }
    return $found
  }

  function Get-ColLetter {
    param([int]$ColNum)
    if ($ColNum -lt 1) { return 'A' }
    $s = ''
    $n = $ColNum
    while ($n -gt 0) {
      $rem = ($n - 1) % 26
      $s = [char](65 + $rem) + $s
      $n = [Math]::Floor(($n - 1) / 26)
    }
    return $s
  }

  function Invoke-OfficeList {
    $apps = Get-OfficeApps
    $items = New-Object System.Collections.ArrayList
    $seenNames = @{}
    foreach ($entry in $apps) {
      $app = $entry.app
      $count = $app.Workbooks.Count
      for ($i = 1; $i -le $count; $i++) {
        try {
          $wb = $app.Workbooks.Item($i)
          $wbName = [string]$wb.Name
          $fullName = ''
          try { $fullName = [string]$wb.FullName } catch {}
          $key = "$($entry.label)|$wbName|$fullName"
          if ($seenNames.ContainsKey($key)) { continue }
          $seenNames[$key] = $true
          $sheets = New-Object System.Collections.ArrayList
          for ($s = 1; $s -le $wb.Worksheets.Count; $s++) {
            [void]$sheets.Add([string]$wb.Worksheets.Item($s).Name)
          }
          $activeSheet = ''
          try { $activeSheet = [string]$wb.ActiveSheet.Name } catch {}
          [void]$items.Add([PSCustomObject]@{
            progId = $entry.progId
            appLabel = $entry.label
            workbook = $wbName
            fullName = $fullName
            activeSheet = $activeSheet
            sheets = @($sheets)
          })
        } catch {}
      }
    }
    return @{ ok = $true; items = @($items) }
  }

  function Find-OfficeTarget {
    param([string]$ProgId, [string]$WorkbookName, [string]$SheetName)
    $apps = Get-OfficeApps
    foreach ($entry in $apps) {
      if ($ProgId -and $entry.progId -ne $ProgId) { continue }
      $app = $entry.app
      for ($i = 1; $i -le $app.Workbooks.Count; $i++) {
        $wb = $app.Workbooks.Item($i)
        if ([string]$wb.Name -eq $WorkbookName -or [string]$wb.FullName -eq $WorkbookName) {
          $ws = $null
          if ($SheetName) {
            for ($s = 1; $s -le $wb.Worksheets.Count; $s++) {
              if ([string]$wb.Worksheets.Item($s).Name -eq $SheetName) { $ws = $wb.Worksheets.Item($s); break }
            }
          }
          if ($null -eq $ws) { $ws = $wb.ActiveSheet }
          return [PSCustomObject]@{ app = $app; wb = $wb; ws = $ws }
        }
      }
    }
    return $null
  }

  function Invoke-OfficeRead {
    param($Payload)
    $target = Find-OfficeTarget -ProgId ([string]$Payload.progId) -WorkbookName ([string]$Payload.workbook) -SheetName ([string]$Payload.sheetName)
    if ($null -eq $target) {
      return @{ ok = $false; error = "找不到已打开的工作簿「$($Payload.workbook)」，请确认它仍在 WPS / Excel 中打开着" }
    }
    $ws = $target.ws
    $ur = $ws.UsedRange
    $firstRow = [int]$ur.Row
    $firstCol = [int]$ur.Column
    $lastRow = if ($ur.Rows.Count -gt 0) { $firstRow + [int]$ur.Rows.Count - 1 } else { 0 }
    $lastCol = if ($ur.Columns.Count -gt 0) { $firstCol + [int]$ur.Columns.Count - 1 } else { 1 }
    if ($lastRow -gt 5000) { $lastRow = 5000 }
    if ($lastCol -gt 40) { $lastCol = 40 }
    if ($lastCol -lt 1) { $lastCol = 1 }

    $rows = New-Object System.Collections.ArrayList
    if ($lastRow -gt 0) {
      $endCol = Get-ColLetter -ColNum $lastCol
      $vals = $ws.Range("A1:${endCol}${lastRow}").Value2
      if ($lastRow -eq 1 -and $lastCol -eq 1) {
        $v = if ($null -eq $vals) { '' } else { [string]$vals }
        [void]$rows.Add(@($v))
      } else {
        for ($r = 1; $r -le $lastRow; $r++) {
          $line = New-Object string[] $lastCol
          for ($c = 1; $c -le $lastCol; $c++) {
            $cellVal = $vals[$r, $c]
            $line[$c - 1] = if ($null -eq $cellVal) { '' } else { [string]$cellVal }
          }
          [void]$rows.Add($line)
        }
      }
    }
    return @{
      ok = $true
      workbook = [string]$target.wb.Name
      sheetName = [string]$ws.Name
      totalRows = $lastRow
      totalCols = $lastCol
      rows = @($rows)
    }
  }

  function Invoke-OfficeHighlight {
    param($Payload)
    $target = Find-OfficeTarget -ProgId ([string]$Payload.progId) -WorkbookName ([string]$Payload.workbook) -SheetName ([string]$Payload.sheetName)
    if ($null -eq $target) {
      return @{ ok = $false; error = "找不到已打开的工作簿「$($Payload.workbook)」，无法同步操作" }
    }
    $ws = $target.ws
    $ur = $ws.UsedRange
    $lastCol = if ($Payload.maxCols -and [int]$Payload.maxCols -gt 0) {
      [int]$Payload.maxCols
    } elseif ($ur.Columns.Count -gt 0) {
      [int]$ur.Column + [int]$ur.Columns.Count - 1
    } else { 1 }
    if ($lastCol -lt 1) { $lastCol = 1 }
    $fallbackEndCol = Get-ColLetter -ColNum ([Math]::Max($lastCol + 12, 26))
    $mode = if ([string]$Payload.mode -eq 'restore') { 'restore' } else { 'highlight' }
    $cnt = 0
    foreach ($r in @($Payload.rows)) {
      $rowNo = [int]$r
      if ($rowNo -lt 1) { continue }
      try {
        $rng = $ws.Rows.Item($rowNo)
        if ($mode -eq 'restore') {
          $rng.Interior.ColorIndex = -4142
        } else {
          $rng.Interior.Color = 65535
        }
      } catch {
        $rng = $ws.Range("A${rowNo}:${fallbackEndCol}${rowNo}")
        if ($mode -eq 'restore') {
          $rng.Interior.ColorIndex = -4142
        } else {
          $rng.Interior.Color = 65535
        }
      }
      $cnt++
    }
    return @{ ok = $true; mode = $mode; count = $cnt; sheetName = [string]$ws.Name }
  }

  # ---- 方案一：金山文档 UIAutomation 多标签页识别与自动接入 ----
  function Get-KdocsWindows {
    $tops = [XpcWinAuto]::ListTopWindows()
    $results = New-Object System.Collections.ArrayList
    foreach ($w in $tops) {
      if ($w.Name -match '^(任务栏|Program Manager|Windows 输入体验|搜索栏|设置|微信|WorkBuddy|双表核对)') { continue }
      $procName = [XpcWinAuto]::GetWindowProcessName($w.Handle)
      $isMin = [XpcWinAuto]::IsWindowMinimized($w.Handle)

      if ($isMin) {
        if ($procName -match '^(kdocs|wps|wpsoffice|et|金山文档)' -or $w.Name -match '金山文档|WPS云文档') {
          $isWpsMin = ($procName -match '^(wps|wpsoffice|et)$') -and ($w.Name -match '\s*-\s*WPS Office$')
          $cleanTitle = if ($w.Name -match '^(.+?)\s*-\s*WPS Office$') { $Matches[1].Trim() } else { $w.Name }
          [void]$results.Add([PSCustomObject]@{
            handle = $w.Handle
            tabName = ''
            tabControlType = 50000
            fileId = ''
            title = $cleanTitle
            source = if ($isWpsMin) { 'WPS Office 云端表（已最小化）' } else { '金山文档（已最小化，点击自动还原）' }
            active = $false
            minimized = $true
            isWpsCef = $isWpsMin
          })
        }
        continue
      }

      if ($procName -match '^(wps|wpsoffice|et)$' -and $w.Name -match '^(.+?)\s*-\s*WPS Office$') {
        $wpsTitle = $Matches[1].Trim()
        if ($wpsTitle -notmatch '^(首页|稻壳|WPS|新建|云文档|稻壳AI模板)$' -and [XpcWinAuto]::HasChildClass($w.Handle, 'CefBrowserWindow')) {
          [void]$results.Add([PSCustomObject]@{
            handle = $w.Handle
            tabName = ''
            tabControlType = 50000
            fileId = ''
            title = $wpsTitle
            source = 'WPS Office 云端表'
            active = $true
            minimized = $false
            isWpsCef = $true
          })
        }
        continue
      }

      $nodes = [XpcWinAuto]::WalkWindow($w.Handle, 280, 9)
      $kdocsDocs = @($nodes | Where-Object { $_.ControlType -eq 50030 -and $_.Value -match '(kdocs\.cn|docs\.wps\.cn)/(l|p|et|wo)/|kdocs\.cn/ksop/' })
      $isClient = @($nodes | Where-Object { $_.ControlType -eq 50030 -and $_.Value -match 'app\.asar|docs\.wps\.cn' }).Count -gt 0

      if ($kdocsDocs.Count -eq 0) {
        if ($procName -match '^(msedge|chrome|360se|360chrome|qqbrowser|firefox|browser)$') {
          $browserTabs = @($nodes | Where-Object { $_.ControlType -eq 50019 -and $_.Name -match '金山文档|WPS云文档' -and $_.Width -gt 0 })
          foreach ($bt in $browserTabs) {
            [void]$results.Add([PSCustomObject]@{
              handle = $w.Handle
              tabName = $bt.Name
              tabControlType = 50019
              title = $bt.Name
              source = '浏览器标签页'
              active = $false
              minimized = $false
            })
          }
        }
        continue
      }

      $docNode = $kdocsDocs | Select-Object -First 1
      $activeFileId = ''
      if ($docNode -and $docNode.Value -match '(?:kdocs\.cn|docs\.wps\.cn)/(?:l|p|et|wo)/([A-Za-z0-9_-]+)') {
        $activeFileId = $Matches[1]
      } elseif ($kdocsDocs.Count -gt 0 -and $kdocsDocs[0].Value -match 'origin=https?%3A%2F%2F(?:www\.|365\.)?(?:kdocs\.cn|docs\.wps\.cn)%2F(?:l|p|et|wo)%2F([A-Za-z0-9_-]+)') {
        $activeFileId = $Matches[1]
      }

      if ($isClient) {
        $homeBtn = $nodes | Where-Object { $_.ControlType -eq 50000 -and $_.Name -eq '首页' } | Select-Object -First 1
        if ($homeBtn) {
          $homeCy = $homeBtn.Top + ($homeBtn.Height / 2.0)
          $skipNames = @('首页','应用中心','消息中心','头像入口','最小化','最大化','关闭','新建','+')
          $tabs = @($nodes | Where-Object {
            $_.ControlType -eq 50000 -and
            $_.Name -and
            ($skipNames -notcontains $_.Name) -and
            $_.Width -gt 30 -and
            ([Math]::Abs(($_.Top + ($_.Height / 2.0)) - $homeCy) -le 18)
          })
          if ($tabs.Count -gt 0) {
            foreach ($tb in $tabs) {
              $isAct = ($tb.Name -eq $w.Name)
              [void]$results.Add([PSCustomObject]@{
                handle = $w.Handle
                tabName = $tb.Name
                tabControlType = 50000
                fileId = if ($isAct) { $activeFileId } else { '' }
                title = $tb.Name
                source = '金山文档客户端'
                active = $isAct
                minimized = $false
              })
            }
            continue
          }
        }
      }

      $title = if ($docNode.Name) { $docNode.Name } else { $w.Name }
      [void]$results.Add([PSCustomObject]@{
        handle = $w.Handle
        tabName = ''
        tabControlType = 50000
        fileId = $activeFileId
        title = $title
        source = if ($isClient) { '金山文档客户端' } else { '浏览器网页版' }
        active = $true
        minimized = $false
      })
    }
    return @{ ok = $true; windows = @($results) }
  }

  function Find-UiaNode {
    param([long]$Hwnd, [string]$Name, [int]$ControlType = -1, [string]$MatchPrefix = '')
    return [XpcWinAuto]::FindNodeFast($Hwnd, $Name, $ControlType, $MatchPrefix, 500, 12)
  }

  function Wait-UiaNode {
    param([long]$Hwnd, [string]$Name, [int]$ControlType = -1, [string]$MatchPrefix = '', [int]$TimeoutMs = 4500)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $TimeoutMs) {
      $found = Find-UiaNode -Hwnd $Hwnd -Name $Name -ControlType $ControlType -MatchPrefix $MatchPrefix
      if ($found) { return $found }
      Start-Sleep -Milliseconds 80
    }
    return $null
  }

  function Click-UiaNode {
    param($Node)
    $cx = [int]($Node.Left + ($Node.Width / 2))
    $cy = [int]($Node.Top + ($Node.Height / 2))
    [XpcWinAuto]::ClickAt($cx, $cy)
  }

  function Get-ClipboardTextSafe {
    try { return [System.Windows.Forms.Clipboard]::GetText() } catch { return '' }
  }

  function Set-ClipboardTextSafe {
    param([string]$Text)
    try {
      if ([string]::IsNullOrEmpty($Text)) { [System.Windows.Forms.Clipboard]::Clear() }
      else { [System.Windows.Forms.Clipboard]::SetText($Text) }
    } catch {}
  }

  function Invoke-KdocsAutoConnect {
    param($Payload)
    $hwnd = [long]$Payload.handle
    $tabName = [string]$Payload.tabName
    $scriptText = [string]$Payload.scriptText
    $existingToken = [string]$Payload.existingToken
    $forceUpdate = [bool]$Payload.forceUpdateScript
    $tabControlType = if ($Payload.tabControlType) { [int]$Payload.tabControlType } else { 50000 }
    if ($hwnd -le 0) {
      return @{ ok = $false; error = '请先选择一个已打开的金山文档窗口' }
    }

    Write-BridgeLog "auto-connect start: hwnd=$hwnd tab=$tabName forceUpdate=$forceUpdate"
    $prevFg = [XpcWinAuto]::GetForegroundHandle()
    $backupClip = Get-ClipboardTextSafe
    try {
      [XpcWinAuto]::EnsureDpi()
      [XpcWinAuto]::FocusWindow($hwnd)
      Start-Sleep -Milliseconds 150
      $dpi = [XpcWinAuto]::GetWindowDpiScale($hwnd)

      if ($tabName) {
        $curTitle = [XpcWinAuto]::GetWindowTitle($hwnd)
        if ($curTitle -ne $tabName) {
          $tabNode = Find-UiaNode -Hwnd $hwnd -Name $tabName -ControlType $tabControlType
          if (-not $tabNode) {
            $tabNode = Find-UiaNode -Hwnd $hwnd -Name $tabName -ControlType -1
          }
          if ($tabNode) {
            Click-UiaNode $tabNode
            Start-Sleep -Milliseconds 350
          }
        }
      }

      # Check whether pair-check or 创建脚本 is already visible on the active tab
      $existingPair = Find-UiaNode -Hwnd $hwnd -Name 'pair-check' -ControlType -2
      $createBtn = if (-not $existingPair) { Find-UiaNode -Hwnd $hwnd -Name '创建脚本' -ControlType 50000 } else { $null }

      if (-not $existingPair -and -not $createBtn) {
        # 1. 打开 效率 -> 高级开发 -> AirScript脚本编辑器
        $effBtn = Wait-UiaNode -Hwnd $hwnd -Name '效率' -ControlType 50000 -TimeoutMs 3000
        if (-not $effBtn) {
          $loginBtn = Find-UiaNode -Hwnd $hwnd -Name '立即登录' -ControlType 50000
          if ($loginBtn) {
            Write-BridgeLog "auto-connect fail: not logged in"
            return @{ ok = $false; error = '该窗口尚未登录金山账号，请先登录后重试' }
          }
          Write-BridgeLog "auto-connect fail: 效率 not found"
          return @{ ok = $false; error = '没找到「效率」菜单，请确认当前打开的是金山文档表格（不是微信小程序或首页列表）' }
        }
        Click-UiaNode $effBtn
        Start-Sleep -Milliseconds 180

        $advBtn = Wait-UiaNode -Hwnd $hwnd -Name '高级开发' -ControlType 50000 -TimeoutMs 2500
        if (-not $advBtn) {
          Write-BridgeLog "auto-connect fail: 高级开发 not found"
          return @{ ok = $false; error = '点击「效率」后未找到「高级开发」按钮' }
        }
        Click-UiaNode $advBtn
        Start-Sleep -Milliseconds 180

        $airBtn = Wait-UiaNode -Hwnd $hwnd -Name 'AirScript脚本编辑器' -TimeoutMs 2500
        if (-not $airBtn) {
          Write-BridgeLog "auto-connect fail: AirScript脚本编辑器 not found"
          return @{ ok = $false; error = '未找到「AirScript脚本编辑器」入口' }
        }
        Click-UiaNode $airBtn

        # 等待脚本编辑器加载
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 6000) {
          $existingPair = Find-UiaNode -Hwnd $hwnd -Name 'pair-check' -ControlType -2
          if ($existingPair) { break }
          $createBtn = Find-UiaNode -Hwnd $hwnd -Name '创建脚本' -ControlType 50000
          if ($createBtn) { break }
          Start-Sleep -Milliseconds 100
        }
      }

      if (-not $existingPair) {
        if (-not $createBtn) {
          return @{ ok = $false; error = 'AirScript 编辑器加载超时，请确认表格处于联网可编辑状态' }
        }
        $sharedItem = Find-UiaNode -Hwnd $hwnd -Name '文档共享脚本' -ControlType 50011
        if (-not $sharedItem) {
          Click-UiaNode $createBtn
          $sharedItem = Wait-UiaNode -Hwnd $hwnd -Name '文档共享脚本' -ControlType 50011 -TimeoutMs 2500
        }
        if (-not $sharedItem) {
          return @{ ok = $false; error = '未找到「文档共享脚本」选项（可能当前账号没有该文档的编辑权限）' }
        }
        Click-UiaNode $sharedItem
        Start-Sleep -Milliseconds 450

        $nameBox = Wait-UiaNode -Hwnd $hwnd -Name '新建脚本' -ControlType 50004 -TimeoutMs 2500
        if ($nameBox) {
          Click-UiaNode $nameBox
          Start-Sleep -Milliseconds 80
        }
        Set-ClipboardTextSafe 'pair-check'
        [XpcWinAuto]::SendKeysText('^a')
        Start-Sleep -Milliseconds 60
        [XpcWinAuto]::SendKeysText('^v')
        Start-Sleep -Milliseconds 80
        [XpcWinAuto]::SendKeysText('{ENTER}')
        Start-Sleep -Milliseconds 250

        $editor = Wait-UiaNode -Hwnd $hwnd -MatchPrefix '编辑器内容' -TimeoutMs 3000
        if (-not $editor) {
          return @{ ok = $false; error = '未定位到 AirScript 代码编辑器区域' }
        }
        Click-UiaNode $editor
        Start-Sleep -Milliseconds 120
        Set-ClipboardTextSafe $scriptText
        [XpcWinAuto]::SendKeysText('^a')
        Start-Sleep -Milliseconds 80
        [XpcWinAuto]::SendKeysText('^v')
        Start-Sleep -Milliseconds 180
        [XpcWinAuto]::SendKeysText('^s')
        Start-Sleep -Milliseconds 1000
      } else {
        Click-UiaNode $existingPair
        Start-Sleep -Milliseconds 180
        if ($forceUpdate -and -not [string]::IsNullOrWhiteSpace($scriptText)) {
          $editor = Wait-UiaNode -Hwnd $hwnd -MatchPrefix '编辑器内容' -TimeoutMs 3000
          if ($editor) {
            Click-UiaNode $editor
            Start-Sleep -Milliseconds 120
            Set-ClipboardTextSafe $scriptText
            [XpcWinAuto]::SendKeysText('^a')
            Start-Sleep -Milliseconds 80
            [XpcWinAuto]::SendKeysText('^v')
            Start-Sleep -Milliseconds 180
            [XpcWinAuto]::SendKeysText('^s')
            Start-Sleep -Milliseconds 1000
            Write-BridgeLog "auto-connect upgraded pair-check script on tab=$tabName"
          }
        }
      }

      # 2. 找到 pair-check 并点击右侧 "..." -> "复制脚本webhook"
      $nodes = [XpcWinAuto]::WalkWindow($hwnd, 500, 12)
      $pairNode = $nodes | Where-Object { ($_.Name -eq 'pair-check' -or $_.Value -eq 'pair-check') -and $_.Width -gt 0 } | Select-Object -First 1
      if (-not $pairNode) {
        return @{ ok = $false; error = '未能在脚本列表中定位到 pair-check' }
      }
      $pairCx = [int]($pairNode.Left + ($pairNode.Width / 2))
      $pairCy = [int]($pairNode.Top + ($pairNode.Height / 2))
      # 悬停以唤出右侧 "..." 菜单按钮
      [XpcWinAuto]::MoveCursor($pairCx, $pairCy)
      Start-Sleep -Milliseconds 180
      $nodesAfterHover = [XpcWinAuto]::WalkWindow($hwnd, 500, 12)
      $dotsNode = $nodesAfterHover | Where-Object {
        ($_.Name -eq '...' -or $_.Name -eq '···' -or $_.Name -eq '更多') -and
        $_.Width -gt 0 -and
        ([Math]::Abs(($_.Top + ($_.Height / 2)) - $pairCy) -le 24)
      } | Select-Object -First 1

      if ($dotsNode) {
        Click-UiaNode $dotsNode
      } else {
        $dotsX = [int]($pairNode.Left + [Math]::Round(138 * $dpi))
        [XpcWinAuto]::ClickAt($dotsX, $pairCy)
      }

      $copyWhItem = Wait-UiaNode -Hwnd $hwnd -Name '复制脚本webhook' -TimeoutMs 2500
      if (-not $copyWhItem) {
        return @{ ok = $false; error = '未能打开「复制脚本webhook」菜单' }
      }
      Set-ClipboardTextSafe ''
      Click-UiaNode $copyWhItem
      Start-Sleep -Milliseconds 200
      $webhook = (Get-ClipboardTextSafe).Trim()
      if ($webhook -notmatch '^https://(www\.|365\.)?(kdocs\.cn|docs\.wps\.cn)/api/v3/ide/file/') {
        return @{ ok = $false; error = "未能获取到有效的 Webhook 地址（剪贴板内容：$webhook）" }
      }

      # 3. 获取或复用 AirScript-Token
      $token = $existingToken.Trim()
      $reusedToken = $true
      if ([string]::IsNullOrWhiteSpace($token)) {
        $reusedToken = $false
        $bugBtn = Wait-UiaNode -Hwnd $hwnd -Name 'bug' -ControlType 50000 -TimeoutMs 2000
        if (-not $bugBtn) {
          return @{ ok = $false; error = '已拿到 Webhook，但未能定位「脚本令牌」按钮' }
        }
        $tokX = [int](($bugBtn.Left + ($bugBtn.Width / 2)) + [Math]::Round(117 * $dpi))
        $tokY = [int]($bugBtn.Top + ($bugBtn.Height / 2))
        [XpcWinAuto]::ClickAt($tokX, $tokY)

        $ackBox = Wait-UiaNode -Hwnd $hwnd -Name '我已知晓' -TimeoutMs 2500
        if ($ackBox) {
          Click-UiaNode $ackBox
          Start-Sleep -Milliseconds 200
          $createTok = Wait-UiaNode -Hwnd $hwnd -Name '创建脚本令牌' -TimeoutMs 2000
          if ($createTok) {
            Click-UiaNode $createTok
            Start-Sleep -Milliseconds 500
          }
        }
        $copyTok = Wait-UiaNode -Hwnd $hwnd -Name '复制脚本令牌' -TimeoutMs 3000
        if (-not $copyTok) {
          $delTok = Find-UiaNode -Hwnd $hwnd -Name '删除令牌' -ControlType 50000
          if ($delTok) {
            return @{
              ok = $false
              needTokenOnly = $true
              webhook = $webhook
              docTitle = if ($tabName) { $tabName } elseif ($Payload.docTitle) { [string]$Payload.docTitle } else { '' }
              error = "已自动拿到「$tabName」的 Webhook，但当前金山账号以前创建过脚本令牌（金山规定旧令牌仅创建时可见一次）。请在下方「脚本令牌」填一次旧令牌并点「拉取云端表」（填一次后本机永久记住，以后换表都一键直连）；或在金山文档窗口点「删除令牌」新建后再点「一键自动接入」。"
            }
          }
          return @{ ok = $false; error = '已拿到 Webhook，但「复制脚本令牌」未出现（可能需要手动确认安全提示）' }
        }
        Set-ClipboardTextSafe ''
        Click-UiaNode $copyTok
        Start-Sleep -Milliseconds 300
        $token = (Get-ClipboardTextSafe).Trim()
        if ([string]::IsNullOrWhiteSpace($token)) {
          return @{ ok = $false; error = '已拿到 Webhook，但未能从剪贴板读到脚本令牌' }
        }
      }

      # 4. 尝试关闭 AirScript 脚本编辑器弹窗，露出表格
      $scriptDoc = Find-UiaNode -Hwnd $hwnd -Name '金山文档-script' -ControlType 50030
      if ($scriptDoc) {
        $closeX = [int]($scriptDoc.Left + $scriptDoc.Width - [Math]::Round(24 * $dpi))
        $closeY = [int]($scriptDoc.Top - [Math]::Round(39 * $dpi))
        if ($closeY -gt 0) {
          [XpcWinAuto]::ClickAt($closeX, $closeY)
          Start-Sleep -Milliseconds 150
        }
      }

      Write-BridgeLog "auto-connect ok: tab=$tabName reusedToken=$reusedToken"
      return @{
        ok = $true
        webhook = $webhook
        token = $token
        reusedToken = $reusedToken
        docTitle = if ($tabName) { $tabName } elseif ($Payload.docTitle) { [string]$Payload.docTitle } else { '' }
      }
    } catch {
      Write-BridgeLog "auto-connect exception: $($_.Exception.Message)"
      return @{ ok = $false; error = "自动接入异常：$($_.Exception.Message)" }
    } finally {
      Set-ClipboardTextSafe $backupClip
      if ($prevFg -gt 0 -and $prevFg -ne $hwnd) {
        try { [XpcWinAuto]::FocusWindow($prevFg) } catch {}
      }
    }
  }

  function Invoke-KdocsOpenUrl {
    param($Payload)
    $url = ([string]$Payload.url).Trim()
    if ($url -notmatch '^https://(www\.|365\.)?(kdocs\.cn|docs\.wps\.cn)/(l|p|et|wo)/([A-Za-z0-9_-]+)') {
      return @{ ok = $false; error = '请粘贴有效的金山文档 / WPS 云文档分享链接（如 https://www.kdocs.cn/l/...）' }
    }
    $fid = $Matches[4]

    $cur = (Get-KdocsWindows).windows
    $existing = @($cur | Where-Object { -not $_.isWpsCef -and $_.fileId -eq $fid }) | Select-Object -First 1
    if ($existing) {
      return @{ ok = $true; window = $existing }
    }

    Write-BridgeLog "open-url launching Edge for fileId=$fid"
    $edge = "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
    if (-not (Test-Path $edge)) { $edge = "C:\Program Files\Microsoft\Edge\Application\msedge.exe" }
    if (Test-Path $edge) {
      Start-Process -FilePath $edge -ArgumentList @($url)
    } else {
      Start-Process $url
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 11000) {
      Start-Sleep -Milliseconds 450
      $wins = (Get-KdocsWindows).windows
      $found = @($wins | Where-Object { -not $_.isWpsCef -and $_.fileId -eq $fid }) | Select-Object -First 1
      if ($found) {
        $waitSw = [System.Diagnostics.Stopwatch]::StartNew()
        while ($waitSw.ElapsedMilliseconds -lt 4000) {
          $loginBtn = Find-UiaNode -Hwnd $found.handle -Name '立即登录' -ControlType 50000
          if ($loginBtn) {
            return @{ ok = $false; error = '已在浏览器打开该表，请先在浏览器点「立即登录」金山账号，然后再点一次「⚡ 链接接入」' }
          }
          $effBtn = Find-UiaNode -Hwnd $found.handle -Name '效率' -ControlType 50000
          if ($effBtn) {
            return @{ ok = $true; window = $found }
          }
          Start-Sleep -Milliseconds 250
        }
        return @{ ok = $true; window = $found }
      }
    }
    return @{ ok = $false; error = '已在浏览器打开链接，但等待页面加载超时，请确认浏览器已登录金山账号后点「重新扫描」' }
  }

  # ---- 官方 kdocs-cli 引擎（免脚本/免点击/直接读写 WPS 云端表） ----
  function Get-KdocsCliPath {
    $candidates = @(
      (Join-Path $env:LOCALAPPDATA 'kdocs-cli\kdocs-cli.exe'),
      (Join-Path $AppRoot 'kdocs-cli.exe')
    )
    foreach ($c in $candidates) {
      if ($c -and (Test-Path $c)) { return $c }
    }
    $cmd = Get-Command 'kdocs-cli' -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
  }

  function Format-CliArg {
    param([string]$Arg)
    if ($null -eq $Arg) { return '""' }
    $esc = [regex]::Replace($Arg, '(\\*)"', '$1$1\"')
    $esc = [regex]::Replace($esc, '(\\+)$', '$1$1')
    return '"' + $esc + '"'
  }

  function Invoke-KdocsCli {
    param([string[]]$CliArgs, [int]$TimeoutMs = 30000)
    $exe = Get-KdocsCliPath
    if (-not $exe) {
      throw '尚未安装 kdocs-cli，请先点「一键安装官方云组件」'
    }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = (($CliArgs | ForEach-Object { Format-CliArg $_ }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $errSb = New-Object System.Text.StringBuilder
    $errEvent = Register-ObjectEvent -InputObject $proc -EventName ErrorDataReceived -Action {
      if ($null -ne $EventArgs.Data) { [void]$Event.MessageData.AppendLine($EventArgs.Data) }
    } -MessageData $errSb
    try {
      [void]$proc.Start()
      $proc.BeginErrorReadLine()
      $stdout = $proc.StandardOutput.ReadToEnd()
      if (-not $proc.WaitForExit($TimeoutMs)) {
        try { $proc.Kill() } catch {}
        throw 'kdocs-cli 调用超时，请检查网络连接后重试'
      }
      $proc.WaitForExit()
    } finally {
      if ($errEvent) {
        try { Unregister-Event -SourceIdentifier $errEvent.Name -ErrorAction SilentlyContinue } catch {}
        try { Remove-Job -Id $errEvent.Id -Force -ErrorAction SilentlyContinue } catch {}
      }
    }

    $stderr = $errSb.ToString().Trim()
    $outTrim = ([string]$stdout).Trim()
    $parsed = $null
    if ($outTrim.StartsWith('{') -or $outTrim.StartsWith('[')) {
      try { $parsed = $outTrim | ConvertFrom-Json } catch { $parsed = $null }
    }
    if ($null -ne $parsed -and $null -ne $parsed.PSObject.Properties['code'] -and [int]$parsed.code -ne 0) {
      $msg = if ($parsed.message) { [string]$parsed.message } else { "错误码 $($parsed.code)" }
      if ([int]$parsed.code -eq 400006) {
        throw "AUTH_EXPIRED:金山登录已过期，请点「重新登录 WPS/金山账号」"
      }
      throw $msg
    }
    if ($proc.ExitCode -ne 0 -and $null -eq $parsed) {
      $errObj = $null
      foreach ($line in ($stderr -split "`r?`n")) {
        $lt = $line.Trim()
        if ($lt.StartsWith('{')) {
          try { $errObj = $lt | ConvertFrom-Json; break } catch {}
        }
      }
      if ($errObj -and $errObj.message) {
        if ($errObj.code -and [int]$errObj.code -eq 400006) {
          throw "AUTH_EXPIRED:金山登录已过期，请点「重新登录 WPS/金山账号」"
        }
        throw [string]$errObj.message
      }
      if ($stderr) { throw $stderr }
      throw "kdocs-cli 返回退出码 $($proc.ExitCode)"
    }
    return [PSCustomObject]@{ raw = $outTrim; data = $parsed; stderr = $stderr }
  }

  function Get-KdocsCliStatus {
    $exe = Get-KdocsCliPath
    if (-not $exe) {
      return @{ ok = $true; installed = $false; version = ''; authenticated = $false }
    }
    $ver = ''
    try {
      $vRes = Invoke-KdocsCli -CliArgs @('version') -TimeoutMs 5000
      $ver = ($vRes.raw -split "`r?`n" | Select-Object -First 1).Trim()
    } catch {}
    $auth = $false
    try {
      $aRes = Invoke-KdocsCli -CliArgs @('auth', 'status') -TimeoutMs 6000
      if ($aRes.data) { $auth = [bool]$aRes.data.authenticated }
    } catch {}
    return @{ ok = $true; installed = $true; version = $ver; authenticated = $auth }
  }

  function Install-KdocsCli {
    $dir = Join-Path $env:LOCALAPPDATA 'kdocs-cli'
    $exe = Join-Path $dir 'kdocs-cli.exe'
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $arch = if ($env:PROCESSOR_ARCHITECTURE -match 'ARM64' -or $env:PROCESSOR_ARCHITEW6432 -match 'ARM64') { 'arm64' } else { 'amd64' }
    $urls = @(
      "https://wpsai.wpscdn.cn/skillhub/pro/v2.10.2/releases/kdocs-cli-2.10.2-windows-${arch}.zip",
      "https://wpsai.wpscdn.cn/skillhub/pro/v2.9.0/releases/kdocs-cli-2.9.0-windows-${arch}.zip"
    )
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "xpc-kdocs-cli-$PID"
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
      $zipPath = Join-Path $tmp 'kdocs-cli.zip'
      $dlOk = $false
      foreach ($u in $urls) {
        try {
          Invoke-WebRequest -Uri $u -OutFile $zipPath -UseBasicParsing -TimeoutSec 30
          if ((Test-Path $zipPath) -and (Get-Item $zipPath).Length -gt 100000) {
            $dlOk = $true
            break
          }
        } catch {}
      }
      if (-not $dlOk) {
        return @{ ok = $false; error = '从 WPS 官方下载 kdocs-cli 失败，请检查网络连接' }
      }
      Expand-Archive -Path $zipPath -DestinationPath $tmp -Force
      $bin = Get-ChildItem -Path $tmp -Filter 'kdocs-cli.exe' -Recurse | Select-Object -First 1
      if (-not $bin) {
        return @{ ok = $false; error = '安装包内未找到 kdocs-cli.exe' }
      }
      Copy-Item -Path $bin.FullName -Destination $exe -Force
    } finally {
      Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    return (Get-KdocsCliStatus)
  }

  function Start-KdocsCliLogin {
    $exe = Get-KdocsCliPath
    if (-not $exe) {
      $inst = Install-KdocsCli
      if (-not $inst.installed) {
        return @{ ok = $false; error = if ($inst.error) { $inst.error } else { '安装 kdocs-cli 失败' } }
      }
      $exe = Get-KdocsCliPath
    }
    Start-Process -FilePath $exe -ArgumentList @('auth', 'login') -WindowStyle Hidden
    return @{ ok = $true; started = $true }
  }

  function Get-KdocsTargetHash($Payload) {
    $u = ([string]$Payload.url).Trim()
    $lid = ([string]$Payload.linkId).Trim()
    $fid = ([string]$Payload.fileId).Trim()
    if ($u) { return @{ url = $u } }
    if ($lid) { return @{ link_id = $lid } }
    if ($fid) { return @{ file_id = $fid } }
    return $null
  }

  function Invoke-KdocsCliRecent {
    param([string]$Query = '')
    $res = Invoke-KdocsCli -CliArgs @('drive', 'list-latest-items', '{}') -TimeoutMs 15000
    $items = New-Object System.Collections.ArrayList
    $rawItems = if ($res.data -and $res.data.items) { @($res.data.items) } else { @() }
    $qLower = ([string]$Query).Trim().ToLowerInvariant()
    foreach ($it in $rawItems) {
      $f = $it.file
      if (-not $f) { continue }
      $fname = [string]$f.name
      if ($fname -notmatch '\.(xlsx|xls|et|ksheet)$') { continue }
      if ($qLower -and -not $fname.ToLowerInvariant().Contains($qLower)) { continue }
      $title = ($fname -replace '\.(xlsx|xls|et|ksheet)$', '')
      [void]$items.Add([PSCustomObject]@{
        title = $title
        name = $fname
        linkUrl = [string]$f.link_url
        linkId = [string]$f.link_id
        fileId = [string]$f.id
        shared = [bool]$f.shared
        mtime = $it.mtime
        src = if ($it.file_src -and $it.file_src.name) { [string]$it.file_src.name } else { '云文档' }
      })
    }
    return @{ ok = $true; items = @($items) }
  }

  function Invoke-KdocsCliSheets {
    param($Payload)
    $tgt = Get-KdocsTargetHash $Payload
    if ($null -eq $tgt) {
      return @{ ok = $false; error = '缺少云端表格 url / linkId / fileId' }
    }
    $infoJson = $tgt | ConvertTo-Json -Compress
    $infoRes = Invoke-KdocsCli -CliArgs @('sheet', 'get-sheets-info', $infoJson) -TimeoutMs 20000
    $allSheets = if ($infoRes.data -and $infoRes.data.detail -and $infoRes.data.detail.sheetsInfo) {
      @($infoRes.data.detail.sheetsInfo | Where-Object { ([string]$_.sheetName) -notmatch '^WpsReserved_' })
    } else { @() }
    if ($allSheets.Count -eq 0) {
      return @{ ok = $false; error = '未在该云文档里找到任何可读取的工作表（确认链接是否为表格文件）' }
    }
    $sheets = New-Object System.Collections.ArrayList
    $names = New-Object System.Collections.ArrayList
    foreach ($s in $allSheets) {
      $sn = [string]$s.sheetName
      $isEmpty = [bool]$s.isEmpty -or [int]$s.rowTo -lt 0
      $rc = if ($isEmpty) { 0 } else { [int]$s.rowTo + 1 }
      $cc = if ($isEmpty) { 0 } else { [Math]::Max(1, [int]$s.colTo + 1) }
      [void]$sheets.Add([PSCustomObject]@{
        sheetId = [int]$s.sheetId
        sheetName = $sn
        rowCount = $rc
        colCount = $cc
        isEmpty = $isEmpty
        isVisible = [bool]$s.isVisible
      })
      [void]$names.Add($sn)
    }
    return @{
      ok = $true
      sheets = [object[]]$sheets.ToArray()
      sheetNames = [string[]]$names.ToArray()
    }
  }

  function Invoke-KdocsCliRead {
    param($Payload)
    $tgt = Get-KdocsTargetHash $Payload
    if ($null -eq $tgt) {
      return @{ ok = $false; error = '缺少云端表格 url / linkId / fileId' }
    }
    $infoJson = $tgt | ConvertTo-Json -Compress
    $infoRes = Invoke-KdocsCli -CliArgs @('sheet', 'get-sheets-info', $infoJson) -TimeoutMs 20000
    $allSheets = if ($infoRes.data -and $infoRes.data.detail -and $infoRes.data.detail.sheetsInfo) {
      @($infoRes.data.detail.sheetsInfo | Where-Object { ([string]$_.sheetName) -notmatch '^WpsReserved_' })
    } else { @() }
    if ($allSheets.Count -eq 0) {
      return @{ ok = $false; error = '未在该云文档里找到任何可读取的工作表（确认链接是否为表格文件）' }
    }

    $wantSheet = ([string]$Payload.sheetName).Trim()
    $target = $null
    if ($wantSheet) {
      $target = $allSheets | Where-Object { [string]$_.sheetName -eq $wantSheet } | Select-Object -First 1
    }
    if ($null -eq $target) {
      $target = $allSheets | Where-Object { $_.isVisible -and -not $_.isEmpty } | Select-Object -First 1
    }
    if ($null -eq $target) { $target = $allSheets[0] }

    $wsId = [int]$target.sheetId
    $sheetNames = [string[]]@($allSheets | ForEach-Object { [string]$_.sheetName })
    if ([bool]$target.isEmpty -or [int]$target.rowTo -lt 0) {
      return @{
        ok = $true
        sheetId = $wsId
        sheetName = [string]$target.sheetName
        sheetNames = $sheetNames
        totalRows = 0
        totalCols = 1
        rows = @()
      }
    }

    $totalRows = [int]$target.rowTo + 1
    $totalCols = [Math]::Max(1, [int]$target.colTo + 1)
    $readRows = [Math]::Min($totalRows, 20000)
    $readCols = [Math]::Min($totalCols, 40)

    $grid = New-Object System.Collections.ArrayList
    for ($r = 0; $r -lt $readRows; $r++) {
      [void]$grid.Add((New-Object string[] $readCols))
    }

    $chunk = 300
    for ($start = 0; $start -lt $readRows; $start += $chunk) {
      $end = [Math]::Min($readRows - 1, $start + $chunk - 1)
      $reqObj = @{}
      foreach ($k in $tgt.Keys) { $reqObj[$k] = $tgt[$k] }
      $reqObj['worksheet_id'] = $wsId
      $reqObj['range'] = @{
        rowFrom = $start
        rowTo = $end
        colFrom = 0
        colTo = ($readCols - 1)
      }
      $reqJson = $reqObj | ConvertTo-Json -Compress -Depth 4
      $rdRes = Invoke-KdocsCli -CliArgs @('sheet', 'get-range-data', $reqJson) -TimeoutMs 25000
      $cells = if ($rdRes.data -and $rdRes.data.detail -and $rdRes.data.detail.rangeData) { @($rdRes.data.detail.rangeData) } else { @() }
      foreach ($c in $cells) {
        $rr = [int]$c.rowFrom
        $cc = [int]$c.colFrom
        if ($rr -ge 0 -and $rr -lt $readRows -and $cc -ge 0 -and $cc -lt $readCols) {
          $txt = if ($null -ne $c.cellText) { [string]$c.cellText } elseif ($null -ne $c.originalCellValue) { [string]$c.originalCellValue } else { '' }
          $grid[$rr][$cc] = $txt
        }
      }
    }

    return @{
      ok = $true
      sheetId = $wsId
      sheetName = [string]$target.sheetName
      sheetNames = $sheetNames
      totalRows = $totalRows
      totalCols = $readCols
      rows = @($grid)
    }
  }

  function Invoke-KdocsCliHighlight {
    param($Payload)
    $tgt = Get-KdocsTargetHash $Payload
    if ($null -eq $tgt) {
      return @{ ok = $false; error = '缺少云端表格 url / linkId / fileId' }
    }
    $wsId = if ($Payload.sheetId) { [int]$Payload.sheetId } else { 0 }
    if ($wsId -le 0) {
      $infoJson = $tgt | ConvertTo-Json -Compress
      $infoRes = Invoke-KdocsCli -CliArgs @('sheet', 'get-sheets-info', $infoJson) -TimeoutMs 15000
      $allSheets = if ($infoRes.data -and $infoRes.data.detail -and $infoRes.data.detail.sheetsInfo) { @($infoRes.data.detail.sheetsInfo) } else { @() }
      $want = ([string]$Payload.sheetName).Trim()
      $match = if ($want) { $allSheets | Where-Object { [string]$_.sheetName -eq $want } | Select-Object -First 1 } else { $allSheets[0] }
      if (-not $match) { $match = $allSheets[0] }
      if ($match) { $wsId = [int]$match.sheetId }
    }
    if ($wsId -le 0) {
      return @{ ok = $false; error = '无法定位目标工作表 ID' }
    }

    $seen = @{}
    $nums = New-Object System.Collections.Generic.List[int]
    foreach ($r in @($Payload.rows)) {
      $rn = [int]$r
      if ($rn -ge 1 -and -not $seen.ContainsKey($rn)) {
        $seen[$rn] = $true
        [void]$nums.Add($rn)
      }
    }
    if ($nums.Count -eq 0) {
      return @{ ok = $true; mode = [string]$Payload.mode; count = 0; ranges = 0 }
    }
    $nums.Sort()

    $intervals = New-Object System.Collections.ArrayList
    foreach ($rn in $nums) {
      $z = $rn - 1
      if ($intervals.Count -gt 0 -and ($intervals[$intervals.Count - 1].row_to + 1) -eq $z) {
        $intervals[$intervals.Count - 1].row_to = $z
      } else {
        [void]$intervals.Add([PSCustomObject]@{ row_from = $z; row_to = $z })
      }
    }

    $maxCols = if ($Payload.maxCols -and [int]$Payload.maxCols -gt 0) { [int]$Payload.maxCols } else { 1 }
    $targetCols = [Math]::Max($maxCols + 12, 26)
    $colTo = [Math]::Max(0, $targetCols - 1)
    $mode = if ([string]$Payload.mode -eq 'restore') { 'restore' } else { 'highlight' }
    $fillObj = if ($mode -eq 'restore') {
      @{ type = 0; back = @{ type = 254; value = 0; tint = 0 }; fore = @{ type = 255; value = 0; tint = 0 } }
    } else {
      @{ type = 1; back = @{ type = 2; value = [long]4294967040; tint = 0 }; fore = @{ type = 255; value = 0; tint = 0 } }
    }

    $batchLimit = 40
    for ($i = 0; $i -lt $intervals.Count; $i += $batchLimit) {
      $endIdx = [Math]::Min($intervals.Count - 1, $i + $batchLimit - 1)
      $rangeData = New-Object System.Collections.ArrayList
      for ($j = $i; $j -le $endIdx; $j++) {
        $iv = $intervals[$j]
        [void]$rangeData.Add(@{
          op_type = 'cell_operation_type_format'
          row_from = $iv.row_from
          row_to = $iv.row_to
          col_from = 0
          col_to = $colTo
          xf = @{ fill = $fillObj }
        })
      }
      $reqObj = @{}
      foreach ($k in $tgt.Keys) { $reqObj[$k] = $tgt[$k] }
      $reqObj['worksheet_id'] = $wsId
      $reqObj['range_data'] = @($rangeData)
      $reqJson = $reqObj | ConvertTo-Json -Compress -Depth 8
      [void](Invoke-KdocsCli -CliArgs @('sheet', 'range-data-batch-update', $reqJson) -TimeoutMs 25000)
    }

    return @{ ok = $true; mode = $mode; count = $nums.Count; ranges = $intervals.Count }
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
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object @{
            ok = $true
            version = $BridgeVersion
            capabilities = @('kdocs', 'office', 'kdocs_auto', 'kdocs_cli', 'ocr')
          }
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/ocr/status') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Get-OcrStatus)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/ocr/vlm-config') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Get-SavedVlmConfig)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/ocr/install-progress') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Get-OcrInstallProgress)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/kdocs-cli/status') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Get-KdocsCliStatus)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/kdocs-cli/recent') {
          $q = if ($req.QueryString -and $req.QueryString['q']) { [string]$req.QueryString['q'] } else { '' }
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsCliRecent -Query $q)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/office/list') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-OfficeList)
          continue
        }

        if ($method -eq 'GET' -and $path -eq '/kdocs/windows') {
          Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Get-KdocsWindows)
          continue
        }

        if ($method -eq 'POST') {
          $reader = New-Object System.IO.StreamReader($req.InputStream, [System.Text.Encoding]::UTF8)
          $bodyText = $reader.ReadToEnd()
          $reader.Dispose()
          $payload = $bodyText | ConvertFrom-Json

          if ($path -eq '/kdocs') {
            $argv = if ($null -ne $payload.argv) { $payload.argv } else { @{} }
            $result = Invoke-KdocsAirScript -Webhook ([string]$payload.webhook) -Token ([string]$payload.token) -Argv $argv
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object $result
            continue
          }
          if ($path -eq '/office/read') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-OfficeRead -Payload $payload)
            continue
          }
          if ($path -eq '/office/highlight') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-OfficeHighlight -Payload $payload)
            continue
          }
          if ($path -eq '/kdocs/auto-connect') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsAutoConnect -Payload $payload)
            continue
          }
          if ($path -eq '/kdocs/open-url') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsOpenUrl -Payload $payload)
            continue
          }
          if ($path -eq '/kdocs-cli/install') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Install-KdocsCli)
            continue
          }
          if ($path -eq '/kdocs-cli/login') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Start-KdocsCliLogin)
            continue
          }
          if ($path -eq '/kdocs-cli/sheets') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsCliSheets -Payload $payload)
            continue
          }
          if ($path -eq '/kdocs-cli/read') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsCliRead -Payload $payload)
            continue
          }
          if ($path -eq '/kdocs-cli/highlight') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-KdocsCliHighlight -Payload $payload)
            continue
          }
          if ($path -eq '/ocr/recognize') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-OcrRecognize -Payload $payload)
            continue
          }
          if ($path -eq '/ocr/vlm') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Invoke-OcrVlm -Payload $payload)
            continue
          }
          if ($path -eq '/ocr/vlm-config') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Save-VlmConfig -Payload $payload)
            continue
          }
          if ($path -eq '/ocr/install-rapidocr') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Install-RapidOcrPackage)
            continue
          }
          if ($path -eq '/ocr/install-cancel') {
            Send-JsonResponse -Resp $resp -StatusCode 200 -Object (Stop-RapidOcrInstall)
            continue
          }
        }

        Send-JsonResponse -Resp $resp -StatusCode 404 -Object @{ ok = $false; error = 'Not Found' }
      } catch {
        Write-BridgeLog "Request error ($($req.Url.AbsolutePath)): $($_.Exception.Message)"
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
