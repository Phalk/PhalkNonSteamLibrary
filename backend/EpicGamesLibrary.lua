-- Optional Epic Games integration. Keep all Epic library, Legendary, Steam shortcut,
-- and frontend behavior in this file so removing it disables the module cleanly.
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local config = require('phalk_config')

local M = {}
local process = require('bgm_process')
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
local defaultInstallPath = fs.join(legendaryHome, 'Games', 'Epic Games')
local epicSettingsPath = fs.join(root, 'settings.json')
local activeJob = nil
local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'

local function validAccount(value)
  return type(value) == 'string' and value:match('^%d+$') ~= nil and #value <= 20
end

local function epicCredentialsPath(account)
  return config.path('epic-' .. account .. '.json')
end

local function readJson(path)
  if not fs.is_file(path) then return nil end
  local raw = utils.read_file(path)
  if type(raw) ~= 'string' then return nil end
  local ok, value = pcall(json.decode, raw)
  return ok and type(value) == 'table' and value or nil
end

local function writeJson(path, value)
  local parent = path:match('^(.*)[/\\][^/\\]+$')
  if parent and not fs.is_directory(parent) then fs.create_directories(parent) end
  return utils.write_file(path, json.encode(value)) == true
end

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

local function encodeForm(value)
  return tostring(value or ''):gsub('([^%w%-%_%.%~])', function(c)
    return string.format('%%%02X', c:byte())
  end)
end

local function request(method, url, body, headers)
  local ok, http = pcall(require, 'http')
  if not ok then return nil, 'HTTP service unavailable' end
  local options = { method = method, timeout = 20, headers = headers or {} }
  if body then options.data = body end
  local called, response
  if type(http.request) == 'function' then called, response = pcall(http.request, url, options)
  elseif method == 'GET' and type(http.get) == 'function' then called, response = pcall(http.get, url, options)
  elseif method == 'POST' and type(http.post) == 'function' then called, response = pcall(http.post, url, options) end
  if not called or type(response) ~= 'table' then return nil, 'Request failed' end
  local decoded
  if type(response.body) == 'string' and #response.body < 16 * 1024 * 1024 then
    local parsed, value = pcall(json.decode, response.body)
    if parsed and type(value) == 'table' then decoded = value end
  end
  return response, decoded
end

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

