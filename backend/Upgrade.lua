local fs = require('fs')
local utils = require('utils')
local json = require('json')
local storage = require('Storage')

local M = {}

local function legacyPath(name)
  return fs.join(storage.root, name)
end

local function removeVerified(path)
  return require('phalk_process').removeOwnedFile(path)
end

local function readObject(path)
  local safe, err = require('phalk_process').safePath(path)
  if not safe then return nil, err end
  local raw = utils.read_file(path)
  if type(raw) ~= 'string' or not raw:match('^%s*{') then
    return nil, 'Invalid legacy document'
  end
  local ok, value = pcall(json.decode, raw)
  if not ok or type(value) ~= 'table' then
    return nil, 'Invalid JSON document'
  end
  return value
end

local function writeVerified(path, value)
  local safe, err = require('phalk_process').safePath(path)
  if not safe then return false, err end
  local ok, raw = pcall(json.encode, value)
  if not ok or type(raw) ~= 'string' then
    return false, 'Could not encode upgrade data'
  end
  local written, err = storage.writeFile(path, raw)
  if not written then return false, err end
  if utils.read_file(path) ~= raw then
    return false, 'Could not verify upgraded document'
  end
  return true
end

function M.migrateLinks()
  local source = legacyPath('links.json')
  local backup = legacyPath('links.json.bak')
  local temporary = legacyPath('links.json.tmp')
  local destination = storage.path('data', 'links.json')
  local candidates = {source, backup, temporary}
  local process = require('phalk_process')
  local found = false
  local old, recoveredFrom

  for _, path in ipairs(candidates) do
    local safe, err = process.safePath(path)
    if not safe then return false, err end

    if fs.is_file(path) then
      found = true
      if not old then
        local value = readObject(path)
        if value and value.version == 2 and type(value.links) == 'table' then
          old = value
          recoveredFrom = path
        end
      end
    end
  end

  if not found then return true end
  if not old then
    return false, 'Could not recover legacy game links'
  end

  local current = {version = 2, links = {}}
  if fs.is_file(destination) then
    current = readObject(destination)
    if not current or current.version ~= 2 or type(current.links) ~= 'table' then
      return false, 'Invalid destination links document'
    end
  end

  for key, value in pairs(old.links) do
    if current.links[key] == nil then
      current.links[key] = value
    end
  end

  local ok, err = writeVerified(destination, current)
  if not ok then return false, err end

  for _, path in ipairs(candidates) do
    if path ~= recoveredFrom then
      ok, err = removeVerified(path)
      if not ok then return false, err end
    end
  end

  return removeVerified(recoveredFrom)
end

local function nonempty(value)
  return type(value) == 'string' and value:match('%S') ~= nil
end

local function sessionIdentity(provider, value)
  if type(value) ~= 'table' then return nil end

  if provider == 'epic' then
    if nonempty(value.refreshToken) and nonempty(value.accountId) then
      return value.accountId
    end
  elseif provider == 'gog' then
    local id = value.userId
    if nonempty(value.refreshToken) and
        type(id) == 'string' and id:match('^%d+$') then
      return id
    end
  elseif provider == 'retroachievements' then
    if nonempty(value.username) and nonempty(value.key) then
      return value.username:lower()
    end
  end

  return nil
end

local function sessionUsable(provider, value)
  if not sessionIdentity(provider, value) then return false end
  if provider == 'retroachievements' then return true end

  local now = os.time()
  local accessValid = nonempty(value.accessToken)
    and (tonumber(value.accessExpires) or 0) > now
  local refreshValid = (tonumber(value.refreshExpires) or 0) > now

  return accessValid or refreshValid
end

function M.migrateAccount(account, provider)
  if not storage.validAccount(account) then
    return false, 'Invalid account'
  end
  if not ({epic = true, gog = true, retroachievements = true})[provider] then
    return false, 'Invalid account provider'
  end

  local source = legacyPath(provider .. '-' .. account .. '.json')
  local destination = storage.accountPath(account, provider .. '.json')
  local process = require('phalk_process')

  for _, path in ipairs({source, destination}) do
    local safe, err = process.safePath(path)
    if not safe then return false, err end
    if fs.is_directory(path) then
      return false, 'Expected an account session file'
    end
  end

  if not fs.is_file(source) then return true end

  local old, err = readObject(source)
  if not old then return false, err end

  if next(old) == nil then
    return removeVerified(source)
  end

  local oldIdentity = sessionIdentity(provider, old)
  if not oldIdentity then
    return false, 'Invalid legacy account session'
  end

  if fs.is_file(destination) then
    local current
    current, err = readObject(destination)
    if not current then return false, err end

    if next(current) ~= nil then
      local currentIdentity = sessionIdentity(provider, current)
      if not currentIdentity then
        return false, 'Invalid destination account session'
      end
      if currentIdentity ~= oldIdentity then
        return false, 'Conflicting account sessions'
      end

      if sessionUsable(provider, current)
          or not sessionUsable(provider, old) then
        return removeVerified(source)
      end
    end
  end

  local ok, why = writeVerified(destination, old)
  if not ok then return false, why end
  return removeVerified(source)
