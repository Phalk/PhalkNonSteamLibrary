-- GOG integration. Shared library operations are in PhalkLibrary.lua.
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local config = require('phalk_config')
local shared = require('phalk_store')
local cloud = require('CloudSaves')
local validAccount = shared.validAccount
local readJson, writeJson, request = shared.readJson, shared.writeJson, shared.request
local validFolder, readTail, isWindows = shared.validFolder, shared.readTail, shared.isWindows
local store

local M = {}
local root = config.path('GOG')
local gogdlHome = os.getenv('USERPROFILE') or os.getenv('HOME') or ''
local defaultGogdlPath = fs.join(root, 'bin', 'gogdl.exe')
local gogdlPath = defaultGogdlPath
local defaultInstallPath = fs.join(gogdlHome, 'Games', 'GOG')
local gogSettingsPath = fs.join(root, 'settings.json')
local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'

local function gogCredentialsPath(account)
  return require('Storage').accountPath(account,'gog.json')
end

local defaultCometPath = fs.join(root, 'bin', 'comet.exe')
local comet = defaultCometPath

local function loadGOGSettings()
  local saved = readJson(gogSettingsPath) or {}
  if type(saved.gogdlPath) == 'string' and saved.gogdlPath ~= '' and fs.is_file(saved.gogdlPath) then
    gogdlPath = saved.gogdlPath
  else
    gogdlPath = defaultGogdlPath
  end
  comet = type(saved.cometPath) == "string" and fs.is_file(saved.cometPath) and saved.cometPath or defaultCometPath
  return saved
end

loadGOGSettings()

local authPath = fs.join(root, 'auth.json')
local registry = fs.join(root, 'installed.json')
local powershell = fs.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')

local updateCache = {}
local function listGOG(account)
  local user = GOGLibraryCredentials(account)
  if not user then return nil, 'Connect GOG in External accounts first.' end
  local settings = loadGOGSettings()
  local games, seen, page = {}, {}, 1
  repeat
    local response, data = request('GET', 'https://embed.gog.com/account/getFilteredProducts?mediaType=1&page=' .. page,
      nil, { Authorization = 'Bearer ' .. user.accessToken, Accept = 'application/json' })
    if not response or tonumber(response.status) ~= 200 or not data or type(data.products) ~= 'table' then
      return nil, 'Could not load GOG library.'
    end
    for _, product in ipairs(data.products) do
      local id = tostring(product.id)
      local hidden = product.isHidden == true
      if validAccount(id) and not seen[id] and not product.isDlc and (not hidden or settings.importHiddenGames == true) then
        local slug=type(product.slug)=='string' and product.slug or type(product.urlSlug)=='string' and product.urlSlug or nil
        local storeUrl=type(product.url)=='string' and product.url:match('^https://www%.gog%.com/en/game/[%w_%-]+$') and product.url
          or slug and 'https://www.gog.com/en/game/'..slug
        games[#games+1] = { app_name = id, title = product.title or id, store_url=storeUrl, added=shared.acquisitionDate(product), hidden = hidden,
          hideInSteam = hidden and settings.keepHiddenInSteam ~= false }
        seen[id] = true
      end
    end
    page = page + 1
  until page > (tonumber(data.totalPages) or 1)
  table.sort(games, function(a,b) return a.title:lower() < b.title:lower() end)
  return games
end

local function inspect(path, id)
  if not validAccount(id) or type(path) ~= 'string' then return end
  local info = readJson(fs.join(path, 'goggame-' .. id .. '.info'))
  local fallback
  for _, task in ipairs(info and info.playTasks or {}) do
    if type(task.path) == 'string' and task.path:lower():match('%.exe$') then
      local exe = task.path:gsub('\\', '/')
      if fs.is_file(fs.join(path, exe)) then
        local game = { install_path = path, executable = exe }
        if task.isPrimary then return game end
        fallback = fallback or game
      end
    end
  end
  return fallback
end

local function installedGames()
  local games = {}
  local records = readJson(registry)
  if not records and fs.is_file(registry) then return nil, 'Could not read GOG installation data.' end
  for id, entry in pairs(records or {}) do
    if type(entry) ~= 'table' or type(entry.install_path) ~= 'string' then
      return nil, 'Invalid GOG installation data.'
    end
    games[id] = inspect(entry.install_path, id)
  end
  return games
end

local function findGame(base, id)
  if not fs.is_directory(base) then return end
  for _, folder in ipairs(fs.list(base) or {}) do
    local game = inspect(fs.join(base, folder.name), id)
    if game then return game end
  end
end

local function externalInstallPaths(games)
  local settings = loadGOGSettings()
  local galaxy = fs.join(os.getenv('ProgramFiles(x86)') or 'C:/Program Files (x86)', 'GOG Galaxy', 'Games')
  local paths = {}
  for _, base in ipairs({settings.installPath or defaultInstallPath, galaxy}) do
    if fs.is_directory(base) then
      for _, folder in ipairs(fs.list(base) or {}) do
        local path = fs.join(base, folder.name)
        if fs.is_directory(path) then
          for _, file in ipairs(fs.list(path) or {}) do
            local id = file.name:match('^goggame%-(%d+)%.info$')
            if id and not paths[id] then paths[id] = path end
          end
        end
      end
    end
  end
  for _, game in ipairs(games) do
    if not game.installed then game.external_install_path = paths[game.app_name] end
  end
end
local function ensureDirectories()
  shared.ensureDirectories(root)
end
local function infoArgs(name)
  return {'--auth-config-path',authPath,'info',name,'--platform','windows','--with-dlcs'}
end

local function spawnStage(job, stage, executable, args, tag)
  return shared.spawnStage(root, job, stage, executable, args, tag, 'gog')
end

local querySize, stopSize = shared.sizeLookup(spawnStage, readTail, function(info)
  -- gogdl reports install footprint separately from download size. Prefer its
  -- platform-level disk_size, then the per-language disk_size (never download_size).
  local platformDiskSize = tonumber(info.disk_size)
  if platformDiskSize and platformDiskSize > 0 then return platformDiskSize end
  local sizes = info.size
  if type(sizes) ~= 'table' then return 0 end
  -- gogdl defaults to en-US and includes the common depot in each language total.
  local selected = sizes['en-US'] or sizes['*']
  local diskSize = selected and tonumber(selected.disk_size)
  if diskSize and diskSize > 0 then return diskSize end
  -- Some games expose only localized entries. Use the largest install footprint
  -- as a safe estimate instead of falling back to the compressed download size.
  for _, languageSize in pairs(sizes) do
    local candidate = type(languageSize) == 'table' and tonumber(languageSize.disk_size)
    if candidate and candidate > (diskSize or 0) then diskSize = candidate end
  end
  return diskSize or 0
end)