local function listEpicGames(account)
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
      local title = record.title or metadata.title or metadata.displayName or metadata.name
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
        games[#games + 1] = { app_name = appName, title = displayTitle }
      end
    end
    local cursor = payload.responseMetadata and payload.responseMetadata.nextCursor
    if type(cursor) ~= 'string' or cursor == '' then break end
    url = libraryUrl .. '&cursor=' .. encodeForm(cursor)
  end
  table.sort(games, function(a, b) return a.title:lower() < b.title:lower() end)
  return games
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

local function isWindows()
  return (os.getenv('OS') or '') == 'Windows_NT'
end

local function ensureDirectories()
  if not fs.is_directory(root) then fs.create_directories(root) end
  local bin = fs.join(root, 'bin')
  if not fs.is_directory(bin) then fs.create_directories(bin) end
  if legendaryHome ~= '' and not fs.is_directory(legendaryConfig) then fs.create_directories(legendaryConfig) end
end

local function prepareLegendary()
  if not isWindows() then return nil, 'This Epic integration currently requires Windows.' end
  ensureDirectories()
  if fs.is_file(legendaryPath) then return legendaryPath end
  local ok, http = pcall(require, 'http')
  if not ok or type(http.download) ~= 'function' then return nil, 'The download service is unavailable.' end
  local url = 'https://github.com/legendary-gl/legendary/releases/download/' .. legendaryVersion .. '/legendary_windows_x64.exe'
  local partial = legendaryPath .. '.download'
  local called, response = pcall(http.download, url, partial, { timeout = 300 })
  if not called or type(response) ~= 'table' or tonumber(response.status) ~= 200 then
    os.remove(partial)
    return nil, 'Could not download Legendary.'
  end
  return partial
end

local function readTail(path, limit)
  limit = limit or 8192
  local file = io.open(path, 'rb')
  if not file then return '' end
  local size = file:seek('end') or 0
  file:seek('set', math.max(0, size - limit))
  local text = file:read(limit) or ''
  file:close()
  return text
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

local function safeAppName(name)
  return type(name) == 'string' and name:match('^[%w%._%-]+$') ~= nil and not name:find('..', 1, true)
end

-- Steam can lose the game after the intermediate console exits. Only use
-- processes recorded for the latest launch of this exact shortcut.
local function trackedProcesses(gameId, name)
  local log = fs.join(require('millennium').steam_path(), 'logs', 'gameprocess_log.txt')
  local tracked, launched = {}, false
  for line in readTail(log, 512 * 1024):gmatch('[^\r\n]+') do
    local stamp, id, pid, command = line:match('^%[([^%]]+)%] AppID (%d+) adding PID (%d+) as a tracked process(.*)$')
    if id == gameId then
      if command:lower():find('conhost.exe --headless ', 1, true) then
        tracked = {}
        launched = command:match(' launch "?([%w%._%-]+)"?"?$') == name
      elseif launched then
        tracked[pid] = stamp
      end
    else
      local ended, exited = line:match('AppID (%d+) no longer tracking PID (%d+)')
      if ended == gameId then tracked[exited] = nil end
    end
  end
  return tracked
end

local stopHandles = {}
local function stopGame(account, name, gameId)
  if not isWindows() or not safeAppName(name) or not validAccount(gameId) then
    return { error = 'Invalid Epic shortcut.' }
  end
  if stopHandles[name] then return { pending = true } end
  local id = math.floor(tonumber(gameId) / 4294967296)
  local path = fs.join(require('millennium').steam_path(), 'userdata', account, 'config', 'shortcuts.vdf')
  local verified = false
  for _, entry in ipairs(require('shortcuts').parse(path) or {}) do
    if tonumber(entry.appid) == id and (entry.launch_options or ''):match(' launch "?([%w%._%-]+)"?$') == name
        and entry.launch_options:lower():find('legendary.exe', 1, true) then
      verified = true
      break
    end
  end
  if not verified then return { error = 'Epic shortcut could not be verified.' } end
  local installed = installedGames()
  local game = installed and installed[name]
  if not game or not game.install_path or not game.executable then return { ok = true } end
  local target = fs.join(game.install_path, game.executable):gsub('/', '\\')
  local candidates = {}
  for pid, stamp in pairs(trackedProcesses(gameId, name)) do
    if stamp:match('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$') then
      candidates[#candidates+1] = "@{id=" .. pid .. ";at='" .. stamp .. "'}"
    end
  end
  if #candidates == 0 then return { ok = true } end
  -- Keep the process handle open through the identity check and termination.
  local script = "$ErrorActionPreference='Stop'; $target='" .. target:gsub("'", "''") .. "'; $items=@(" .. table.concat(candidates, ',') .. ');' ..
    [[Start-Sleep -Milliseconds 800
    foreach($item in $items) {
      $p=Get-Process -Id $item.id -ErrorAction SilentlyContinue
      if(!$p){continue}
      try {
        $null=$p.Handle
        if($p.Path -ine $target){continue}
        $time=[datetime]::ParseExact($item.at,'yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)
        if([math]::Abs(($p.StartTime-$time).TotalSeconds) -gt 5){continue}
        if(!$p.HasExited){$p.Kill()}
      } finally {$p.Dispose()}
    }]]
  local exe = fs.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  local handle, err = process.spawn(exe, {'-NoProfile', '-NonInteractive', '-Command', script}, fs.join(root, 'stop-' .. name .. '.log'))
  if not handle then return { error = err } end
  stopHandles[name] = handle
  return { ok = true, pending = true }
end

local function pollStop(name)
  local handle = stopHandles[name]
  if not handle then return { ok = true } end
  local success = process.poll(handle)
  if success == nil then return { pending = true } end
  stopHandles[name] = nil
  if not success then return { error = 'Could not stop the Epic game.' } end
  return { ok = true }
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
  local log = fs.join(root, tag .. '.log')
  local handle, err = process.spawn(executable, args, log)
  if not handle then return nil, err end
  job.stage, job.handle, job.log = stage, handle, log
  job.started = os.time()
  return true
end

local function validFolder(path)
  return type(path) == 'string' and #path <= 1024 and not path:find('[%z\r\n"]')
end

local function startJob(account, action, appName, installPath)
  if activeJob and activeJob.state == 'running' then return nil, 'Another Epic operation is already running.' end
  if not safeAppName(appName) then return nil, 'Invalid Epic game identifier.' end
  if action ~= 'install' and action ~= 'uninstall' and action ~= 'import' and action ~= 'prepare' then
    return nil, 'Unsupported Epic operation.'
  end
  if action == 'import' then
    if not validFolder(installPath) or installPath == '' then
      return nil, 'Enter the existing game folder to import.'
    end
    if not fs.is_directory(installPath) then return nil, 'That game folder does not exist.' end
  elseif action == 'install' then
    if type(installPath) ~= 'string' or installPath == '' then
      local settings = loadEpicSettings()
      installPath = type(settings.installPath) == 'string' and settings.installPath ~= '' and settings.installPath or defaultInstallPath
    end
    if not validFolder(installPath) then
      return nil, 'Invalid install folder.'
    end
  end
  if action == 'install' or action == 'uninstall' then
    local installed, err = installedGames()
    if not installed then return nil, err end
    local game = installed[appName]
    if action == 'uninstall' and not game then return nil, 'This game is not installed through Legendary.' end
    if action == 'install' and game and game.install_path and fs.is_directory(game.install_path) then
      activeJob = { account = account, action = action, app_name = appName,
        state = 'done', progress = 100, install_path = game.install_path }
      return true
    end
  end
  local credentials = readJson(epicCredentialsPath(account))
  if not credentials or type(credentials.refreshToken) ~= 'string' or credentials.refreshToken == '' then
    return nil, 'Connect Epic in External accounts first.'
  end
  local executable, toolError = prepareLegendary()
  if not executable then return nil, toolError end
  local args
  if action == 'install' then
    args = { '--yes', 'install', appName }
    if type(installPath) == 'string' and installPath ~= '' then
      args[#args + 1] = '--base-path'; args[#args + 1] = installPath
    end
  elseif action == 'uninstall' then
    args = { '--yes', 'uninstall', appName }
  elseif action == 'prepare' then
    args = { 'list-games', '--json' }
  else
    args = { '--yes', 'import', appName, installPath }
  end
  local job = { account = account, action = action, app_name = appName, executable = executable,
    args = args, state = 'running', progress = 0 }
  if executable ~= defaultLegendaryPath then
    local stage, stageArgs, stageName = 'game', job.args, 'job-' .. job.app_name
    if not sessionMatches(account) then
      local code, err = exchangeCode(account)
      if not code then return nil, err end
      stage, stageArgs, stageName = 'auth', { 'auth', '--token', code }, 'auth'
    end
    local started, err = spawnStage(job, stage, executable, stageArgs, stageName)
    if not started then return nil, err end
    activeJob = job
    return true
  end
  local started, err = spawnStage(job, 'verify', fs.join(systemRoot, 'System32', 'certutil.exe'),
    { '-hashfile', executable, 'SHA256' }, 'sha256')
  if not started then return nil, err end
  activeJob = job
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
  if (game ~= nil) ~= (job.action ~= 'uninstall') then
    return nil, 'Legendary did not confirm the requested change.'
  end
  job.state, job.progress = 'done', 100
  job.install_path = game and game.install_path or ''
  return true
end

local function pollJob()
  local job = activeJob
  if not job or job.state ~= 'running' then return job end
  local done, code = process.poll(job.handle)
  if done == nil then
    if job.stage == 'game' then
      for percent in readTail(job.log):gmatch('Progress:%s*([%d.]+)%%') do
        job.progress = math.min(100, tonumber(percent) or job.progress)
      end
    elseif os.time() - job.started > 90 then
      process.terminate(job.handle)
      job.handle, job.state, job.error = nil, 'error', 'Legendary preparation timed out.'
    end
    return job
  end
  -- poll closes the handle on exit. Never poll it again, even if the next stage fails.
  job.handle = nil
  local ok, advanced, err = true, false, 'Legendary exited with code ' .. tostring(code) .. '.'
  if done then ok, advanced, err = pcall(advanceJob, job) end
  if not ok or not advanced then
    job.state, job.exit_code = 'error', code
    job.error = ok and (err or 'Could not start Legendary.') or tostring(advanced)
  end
  return job
end

local function publicJob(job)
  if not job then return nil end
  return { action = job.action, app_name = job.app_name, state = job.state,
    progress = job.progress or 0, error = job.error, exit_code = job.exit_code,
    stage = job.stage, install_path = job.install_path }
end

function EpicGamesRPC(payload)
  if type(payload) ~= 'string' or #payload > 16384 then return json.encode({ error = 'Invalid request.' }) end
  local ok, requestValue = pcall(json.decode, payload)
  if not ok or type(requestValue) ~= 'table' then return json.encode({ error = 'Invalid request.' }) end
  local success, result = pcall(function()
    local account = tostring(requestValue.account or '')
    if not validAccount(account) then return { error = 'Invalid Steam account.' } end
    local action = requestValue.action
    if activeJob and activeJob.account ~= account then
      if activeJob.state == 'running' then return { error = 'Another account has an active Epic operation.' } end
      activeJob = nil
    end
    if action == 'stop' then
      return stopGame(account, requestValue.app_name, requestValue.game_id)
    elseif action == 'poll-stop' then
      return pollStop(requestValue.app_name)
    elseif action == 'installed' then
      local installed, err = installedGames()
      if not installed then return { error = err } end
      local paths = {}
      for name, game in pairs(installed) do
        if type(game) == 'table' then paths[name] = game.install_path end
      end
      return { paths = paths }
    elseif action == 'library' then
      local games, err = listEpicGames(account)
      if not games then return { error = err } end
      local installed, installedError = installedGames()
      if not installed then return { error = installedError } end
      for _, game in ipairs(games) do
        if game.title == game.app_name then game.title = localTitle(game.app_name) or game.title end
        local localGame = installed[game.app_name]
        game.installed = localGame ~= nil and fs.is_directory(localGame.install_path or '')
        game.install_path = localGame and localGame.install_path or ''
      end
      externalInstallPaths(games)
      return { games = games, needsPreparation = not fs.is_file(legendaryPath) or not sessionMatches(account)
        or not fs.is_directory(fs.join(legendaryConfig, 'metadata')) }
    elseif action == 'start' then
      local started, err = startJob(account, tostring(requestValue.operation or ''), requestValue.app_name, requestValue.install_path)
      if not started then return { error = err } end
      return { ok = true, job = publicJob(activeJob) }
    elseif action == 'poll' then
      return { job = publicJob(pollJob()) }
    elseif action == 'cancel' then
      local job = activeJob
      if job and job.state == 'running' and job.handle then
        process.terminate(job.handle)
        job.handle = nil; job.state = 'cancelled'
      end
      return { job = publicJob(job) }
    elseif action == 'settings' then
      local saved = readJson(epicCredentialsPath(account))
      local settings = loadEpicSettings()
      return { connected = saved ~= nil and type(saved.refreshToken) == 'string' and saved.refreshToken ~= '',
        legendaryPath = legendaryPath, defaultInstallPath = defaultInstallPath,
        installPath = type(settings.installPath) == 'string' and settings.installPath ~= '' and settings.installPath or defaultInstallPath,
        autoAddNewGames = settings.autoAddNewGames == true }
    elseif action == 'launcher' then
      local executable = legendaryPath
      local steamPath = require('millennium').steam_path()
      local icon = fs.join(steamPath, 'millennium', 'plugins', 'PhalkNonSteamLibrary', 'backend', 'assets', 'epic-games.png')
      local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'
      return { executable = executable, conhost = fs.join(systemRoot, 'System32', 'conhost.exe'), icon = icon }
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
    elseif action == 'set-auto-add' then
      if type(requestValue.enabled) ~= 'boolean' then return { error = 'Invalid Auto-add new games setting.' } end
      local settings = loadEpicSettings()
      settings.autoAddNewGames = requestValue.enabled
      if not writeJson(epicSettingsPath, settings) then return { error = 'Could not save Epic Games settings.' } end
      return { ok = true, autoAddNewGames = settings.autoAddNewGames }
    end
    return { error = 'Unknown Epic operation.' }
  end)
  return json.encode(success and result or { error = tostring(result) })
end

function M.shutdown()
  for _, handle in pairs(stopHandles) do
    if process.poll(handle) == nil then pcall(process.terminate, handle) end
  end
  stopHandles = {}
  if activeJob and activeJob.handle then
    pcall(process.terminate, activeJob.handle)
    activeJob.handle, activeJob.state = nil, 'cancelled'
  end
end

-- BEGIN FRONTEND
local frontend = [==========[
(() => {
  window.PhalkEpicGames?.onDismount?.();
  const storageKey='PhalkNonSteamLibrary.epicGames.shortcuts.v1';
  const installPathKey='PhalkNonSteamLibrary.epicGames.installPath.v1';
  const api=window.MILLENNIUM_API;
  const appIds=new Map();
  let games=[], defaultInstallPath='', configuredInstallPath='', autoAddNewGamesEnabled=false, stopped=false, patchUndo=[], statusTimer, menuTimer, settingsTimer, startTimer, autoAddLoadTimer, autoAddTimer, lastJob, settingsSection, addAllRunning=false, autoAddRunning=false;
  try { for(const [name,id] of Object.entries(JSON.parse(localStorage.getItem(storageKey)||'{}'))) appIds.set(name,Number(id)>>>0); } catch {}
  const accountId=()=>String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
  function rpc(action,extra={}) {
    const client=typeof Millennium!=='undefined'?Millennium:(window.Millennium||api?.Millennium);
    if(!client?.callServerMethod) throw Error('Millennium backend RPC is unavailable.');
    return Promise.resolve(client.callServerMethod('PhalkNonSteamLibrary','EpicGamesRPC',{payload:JSON.stringify({account:accountId(),action,...extra})})).then(value=>{
      if(value&&typeof value==='object'&&'returnValue'in value)value=value.returnValue;
      if(typeof value==='string'){try{value=JSON.parse(value);if(typeof value==='string')value=JSON.parse(value);}catch{}}
      return value;
    });
  }
  function saveIds(){try{localStorage.setItem(storageKey,JSON.stringify(Object.fromEntries(appIds)));}catch{}}
  function savedInstallPath(){try{return String(localStorage.getItem(installPathKey)||configuredInstallPath||defaultInstallPath).trim();}catch{return configuredInstallPath||defaultInstallPath;}}
  const installedPaths = new Map();
  const jobListeners = new Set();
  function byId(id){id=Number(id)>>>0;for(const [name,appId] of appIds)if(appId===id)return games.find(game=>game.app_name===name)||{app_name:name,title:name,installed:installedPaths.has(name),install_path:installedPaths.get(name)||''};}
  function installState(id){id=Number(id)>>>0;for(const [name,appId] of appIds)if(appId===id)return installedPaths.has(name)||games.find(game=>game.app_name===name)?.installed===true;}
  function readShortcut(appId){
    return new Promise(resolve=>{
      let settled=false,registration;
      const finish=details=>{if(settled)return;settled=true;clearTimeout(timer);queueMicrotask(()=>registration?.unregister?.());resolve(details);};
      const timer=setTimeout(()=>finish(undefined),2500);
      try{registration=window.SteamClient?.Apps?.RegisterForAppDetails?.(appId,details=>finish(details));}catch{finish(undefined);}
    });
  }
  async function discoverShortcuts(force=false){
    if(!games.length)return;
    if(!force&&appIds.size)return;
    const candidates=(window.appStore?.allApps||[]).map(app=>Number(app.appid)>>>0).filter(id=>id>=0x80000000);
    const gameNames=new Set(games.map(game=>game.app_name));
    for(let start=0;start<candidates.length;start+=20){
      const batch=candidates.slice(start,start+20),details=await Promise.all(batch.map(readShortcut));
      batch.forEach((id,index)=>{
        const item=details[index];
        const exe=String(item?.strShortcutExe||'').replace(/"/g,'').toLowerCase();
        const args=String(item?.strShortcutLaunchOptions||item?.strLaunchOptions||'');
        if(!/(^|[\\/])conhost\.exe$/i.test(exe)||!args.includes('--headless')||!args.toLowerCase().includes('legendary.exe'))return;
        for(const name of gameNames){
          if(new RegExp(`(?:^|\\s)launch\\s+"?${name}"?(?:\\s|$)`,'i').test(args)){appIds.set(name,id);break;}
        }
      });
    }
    saveIds();
  }
  const epicStatus=new WeakMap();
  function syncOverview(overview){
    const game=byId(overview?.appid);
    if(!game)return;
    const job=lastJob?.app_name===game.app_name&&lastJob.state==='running'?lastJob:null;
    const local=overview.local_per_client_data;
    const clients=Array.isArray(overview.per_client_data)?overview.per_client_data:[];
    const data=local||clients.find(client=>overview.BIsPerClientDataLocal?.(client));
    if(!data)return;
    const previous=epicStatus.get(data);
    const owned=previous!==undefined&&previous===data.display_status;
    // Steam owns running, launching, streaming and stopping states.
    if(!owned&&data.display_status!=null&&![8,9,11].includes(data.display_status)){
      epicStatus.delete(data);
      return;
    }
    if(!job&&game.installed){
      if(owned||data.display_status===9){
        data.display_status=11;
        data.status_percentage=0;
      }
      if(data.installed===false)data.installed=true;
      epicStatus.delete(data);
      return;
    }
    const display=job?(job.action==='uninstall'?2:7):9;
    data.installed=job?.action==='uninstall'&&game.installed;
    data.display_status=display;
    data.status_percentage=job?.progress||0;
    epicStatus.set(data,display);
    if(!data.installed)overview.size_on_disk=undefined;
  }
  function refreshSteam(){
    const collection=window.collectionStore;
    if(collection&&typeof collection.OnAppOverviewChange==='function'&&api?.beforePatch&&!collection.__phalkEpicGamesPatched){
      const undo=api.beforePatch(collection,'OnAppOverviewChange',args=>{
        const apps=args?.[0];
        if(Array.isArray(apps))queueMicrotask(()=>{for(const app of apps)syncOverview(app);});
      });
      collection.__phalkEpicGamesPatched=true;patchUndo.push(()=>{undo?.();delete collection.__phalkEpicGamesPatched;});
    }
    for(const id of appIds.values())syncOverview(window.appStore?.GetAppOverviewByAppID?.(id));
  }
  async function stopAfterSteam(name,gameId){
    let result=await rpc('stop',{app_name:name,game_id:gameId});
    while(result?.pending&&!stopped){
      await new Promise(resolve=>setTimeout(resolve,500));
      result=await rpc('poll-stop',{app_name:name});
    }
    if(result?.error)throw Error(result.error);
  }
  function patchInstallActions(){
    const installs=window.SteamClient?.Installs,downloads=window.SteamClient?.Downloads;
    function replace(target,key,callback){
      if(!target||typeof target[key]!=='function')return;
      const original=target[key];
      function wrapped(...args){return callback.call(this,original,args);}
      target[key]=wrapped;patchUndo.push(()=>{if(target[key]===wrapped)target[key]=original;});
    }
    function stopShortcut(original,args){
      const result=original.apply(this,args);
      const gameId=String(args[0]);
      if(!/^\d{1,20}$/.test(gameId))return result;
      const id=Number(BigInt(gameId)>>32n);
      const game=byId(id);
      if(game?.installed&&String(window.appStore?.GetAppOverviewByAppID?.(id)?.GetGameID?.())===gameId){
        stopAfterSteam(game.app_name,gameId).catch(reportError);
      }
      return result;
    }
    replace(window.SteamClient?.Apps,'TerminateApp',stopShortcut);
    replace(window.SteamClient?.Apps,'CancelLaunch',stopShortcut);
    replace(installs,'OpenInstallWizard',(original,args)=>{
      const ids=Array.isArray(args[0])?args[0]:[args[0]],ours=ids.filter(id=>byId(id)),theirs=ids.filter(id=>!byId(id));
      if(!ours.length)return original.apply(installs,args);
      if(theirs.length)original.call(installs,theirs,...args.slice(1));
      for(const id of ours) startOperation('install',byId(id)).catch(reportError);
    });
    replace(installs,'OpenUninstallWizard',(original,args)=>{
      const ids=Array.isArray(args[0])?args[0]:[args[0]],ours=ids.filter(id=>byId(id)),theirs=ids.filter(id=>!byId(id));
      if(!ours.length)return original.apply(installs,args);
      if(theirs.length)original.call(installs,theirs,...args.slice(1));
      for(const id of ours){
        const game=byId(id);
        if(game?.installed)startOperation('uninstall',game).catch(reportError);
      }
    });
    replace(downloads,'ResumeAppUpdate',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      startOperation('install',game).catch(reportError);
    });
    replace(downloads,'RemoveFromDownloadList',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      if(lastJob?.app_name===game.app_name)cancelJob().catch(reportError);
    });
  }
  const menuPatches=new Map();
  function restoreMenu(menu,record){
    if(menu.BuildManageSubmenu===record.wrapped)menu.BuildManageSubmenu=record.original;
  }
  function menuItemType(fiber){
    const stack=fiber?.child?[fiber.child]:[];
    while(stack.length){
      const node=stack.pop(),props=node.memoizedProps;
      if(typeof node.type!=='string'&&node.type&&typeof props?.onSelected==='function'&&props.children!=null)return node.type;
      if(node.child)stack.push(node.child);
      if(node.sibling)stack.push(node.sibling);
    }
  }
  function menuDocuments(){
    const docs=new Set([document]);
    for(const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[]){
      if(entry.BrowserWindow?.document)docs.add(entry.BrowserWindow.document);
    }
    for(const popup of window.g_PopupManager?.GetPopups?.()||[]){
      if(popup.window?.document)docs.add(popup.window.document);
    }
    return docs;
  }
  function hasUninstall(children){
    return Array.isArray(children)&&children.some(child=>child?.key==='Uninstall'||hasUninstall(child?.props?.children));
  }
  function hasImportExisting(children){
    return Array.isArray(children)&&children.some(child=>child?.key==='ImportExistingInstall'||hasImportExisting(child?.props?.children));
  }
  function contextMenus(){
    const React=window.SP_REACT;
    if(!React?.createElement||!React.cloneElement)return;
    const visited=new Set(),active=new Set();
    for(const doc of menuDocuments()){
      for(const element of doc.querySelectorAll('div')){
        const key=Object.keys(element).find(name=>name.startsWith('__reactFiber$'));
        for(let fiber=key&&element[key];fiber&&!visited.has(fiber);fiber=fiber.return){
          visited.add(fiber);
          const menu=fiber.stateNode;
          if(typeof menu?.BuildManageSubmenu!=='function'||typeof menu.GetOnSelectFunctionForAppActions!=='function'||
             typeof menu.GetTargetApps!=='function'||typeof menu.forceUpdate!=='function')continue;
          const targets=menu.GetTargetApps();
          if(targets?.length!==1||!byId(targets[0]?.appid))continue;
          active.add(menu);
          if(menuPatches.has(menu))continue;
          const Item=api?.MenuItem||menuItemType(fiber);
          if(!Item)continue;
          const original=menu.BuildManageSubmenu;
          function wrapped(apps,client,...rest){
            const group=original.call(this,apps,client,...rest);
            const game=apps?.length===1&&byId(apps[0]?.appid);
            if(!game||!group?.props)return group;
            const children=React.Children.toArray(group.props.children);
            if(game.installed){
              if(hasUninstall(children))return group;
              // Steam confirms the action before calling OpenUninstallWizard.
              const onSelected=this.GetOnSelectFunctionForAppActions('Uninstall',apps,client);
              const item=React.createElement(Item,{key:'Uninstall',onSelected},'Uninstall');
              return React.cloneElement(group,undefined,...children,item);
            }
            if(hasImportExisting(children))return group;
            const onSelected=()=>{
              const path=String(game.external_install_path||window.prompt(`Existing install folder for ${game.title}:`,'')||'').trim();
              if(path)startOperation('import',game,path).catch(reportError);
            };
            const item=React.createElement(Item,{key:'ImportExistingInstall',onSelected},'Import Existing Install');
            return React.cloneElement(group,undefined,...children,item);
          }
          menu.BuildManageSubmenu=wrapped;
          menuPatches.set(menu,{original,wrapped});
          menu.forceUpdate();
        }
      }
    }
    for(const [menu,record] of menuPatches){
      if(active.has(menu))continue;
      restoreMenu(menu,record);
      menuPatches.delete(menu);
    }
  }
  function watchContextMenus(){
    if(stopped)return;
    if(appIds.size||menuPatches.size){
      try{contextMenus();}catch(error){console.warn('[Phalk Epic Games] context menu',error);}
    }
    menuTimer=setTimeout(watchContextMenus,350);
  }
  async function reload(prepare=false){
    let data=await rpc('library');if(data?.error)throw Error(data.error);
    if(prepare&&data?.needsPreparation){
      await startOperation('prepare',{app_name:'Legendary'});
      while(!stopped&&lastJob?.state==='running')await new Promise(resolve=>setTimeout(resolve,300));
      if(stopped||lastJob?.state!=='done')throw Error(lastJob?.error||'Legendary preparation cancelled.');
      data=await rpc('library');
      if(data?.error||data?.needsPreparation)throw Error(data?.error||'Legendary preparation failed.');
    }
    games=Array.isArray(data?.games)?data.games:[];
    installedPaths.clear();
    for(const game of games)if(game.installed)installedPaths.set(game.app_name,game.install_path);
    await discoverShortcuts();

    refreshSteam();return games;
  }
  function waitForShortcut(id,timeout=1500){
    const until=Date.now()+timeout;
    return new Promise(resolve=>{const check=()=>{if(window.appStore?.GetAppOverviewByAppID?.(id)||Date.now()>=until)return resolve();setTimeout(check,50);};check();});
  }
  function isDefaultConhostIcon(icon,conhost){
    const value=String(icon||'').trim().replace(/^"|"$/g,'').split(',')[0].replace(/\//g,'\\').toLowerCase();
    // Steam can omit strShortcutIcon from app details even when a custom icon
    // exists. Treat an empty field as unknown and preserve the current icon.
    if(!value)return false;
    const expected=String(conhost||'').replace(/\//g,'\\').toLowerCase();
    return value===expected||value.endsWith('\\conhost.exe');
  }
  async function updateShortcut(id,game,launch,isNew=false){
    const apps=window.SteamClient?.Apps;if(!apps)return;
    await waitForShortcut(id);
    const conhost=String(launch.conhost||'').replace(/\//g,'\\');
    const legendaryExe=String(launch.executable||'').replace(/\//g,'\\');
    const args='--headless "'+legendaryExe+'" launch "'+game.app_name+'"';
    apps.SetShortcutName?.(id,game.title);
    if(conhost)apps.SetShortcutExe?.(id,conhost);
    apps.SetShortcutStartDir?.(id,game.installed?game.install_path||'':'');
    apps.SetShortcutLaunchOptions?.(id,args);
    if(launch.icon&&typeof apps.SetShortcutIcon==='function'){
      if(isNew){
        await apps.SetShortcutIcon(id,String(launch.icon));
      }else{
        const details=await readShortcut(id);
        if(details&&isDefaultConhostIcon(details.strShortcutIcon,conhost))await apps.SetShortcutIcon(id,String(launch.icon));
      }
    }
  }
  async function addAll(){
    if(addAllRunning)throw Error('Epic library synchronization is already running.');
    addAllRunning=true;
    try{
      const list=await reload(true);
      const currentCollection=window.collectionStore?.userCollections?.find(item=>item.displayName==='Epic Games');
      if(currentCollection&&!currentCollection.AsDragDropCollection?.())throw Error('A collection named Epic Games already exists and cannot be edited. Rename it or choose a normal collection.');
      const launch=await rpc('launcher');if(launch?.error)throw Error(launch.error);
      const apps=window.SteamClient?.Apps;if(!apps?.AddShortcut)throw Error('Steam shortcut creation is unavailable.');
      const conhost=String(launch.conhost).replace(/\//g,'\\');
      let added=0;
      for(const game of list){
        if(appIds.has(game.app_name)){
          const existingId=appIds.get(game.app_name);
          if(window.appStore?.GetAppOverviewByAppID?.(existingId)){
            await updateShortcut(existingId,game,launch);
            continue;
          }
        }
        appIds.delete(game.app_name);
        const id=await apps.AddShortcut(game.title,conhost,'','');
        const normalized=Number(id)>>>0;if(!normalized)continue;
        appIds.set(game.app_name,normalized);
        await updateShortcut(normalized,game,launch,true);
        added++;
      }
      saveIds();
      await addToCollection([...appIds.values()]);
      refreshSteam();
      return added;
    }finally{addAllRunning=false;}
  }
  const autoAddIntervalMs=5*60*1000;
  function scheduleAutoAdd(delay=autoAddIntervalMs){
    clearTimeout(autoAddTimer);
    if(stopped||!autoAddNewGamesEnabled)return;
    autoAddTimer=setTimeout(async()=>{await checkForNewGames();scheduleAutoAdd(autoAddIntervalMs);},delay);
  }
  async function checkForNewGames(){
    if(stopped||!autoAddNewGamesEnabled||autoAddRunning||addAllRunning||starting||lastJob?.state==='running')return;
    autoAddRunning=true;
    try{await addAll();}catch(error){reportError(error);}finally{autoAddRunning=false;}
  }
  async function loadAutoAddPreference(){
    if(stopped)return;
    if(!accountId()){autoAddLoadTimer=setTimeout(loadAutoAddPreference,1000);return;}
    try{
      const value=await rpc('settings');
      if(value?.error)throw Error(value.error);
      autoAddNewGamesEnabled=value?.autoAddNewGames===true;
      if(autoAddNewGamesEnabled)scheduleAutoAdd(0);
    }catch{autoAddLoadTimer=setTimeout(loadAutoAddPreference,5000);}
  }
  async function saveAutoAddPreference(enabled){
    const value=await rpc('set-auto-add',{enabled:enabled===true});
    if(value?.error)throw Error(value.error);
    autoAddNewGamesEnabled=value?.autoAddNewGames===true;
    if(autoAddNewGamesEnabled)scheduleAutoAdd(0);
    else clearTimeout(autoAddTimer);
    return autoAddNewGamesEnabled;
  }
  async function addToCollection(ids){
    const collection=window.collectionStore;if(!collection||!ids.length)return;
    const wanted=new Set(ids.map(id=>Number(id)>>>0));
    const apps=(window.appStore?.allApps||[]).filter(app=>wanted.has(Number(app.appid)>>>0));
    if(!apps.length)return;
    const existing=collection.userCollections?.find(item=>item.displayName==='Epic Games');
    if(!existing){await collection.NewUnsavedCollection('Epic Games',undefined,apps).Save();return;}
    const editable=existing.AsDragDropCollection?.();if(!editable)return;
    const present=new Set((existing.allApps||[]).map(app=>Number(app.appid)>>>0));
    const missing=apps.filter(app=>!present.has(Number(app.appid)>>>0));
    if(missing.length){editable.AddApps(missing);await existing.Save();}
  }
  async function removeAll(){
    const collections=window.collectionStore?.userCollections||[];
    const collection=Array.from(collections).find(item=>(item.displayName||item.m_strName||item.name)==='Epic Games');
    const ids=new Set([...appIds.values()].map(id=>Number(id)>>>0));
    for(const app of collection?.allApps||collection?.visibleApps||[]){const id=Number(typeof app==='number'?app:app.appid)>>>0;if(id>=0x80000000)ids.add(id);}
    const count=ids.size;
    if(!count)return 0;
    const apps=window.SteamClient?.Apps;if(typeof apps?.RemoveShortcut!=='function')throw Error('Steam shortcut removal is unavailable.');
    let removed=0;
    for(const id of ids){await Promise.resolve(apps.RemoveShortcut(id));removed++;if(removed%25===0)await new Promise(resolve=>setTimeout(resolve,50));}
    appIds.clear();saveIds();refreshSteam();
    return removed;
  }
  let starting=false;
  function reportError(error){
    console.warn('[Phalk Epic Games]',error);
    for(const listener of jobListeners)listener(error.message||String(error));
  }
  function publishJob(job){
    if(stopped||!job)return;
    lastJob=job;
    const name=job.app_name;
    const game=games.find(row=>row.app_name===name);
    if(job.state==='done'&&job.action!=='prepare'){
      if(job.install_path)installedPaths.set(name,job.install_path);
      else installedPaths.delete(name);
      if(game){
        game.installed=installedPaths.has(name);
        game.install_path=job.install_path||'';
      }
      const id=appIds.get(name);
      if(id!==undefined){
        try{
          Promise.resolve(window.SteamClient?.Apps?.SetShortcutStartDir?.(id,job.install_path||'')).catch(reportError);
        }catch(error){reportError(error);}
      }
    }
    refreshSteam();
    const message=job.error||[game?.title||name,job.action,job.stage,job.state,
      job.state==='running'?job.progress+'%':''].filter(Boolean).join(' ? ');
    for(const listener of jobListeners)listener(message);
    clearTimeout(statusTimer);
    if(job.state==='running')statusTimer=setTimeout(installStatusPoll,job.stage==='game'?1500:300);
  }
  async function installStatusPoll(){
    if(stopped||lastJob?.state!=='running')return;
    const current=lastJob;
    try{
      const result=await rpc('poll');
      if(lastJob!==current)return;
      if(result?.error||!result?.job)throw Error(result?.error||'Epic operation unavailable.');
      publishJob(result.job);
    }catch(error){
      reportError(error);
      if(!stopped&&lastJob===current)statusTimer=setTimeout(installStatusPoll,4000);
    }
  }
  async function cancelJob(){
    const result=await rpc('cancel');
    if(result?.error)throw Error(result.error);
    publishJob(result?.job);
  }
  async function startOperation(operation,game,path){
    if(starting||lastJob?.state==='running')throw Error('Another Epic operation is already running.');
    starting=true;
    try{
      const result=await rpc('start',{operation,app_name:game.app_name,
        install_path:operation==='install'?savedInstallPath():path});
      if(result?.error||!result?.job)throw Error(result?.error||'Could not start Legendary.');
      publishJob(result.job);
    }finally{starting=false;}
  }
  function registerSettings(){
    if(settingsSection)return;
    const React=window.SP_REACT;if(!React?.createElement)return;
    const h=React.createElement;
    function Panel(){
      const [path,setPath]=React.useState(''),[legendaryExe,setLegendaryExe]=React.useState(''),[connected,setConnected]=React.useState(false),[autoAdd,setAutoAdd]=React.useState(false),[busy,setBusy]=React.useState(false),[message,setMessage]=React.useState(''),[confirmRemove,setConfirmRemove]=React.useState(false);
      const ui=window.PhalkNonSteamLibrary?.useSettingsUI?.(React)||window.PhalkNonSteamLibrary?.createSettingsUI?.(React)||{};
      React.useEffect(()=>{
        const update=message=>setMessage(message);
        jobListeners.add(update);
        if(lastJob?.state==='running')update(lastJob.app_name+' ? '+lastJob.progress+'%');
        return ()=>jobListeners.delete(update);
      },[]);
      React.useEffect(()=>{let active=true;rpc('settings').then(value=>{if(active){defaultInstallPath=String(value?.defaultInstallPath||'');configuredInstallPath=String(value?.installPath||'');autoAddNewGamesEnabled=value?.autoAddNewGames===true;if(autoAddNewGamesEnabled)scheduleAutoAdd(0);setPath(savedInstallPath());setLegendaryExe(String(value?.legendaryPath||''));setConnected(value?.connected===true);setAutoAdd(autoAddNewGamesEnabled);setMessage(value?.connected?'Epic account connected.':'Connect Epic in External accounts first.');}}).catch(error=>{if(active)setMessage(error.message||String(error));});reload().catch(error=>{if(active)setMessage(error.message||String(error));});return()=>{active=false;};},[]);
      async function refresh(){setBusy(true);setMessage('Loading the Epic library and installed games...');try{const data=await reload();setMessage(`${data.length} game(s) found.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      async function save(){setBusy(true);try{const value=path.trim()||defaultInstallPath,exe=legendaryExe.trim();if(!value||value.length>1024||/[\r\n\0"]/.test(value))throw Error('Invalid install folder.');if(exe.length>1024||/[\r\n\0"]/.test(exe))throw Error('Invalid Legendary executable path.');const result=await rpc('save-settings',{install_path:value,legendary_path:exe});if(result?.error)throw Error(result.error);localStorage.setItem(installPathKey,value);configuredInstallPath=value;setPath(value);setLegendaryExe(result?.legendaryPath||exe);const launch=await rpc('launcher');const apps=window.SteamClient?.Apps;if(!launch?.error)for(const [name,id] of appIds){if(!window.appStore?.GetAppOverviewByAppID?.(id))continue;apps?.SetShortcutLaunchOptions?.(id,'--headless "'+String(launch.executable||'').replace(/\//g,'\\')+'" launch "'+name+'"');}setMessage('Epic Games settings saved.');}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      async function toggleAutoAdd(value){setAutoAdd(value);try{const enabled=await saveAutoAddPreference(value);setAutoAdd(enabled);setMessage(enabled?'Auto-add new games is enabled. New games are checked every five minutes.':'Auto-add new games is disabled.');}catch(error){setAutoAdd(!value);setMessage(error.message||String(error));}}
      async function confirmRemoveAll(){setBusy(true);try{const count=await removeAll();setConfirmRemove(false);setMessage(`${count||0} Epic shortcut(s) removed. Installed game files were not changed.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      return h('div',{style:window.PhalkNonSteamLibrary?.formStyles?.page},
        ui.section?.('Epic Library',ui.status?.('Use Steam native library buttons to install, play, and uninstall. Legendary runs in the background without opening a terminal window.'),
          ui.button?.(busy?'Please wait...':'Refresh library',{disabled:busy||!connected,onClick:refresh}),
          ui.button?.('Add all',{primary:true,disabled:busy||!connected,onClick:async()=>{setBusy(true);try{const n=await addAll();setMessage(`${n} game(s) added to the Epic Games collection.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}}),
          ui.button?.('Remove all',{disabled:busy,onClick:()=>setConfirmRemove(true)}),
          ui.toggle?.('Auto-add new games',autoAdd,toggleAutoAdd,{disabled:busy||!connected}),
          confirmRemove?h('div',{style:{display:'flex',alignItems:'center',gap:'10px',flexWrap:'wrap'}},ui.status?.('Remove Epic shortcuts from Steam? Installed files will remain on disk.'),ui.button?.('Confirm removal',{primary:true,disabled:busy,onClick:confirmRemoveAll}),ui.button?.('Cancel',{disabled:busy,onClick:()=>setConfirmRemove(false)})):null,
          lastJob?.state==='running'?ui.button?.('Cancel operation',{onClick:()=>cancelJob().catch(reportError)}):null,
          ui.status?.(message,{role:'status','aria-live':'polite'})),
        ui.section?.('Installation',ui.text?.('Base folder for new installs',path,setPath,{placeholder:'Example: D:\\Games\\Epic'}),
          ui.text?.('Legendary executable',legendaryExe,setLegendaryExe,{placeholder:'Default Legendary executable path'}),
          ui.button?.('Save settings',{disabled:busy,onClick:save}),
          ui.status?.('Legendary downloads automatically when first needed. Use Import Existing Install from an uninstalled Epic game context menu to register files already on disk.')));
    }
    function EpicSettings(){
      const [open,setOpen]=React.useState(false);
      return h('details',{onToggle:event=>setOpen(event.currentTarget.open),className:'DialogSettingsSection DialogControlsSection',style:{...window.PhalkNonSteamLibrary?.formStyles?.section,padding:'12px 16px',borderRadius:'4px'}},h('summary',{className:'DialogControlsSectionHeader',style:{cursor:'pointer',fontWeight:600,userSelect:'none'}},'Epic Games'),open?h(Panel):null);
    }
    settingsSection=()=>h(EpicSettings);
  }
  function ensureSettingsSection(){
    if(stopped||settingsSection)return;
    registerSettings();
    if(!settingsSection)settingsTimer=setTimeout(ensureSettingsSection,500);
  }
  async function loadInstalledState(){
    if(stopped||!appIds.size)return;
    if(!accountId()){startTimer=setTimeout(loadInstalledState,1000);return;}
    const result=await rpc('installed').catch(()=>null);
    if(stopped)return;
    if(!result?.paths){startTimer=setTimeout(loadInstalledState,2500);return;}
    installedPaths.clear();
    for(const [name,path] of Object.entries(result.paths))installedPaths.set(name,path);
    refreshSteam();
  }
  async function start(){
    if(stopped)return;
    ensureSettingsSection();
    patchInstallActions();
    watchContextMenus();
    loadAutoAddPreference();
    if(appIds.size){refreshSteam();loadInstalledState();}
  }
  window.PhalkEpicGames={refresh:reload,addAll,removeAll,installState,settingsSection:()=>{ensureSettingsSection();return settingsSection?.()||null;},onDismount(){stopped=true;clearTimeout(statusTimer);clearTimeout(menuTimer);clearTimeout(settingsTimer);clearTimeout(startTimer);clearTimeout(autoAddLoadTimer);clearTimeout(autoAddTimer);for(const [menu,record] of menuPatches)restoreMenu(menu,record);menuPatches.clear();settingsSection=undefined;for(const undo of patchUndo.reverse())try{undo?.();}catch{};}};
  const core=window.PhalkNonSteamLibrary;
  if(core&&typeof core.onDismount==='function'&&!core.__phalkEpicGamesLifecycle){
    const original=core.onDismount;function wrapped(){window.PhalkEpicGames?.onDismount?.();return original.apply(this,arguments);}
    core.onDismount=wrapped;core.__phalkEpicGamesLifecycle=true;patchUndo.push(()=>{if(core.onDismount===wrapped)core.onDismount=original;delete core.__phalkEpicGamesLifecycle;});
  }
  start();
})();
]==========]
-- END FRONTEND

return M