end

local function validIGDBCredentials(raw)
  if type(raw) ~= 'string' or #raw > 65536 then return false end
  local values = {}
  for line in (raw .. '\n'):gmatch('(.-)\r?\n') do
    local key, value = line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if key then
      values[key:lower()] = value:gsub('^"(.*)"$', '%1'):gsub("^'(.*)'$", '%1')
    end
  end
  return type(values.twitch_client_id) == 'string'
    and values.twitch_client_id ~= ''
    and type(values.twitch_client_secret) == 'string'
    and values.twitch_client_secret ~= ''
end

function M.migrateIGDB()
  local source = legacyPath('.env')
  local destination = storage.path('config', 'igdb-credentials.txt')

  local process = require('phalk_process')
  for _, path in ipairs({source, destination}) do
    local safe, err = process.safePath(path)
    if not safe then return false, err end
  end

  if not fs.is_file(source) then return true end

  if fs.is_directory(destination) then
    return false, 'Expected an IGDB credentials file'
  end

  if fs.is_file(destination) then
    local current = utils.read_file(destination)
    if validIGDBCredentials(current) then
      return removeVerified(source)
    end
  end

  local raw = utils.read_file(source)
  if not validIGDBCredentials(raw) then
    return false, 'Invalid legacy IGDB credentials'
  end

  local ok, err = storage.writeFile(destination, raw)
  if not ok then return false, err end
  if utils.read_file(destination) ~= raw then
    return false, 'Could not verify IGDB credentials'
  end

  return removeVerified(source)
end

