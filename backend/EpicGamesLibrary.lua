-- Epic Games integration. Shared library operations are in PhalkLibrary.lua.
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local config = require('phalk_config')
local shared = require('phalk_store')
local cloud = require('CloudSaves')
local validAccount, safeAppName = shared.validAccount, shared.safeAppName
local readJson, writeJson, request = shared.readJson, shared.writeJson, shared.request
local validFolder, readTail, isWindows = shared.validFolder, shared.readTail, shared.isWindows
local store

local M = {}
local root = config.path('EpicGames')
local accountUrl = 'https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token'
local exchangeUrl = 'https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/exchange'
-- Ask Epic for game-category items only. This excludes add-ons, digital extras,
-- software, Unreal assets, and subscriptions before we build Steam shortcuts.
local libraryUrl = 'https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true&includeTitles=true&includeCategories=games&platform=Windows'
local epicBasic = 'MzRhMDJjZjhmNDQxNGUyOWIxNTkyMTg3NmRhMzZmOWE6ZGFhZmJjY2M3Mzc3NDUwMzlkZmZlNTNkOTRmYzc2Y2Y='
local legendaryVersion = '0.21.0'
local legendarySha256 = '4c01a14c0acb0c46069b197ae7212ea4ea6b861661126ca0593cdac31658fb01'
local legendaryHome = os.getenv('USERPROFILE') or os.getenv('HOME') or ''
local legendaryConfig = fs.join(legendaryHome, '.config', 'legendary')
local defaultLegendaryPath = fs.join(root, 'bin', 'legendary.exe')
local legendaryPath = defaultLegendaryPath
local launchScriptPath = fs.join(root, 'Epic-launch.ps1')
local defaultInstallPath = fs.join(legendaryHome, 'Games', 'Epic Games')
local epicSettingsPath = fs.join(root, 'settings.json')
local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'

local function epicCredentialsPath(account)
  return require('Storage').accountPath(account,'epic.json')
end

