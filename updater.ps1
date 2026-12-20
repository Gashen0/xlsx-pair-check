[CmdletBinding()]
param([switch]$CheckUpdate,[switch]$SkipSelfUpdate,[switch]$Rollback,[switch]$Status)
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
$UpdaterVersion='2.10.5'
$Channel='stable-wasm'
$StableManifest='stable/manifest-v2.json'
$Source=@('https://gashen0.github.io/xlsx-pair-check','https://raw.githubusercontent.com/Gashen0/xlsx-pair-check/main')
$Baseline='484a886b71e71cfe0a1d0a370b411085c0b2d7ff2b2f737c78ff24a443e5a980'
$MaxHtml=95000000
$LegacyHashes=@{
  '2.11.0'='484a886b71e71cfe0a1d0a370b411085c0b2d7ff2b2f737c78ff24a443e5a980'
  '2.10.5'='8daa37957248a89b52bcac2bcbbf7106ee57bdde113307379e83d9bdb8da10cd'
  '2.10.4'='eda581f2db474bb2eeba06b93fded60530741469b40a16a115736a7322ebf0af'
  '2.10.3'='c402134ca15be95e423f5408c2dc8fc1c6d458d22c15e341e46d5776e94b095e'
  '2.10.2'='f27f8bd735a1438b604a368ea2755c9527438a5ba3354f958313f08b94af9645'
  '2.10.1'='fecf1b26d9878dc0ebe5cda18a3d6f6a28741fa1b8b8f7bd621cddcc5bc7d99a'
  '2.10.0'='0c66c8362e32bf2375269723e6d00f0f626e38ccc0b21607d190de149d422d18'
  '2.9.1'='1a279759dbc2a7a6f0e8668595bff736a2ffc6e6f15499de854dd095d4dea236'
  '2.9.0'='24f6841b26d1146f7f6681c70a07e3c83f3aefee24d3b72ef0701a647865d176'
  '2.8.0'='74934c83fc4d2a882e7e3d1765aedacd5e4ba6315381d244709e7c018b4cae86'
  '2.7.0'='abc1064f12d07389c3a3344ce5783151e9e30fd218be4894929361d04c2fbc7f'
  '2.6.1'='08b2e3cacae70d58740915b42dfeb56638ce842323a35f5c45cb80525bc8c34a'
  '2.6.0'='47dcc8ca6e6f99e2f33006ac7cdee8d9d9912cd475443ab21dd7f564ea82d8bc'
  '2.5.2'='89725176a578fbb8f091291d87494b7a0bbe5e0419b63f7e71ecdce151d71be1'
  '2.5.1'='c653698fedc640d5aed8664d13311955bf0521384a63e4dbf9cc91c0821801a2'
  '2.5.0'='eefdab42af91060c05b18a7578b5202bc0c09d8690a530e3a0efc45f7a6175ca'
  '2.4.1'='ff9835994d6a9d1f0ba296853e6d39b29418ce7e7fb4c8204fe6a39a14cf6d05'
  '2.4.0'='bd751afb7e7d927423988bbbf53bd5d244adce88a9c0b23582040be07aba6451'
  '2.3.2'='448903b610836a157d42037475f5003c5dd403f99749921d6a4287966485b8db'
  '2.3.1'='efaa502cc2bc5b51d25bb9fd2c0c900cc51492a075d0db8eac7f3c4b83e7a78e'
  '2.3.0'='7deae1d64a883fe90efec294d036649403e265baa44dc6262f8a51aed182b584'
  '2.2.0'='19f251eab33ac3323455f30b78e191b1d86dcd9f2a9c803dfd4d5c3199fb905d'
  '2.1.1'='06ea6912a4216af54f28399d7932f25d2489870e30666883652e4e2088b57301'
  '2.1.0'='b3d71fd0ca7e7213afab08d4d3a1a0d8f4c33cd000688c8e85c986f3375acb79'
}