local function listLegacyFiles()
  local safe, err = require('phalk_process').safePath(storage.root)
  if not safe then return nil, err end
  if not fs.is_directory(storage.root) then return {} end

  local ok, entries = pcall(fs.list, storage.root)
  if not ok or type(entries) ~= 'table' then
    return nil, 'Could not enumerate legacy storage'
  end

  local files = {}
  for _, entry in ipairs(entries) do
    local name = type(entry) == 'table' and entry.name
    if type(name) == 'string' and name ~= ''
        and name ~= '.' and name ~= '..'
        and not name:find('[/\\:]') then
      if fs.is_file(legacyPath(name)) then
        files[#files + 1] = name
      end
    end
  end

  table.sort(files)
  return files
end

function M.migrateAccounts()
  local files, err = listLegacyFiles()
  if not files then return false, err end

  for _, name in ipairs(files) do
    local provider, account = name:match('^([a-z]+)%-(%d+)%.json$')
    if account and storage.validAccount(account)
        and ({epic = true, gog = true, retroachievements = true})[provider] then
      local ok, why = M.migrateAccount(account, provider)
      if not ok then return false, why end
    end
  end

  return true
end

local obsoleteFiles = {
  ['.env.download.tmp'] = true,
  -- Legacy links temporary files are handled by migrateLinks.
  ['epic-no-achievements.json'] = true,
  ['gog-no-achievements.json'] = true,
  ['diagnostic.log'] = true,
  ['diagnostic.log.1'] = true,
  ['diagnostic.log.2'] = true,
  ['update-test.json'] = true
}

local obsoletePatterns = {
  '^artwork%-%d+%-%d+%.tmp$',
  '^artwork%-%d+%-%d+%.tmp%.log$',
  '^sgdb%-%d+%-%d+%.tmp$',
  '^achievement%-sources%-%d+%.json$',
  '^achievement%-source%-discovery%-%d+%.json$',
  '^ra%-catalog%-%d+%.json$'
}

local function obsolete(name)
  if obsoleteFiles[name] then return true end
  for _, pattern in ipairs(obsoletePatterns) do
    if name:match(pattern) then return true end
  end
  return false
end

function M.cleanLegacyFiles()
  local files, err = listLegacyFiles()
  if not files then return false, err end

  for _, name in ipairs(files) do
    if obsolete(name) then
      local ok, why = removeVerified(legacyPath(name))
      if not ok then return false, why end
    end
  end

  return true
end

local storeLogPrefixes = {
  'job-', 'size-', 'info-', 'manifest-', 'remove-',
  'stop-', 'cloud-open-', 'cloud-sync-'
}

local storeObsoleteFiles = {
  ['games.log'] = true,
  ['auth.log'] = true,
  ['sha256.log'] = true,
  ['install-sizes.json'] = true,
  ['update-test.json'] = true
}

local function obsoleteStoreFile(name)
  if storeObsoleteFiles[name] then return true end
  for _, prefix in ipairs(storeLogPrefixes) do
    if name:sub(1, #prefix) == prefix then
      local id = name:sub(#prefix + 1):match('^([%w%._%-]+)%.log$')
      if id and not id:find('..', 1, true) then return true end
    end
  end
  return false
end

function M.cleanStoreFiles()
  for _, provider in ipairs({'EpicGames', 'GOG'}) do
    local directory = legacyPath(provider)
    local safe, err = require('phalk_process').safePath(directory)
    if not safe then return false, err end
    if fs.is_directory(directory) then
      local ok, entries = pcall(fs.list, directory)
      if not ok or type(entries) ~= 'table' then
        return false, 'Could not enumerate legacy store files'
      end
      for _, entry in ipairs(entries) do
        local name = type(entry) == 'table' and entry.name
        if type(name) == 'string' and obsoleteStoreFile(name) then
          local path = fs.join(directory, name)
          local removed, err = removeVerified(path)
          if not removed then return false, err end
        end
      end
    end
  end
  return true
end

function M.cleanLegacyDirectories()
  local process = require('phalk_process')

  for _, name in ipairs({'GameMusic'}) do
    local path = legacyPath(name)
    local ok, err = process.removeOwnedTree(path)
    if not ok then return false, err end
  end

  return true
end

local function statePath()
  return storage.path('config', 'upgrade-0.5.0.json')
end

function M.readState()
  local path = statePath()
  local safe, err = require('phalk_process').safePath(path)
  if not safe then return nil, err end

  if not fs.is_file(path) then
    return {
      version = 1,
      backendComplete = false,
      frontendComplete = false
    }
  end

  local state, why = readObject(path)
  if not state then return nil, why end

  if state.version ~= 1
      or type(state.backendComplete) ~= 'boolean'
      or type(state.frontendComplete) ~= 'boolean'
      or (state.frontendComplete and not state.backendComplete) then
    return nil, 'Invalid upgrade state'
  end

  return state
end

function M.runBackend()
  local state, err = M.readState()
  if not state then return false, err end
  if state.backendComplete then return true end

  local steps = {
    {'Game links', M.migrateLinks},
    {'Account sessions', M.migrateAccounts},
    {'IGDB credentials', M.migrateIGDB},
    {'Legacy files', M.cleanLegacyFiles},
    {'Store files', M.cleanStoreFiles},
    {'Legacy directories', M.cleanLegacyDirectories}
  }

  for _, step in ipairs(steps) do
    local called, ok, why = pcall(step[2])
    if not called then
      return false, step[1] .. ': unexpected upgrade error'
    end
    if not ok then
      return false, step[1] .. ': ' .. tostring(why or 'failed')
    end
  end

  state.backendComplete = true
  return writeVerified(statePath(), state)
end

function M.completeFrontend()
  local state, err = M.readState()
  if not state then return false, err end

  if not state.backendComplete then
    return false, 'Backend upgrade is incomplete'
  end

  if state.frontendComplete then return true end

  state.frontendComplete = true
  return writeVerified(statePath(), state)
end

local legacyStoragePrefixes = {
  'PhalkLocalAchievements.',
  'PhalkNonSteamLibrary.'
}

function M.frontendCleanupScript()
  local prefixes = json.encode(legacyStoragePrefixes)
  return [[
    (() => {
      if (location.origin !== 'https://steamloopback.host') {
        throw new Error('Unexpected Steam storage origin');
      }

      const prefixes = ]] .. prefixes .. [[;
      const owned = key => typeof key === 'string' && (
        prefixes.some(prefix => key.startsWith(prefix)) ||
        /^HomePlaytime\.\d{1,20}$/.test(key)
      );

      const keys = [];
      let characters = 0;

      for (let i = 0; i < localStorage.length; i++) {
        const key = localStorage.key(i);
        if (owned(key)) {
          keys.push(key);
          characters += localStorage.getItem(key)?.length || 0;
        }
      }

      for (const key of keys) {
        localStorage.removeItem(key);
      }

      for (let i = 0; i < localStorage.length; i++) {
        if (owned(localStorage.key(i))) {
          throw new Error('Legacy storage cleanup incomplete');
        }
      }

      return {
        ok: true,
        removed: keys.length,
        characters,
        remaining: localStorage.length
      };
    })()
  ]]
end

return M