local epicLaunchScript = [=[
param([Parameter(Position=0)][string]$action,[Parameter(Position=1)][string]$id,[Parameter(ValueFromRemainingArguments=$true)][string[]]$gameArgs)
$ErrorActionPreference='Continue'
$settings=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'settings.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$tool=$settings.legendaryPath
if(!$tool){$tool=Join-Path $PSScriptRoot 'bin\legendary.exe'}
$installed=Get-Content -LiteralPath (Join-Path (Join-Path $env:USERPROFILE '.config\legendary') 'installed.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$game=$installed.PSObject.Properties[$id].Value
if($action -eq 'open-saves'){
  $savePath=[Environment]::ExpandEnvironmentVariables([string]$game.save_path)
  if([string]::IsNullOrWhiteSpace($savePath)){[Console]::Error.WriteLine('Epic did not provide a local save folder for this game.');exit 1}
  if(!(Test-Path -LiteralPath $savePath -PathType Container)){New-Item -ItemType Directory -Force -Path $savePath | Out-Null}
  Start-Process -FilePath (Join-Path $env:WINDIR 'explorer.exe') -ArgumentList ('"'+$savePath+'"')
  exit 0
}
]=] .. cloud.launcher .. [=[
function Sync-CloudSaves([string]$direction='auto'){
  $details=@{direction=$direction}
  $message=switch($direction){
    'download' {'Downloading saves...'}
    'upload' {'Uploading saves...'}
    'postgame' {'Checking for changes...'}
    default {'Checking saves...'}
  }
  Set-CloudStatus 'syncing' $message $details
  $syncArgs=@('-y','sync-saves','--accept-path',$id)
  switch($direction){
    'upload' {$syncArgs+='--force-upload'}
    'download' {$syncArgs+='--force-download'}
    'check' {$syncArgs=@('--debug')+$syncArgs+@('--skip-upload','--skip-download')}
    'prelaunch' {$syncArgs+='--skip-upload'}
    'postgame' {$syncArgs+='--skip-download'}
  }
  $output=@(& $tool @syncArgs 2>&1)
  $code=$LASTEXITCODE
  $text=($output | ForEach-Object {[string]$_}) -join "\n"
  if($code -ne 0 -or $text -match '(?im)^\[.*?\]\s+(ERROR|CRITICAL):|Traceback \(most recent call last\)'){
    Set-CloudStatus 'error' 'Could not sync Epic saves.' $details
    return $false
  }
  $installed=Get-Content -LiteralPath (Join-Path $env:USERPROFILE '.config\legendary\installed.json') -Raw -Encoding UTF8 | ConvertFrom-Json
  $path=[Environment]::ExpandEnvironmentVariables([string]$installed.PSObject.Properties[$id].Value.save_path)
  if(!$path){
    Set-CloudStatus 'unavailable' 'Cloud saves unavailable.' $details
    return $false
  }
  $script:cloudSavePaths=@($path)
  if($direction -eq 'check'){
    $files=@(Get-LocalFiles $path)
    $details.localFiles=$files.Count
    if($files.Count){
      $latest=$files | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1
      $details.localModified=[DateTimeOffset]::new($latest.LastWriteTimeUtc).ToUnixTimeMilliseconds()
    }
    # Legendary only prints the remote timestamp for matching saves in debug mode.
    if($text -match '(?:Remote|Cloud) save date:\s*(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})'){
      $stamp=$Matches[1]
      $remote=[DateTimeOffset]::ParseExact($stamp,'yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::AssumeUniversal)
      $details.cloudModified=$remote.ToUnixTimeMilliseconds()
    }
    if($text -match 'Got (\d+) remote save game'){$details.remoteSaveGames=[int]$Matches[1]}
    $details.inSync=($text -match 'up to date, skipping|No cloud or local savegame found')
    $message='Cloud status refreshed.'
  }elseif($text -match 'No cloud or local savegame found'){
    $message='No saves found.'
  }elseif($text -match 'up to date, skipping'){
    $message='Saves up to date.'
  }elseif($direction -eq 'prelaunch' -and $text -match 'uploading is disabled|Local save .* is newer'){
    $script:pendingUpload=$true
    $details.pendingUpload=$true
    $message='Local saves will upload after play.'
  }elseif($direction -eq 'postgame' -and $text -match 'downloading is disabled|Cloud save .* is newer'){
    Set-CloudStatus 'conflict' 'Cloud saves are newer. Local saves kept.' $details
    return $false
  }elseif($direction -ne 'prelaunch' -and $text -match 'Finished uploading savegame|Successfully completed savegame upload'){
    $message='Saves uploaded.'
  }elseif($direction -ne 'prelaunch' -and $text -match 'Uploading local savegame'){
    # Older clients may omit a completion line. Verify the server state.
    $verify=@(& $tool -y sync-saves --accept-path $id --skip-upload --skip-download 2>&1)
    if($LASTEXITCODE -ne 0 -or ($verify -join "\n") -notmatch 'up to date, skipping'){
      Set-CloudStatus 'error' 'Could not confirm upload.' $details
      return $false
    }
    $message='Saves uploaded.'
  }elseif($direction -ne 'postgame' -and $text -match 'Successfully completed savegame download'){
    $message='Saves downloaded.'
  }else{
    Set-CloudStatus 'error' 'Could not confirm Epic save status.' $details
    return $false
  }
  Set-CloudStatus 'done' $message $details
  return $true
}
if($action -in @('sync-auto','sync-upload','sync-download','sync-check')){
  if(!(Test-CloudSavesEnabled)){exit 0}
  if($action -ne 'sync-check' -and $game -and $game.install_path -and $game.executable){
    $target=[IO.Path]::GetFullPath((Join-Path $game.install_path $game.executable))
    $running=@(Get-CimInstance Win32_Process -Filter "Name='$([IO.Path]::GetFileName($target).Replace("'","''"))'" -ErrorAction SilentlyContinue | Where-Object {$_.ExecutablePath -and [IO.Path]::GetFullPath($_.ExecutablePath) -ieq $target})
    if($running.Count){Set-CloudStatus 'error' 'Close the game before syncing saves.' @{direction=$action};exit 1}
  }
  if($action -eq 'sync-upload'){$direction='upload'}elseif($action -eq 'sync-download'){$direction='download'}elseif($action -eq 'sync-check'){$direction='check'}else{$direction='auto'}
  if($direction -eq 'download' -and $game -and $game.save_path -and (Test-Path -LiteralPath $game.save_path -PathType Container)){
    try{
      $items=@(Get-ChildItem -LiteralPath $game.save_path -Force -ErrorAction Stop)
      if($items.Count){
        $stamp=[DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss-fff')
        $backup=Join-Path (Join-Path (Join-Path $env:LOCALAPPDATA 'PhalkNonSteamLibrary\EpicCloudBackups') $id) $stamp
        New-Item -ItemType Directory -Force -Path $backup | Out-Null
        foreach($item in $items){Copy-Item -LiteralPath $item.FullName -Destination $backup -Recurse -Force -ErrorAction Stop}
      }
    }catch{Set-CloudStatus 'error' 'Could not back up local saves; download was cancelled.' @{error=$_.Exception.Message;direction=$direction};exit 1}
  }
  if(Sync-CloudSaves $direction){exit 0}else{exit 1}
}
try {
  Start-SaveSession
  & $tool launch $id @gameArgs
  $launchCode=$LASTEXITCODE
  if($game -and $game.install_path -and $game.executable){
    $target=[IO.Path]::GetFullPath((Join-Path $game.install_path $game.executable))
    $deadline=[DateTime]::UtcNow.AddSeconds(45);$seen=$false
    do {
      $running=@(Get-CimInstance Win32_Process -Filter "Name='$([IO.Path]::GetFileName($target).Replace("'","''"))'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and ([IO.Path]::GetFullPath($_.ExecutablePath) -ieq $target) })
      if($running.Count){$seen=$true;break}
      Start-Sleep -Milliseconds 500
    } while([DateTime]::UtcNow -lt $deadline)
    if($seen){
      do {
        Start-Sleep -Milliseconds 500
        $running=@(Get-CimInstance Win32_Process -Filter "Name='$([IO.Path]::GetFileName($target).Replace("'","''"))'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and ([IO.Path]::GetFullPath($_.ExecutablePath) -ieq $target) })
      } while($running.Count)
      Finish-SaveSession
    }
  }
  exit $launchCode
} catch {
  Set-CloudStatus 'error' 'Could not sync Epic saves.'
  exit 1
}
]=]

shared.updateLauncher(launchScriptPath, epicLaunchScript)

local function loadEpicSettings()
  local saved = readJson(epicSettingsPath) or {}
  if type(saved.legendaryPath) == 'string' and saved.legendaryPath ~= '' and fs.is_file(saved.legendaryPath) then
    legendaryPath = saved.legendaryPath
  else
    legendaryPath = defaultLegendaryPath
  end
  return saved
end

loadEpicSettings()

local encodeForm = config.encode

local function epicState(account)
  local path = epicCredentialsPath(account)
  local saved = readJson(path)
  if not saved or type(saved.refreshToken) ~= 'string' or saved.refreshToken == '' then
    return nil, 'Connect Epic in the existing achievement settings first.'
  end
  if type(saved.accessToken) ~= 'string' or saved.accessToken == '' or os.time() >= (tonumber(saved.accessExpires) or 0) then
    if os.time() >= (tonumber(saved.refreshExpires) or 0) then return nil, 'The Epic session expired. Reconnect Epic in achievement settings.' end
    local form = 'grant_type=refresh_token&refresh_token=' .. encodeForm(saved.refreshToken) .. '&token_type=eg1'
    local response, payload = request('POST', accountUrl, form, {
      Authorization = 'basic ' .. epicBasic,
      ['Content-Type'] = 'application/x-www-form-urlencoded',
      Accept = 'application/json',
    })
    if not response or tonumber(response.status) ~= 200 or not payload or type(payload.access_token) ~= 'string' then
      return nil, 'Could not refresh the Epic session.'
    end
    saved.accessToken = payload.access_token
    saved.refreshToken = payload.refresh_token or saved.refreshToken
    saved.accessExpires = os.time() + (tonumber(payload.expires_in) or 3600) - 60
    saved.refreshExpires = os.time() + (tonumber(payload.refresh_expires) or 0)
    if saved.refreshExpires <= os.time() then saved.refreshExpires = os.time() + 30 * 86400 end
    if not writeJson(path, saved) then return nil, 'Could not save the refreshed Epic session.' end
  end
  return saved
end

local updateCache = {}
local function listEpicGames(account,focusedName)
  local credentials, err = epicState(account)
  if not credentials then return nil, err end
  local url, games, seen = libraryUrl, {}, {}
  for _ = 1, 30 do
    local response, payload = request('GET', url, nil, {
      Authorization = 'Bearer ' .. credentials.accessToken,
      ['Epic-Account-ID'] = credentials.accountId or '',
      ['User-Agent'] = 'EpicGamesPlugin/1.0',
      Accept = 'application/json',
    })
    if not response or tonumber(response.status) ~= 200 or not payload then return nil, 'Epic could not return the library.' end
    for _, record in ipairs(payload.records or {}) do
      local metadata = type(record.metadata) == 'table' and record.metadata or {}
      local appName = record.appName or metadata.appName or metadata.app_name
      if focusedName then
        if appName==focusedName then
          return {added=shared.acquisitionDate(record) or shared.acquisitionDate(metadata)}
        end
      else
        local title = record.title or metadata.title or metadata.displayName or metadata.name
        local slug=record.urlSlug or metadata.urlSlug or record.productSlug or metadata.productSlug or record.storeSlug or metadata.storeSlug
        if type(slug)=='string' then slug=slug:gsub('^/+',''):gsub('/home/?$',''):gsub('/+$','') else slug=nil end
        local storeUrl=type(record.storeUrl)=='string' and record.storeUrl:match('^https://store%.epicgames%.com/p/[%w_/%-]+$') and record.storeUrl
          or type(metadata.storeUrl)=='string' and metadata.storeUrl:match('^https://store%.epicgames%.com/p/[%w_/%-]+$') and metadata.storeUrl
          or slug and slug~='' and 'https://store.epicgames.com/p/'..slug
        local displayTitle = type(title) == 'string' and title or appName
        local titleKind = type(displayTitle) == 'string' and displayTitle:lower() or ''
        local isNonGame = record.recordType ~= nil and record.recordType ~= 'APPLICATION'
          or titleKind:match('%s*[%(%[]%s*demo%s*[%]%)]%s*$') ~= nil
          or titleKind:match('%s*[%(%[]%s*playtest%s*[%]%)]%s*$') ~= nil
          or titleKind:match('%s*[%(%[]%s*dlc%s*[%]%)]%s*$') ~= nil
          or titleKind:match('%s+demo%s*$') ~= nil
          or titleKind:match('%s+playtest%s*$') ~= nil
          or titleKind:match('%s+dlc%s*$') ~= nil
        if type(appName) == 'string' and appName:match('^[%w%._%-]+$') and not seen[appName] and not isNonGame then
          seen[appName] = true
          games[#games + 1] = { app_name = appName, title = displayTitle, store_url=storeUrl, added=shared.acquisitionDate(record) or shared.acquisitionDate(metadata) }
        end
      end
    end
    local cursor = payload.responseMetadata and payload.responseMetadata.nextCursor
    if type(cursor) ~= 'string' or cursor == '' then break end
    url = libraryUrl .. '&cursor=' .. encodeForm(cursor)
  end
  table.sort(games, function(a, b) return a.title:lower() < b.title:lower() end)
  return games
end

local queryInfo,stopInfo=shared.infoLookup(spawnStage,readTail)
local function epicStoreURL(account,appName)
  if not safeAppName(appName) then return {} end
  local info=readJson(fs.join(legendaryConfig,'metadata',appName..'.json'))
  if type(info)~='table' then
    local result=queryInfo(account,appName,legendaryPath,{'info',appName,'--json','--platform','Windows'})
    if result.pending or result.error then return result end
    info=result.info
  end
  if type(info)~='table' then return {} end
  local assets=type(info.asset_infos)=='table' and info.asset_infos or {}
  local asset=type(info.asset_info)=='table' and info.asset_info
    or type(assets.Windows)=='table' and assets.Windows
    or type(assets.windows)=='table' and assets.windows or {}
  local metadata=type(info.metadata)=='table' and info.metadata or {}
  local namespace=info.namespace or asset.namespace or metadata.namespace or info.catalog_namespace
  if type(namespace)~='string' or not namespace:match('^[%w%-]+$') then return {} end
  local query='query { Catalog { game: catalogNs(namespace: "'..namespace..'") { mappings(pageType: "productHome") { pageSlug pageType } } } }'
  local response,payload=request('POST','https://launcher.store.epicgames.com/graphql',json.encode({query=query}),{
    ['Content-Type']='application/json',Accept='application/json',
    ['User-Agent']='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 EpicGamesLauncher'
  })
  if not response or tonumber(response.status)~=200 or type(payload)~='table' then return {} end
  local mappings=payload.data and payload.data.Catalog and payload.data.Catalog.game and payload.data.Catalog.game.mappings
  for _,mapping in ipairs(mappings or {}) do
    local slug=mapping.pageSlug
    if mapping.pageType=='productHome' and type(slug)=='string' and slug:match('^[%w_/%-]+$') then
      slug=slug:gsub('^/+',''):gsub('/home/?$',''):gsub('/+$','')
      if slug~='' then return {store_url='https://store.epicgames.com/p/'..slug} end
      break
    end
  end
  return {}
end

local function externalInstallPaths(games)
  local byName, byTitle = {}, {}
  for _, game in ipairs(games) do
    byName[game.app_name:lower()] = game
    byTitle[game.title:lower()] = game
  end
  local function attach(appName, title, path)
    if type(path) ~= 'string' or path == '' then return end
    local game = type(appName) == 'string' and byName[appName:lower()] or nil
    if not game and type(title) == 'string' then game = byTitle[title:lower()] end
    if game and not game.installed then game.external_install_path = path end
  end
  local roaming = os.getenv('APPDATA') or ''
  if roaming ~= '' then
    local heroic = readJson(fs.join(roaming, 'heroic', 'legendaryConfig', 'legendary', 'installed.json'))
    if type(heroic) == 'table' then
      for name, record in pairs(heroic) do
        if type(record) == 'table' then
          attach(tostring(name), record.title or record.app_title, record.install_path or record.installPath)
        end
      end
    end
  end
  local programData = os.getenv('ProgramData') or os.getenv('ALLUSERSPROFILE') or 'C:/ProgramData'
  local manifests = fs.join(programData, 'Epic', 'EpicGamesLauncher', 'Data', 'Manifests')
  local ok, entries = pcall(fs.list, manifests)
  if ok and type(entries) == 'table' then
    for _, entry in ipairs(entries) do
      local name = type(entry) == 'table' and tostring(entry.name or '') or ''
      if name:lower():match('%.item$') then
        local record = readJson(fs.join(manifests, name))
        if record then attach(record.AppName or record.appName, record.DisplayName or record.title, record.InstallLocation) end
      end
    end
  end
end

local function ensureDirectories()
  shared.ensureDirectories(root)
  if legendaryHome ~= '' and not fs.is_directory(legendaryConfig) then fs.create_directories(legendaryConfig) end
end

local function prepareLegendary()
  if not isWindows() then return nil, 'This Epic integration currently requires Windows.' end
  ensureDirectories()
  if fs.is_file(legendaryPath) then return legendaryPath end
  -- Recover downloads left by earlier versions through the same verification stage.
  local partial = legendaryPath .. '.download'
  if fs.is_file(partial) then return partial end
  local ok, http = pcall(require, 'http')
  if not ok or type(http.download) ~= 'function' then return nil, 'The download service is unavailable.' end
  local url = 'https://github.com/legendary-gl/legendary/releases/download/' .. legendaryVersion .. '/legendary_windows_x64.exe'
  local called, response = pcall(http.download, url, partial, { timeout = 300 })
  if not called or type(response) ~= 'table' or tonumber(response.status) ~= 200 then
    os.remove(partial)
    return nil, 'Could not download Legendary.'
  end
  return partial
end

local function sessionMatches(account)
  local saved = readJson(epicCredentialsPath(account))
  local session = readJson(fs.join(legendaryConfig, 'user.json'))
  return saved and session and type(saved.accountId) == 'string' and saved.accountId ~= ''
    and saved.accountId == session.account_id and type(session.refresh_token) == 'string'
    and session.refresh_token ~= ''
end

local function exchangeCode(account)
  local credentials, err = epicState(account)
  if not credentials then return nil, err end
  local response, value = request('GET', exchangeUrl, nil, {
    Authorization = 'Bearer ' .. credentials.accessToken,
    ['Epic-Account-ID'] = credentials.accountId or '',
    Accept = 'application/json',
  })
  if not response or tonumber(response.status) ~= 200 or not value or type(value.code) ~= 'string' then
    return nil, 'Epic could not provide a Legendary session.'
  end
  return value.code
end

local function hasInstalledPayload(game)
  if type(game) ~= 'table' or type(game.install_path) ~= 'string' or game.install_path == ''
    or not fs.is_directory(game.install_path) then return false end
  if type(game.executable) == 'string' and game.executable ~= '' then
    local executable = game.executable
    local target = executable
    if not executable:match('^%a:[/\\]') and not executable:match('^[/\\]') then
      target = fs.join(game.install_path, executable)
    end
    if fs.is_file(target) then return true end
  end
  return type(game.manifest_path) == 'string' and game.manifest_path ~= '' and fs.is_file(game.manifest_path)
end

local function installedGames()
  local path = fs.join(legendaryConfig, 'installed.json')
  if not fs.is_file(path) then return {} end
  local games = readJson(path)
  if not games then return nil, 'Could not read Legendary installation data.' end
  local valid = {}
  for name, game in pairs(games) do
    if hasInstalledPayload(game) then valid[name] = game end
  end
  return valid
end

local function localTitle(name)
  if not safeAppName(name) then return nil end
  local file = io.open(fs.join(legendaryConfig, 'metadata', name .. '.json'), 'rb')
  if not file then return nil end
  for line in file:lines() do
    local title = line:match('^  "app_title":%s*(.-),?$')
    if title then
      file:close()
      local ok, decoded = pcall(json.decode, title)
      if ok and type(decoded) == 'string' then return decoded end
      return nil
    end
  end
  file:close()
end

local function spawnStage(job, stage, executable, args, tag)
  return shared.spawnStage(root, job, stage, executable, args, tag, 'epic')
end

local querySize, stopSize = shared.sizeLookup(spawnStage, readTail, function(info, name)
  local manifest = info.manifest
  -- Epic can assign a separate identifier to the build's manifest.
  if type(manifest) == 'table' and type(info.game) == 'table' and info.game.app_name == name then
    return tonumber(manifest.disk_size)
  end
end)

local function startJob(account, action, appName, installPath)
  local ok, path, interrupted, complete = shared.prepareJob(store, account, action, appName, installPath)
  if not ok then return nil, path end
  if complete then return true end
  installPath = path
  if action == 'uninstall' and interrupted and not (readJson(fs.join(legendaryConfig,'installed.json')) or {})[appName] then
    local path=interrupted.partial_path
    local job={account=account,action=action,app_name=appName,state='running',progress=0}
    if not path then store.activeJob=job; job.state='done'; job.progress=100; return true end
    if not path:match('^%a:[/\\].+') or path:find('%.%.') then return nil,'Invalid game folder.' end
    local command="$ErrorActionPreference='Stop'; if(Test-Path -LiteralPath '"..path:gsub("'","''").."'){Remove-Item -LiteralPath '"..path:gsub("'","''").."' -Recurse -Force}"
    local ok,err=spawnStage(job,'game',fs.join(systemRoot,'System32','WindowsPowerShell','v1.0','powershell.exe'),{'-NoProfile','-NonInteractive','-Command',command},'remove-'..appName)
    if not ok then return nil,err end
    store.activeJob=job; return true
  end
  if action == 'update' then
    local installed = installedGames()
    local game = installed and installed[appName]
    local cached = updateCache[account]
    local version = game and game.version or 'unknown'
    local latest = cached and cached.versions[appName] or 'unknown'
    shared.logUpdate(store, appName .. ' installed=' .. tostring(version) .. ' cached remote=' .. tostring(latest))
  end
  local credentials = readJson(epicCredentialsPath(account))
  if not credentials or type(credentials.refreshToken) ~= 'string' or credentials.refreshToken == '' then
    return nil, 'Connect Epic in External accounts first.'
  end
  local executable, toolError = prepareLegendary()
  if not executable then return nil, toolError end
  local args
  if action == 'install' then
    local metadata=readJson(fs.join(legendaryConfig,'metadata',appName..'.json')) or {}
    local folder=metadata.metadata and metadata.metadata.customAttributes and metadata.metadata.customAttributes.FolderName
    folder=type(folder)=='table' and folder.value or appName
    if type(folder)~='string' or folder=='' or folder:find('[/\\:]') or folder=='.' or folder=='..' then return nil,'Invalid game download folder.' end
    args = { '--yes', 'install', appName, '--game-folder', folder }
    installPath = fs.join(installPath, folder)
    if type(installPath) == 'string' and installPath ~= '' then
      args[#args + 1] = '--base-path'; args[#args + 1] = installPath:match('^(.*)[/\\][^/\\]+$')
    end
  elseif action == 'update' then
    args = { '--yes', 'update', appName }
  elseif action == 'repair' then
    args = { '--yes', 'repair', appName }
  elseif action == 'uninstall' then
    args = { '--yes', 'uninstall', appName }
  elseif action == 'prepare' then
    args = { 'list-games', '--json' }
  else
    args = { '--yes', 'import', appName, installPath }
  end
  local job = { account = account, action = action, app_name = appName, executable = executable,
    args = args, state = 'running', progress = 0, partial_path = installPath }
  -- Only an existing, explicitly configured executable can bypass the bundled tool check.
  if executable == legendaryPath and legendaryPath ~= defaultLegendaryPath then
    local stage, stageArgs, stageName = 'game', job.args, 'job-' .. job.app_name
    if not sessionMatches(account) then
      local code, err = exchangeCode(account)
      if not code then return nil, err end
      stage, stageArgs, stageName = 'auth', { 'auth', '--token', code }, 'auth'
    end
    local started, err = spawnStage(job, stage, executable, stageArgs, stageName)
    if not started then return nil, err end
    store.activeJob = job
    return true
  end
  local started, err = spawnStage(job, 'verify', fs.join(systemRoot, 'System32', 'certutil.exe'),
    { '-hashfile', executable, 'SHA256' }, 'sha256')
  if not started then return nil, err end
  store.activeJob = job
  return true
end

local function advanceJob(job)
  if job.stage == 'verify' then
    local hash = readTail(job.log):lower():match('[^\r\n]+\r?\n(%x+)')
    if hash ~= legendarySha256 then
      if job.executable ~= legendaryPath then os.remove(job.executable) end
      return nil, 'Legendary failed its SHA-256 check.'
    end
    if job.executable ~= legendaryPath then
      local moved, err = os.rename(job.executable, legendaryPath)
      if not moved then return nil, err end
    end
    if not sessionMatches(job.account) then
      local code, err = exchangeCode(job.account)
      if not code then return nil, err end
      return spawnStage(job, 'auth', legendaryPath, { 'auth', '--token', code }, 'auth')
    end
  end
  if job.stage == 'auth' and not sessionMatches(job.account) then
    return nil, 'Legendary is signed in to a different Epic account.'
  end
  if job.action == 'prepare' and (job.stage == 'game' or fs.is_directory(fs.join(legendaryConfig, 'metadata'))) then
    job.state, job.progress = 'done', 100
    return true
  end
  if job.stage ~= 'game' then
    return spawnStage(job, 'game', legendaryPath, job.args, 'job-' .. job.app_name)
  end
  local installed, err = installedGames()
  if not installed then return nil, err end
  local game = installed[job.app_name]
  if job.action ~= 'repair' and (game ~= nil) ~= (job.action ~= 'uninstall') then
    return nil, 'Legendary did not confirm the requested change.'
  end
  if (job.action == 'update' or job.action == 'repair') and game then
    shared.logUpdate(store, job.app_name .. ' confirmed installed=' .. tostring(game.version or 'unknown'))
  end
  job.state, job.progress = 'done', 100
  job.install_path = game and game.install_path or ''
  return true
end

store = shared.newStore('Epic', root, safeAppName, launchScriptPath, epicLaunchScript, installedGames)
store.tools = 'Legendary'
store.settingsName = 'Epic Games'
store.settingsPath = epicSettingsPath
store.defaultInstallPath = defaultInstallPath
store.loadSettings = loadEpicSettings
store.startJob = startJob
store.advanceJob = advanceJob
-- Legendary reports verification by file count and downloads by percentage.
store.progressPattern = '[Pp]rogress:[^%%\r\n]-([%d.]+)%%'
function store.checkCloudTools()
  if not fs.is_file(legendaryPath) then return 'Legendary is unavailable.' end
end

function store.validCloudGame(game)
  return type(game)=='table'
end

local function storeAction(account, action, requestValue)
  if action == 'acquisition' then
    local name=requestValue.app_name
    if not safeAppName(name) then return {} end
    return listEpicGames(account,name) or {}
  elseif action == 'store-url' then
    return epicStoreURL(account,requestValue.app_name)
  elseif action == 'size' then
    local name = requestValue.app_name
    if not safeAppName(name) or not fs.is_file(legendaryPath) or not sessionMatches(account) then return {bytes=0} end
    return querySize(account, name, legendaryPath, {'info',name,'--json','--platform','Windows'})
  elseif action == 'library' then
    local games, installed = shared.library(account, listEpicGames, installedGames, localTitle)
    if not games then return { error = installed } end
    local cached=updateCache[account]
    if not cached or os.time()-cached.at>=1800 then
      local user=epicState(account)
      local response, assets
      if user then response,assets=request('GET','https://launcher-public-service-prod06.ol.epicgames.com/launcher/api/public/assets/Windows?label=Live',nil,{Authorization='Bearer '..user.accessToken,Accept='application/json'}) end
      cached={at=os.time(),versions={}}
      if response and tonumber(response.status)==200 and type(assets)=='table' then
        for _,asset in ipairs(assets) do cached.versions[asset.appName]=asset.buildVersion end
      end
      updateCache[account]=cached
    end
    for _,game in ipairs(games) do
      local installedGame=installed[game.app_name]
      local latest=cached.versions[game.app_name]
      game.update_available=installedGame and latest and installedGame.version~=latest or false
    end
    externalInstallPaths(games)
    return { games = games, needsPreparation = not fs.is_file(legendaryPath) or not sessionMatches(account)
      or not fs.is_directory(fs.join(legendaryConfig, 'metadata')) }
  elseif action == 'settings' then
    local saved = readJson(epicCredentialsPath(account))
    local settings = loadEpicSettings()
    return { connected = saved ~= nil and type(saved.refreshToken) == 'string' and saved.refreshToken ~= '',
      legendaryPath = legendaryPath, defaultInstallPath = defaultInstallPath,
      installPath = type(settings.installPath) == 'string' and settings.installPath ~= '' and settings.installPath or defaultInstallPath,
      autoAddNewGames = settings.autoAddNewGames == true }
  elseif action == 'launcher' then
    local executable = legendaryPath
    if not utils.write_file(launchScriptPath,epicLaunchScript) then return {error='Could not prepare the Epic launcher.'} end
    local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'
    return { executable = executable, powershell = fs.join(systemRoot,'System32','WindowsPowerShell','v1.0','powershell.exe'), conhost = fs.join(systemRoot, 'System32', 'conhost.exe'), script = launchScriptPath }
  elseif action == 'save-settings' then
    local path = tostring(requestValue.install_path or '')
    local executable = tostring(requestValue.legendary_path or '')
    if path == '' then path = defaultInstallPath end
    if not validFolder(path) then return { error = 'Invalid install folder.' } end
    if executable == '' then executable = defaultLegendaryPath end
    if not validFolder(executable) or (executable ~= defaultLegendaryPath and not fs.is_file(executable)) then
      return { error = 'Select an existing Legendary executable, or leave the default path.' }
    end
    local settings = loadEpicSettings()
    settings.installPath, settings.legendaryPath = path, executable
    if not writeJson(epicSettingsPath, settings) then return { error = 'Could not save Epic Games settings.' } end
    legendaryPath = executable
    return { ok = true, installPath = path, legendaryPath = legendaryPath }
  end
  return { error = 'Unknown Epic operation.' }
end

function EpicGamesRPC(payload)
  return shared.rpc(store, payload, storeAction)
end

function M.shutdown()
  stopInfo()
  shared.shutdown(store, stopSize)
end

-- BEGIN FRONTEND
local frontend = [==========[
startStoreLibrary({
  source: 'epic',
  globalName: 'PhalkEpicGames',
  rpcName: 'EpicGamesRPC',
  storageName: 'epicGames',
  storeName: 'Epic',
  collectionName: 'Epic Games',
  prepareName: 'Legendary',
  tools: 'Legendary',
  toolName: 'Legendary',
  executableKey: 'legendaryPath',
  libraryHelp: 'Use Steam native library buttons to install, play, and uninstall. Legendary runs in the background without opening a terminal window.'
});
]==========]
-- END FRONTEND

return M