function Valid-Version([string]$v) { return $v -cmatch '^(?:0|[1-9]\d{0,3})\.(?:0|[1-9]\d{0,3})\.(?:0|[1-9]\d{0,3})$' }
function Read-JsonFile([string]$File,[int]$Limit=65536) {
  $item=Get-Item -LiteralPath $File -ErrorAction Stop
  if($item.PSIsContainer -or $item.Length -gt $Limit -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){ throw '本地清单不安全或过大' }
  return [IO.File]::ReadAllText($item.FullName) | ConvertFrom-Json
}
function Read-State([string]$Root) {
  $file=Join-Path $Root 'current.json'
  if(-not [IO.File]::Exists($file)){return [PSCustomObject]@{current='';previous=''}}
  $s=Read-JsonFile $file
  $a=[string]$s.current;$b=[string]$s.version;$prev=[string]$s.previous
  if($a -and $b -and $a -cne $b){throw '本地两个版本指针不一致，未改动文件'}
  $cur=if($a){$a}else{$b}
  if(($cur -and -not (Valid-Version $cur)) -or ($prev -and -not (Valid-Version $prev))){throw '本地版本格式错误'}
  return [PSCustomObject]@{current=$cur;previous=$prev}
}
function Assert-Folder([string]$Path) {
  $f=Get-Item -LiteralPath $Path -ErrorAction Stop
  if(-not $f.PSIsContainer -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw '拒绝非普通软件目录'}
}
function Assert-Manifest($M) {
  $v=[string]$M.version
  if($M.schema -ne 2 -or $M.channel -cne $Channel -or -not (Valid-Version $v) -or
     $M.file -cne ("stable/v"+$v+"/index.html") -or $M.tag -cne ("v"+$v) -or
     $M.sha256 -cnotmatch '^[a-f0-9]{64}$' -or $M.size -lt 1024 -or $M.size -gt $MaxHtml -or
     -not (Valid-Version ([string]$M.min_updater_version)) -or
     ([Version]$M.min_updater_version -gt [Version]$UpdaterVersion)){
    throw '新频道清单无效；未写版本指针'
  }
}
function Get-Sha([string]$file) { return (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant() }
function Find-Local([string]$Root,[string]$Version) {
  if(-not (Valid-Version $Version)){return $null}
  try {
    $versions=Join-Path $Root 'versions';Assert-Folder $versions
    $dir=Join-Path $versions $Version;Assert-Folder $dir
    $name=Join-Path $dir 'index.html'
    $stat=Get-Item -LiteralPath $name
    if($stat.PSIsContainer -or $stat.Length -gt $MaxHtml -or ($stat.Attributes -band [IO.FileAttributes]::ReparsePoint)){return $null}
    if($Version -ceq '2.11.0' -and (Get-Sha $name) -ceq $Baseline){return $name}
    if($LegacyHashes -and $LegacyHashes.ContainsKey($Version) -and (Get-Sha $name) -ceq $LegacyHashes[$Version]){return $name}
    $manifest=Read-JsonFile (Join-Path $dir 'manifest.json')
    Assert-Manifest $manifest
    if($manifest.version -cne $Version -or $manifest.size -ne $stat.Length -or (Get-Sha $name) -cne $manifest.sha256){return $null}
    return $name
  }catch{return $null}
}
function Put-AtomicJson([string]$File,$Value) {
  $id=[Guid]::NewGuid().ToString('N')
  $tmp=$File+'.pending-'+$id
  $backup=$File+'.replaced-'+$id
  try{
    [IO.File]::WriteAllText($tmp,($Value | ConvertTo-Json -Depth 8 -Compress),(New-Object Text.UTF8Encoding $false))
    if([IO.File]::Exists($File)){[IO.File]::Replace($tmp,$File,$backup)}
    else{[IO.File]::Move($tmp,$File)}
  }finally{
    if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}
    try{if([IO.File]::Exists($backup)){[IO.File]::Delete($backup)}}catch{}
  }
}
function Set-Pointer([string]$Root,[string]$Current,[string]$Previous,[bool]$HoldUpdate=$false) {
  if(-not (Find-Local $Root $Current)){throw '目标未通过完整校验，未改版本指针'}
  if($Previous -and -not (Find-Local $Root $Previous)){throw '找不到已验证旧版本，未改版本指针'}
  Put-AtomicJson (Join-Path $Root 'current.json') ([ordered]@{
    current=$Current;version=$Current;previous=$Previous;hold_update=$HoldUpdate;updated_at=[DateTime]::UtcNow.ToString('o')
  })
}
function Read-Hold([string]$Root) {
  $path=Join-Path $Root 'current.json'
  return [IO.File]::Exists($path) -and ((Read-JsonFile $path).hold_update -eq $true)
}
function Commit-Payload([string]$Root,$Manifest,[string]$Stage) {
  Assert-Manifest $Manifest
  $verify=Get-Item -LiteralPath $Stage
  if($verify.PSIsContainer -or $verify.Length -ne $Manifest.size -or
     ($verify.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-Sha $Stage) -cne $Manifest.sha256){
     throw '新文件大小或校验码不符，旧版未改动'
  }
  $before=Read-State $Root
  if(-not $before.current -or -not (Find-Local $Root $before.current)){throw '未找到已验旧版本；不能用此安装器处理首次安装'}
  if([Version]$Manifest.version -le [Version]$before.current){throw '拒绝自动降级或重复升级'}
  $versions=Join-Path $Root 'versions';Assert-Folder $versions
  $dest=Join-Path $versions ([string]$Manifest.version)
  if(-not [IO.Directory]::Exists($dest)){[void][IO.Directory]::CreateDirectory($dest)}
  Assert-Folder $dest
  $target=Join-Path $dest 'index.html'
  $tmp=Join-Path $dest ('index.pending-'+[Guid]::NewGuid().ToString('N'))
  try{
    [IO.File]::Copy($Stage,$tmp,$false)
    if((Get-Sha $tmp) -cne $Manifest.sha256){throw '落盘复核失败，未切版本'}
    if([IO.File]::Exists($target)){
      if((Get-Sha $target) -cne $Manifest.sha256){throw '此版本号已存在不同内容；请联系支持，未覆盖'}
    }else{[IO.File]::Move($tmp,$target)}
    Put-AtomicJson (Join-Path $dest 'manifest.json') $Manifest
    Set-Pointer $Root ([string]$Manifest.version) ([string]$before.current)
    return $target
  }finally{if([IO.File]::Exists($tmp)){[IO.File]::Delete($tmp)}}
}
function Restore-Previous([string]$Root) {
  $s=Read-State $Root
  if(-not $s.previous -or $s.current -ceq $s.previous){throw '没有可回退版本'}
  $old=Find-Local $Root $s.previous
  if(-not $old){throw '旧版不完整，没有覆盖当前版本'}
  $proved=Find-Local $Root $s.current
  $previous=if($proved){$s.current}else{''}
  Set-Pointer $Root $s.previous $previous $true
  return $old
}
function Read-ChannelAsset([string]$Base,[string]$Rel,[string]$To,[long]$Limit,[int]$Ms) {
  if($Base -cnotin $Source -or $Rel -cnotmatch '^stable/(?:manifest-v2\.json|v\d{1,4}\.\d{1,4}\.\d{1,4}/index\.html)$'){
     throw '拒绝从频道外获取文件'
  }
  $req=[Net.HttpWebRequest]::Create("$Base/$Rel")
  $req.Timeout=15000;$req.ReadWriteTimeout=12000;$req.AllowAutoRedirect=$false
  $req.UserAgent='XiaoJing-StableUpdater/2.10.5'
  $response=$null;$input=$null;$writer=$null;$timer=[Diagnostics.Stopwatch]::StartNew()
  try{
    $response=$req.GetResponse()
    if([int]$response.StatusCode -ne 200 -or $response.ContentLength -gt $Limit){throw '远端内容长度或状态无效'}
    $input=$response.GetResponseStream()
    $writer=[IO.File]::Open($To,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    $buf=New-Object byte[] 65536;$size=0L
    while(($n=$input.Read($buf,0,$buf.Length)) -gt 0){
      $size+=$n
      if($size -gt $Limit -or $timer.ElapsedMilliseconds -gt $Ms){throw '下载超限或超时'}
      $writer.Write($buf,0,$n)
    }
    $writer.Flush($true)
  }finally{
    if($writer){$writer.Dispose()}
    if($input){$input.Dispose()}
    if($response){$response.Dispose()}
  }
}
function Open-PayloadRange([string]$Url,[long]$First,[long]$Last,[string]$ETag,[int]$Timeout) {
  $req=[Net.HttpWebRequest]::Create($Url)
  $req.Timeout=$Timeout;$req.ReadWriteTimeout=$Timeout
  $req.AllowAutoRedirect=$false;$req.UserAgent='XiaoJing-StableUpdater/2.10.5'
  $req.AutomaticDecompression=[Net.DecompressionMethods]::None
  $req.AddRange($First,$Last)
  if($ETag){$req.Headers['If-Range']=$ETag}
  $req.GetResponse()
}
function Write-VerifiedSpan($Response,[long]$First,[long]$Last,[long]$Size,[string]$ETag,$Destination,$Clock,[int]$Budget) {
  $length=$Last-$First+1
  $tag=[string]$Response.Headers['ETag']
  # Never append an unbounded 200, redirect, wrong generation or overlapping byte range.
  if([int]$Response.StatusCode -ne 206 -or $Response.Headers['Content-Range'] -cne "bytes $First-$Last/$Size" -or
     $Response.ContentLength -ne $length -or $tag -cnotmatch '^"[^"\r\n]{1,126}"$' -or ($ETag -and $tag -cne $ETag)){
      throw '更新服务器不支持可验证续传或返回不同的版本；未改动旧版'
  }
  $enc=[string]$Response.Headers['Content-Encoding']
  if($enc -and $enc -ine 'identity'){throw '更新服务器返回了未声明的编码；未改动旧版'}
  if($Destination.Length -ne $First){throw '暂存长度与已验范围不符'}
  $Destination.Position=$First
  $input=$Response.GetResponseStream()
  try{
    $buf=New-Object byte[] 65536;$left=$length
    while($left -gt 0){
      if($Clock.ElapsedMilliseconds -ge $Budget){throw '下载超过总时限；保留现用旧版'}
      $take=[int][Math]::Min($buf.Length,$left)
      $n=$input.Read($buf,0,$take)
      if($n -le 0){throw '更新分段未收全'}
      if($Clock.ElapsedMilliseconds -ge $Budget){throw '下载超过总时限；保留现用旧版'}
      $Destination.Write($buf,0,$n);$left-=$n
    }
    if($input.ReadByte() -ne -1){throw '更新分段长于服务器声明'}
  }finally{$input.Dispose()}
  if($Destination.Length -ne ($Last+1)){throw '写入的更新分段不完整'}
  return $tag
}
function Read-ResumablePayload([string]$Base,[string]$Rel,[string]$To,[long]$Size,[string]$Sha,$Clock,[int]$Budget=720000) {
  if($Base -cnotin $Source -or $Rel -cnotmatch '^stable/v\d{1,4}\.\d{1,4}\.\d{1,4}/index\.html$' -or
     $Size -lt 1024 -or $Size -gt $MaxHtml -or $Sha -cnotmatch '^[a-f0-9]{64}$'){
      throw '拒绝从更新频道白名单以外下载'
  }
  $writer=[IO.File]::Open($To,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  $offset=0L;$etag='';$accepted=$false
  try{
    while($offset -lt $Size){
      $last=[Math]::Min($offset+4194304-1,$Size-1)
      $spanOk=$false
      for($attempt=0;$attempt -lt 4;$attempt++){
        if($Clock.ElapsedMilliseconds -ge $Budget){throw '下载超过总时限；保留现用旧版'}
        $response=$null
        try{
          $ms=[int][Math]::Min(22000,$Budget-$Clock.ElapsedMilliseconds)
          if($ms -lt 1000){throw '下载超过总时限'}
          $response=Open-PayloadRange "$Base/$Rel" $offset $last $etag $ms
          $etag=Write-VerifiedSpan $response $offset $last $Size $etag $writer $Clock $Budget
          $spanOk=$true;break
        }catch{
          if($_.Exception.InnerException -and $_.Exception.InnerException.Response){$_.Exception.InnerException.Response.Dispose()}
          # A partially received segment is never accepted. Retain preceding successful ranges.
          $writer.SetLength($offset);$writer.Position=$offset
          if($attempt -eq 3){throw}
          $pause=[int][Math]::Min(800*(1+$attempt),[Math]::Max(0,$Budget-$Clock.ElapsedMilliseconds))
          if($pause -gt 0){Start-Sleep -Milliseconds $pause}
        }finally{
          if($response){$response.Dispose()}
        }
      }
      if(-not $spanOk){throw '分段下载未完成'}
      $offset=$last+1
    }
    $writer.Flush($true);$writer.Dispose();$writer=$null
    if((Get-Item -LiteralPath $To).Length -ne $Size -or (Get-Sha $To) -cne $Sha){throw '完整包哈希不匹配；保留现用旧版'}
    $accepted=$true
  }finally{
    if($writer){$writer.Dispose()}
    if(-not $accepted -and [IO.File]::Exists($To)){[IO.File]::Delete($To)}
  }
}

function Ask-Update([string]$Question,[string]$Title) {
  $dialog=New-Object -ComObject WScript.Shell
  return ($dialog.Popup($Question,0,$Title,4+32) -eq 6)
}
function Show-Update([string]$Message) {
  $dialog=New-Object -ComObject WScript.Shell
  [void]$dialog.Popup($Message,0,'双表核对更新',64)
}

# The executable entry is deliberately after these definitions. The isolated
# acceptance runner executes the exact AST functions without entering this block.
$root=[IO.Path]::GetFullPath($PSScriptRoot)
Assert-Folder $root
$state=Read-State $root
if($Status){[PSCustomObject]@{updater=$UpdaterVersion;current=$state.current;previous=$state.previous;hold=(Read-Hold $root)}|ConvertTo-Json -Compress;return}
$bytes=[Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant())
$digest=[Security.Cryptography.SHA256]::Create()
try{$mutexName='Local\XiaoJing-Upgrade-'+([BitConverter]::ToString($digest.ComputeHash($bytes))).Replace('-','')}
finally{$digest.Dispose()}
$mutex=[Threading.Mutex]::new($false,$mutexName);$held=$false
try {
  try{$held=$mutex.WaitOne(3000)}catch [Threading.AbandonedMutexException]{$held=$true}
  if(-not $held){if($CheckUpdate){Show-Update '已有一个更新窗口，当前文件未改动。'};return}
  if($Rollback){
    if(Ask-Update '确认回到已校验上一版？不会删除任何版本，回退后暂停自动提示。' '回退双表核对'){
      $old=Restore-Previous $root
      Start-Process -FilePath $old
    }
    return
  }
  $state=Read-State $root
  $local=Find-Local $root $state.current
  if(-not $local -and $state.previous){$local=Find-Local $root $state.previous}
  if(-not $local){if($CheckUpdate){Show-Update '当前没有可验证的旧版本；请使用独立安装包。本更新器未改动现有文件。'};return}
  if(-not $CheckUpdate){
    Start-Process -FilePath $local
    if(Read-Hold $root){return}
  }
  $temp=Join-Path $root ('.stable-pending-'+[Guid]::NewGuid().ToString('N'))
  [void][IO.Directory]::CreateDirectory($temp)
  try{
    $best=$null;$use=$null
    foreach($origin in $Source){
      $p=Join-Path $temp ('manifest-'+[Guid]::NewGuid().ToString('N'))
      try{
        Read-ChannelAsset $origin $StableManifest $p 65536 18000
        $m=Read-JsonFile $p;Assert-Manifest $m
        if(-not $best -or [Version]$m.version -gt [Version]$best.version){$best=$m;$use=$origin}
        elseif($m.version -ceq $best.version -and $m.sha256 -cne $best.sha256){throw '频道同版内容不一致'}
      }catch{if($_.Exception.Message -ceq '频道同版内容不一致'){throw}}
    }
    if(-not $best){if($CheckUpdate){Show-Update '没有收到可验证的更新。现有版本可继续使用。'};return}
    if([Version]$best.version -le [Version]$state.current){if($CheckUpdate){Show-Update ('已经是 v'+$state.current+'。')};return}
    $mb=[Math]::Round(([long]$best.size)/1MB,1)
    $notes=([string]$best.notes)
    if($notes.Length -gt 500){$notes=$notes.Substring(0,500)}
    if(-not (Ask-Update ("新版本 v"+$best.version+"（"+$mb+" MiB）`n"+$notes+"`n保留现用版本，可离线回退。现在下载？") '双表核对更新')){return}
    $selected=$null;$payloadClock=[Diagnostics.Stopwatch]::StartNew()
    foreach($origin in @($use)+@($Source | Where-Object{$_ -cne $use})){
      $p=Join-Path $temp ('payload-'+[Guid]::NewGuid().ToString('N'))
      try{
        Read-ResumablePayload $origin ([string]$best.file) $p ([long]$best.size) ([string]$best.sha256) $payloadClock
        if((Get-Item -LiteralPath $p).Length -eq [long]$best.size -and (Get-Sha $p) -ceq $best.sha256){$selected=$p;break}
      }catch{}
    }
    if(-not $selected){Show-Update '下载失败或校验未通过，保留原版本。';return}
    $installed=Commit-Payload $root $best $selected
    Start-Process -FilePath $installed
  }finally{if([IO.Directory]::Exists($temp)){Remove-Item -LiteralPath $temp -Recurse -Force}}
}catch{if($CheckUpdate -or $Rollback){Show-Update ('未完成：'+$_.Exception.Message)}}
finally{if($held){$mutex.ReleaseMutex()};$mutex.Dispose()}