local launcher = [=[
param([string]$action,[string]$id,[Parameter(ValueFromRemainingArguments=$true)][string[]]$gameArgs)
$ErrorActionPreference = 'Stop'
$game = (Get-Content -LiteralPath "$PSScriptRoot\installed.json" -Raw -Encoding UTF8 | ConvertFrom-Json).$id
$settings = Get-Content -LiteralPath "$PSScriptRoot\settings.json" -Raw -Encoding UTF8 | ConvertFrom-Json
$tool = $settings.gogdlPath
if (!$tool) { $tool = "$PSScriptRoot\bin\gogdl.exe" }
$auth = Get-Content -LiteralPath "$PSScriptRoot\auth.json" -Raw | ConvertFrom-Json
$user = $auth.'46899977096215655'
]=] .. cloud.launcher .. [=[
function Backup-LocalSaves([string]$savePath,[string]$gameId,[string]$name){
  if(!(Test-Path -LiteralPath $savePath -PathType Container)){return ''}
  $items=@(Get-ChildItem -LiteralPath $savePath -Force -ErrorAction Stop)
  if(!$items.Count){return ''}
  $backupRoot=Join-Path $env:LOCALAPPDATA 'PhalkNonSteamLibrary\GOGCloudBackups'
  $stamp=[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss-fff')
  $backupPath=Join-Path (Join-Path (Join-Path $backupRoot $gameId) ([regex]::Replace($name,'[^a-zA-Z0-9_-]','_'))) $stamp
  New-Item -ItemType Directory -Force -Path $backupPath | Out-Null
  foreach($item in $items){Copy-Item -LiteralPath $item.FullName -Destination $backupPath -Recurse -Force -ErrorAction Stop}
  return $backupPath
}
function Get-GameClientId([string]$infoPath,[string]$gameId,[bool]$refresh=$false){
  $info=Get-Content -LiteralPath $infoPath -Raw -Encoding UTF8 | ConvertFrom-Json
  if($info.clientId -and !$refresh){return [string]$info.clientId}
  # Imported GOG installs can have a reduced .info file without Galaxy's
  # clientId. Resolve it from the public Windows build manifest and repair the
  # local metadata so gogdl and later launches see the same value.
  $builds=Invoke-RestMethod -Uri ("https://content-system.gog.com/products/"+$gameId+"/os/windows/builds?generation=2") -TimeoutSec 15
  $item=@($builds.items | Where-Object {$_.link} | Select-Object -First 1)[0]
  if(!$item -or !$item.link){throw 'GOG did not return a Windows build manifest for this game.'}
  $request=[Net.HttpWebRequest]::Create([string]$item.link)
  $request.Method='GET';$request.Timeout=15000;$request.ReadWriteTimeout=15000
  $response=$request.GetResponse()
  try{$input=$response.GetResponseStream();$buffer=New-Object IO.MemoryStream;try{$input.CopyTo($buffer);$bytes=$buffer.ToArray()}finally{$input.Dispose();$buffer.Dispose()}}
  finally{$response.Dispose()}
  if($bytes.Length -lt 7){throw 'The GOG build manifest was empty.'}
  $stream=New-Object IO.MemoryStream(,$bytes[2..($bytes.Length-5)])
  try{
    $deflate=New-Object IO.Compression.DeflateStream($stream,[IO.Compression.CompressionMode]::Decompress)
    try{$output=New-Object IO.MemoryStream;$deflate.CopyTo($output);$manifest=[Text.Encoding]::UTF8.GetString($output.ToArray()) | ConvertFrom-Json}
    finally{$deflate.Dispose();if($output){$output.Dispose()}}
  }finally{$stream.Dispose()}
  if(!$manifest.clientId){throw 'The GOG build manifest has no client ID.'}
  $info | Add-Member -NotePropertyName clientId -NotePropertyValue ([string]$manifest.clientId) -Force
  if($manifest.clientSecret){$info | Add-Member -NotePropertyName clientSecret -NotePropertyValue ([string]$manifest.clientSecret) -Force}
  $json=$info | ConvertTo-Json -Depth 20
  [IO.File]::WriteAllText($infoPath,$json,(New-Object Text.UTF8Encoding($false)))
  return [string]$manifest.clientId
}
function Resolve-CloudSavePath([string]$template){
  $path=$template
  $path=$path.Replace('<?DOCUMENTS?>',[Environment]::GetFolderPath('MyDocuments'))
  $path=$path.Replace('<?SAVED_GAMES?>',(Join-Path $env:USERPROFILE 'Saved Games'))
  $path=$path.Replace('<?APPLICATION_DATA_ROAMING?>',$env:APPDATA).Replace('<?APPDATA?>',$env:APPDATA)
  $path=$path.Replace('<?APPLICATION_DATA_LOCAL?>',$env:LOCALAPPDATA).Replace('<?LOCALAPPDATA?>',$env:LOCALAPPDATA)
  $path=$path.Replace('<?APPLICATION_DATA_LOCAL_LOW?>',(Join-Path $env:LOCALAPPDATA 'Low'))
  $path=$path.Replace('<?USERPROFILE?>',$env:USERPROFILE).Replace('<?USER_PROFILE?>',$env:USERPROFILE)
  $path=$path.Replace('<?INSTALL?>',$game.install_path).Replace('<?INSTALL_PATH?>',$game.install_path)
  return $path.Replace('/','\')
}
function Get-CloudSession($clientId,$infoPath){
  $token=$auth.$clientId
  if(!$token -or $token.loginTime+$token.expires_in -le [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()+60){
    $info=Get-Content -LiteralPath $infoPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if(!$info.clientSecret){
      $clientId=Get-GameClientId $infoPath $id $true
      $info=Get-Content -LiteralPath $infoPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    $refresh=if($token.refresh_token){$token.refresh_token}else{$user.refresh_token}
    $query=@{client_id=$clientId;client_secret=$info.clientSecret;grant_type='refresh_token';refresh_token=$refresh}
    $token=Invoke-RestMethod 'https://auth.gog.com/token' -Body $query -TimeoutSec 12 -ErrorAction Stop
  }
  if(!$token.access_token -or $token.user_id -ne $user.user_id){throw 'Invalid GOG session.'}
  $script:cloudUrl="https://cloudstorage.gog.com/v1/$($user.user_id)/$clientId"
  $script:headers=@{Authorization="Bearer $($token.access_token)";Accept='application/json'}
  $script:agent='GOGGalaxyCommunicationService/2.0.13.27 (Windows_32bit) dont_sync_marker/true installation_source/gog'
}
function Get-RemoteFiles {
  try {
    $listing=Invoke-RestMethod $script:cloudUrl -Headers $script:headers -UserAgent $script:agent -TimeoutSec 15
    foreach($entry in $listing){
      if(!$entry.name -or !$entry.last_modified){throw 'Invalid GOG file list.'}
      if($entry.hash -ne 'aadd86936a80ee8a369579c3926f1b3c'){$entry}
    }
  }catch{
    if(!$_.Exception.Response -or [int]$_.Exception.Response.StatusCode -ne 404){throw}
  }
}
function Compress-CloudSave($item){
  $buffer=[IO.MemoryStream]::new()
  try{
    $gzip=[IO.Compression.GZipStream]::new($buffer,[IO.Compression.CompressionMode]::Compress,$true)
    try{
      $input=$item.local.OpenRead()
      try{$input.CopyTo($gzip)}finally{$input.Dispose()}
    }finally{$gzip.Dispose()}
    $md5=[Security.Cryptography.MD5]::Create()
    try{$hash=[BitConverter]::ToString($md5.ComputeHash($buffer.ToArray())).Replace('-','').ToLowerInvariant()}
    finally{$md5.Dispose()}
    return @{buffer=$buffer;hash=$hash}
  }catch{
    $buffer.Dispose()
    throw
  }
}
function Invoke-CloudTransfer($item){
  $escaped=($item.name.Split('/') | ForEach-Object {[Uri]::EscapeDataString($_)}) -join '/'
  $request=[Net.HttpWebRequest]::Create("$script:cloudUrl/$escaped")
  $request.UserAgent=$script:agent
  $request.Headers['Authorization']=$script:headers.Authorization
  $request.AllowAutoRedirect=$false
  $request.Timeout=20000
  $request.ReadWriteTimeout=20000
  if($item.action -eq 'upload'){
    $request.Method='PUT'
    $request.ContentType='application/octet-stream'
    $request.Headers['Content-Encoding']='gzip'
    $request.Headers['X-Object-Meta-LocalLastModified']=$item.local.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss+00:00')
    $packed=Compress-CloudSave $item
    $buffer=$packed.buffer
    $request.Headers['ETag']=$packed.hash
    $request.ContentLength=$buffer.Length
    $stream=$request.GetRequestStream()
    try{$buffer.WriteTo($stream)}finally{$stream.Dispose();$buffer.Dispose()}
  }else{
    $request.AutomaticDecompression=[Net.DecompressionMethods]::GZip
  }
  $response=$request.GetResponse()
  try{
    if([int]$response.StatusCode -lt 200 -or [int]$response.StatusCode -ge 300){throw 'GOG denied the transfer.'}
    if($item.action -eq 'download'){
      $folder=[IO.Path]::GetDirectoryName($item.path)
      [IO.Directory]::CreateDirectory($folder) | Out-Null
      $temp=Join-Path $folder ([IO.Path]::GetRandomFileName())
      try{
        $stream=[IO.File]::Create($temp)
        try{$response.GetResponseStream().CopyTo($stream)}finally{$stream.Dispose()}
        [IO.File]::SetLastWriteTimeUtc($temp,$item.remoteTime)
        if([IO.File]::Exists($item.path)){[IO.File]::Replace($temp,$item.path,[NullString]::Value)}
        else{[IO.File]::Move($temp,$item.path)}
      }finally{[IO.File]::Delete($temp)}
    }
  }finally{$response.Dispose()}
}
function Get-SaveAction($local,$remote,$direction){
  if($direction -eq 'upload' -or $direction -eq 'download'){return $direction}
  if(!$local){return 'download'}
  if(!$remote){return 'upload'}
  $difference=($local.LastWriteTimeUtc-$remote).TotalSeconds
  if($difference -gt 1){return 'upload'}
  if($difference -lt -1){return 'download'}
  return 'same'
}
function Sync-CloudSaves([string]$direction='auto'){
  try{
    Set-CloudStatus 'syncing' 'Checking saves...' @{direction=$direction}
    $infoPath=Join-Path $game.install_path ("goggame-"+$id+".info")
    $clientId=Get-GameClientId $infoPath $id
    $config=Invoke-RestMethod -Uri ("https://remote-config.gog.com/components/galaxy_client/clients/"+$clientId+"?component_version=2.0.43") -TimeoutSec 12
    $locations=@($config.content.Windows.cloudStorage.locations)
    if(!$locations.Count){Set-CloudStatus 'unavailable' 'Cloud saves unavailable.';return $false}
    Get-CloudSession $clientId $infoPath
    $remoteFiles=@(Get-RemoteFiles)
    $script:cloudSavePaths=@()
    $items=@{}
    foreach($location in $locations){
      $path=Resolve-CloudSavePath ([string]$location.location)
      if(!$path -or $path -match '<\?' -or ![IO.Path]::IsPathRooted($path)){throw 'Unknown save folder.'}
      $root=[IO.Path]::GetFullPath($path).TrimEnd('\')+'\'
      $script:cloudSavePaths+=,$root
      $prefix=$location.name+'/'
      foreach($file in Get-LocalFiles $root){
        $name=$prefix+$file.FullName.Substring($root.Length).Replace('\','/')
        $items[$name]=@{path=$file.FullName;name=$name;local=$file;root=$root;location=$location.name}
      }
      foreach($entry in $remoteFiles){
        if(!$entry.name.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){continue}
        $relative=$entry.name.Substring($prefix.Length)
        if(!$relative -or $relative -match '(^|/)\.\.?(/|$)|[:\\]'){throw 'Invalid cloud path.'}
        $target=[IO.Path]::GetFullPath((Join-Path $root $relative))
        if(!$target.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){throw 'Invalid cloud path.'}
        if(!$items.ContainsKey($entry.name)){
          $items[$entry.name]=@{path=$target;name=$entry.name;root=$root;location=$location.name}
        }
        $items[$entry.name].remoteTime=[DateTimeOffset]::Parse($entry.last_modified).UtcDateTime
        $items[$entry.name].contentHash=[string]$entry.hash
        $items[$entry.name].remoteHash=[string]$entry.hash+'|'+$entry.last_modified
      }
    }
    $details=@{direction=$direction;locations=$locations.Count}
    $downloads=@()
    $uploads=@()
    foreach($item in $items.Values){
      $item.action=Get-SaveAction $item.local $item.remoteTime $direction
      if($direction -in @('check','auto','prelaunch') -and $item.action -ne 'same' -and $item.local -and $item.contentHash){
        # GOG timestamps can differ even when the compressed content is identical.
        $packed=Compress-CloudSave $item
        try{if($packed.hash -eq $item.contentHash){$item.action='same'}}
        finally{$packed.buffer.Dispose()}
      }
      if($direction -eq 'postgame' -and $item.local){
        $changed=$script:beforePlay[$item.path] -ne $script:afterPlay[$item.path]
        if($changed -or $script:pendingFiles.ContainsKey($item.name)){$item.action='upload'}
        else{$item.action='same'}
      }
      if($item.action -eq 'download' -and $item.remoteTime){$downloads+=,$item}
      if($item.action -eq 'upload' -and $item.local){$uploads+=,$item}
    }
    if($direction -eq 'check'){
      $local=@($items.Values | Where-Object {$_.local})
      $remote=@($items.Values | Where-Object {$_.remoteTime})
      $details.localFiles=$local.Count
      $details.cloudFiles=$remote.Count
      if($local.Count){
        $latest=$local | ForEach-Object {$_.local.LastWriteTimeUtc} | Sort-Object -Descending | Select-Object -First 1
        $details.localModified=[DateTimeOffset]::new($latest).ToUnixTimeMilliseconds()
      }
      if($remote.Count){
        $latest=$remote | ForEach-Object {$_.remoteTime} | Sort-Object -Descending | Select-Object -First 1
        $details.cloudModified=[DateTimeOffset]::new($latest).ToUnixTimeMilliseconds()
      }
      $details.inSync=!$downloads.Count -and !$uploads.Count
      $details.outOfSync=!$details.inSync
      Set-CloudStatus 'done' 'Cloud status refreshed.' $details
      return $true
    }
    if($direction -eq 'prelaunch'){
      $script:pendingUpload=$uploads.Count -gt 0
      $script:sessionRemote=@{}
      $script:pendingFiles=@{}
      foreach($item in $uploads){$script:pendingFiles[$item.name]=$true}
      foreach($item in $items.Values){$script:sessionRemote[$item.name]=$item.remoteHash}
      $uploads=@()
    }
    if($direction -eq 'postgame'){
      foreach($item in $items.Values){
        if($item.action -eq 'upload' -and $script:sessionRemote[$item.name] -ne $item.remoteHash){
          Set-CloudStatus 'conflict' 'Cloud saves changed during play. Local saves kept.' $details
          return $false
        }
      }
      $downloads=@()
    }
    $backups=@{}
    foreach($item in $downloads){
      if($item.local -and !$backups[$item.root]){
        $backups[$item.root]=Backup-LocalSaves $item.root $id $item.location
      }
    }
    foreach($group in @('download','upload')){
      $queue=$downloads
      if($group -eq 'upload'){$queue=$uploads}
      $count=$queue.Count
      for($n=0;$n -lt $count;$n++){
        $details.transfer=$group
        $details.percent=[Math]::Floor(100*$n/$count)
        $label=if($group -eq 'download'){'Downloading'}else{'Uploading'}
        Set-CloudStatus 'syncing' ("$label saves... "+$details.percent+'%') $details
        Invoke-CloudTransfer $queue[$n]
      }
    }
    if($direction -eq 'postgame' -and !$uploads.Count){$message='No changes to upload.'}
    elseif($downloads.Count -and $uploads.Count){$message='Saves downloaded and uploaded.'}
    elseif($downloads.Count){$message='Saves downloaded.'}
    elseif($uploads.Count){$message='Saves uploaded.'}
    elseif($direction -eq 'prelaunch' -and $script:pendingUpload){$message='Local saves will upload after play.'}
    elseif(!$items.Count){$message='No saves found.'}
    else{$message='Saves up to date.'}
    if($details.transfer){$details.percent=100}
    $details.pendingUpload=($direction -eq 'prelaunch' -and $script:pendingUpload)
    Set-CloudStatus 'done' $message $details
    return $true
  }catch{
    Set-CloudStatus 'error' 'Could not sync GOG saves.' @{direction=$direction}
    return $false
  }
}
function Wait-GOGGameExit([datetime]$started){
  # A launcher can hand off to another executable and return before the game exits.
  $root=[IO.Path]::GetFullPath($game.install_path).TrimEnd('\')+'\'
  $targets=@{}
  if($game.executable){$targets[[IO.Path]::GetFullPath((Join-Path $root $game.executable))]=$true}
  try{
    $info=Get-Content -LiteralPath (Join-Path $root "goggame-$id.info") -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach($task in $info.playTasks){
      if($task.path -like '*.exe'){
        $path=[IO.Path]::GetFullPath((Join-Path $root $task.path))
        if($path.StartsWith($root,[StringComparison]::OrdinalIgnoreCase)){$targets[$path]=$true}
      }
    }
  }catch{}
  # Only a launcher with alternate executables needs a handoff window.
  $allowHandoff=$targets.Count -gt 1
  $deadline=[DateTime]::UtcNow.AddSeconds(2)
  do{
    $running=@(Get-Process -ErrorAction SilentlyContinue | Where-Object {
      try{
        $path=$_.Path
        $path -and $path.StartsWith($root,[StringComparison]::OrdinalIgnoreCase) -and
          $_.StartTime -ge $started -and $targets.ContainsKey($path)
      }catch{$false}
    })
    if(!$running.Count){
      if(!$allowHandoff -or [DateTime]::UtcNow -ge $deadline){return}
      Start-Sleep -Milliseconds 200
      continue
    }
    foreach($process in $running){
      try{$process.WaitForExit()}catch{}finally{$process.Dispose()}
    }
    $allowHandoff=$false
  }while($true)
}
if($action -eq 'open-saves'){
  try{
    $infoPath=Join-Path $game.install_path ("goggame-"+$id+".info")
    if(!(Test-Path -LiteralPath $infoPath)){throw 'GOG cloud save metadata is missing for this game.'}
    $clientId=Get-GameClientId $infoPath $id
    $config=Invoke-RestMethod -Uri ("https://remote-config.gog.com/components/galaxy_client/clients/"+$clientId+"?component_version=2.0.43") -TimeoutSec 12
    foreach($location in @($config.content.Windows.cloudStorage.locations)){
      $path=Resolve-CloudSavePath ([string]$location.location)
      if([string]::IsNullOrWhiteSpace($path) -or $path -match '<\?[^>]+\?>' -or $path -notmatch '^(?:[A-Za-z]:\\|\\\\)'){continue}
      if(!(Test-Path -LiteralPath $path -PathType Container)){New-Item -ItemType Directory -Force -Path $path | Out-Null}
      Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('"'+$path+'"')
      exit 0
    }
    throw 'GOG did not provide a usable local save folder for this game.'
  }catch{[Console]::Error.WriteLine($_.Exception.Message);exit 1}
}
if($action -in @('sync-auto','sync-upload','sync-download','sync-check')){
  if(!(Test-CloudSavesEnabled)){exit 0}
  if($action -ne 'sync-check' -and $game.executable){
    $target=[IO.Path]::GetFullPath((Join-Path $game.install_path $game.executable))
    $running=@(Get-CimInstance Win32_Process -Filter "Name='$([IO.Path]::GetFileName($target))'" -ErrorAction SilentlyContinue | Where-Object {$_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath) -ieq $target})
    if($running.Count){Set-CloudStatus 'error' 'Close the game before syncing saves.' @{direction=$action};exit 1}
  }
  $direction=switch($action){'sync-upload'{'upload'}'sync-download'{'download'}'sync-check'{'check'}default{'auto'}}
  if(Sync-CloudSaves $direction){exit 0}else{exit 1}
}
$comet = $settings.cometPath
if (!$comet) { $comet = "$PSScriptRoot\bin\comet.exe" }
$service = Start-Process -FilePath $comet -ArgumentList @('--access-token',$user.access_token,'--refresh-token',$user.refresh_token,'--user-id',$user.user_id,'--username',$user.user_id) -WindowStyle Hidden -PassThru
try {
  Start-SaveSession
  $started=Get-Date
  & $tool --auth-config-path "$PSScriptRoot\auth.json" launch $game.install_path $id --platform windows @gameArgs
  $launchCode=$LASTEXITCODE
  if($script:sessionReady -and $launchCode -eq 0){Wait-GOGGameExit $started}
  Finish-SaveSession
  exit $launchCode
} finally {
  if (!$service.HasExited) { $service.Kill() }
}
]=]
local scriptPath = fs.join(root, 'GOG-launch.ps1')
shared.updateLauncher(scriptPath, launcher)

local function manifestPath(id)
  local base = os.getenv('GOGDL_CONFIG_PATH') or os.getenv('APPDATA') or ''
  return fs.join(base, 'heroic_gogdl', 'manifests', id)
end

local function installedManifest(path, id)
  local info = readJson(fs.join(path, 'goggame-' .. id .. '.info'))
  local manifest = readJson(manifestPath(id))
  if not manifest or tostring(manifest.baseProductId) ~= id or not manifest.buildId or
      type(manifest.depots) ~= 'table' or #manifest.depots == 0 then return nil, info end
  if info and info.buildId and tostring(info.buildId) ~= tostring(manifest.buildId) then
    return nil, info
  end
  return manifest, info
end

local function latestBuild(id)
  local cached = updateCache[id]
  if cached and os.time() - cached.at < 1800 then return cached.build end
  local response, builds = request('GET', 'https://content-system.gog.com/products/' .. id ..
    '/os/windows/builds?generation=2', nil, {Accept='application/json'})
  local latest = response and tonumber(response.status) == 200 and builds and builds.items and builds.items[1]
  local build = latest and tostring(latest.build_id or '') or ''
  updateCache[id] = {at=os.time(), build=build}
  return build
end

-- GOG's v2 metadata is zlib-compressed. Resolve the exact installed build
-- outside the Lua VM, leaving existing manifests and game files untouched.
local restoreManifest = [=[
param([string]$id, [string]$build, [string]$language, [string]$target, [string]$gameInfoPath)
$ErrorActionPreference = 'Stop'
$client = New-Object Net.WebClient
try {
  $url = "https://content-system.gog.com/products/$id/os/windows/builds?generation=2"
  $list = $client.DownloadString($url) | ConvertFrom-Json
  $entry = $list.items | Where-Object { [string]$_.build_id -eq $build } | Select-Object -First 1
  if (!$entry -or $entry.link -notmatch '^https://[a-z0-9.-]+\.gog\.com/content-system/v2/meta/') {
    throw 'Installed GOG build unavailable.'
  }
  $bytes = $client.DownloadData($entry.link)
  $inputStream = [IO.MemoryStream]::new($bytes, 2, $bytes.Length - 6)
  $stream = [IO.Compression.DeflateStream]::new($inputStream, [IO.Compression.CompressionMode]::Decompress)
  $reader = [IO.StreamReader]::new($stream)
  try { $meta = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
  if ([string]$meta.baseProductId -ne $id -or [string]$meta.buildId -ne $build -or
      $meta.platform -ne 'windows' -or !$meta.depots) { throw 'Invalid GOG manifest.' }
  $meta | Add-Member -NotePropertyName HGLInstallLanguage -NotePropertyValue $language -Force
  $meta | Add-Member -NotePropertyName HGLdlcs -NotePropertyValue @() -Force
  # Imported installs often have a reduced Galaxy .info file. The full build
  # manifest has the per-game cloud credentials, so copy them into that
  # standard metadata file for every import (not only on the first cloud sync).
  if($meta.clientId -and (Test-Path -LiteralPath $gameInfoPath)){
    try {
      $gameInfo=Get-Content -LiteralPath $gameInfoPath -Raw -Encoding UTF8 | ConvertFrom-Json
      $gameInfo | Add-Member -NotePropertyName clientId -NotePropertyValue ([string]$meta.clientId) -Force
      if($meta.clientSecret){$gameInfo | Add-Member -NotePropertyName clientSecret -NotePropertyValue ([string]$meta.clientSecret) -Force}
      [IO.File]::WriteAllText($gameInfoPath,($gameInfo | ConvertTo-Json -Depth 30),[Text.UTF8Encoding]::new($false))
    } catch { }
  }
  $folder = [IO.Path]::GetDirectoryName($target)
  [IO.Directory]::CreateDirectory($folder) | Out-Null
  $temp = [IO.Path]::Combine($folder, [IO.Path]::GetRandomFileName())
  try {
    [IO.File]::WriteAllText($temp, ($meta | ConvertTo-Json -Compress -Depth 50), [Text.UTF8Encoding]::new($false))
    [IO.File]::Move($temp, $target)
  } finally { [IO.File]::Delete($temp) }
} finally { $client.Dispose() }
]=]

local function prepareManifest(job, path)
  local id = job.app_name
  local manifest, info = installedManifest(path, id)
  if manifest then return true end
  local build = info and info.buildId
  local language = info and type(info.languages) == 'table' and info.languages[1]
  if fs.is_file(manifestPath(id)) or not validAccount(build) or
      type(language) ~= 'string' or not language:match('^[%a%-]+$') then return false end
  local script = fs.join(root, 'GOG-manifest.ps1')
  if not utils.write_file(script, restoreManifest) then return false end
  return spawnStage(job, 'manifest', powershell, {'-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass',
    '-File',script,id,build,language,manifestPath(id),fs.join(path,'goggame-' .. id .. '.info')}, 'manifest-' .. id)
end

local function advanceJob(job)
  if job.stage == 'manifest' then
    if not installedManifest(job.install_path or job.path, job.app_name) then
      return nil, 'Could not verify the installed GOG build. Update skipped.'
    end
    if job.action == 'import' then
      job.state, job.progress = 'done', 100
      return true
    end
  end
  if job.stage == 'info' then
    local raw=readTail(job.log, 2*1024*1024)
    local ok, info=pcall(json.decode, raw:match('(%b{})') or '')
    local folder=ok and type(info)=='table' and info.folder_name
    if type(folder)~='string' or folder=='' or folder:find('[/\\:]') or folder=='.' or folder=='..' then
      return nil, 'Could not identify the game download folder.'
    end
    job.partial_path=fs.join(job.path,folder)
  end
  if job.stage == 'verify' then
    if not readTail(job.log):lower():find(job.hash, 1, true) then
      os.remove(job.partial)
      return nil, 'GOG tool failed SHA-256 verification.'
    end
    local moved, err = os.rename(job.partial, job.target)
    if not moved then return nil, err end
  elseif job.stage == 'game' then
    local records = readJson(registry) or {}
    local game
    if job.action ~= 'uninstall' then
      game = inspect(job.path, job.app_name) or findGame(job.path, job.app_name)
      if not game then return nil, 'Could not verify GOG game files.' end
      game.imported = job.action == 'import' or (records[job.app_name] and records[job.app_name].imported) or false
    end
    records[job.app_name] = game
    if not writeJson(registry, records) then return nil, 'Could not save installation.' end
    job.install_path = game and game.install_path or ''
    if job.action == 'import' then
      local manifest,info=installedManifest(job.install_path,job.app_name)
      if manifest and info and not info.clientId and manifest.clientId then
        info.clientId=tostring(manifest.clientId)
        if manifest.clientSecret then info.clientSecret=tostring(manifest.clientSecret) end
        writeJson(fs.join(job.install_path,'goggame-'..job.app_name..'.info'),info)
      elseif not manifest then
        if prepareManifest(job, job.install_path) then return true end
        job.error = 'Imported. The installed build could not be verified for updates.'
      end
    end
    job.state, job.progress = 'done', 100
    return true
  end
  local tools = {
    {gogdlPath, 'Heroic-Games-Launcher/heroic-gogdl/releases/download/v1.4.1/gogdl_windows_x86_64.exe', 'ae91ff7fd5dab8d1231b374cfe6f4c8802cee26a20016f2f34b527df033f1861'},
    {comet, 'imLinguin/comet/releases/download/v0.4.1/comet-x86_64-pc-windows-msvc.exe', '35c8b1a7d82b9a03839bca9238ed1e68d1c2718ebeb1a0530b26c5f89885b876'}
  }
  for _, tool in ipairs(tools) do
    if not fs.is_file(tool[1]) then
      job.target, job.partial, job.hash = tool[1], tool[1] .. '.download', tool[3]
      local response = require('http').download('https://github.com/' .. tool[2], job.partial, {timeout=300})
      if not response or tonumber(response.status) ~= 200 then return nil, 'Could not download GOG tool.' end
      return spawnStage(job, 'verify', fs.join(systemRoot, 'System32', 'certutil.exe'), {'-hashfile',job.partial,'SHA256'}, 'sha256')
    end
  end
  local user = GOGLibraryCredentials(job.account)
  if not user then return nil, 'Connect GOG in External accounts first.' end
  local auth = {['46899977096215655'] = {access_token=user.accessToken, refresh_token=user.refreshToken,
    user_id=user.userId, loginTime=os.time(), expires_in=math.max(1,user.accessExpires-os.time())}}
  if not writeJson(authPath, auth) or not utils.write_file(scriptPath, launcher) then return nil, 'Could not prepare GOG launcher.' end
  if not fs.is_file(gogSettingsPath) and not writeJson(gogSettingsPath,{gogdlPath=gogdlPath}) then return nil, 'Could not save settings.' end
  if job.action == 'prepare' then job.state, job.progress = 'done', 100; return true end
  
  -- A stale manifest survives uninstall; verify files before trusting it again.
  local command = job.action == 'update' and 'update' or 'download'
  if job.action == 'repair' then
    local manifest, info = installedManifest(job.path, job.app_name)
    local repairPath = job.path
    if not manifest then
      local saved = readJson(manifestPath(job.app_name))
      if saved and type(saved.installDirectory) == 'string' and saved.installDirectory ~= '' then
        repairPath = fs.join(job.path, saved.installDirectory)
        manifest, info = installedManifest(repairPath, job.app_name)
      end
    end
    local repairArgs = {'--auth-config-path', authPath, 'repair', job.app_name, '--platform', 'windows', '--path', repairPath, '--with-dlcs'}
    local language = manifest and manifest.HGLInstallLanguage or (info and type(info.languages) == 'table' and info.languages[1])
    if type(language) == 'string' and language:match('^[%a%-]+$') then
      repairArgs[#repairArgs + 1] = '--lang'
      repairArgs[#repairArgs + 1] = language
    end
    job.path = repairPath
    job.partial_path = repairPath
    return spawnStage(job, 'game', gogdlPath, repairArgs, 'job-' .. job.app_name)
  end
  if job.action == 'update' then
    local manifest, info = installedManifest(job.path, job.app_name)
    if not manifest then
      if job.stage ~= 'manifest' and prepareManifest(job, job.path) then return true end
      return nil, 'Missing or mismatched GOG manifest. Update skipped to avoid a full download.'
    end
    local latest = latestBuild(job.app_name)
    shared.logUpdate(store, job.app_name .. ' installed=' .. tostring(manifest.buildId) .. ' remote=' .. (latest ~= '' and latest or 'unknown'))
    if latest == tostring(manifest.buildId) then
      job.current = true
      job.state, job.progress, job.install_path = 'done', 100, job.path
      return true
    end
    local language = manifest.HGLInstallLanguage or (info and type(info.languages) == 'table' and info.languages[1])
    if type(language) ~= 'string' or not language:match('^[%a%-]+$') then
      return nil, 'Unknown installation language. Update skipped.'
    end
    job.partial_path = job.path
    return spawnStage(job, 'game', gogdlPath, {'--auth-config-path',authPath,command,job.app_name,
      '--platform','windows','--path',job.path,'--lang',language,'--with-dlcs'}, 'job-' .. job.app_name)
  end
  local manifest = readJson(manifestPath(job.app_name))
  if job.action == 'install' and manifest and type(manifest.installDirectory) == 'string' then
    command = 'repair'
    job.path = fs.join(job.path, manifest.installDirectory)
    job.partial_path = job.path
  end
  if command == 'download' and not job.partial_path then
    return spawnStage(job, 'info', gogdlPath, infoArgs(job.app_name), 'info-'..job.app_name)
  end
  return spawnStage(job, 'game', gogdlPath, {'--auth-config-path',authPath,command,job.app_name,
    '--platform','windows','--path',job.path,'--with-dlcs'}, 'job-' .. job.app_name)
end
local function startJob(account, action, appName, installPath)
  if not isWindows() then return nil, 'Windows required.' end
  local ok, path, interrupted, complete = shared.prepareJob(store, account, action, appName, installPath)
  if not ok then return nil, path end
  if complete then return true end
  installPath = path
  ensureDirectories()
  local job = {account=account, action=action, app_name=appName, path=installPath, state='running', progress=0}
  local started, err
  if action == 'import' then
    job.stage = 'game'
    started, err = advanceJob(job)
  elseif action == 'uninstall' then
    local record = (readJson(registry) or {})[appName]
    if record and record.imported then
      job.stage = 'game'
      local removed, err = advanceJob(job)
      if not removed then return nil, err end
      store.activeJob = job
      return true
    end
    local games, readError = installedGames()
    if not games then return nil, readError end
    local installed = games[appName]
    local path = installed and installed.install_path or interrupted and interrupted.partial_path
    if not path then
      job.stage='game'; local ok, err=advanceJob(job); if not ok then return nil,err end
      store.activeJob=job; return true
    end
    if not path:match('^%a:[/\\].+') or path:find('%.%.') then return nil, 'Invalid game folder.' end
    local command = "$ErrorActionPreference='Stop'; if(Test-Path -LiteralPath '" .. path:gsub("'","''") .. "'){Remove-Item -LiteralPath '" .. path:gsub("'","''") .. "' -Recurse -Force}"
    started, err = spawnStage(job, 'game', powershell, {'-NoProfile','-NonInteractive','-Command',command}, 'remove-' .. appName)
  else
    started, err = advanceJob(job)
  end
  if not started then return nil, err end
  store.activeJob = job
  return true
end

store = shared.newStore('GOG', root, validAccount, scriptPath, launcher, installedGames)
store.tools = 'GOG tools'
store.settingsName = 'GOG'
store.settingsPath = gogSettingsPath
store.defaultInstallPath = defaultInstallPath
store.loadSettings = loadGOGSettings
store.startJob = startJob
store.advanceJob = advanceJob
store.progressPattern = 'Progress:%s*([%d.]+)'
function store.checkCloudTools()
  if not fs.is_file(gogdlPath) or not fs.is_file(authPath) then return 'GOG tools or account authentication are unavailable.' end
end

function store.validCloudGame(game)
  return type(game)=='table' and type(game.install_path)=='string' and fs.is_directory(game.install_path)
end

function store.afterStart(requestValue)
  if requestValue.operation=='update' then
    local simulation=readJson(fs.join(root,'update-test.json'))
    if simulation and simulation.app_name==requestValue.app_name then os.remove(fs.join(root,'update-test.json')) end
  end
end

local function storeAction(account, action, requestValue)
  if action == 'acquisition' then
    local id=tostring(requestValue.app_name or '')
    if not validAccount(id) then return {} end
    local user=GOGLibraryCredentials(account)
    if not user then return {} end
    local page=tonumber(requestValue.page or 1)
    if not page or page%1~=0 or page<1 or page==math.huge then return {} end
    local url='https://embed.gog.com/account/settings/orders/data?'..
      'canceled=0&completed=1&in_progress=0&not_redeemed=0&pending=0&redeemed=1&page='..page
    local response,data=request('GET',url,nil,{
      Authorization='Bearer '..user.accessToken,Accept='application/json'
    },5)
    if not response or tonumber(response.status)~=200 or type(data)~='table'
        or type(data.orders)~='table' then return {} end
    for _,order in ipairs(data.orders) do
      local stamp=tonumber(order.date)
      if order.status=='purchase' and stamp and stamp>0 and stamp<=os.time() and type(order.products)=='table' then
        for _,product in ipairs(order.products) do
          if tostring(product.id)==id and not product.isRefunded then
            return {added=math.floor(stamp)}
          end
        end
      end
    end
    local total=tonumber(data.totalPages)
    if #data.orders>0 and total and total%1==0 and page<total then
      return {nextPage=page+1}
    end
    return {}
  elseif action == 'store-url' then
    local id=tostring(requestValue.app_name or '')
    if not validAccount(id) then return {} end
    local user=GOGLibraryCredentials(account)
    local candidates={}
    local response,product=request('GET','https://api.gog.com/products/'..id,nil,{Accept='application/json'})
    if response and tonumber(response.status)==200 and type(product)=='table' then candidates[#candidates+1]=product end
    if user then
      local detailsResponse,details=request('GET','https://embed.gog.com/account/gameDetails/'..id..'.json',nil,{
        Authorization='Bearer '..user.accessToken,Accept='application/json'
      })
      if detailsResponse and tonumber(detailsResponse.status)==200 and type(details)=='table' then candidates[#candidates+1]=details end
    end
    for _,candidate in ipairs(candidates) do
      local url=candidate.url or candidate.storeUrl
      if type(url)=='string' and url:match('^https://www%.gog%.com/en/game/[%w_%-]+$') then return {store_url=url} end
      local slug=candidate.slug or candidate.urlSlug
      if type(slug)=='string' and slug:match('^[%w_%-]+$') then return {store_url='https://www.gog.com/en/game/'..slug} end
    end
    return {}
  elseif action == 'size' then
    local name = requestValue.app_name
    if not validAccount(name) or not fs.is_file(gogdlPath) or not fs.is_file(authPath) then return {bytes=0} end
    return querySize(account, name, gogdlPath, infoArgs(name))
  elseif action == 'library' then
    local games, err = shared.library(account, listGOG, installedGames)
    if not games then return { error = err } end
    for _, game in ipairs(games) do
      if game.installed then
        local manifest=installedManifest(game.install_path,game.app_name)
        local build=manifest and latestBuild(game.app_name) or ''
        game.update_available=build~='' and tostring(manifest.buildId)~=build
      end
    end
    -- Optional local, expiring fixture for testing Steam's native Update action.
    local simulation=readJson(fs.join(root,'update-test.json'))
    if simulation and tonumber(simulation.expires_at) and simulation.expires_at>os.time() then
      for _,game in ipairs(games) do
        if game.installed and game.app_name==simulation.app_name then game.update_available=true end
      end
    end
    externalInstallPaths(games)
    local auth = readJson(authPath) or {}
    local session = auth['46899977096215655']
    local user = GOGLibraryCredentials(account)
    return { games = games, needsPreparation = not fs.is_file(gogdlPath) or not fs.is_file(comet)
      or not fs.is_file(scriptPath) or not session or not user or session.access_token ~= user.accessToken }
  elseif action == 'settings' then
    local saved = readJson(gogCredentialsPath(account))
    local settings = loadGOGSettings()
    return { connected = saved ~= nil and type(saved.refreshToken) == 'string' and saved.refreshToken ~= '',
      gogdlPath = gogdlPath, cometPath = comet, defaultInstallPath = defaultInstallPath,
      installPath = type(settings.installPath) == 'string' and settings.installPath ~= '' and settings.installPath or defaultInstallPath,
      autoAddNewGames = settings.autoAddNewGames == true,
      importHiddenGames = settings.importHiddenGames == true, keepHiddenInSteam = settings.keepHiddenInSteam ~= false }
  elseif action == 'set-hidden-import' then
    if type(requestValue.importHiddenGames) ~= 'boolean' or type(requestValue.keepHiddenInSteam) ~= 'boolean' then
      return { error = 'Invalid hidden game import settings.' }
    end
    local settings = loadGOGSettings()
    settings.importHiddenGames = requestValue.importHiddenGames
    settings.keepHiddenInSteam = requestValue.keepHiddenInSteam
    if not writeJson(gogSettingsPath, settings) then return { error = 'Could not save GOG settings.' } end
    return { ok = true }
  elseif action == 'launcher' then
    local executable = powershell
    local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'
    if not utils.write_file(scriptPath, launcher) then return {error='Could not update GOG launcher.'} end
    return { executable = executable, conhost = fs.join(systemRoot, 'System32', 'conhost.exe'), script = scriptPath }
  elseif action == 'save-settings' then
    local path = tostring(requestValue.install_path or '')
    local executable = tostring(requestValue.gogdl_path or '')
    if path == '' then path = defaultInstallPath end
    if not validFolder(path) then return { error = 'Invalid install folder.' } end
    if executable == '' then executable = defaultGogdlPath end
    if not validFolder(executable) or (executable ~= defaultGogdlPath and not fs.is_file(executable)) then
      return { error = 'Select an existing gogdl executable, or leave the default path.' }
    end
    local settings = loadGOGSettings()
    local cometPath = tostring(requestValue.comet_path or settings.cometPath or '')
    if cometPath == '' then cometPath = defaultCometPath end
    if not validFolder(cometPath) or (cometPath ~= defaultCometPath and not fs.is_file(cometPath)) then
      return { error = 'Select an existing Comet executable, or leave the default path.' }
    end
    settings.installPath, settings.gogdlPath, settings.cometPath = path, executable, cometPath
    if not utils.write_file(scriptPath, launcher) then return { error = 'Could not update GOG launcher.' } end
    if not writeJson(gogSettingsPath, settings) then return { error = 'Could not save GOG settings.' } end
    gogdlPath, comet = executable, cometPath
    return { ok = true, installPath = path, gogdlPath = gogdlPath, cometPath = comet }
  end
  return { error = 'Unknown GOG operation.' }
end

function GOGRPC(payload)
  return shared.rpc(store, payload, storeAction)
end

function M.shutdown()
  shared.shutdown(store, stopSize)
end

-- BEGIN FRONTEND
local frontend = [==========[
startStoreLibrary({
  source: 'gog',
  globalName: 'PhalkGOG',
  rpcName: 'GOGRPC',
  storageName: 'gog',
  storeName: 'GOG',
  collectionName: 'GOG',
  prepareName: 'prepare',
  tools: 'GOG tools',
  toolName: 'gogdl',
  executableKey: 'gogdlPath',
  libraryHelp: 'Steam uses Heroic gogdl for downloads and Comet for Galaxy services. Uninstalling an imported game removes its registration and keeps its files.'
});
]==========]
-- END FRONTEND

return M
