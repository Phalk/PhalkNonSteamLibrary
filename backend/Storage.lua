local fs = require('fs')
local utils = require('utils')
local json = require('json')
local millennium = require('millennium')

local M = {}

M.root = fs.join(millennium.steam_path(), 'millennium', 'config', 'PhalkLibrary')

local directories = {
  config = 'config',
  data = 'data',
  cache = 'cache',
  tools = 'tools',
  media = 'media',
  runtime = 'runtime',
  logs = 'logs',
  temp = 'temp'
}

function M.ensureDirectory(path)
  if not fs.is_directory(path) then
    fs.create_directories(path)
  end
  return fs.is_directory(path)
end

function M.path(category, ...)
  local directory = directories[category]
  assert(directory, 'Unknown storage category: ' .. tostring(category))
  local path = fs.join(M.root, directory)
  for i = 1, select('#', ...) do
    local part = select(i, ...)
    assert(type(part) == 'string' and part ~= '' and part ~= '.' and part ~= '..'
      and not part:find('[/\\:<>|?*"]') and not part:find('%c')
      and not part:match('[%. ]$')
      and not part:upper():match('^CON%.')
      and not part:upper():match('^PRN%.')
      and not part:upper():match('^AUX%.')
      and not part:upper():match('^NUL%.')
      and not part:upper():match('^COM[1-9]%.')
      and not part:upper():match('^LPT[1-9]%.')
      and not ({CON=true,PRN=true,AUX=true,NUL=true})[part:upper()]
      and not part:upper():match('^COM[1-9]$')
      and not part:upper():match('^LPT[1-9]$'),
      'Invalid storage path component')
    path = fs.join(path, part)
  end
  return path
end

function M.initialize()
  for category in pairs(directories) do
    assert(M.ensureDirectory(M.path(category)), 'Could not initialize storage: ' .. category)
  end
end

function M.validAccount(account)
  return type(account) == 'string'
    and #account <= 20
    and account:match('^%d+$') ~= nil
end

function M.accountPath(account, ...)
  assert(M.validAccount(account), 'Invalid Steam account')
  return M.path('data', 'accounts', account, ...)
end

function M.accountCachePath(account, ...)
  assert(M.validAccount(account), 'Invalid Steam account')
  return M.path('cache', 'accounts', account, ...)
end

function M.readJson(path)
  if not fs.is_file(path) then
    return nil, 'File not found'
  end
  local raw, err = utils.read_file(path)
  if type(raw) ~= 'string' then
    return nil, err or 'Could not read file'
  end
  local ok, value = pcall(json.decode, raw)
  if not ok or type(value) ~= 'table' then
    return nil, 'Invalid JSON data'
  end
  return value
end

local sequence = 0

function M.writeFile(path, contents, expectedContents)
  if type(contents) ~= 'string' then
    return false, 'Invalid file contents'
  end

  local parent = path:match('^(.*)[/\\][^/\\]+$')
  if not parent or not M.ensureDirectory(parent) then
    return false, 'Could not create storage directory'
  end

  local process = require('phalk_process')
  local temporary
  repeat
    sequence = sequence + 1
    temporary = path .. '.write-' .. os.time() .. '-' .. sequence .. '.tmp'
  until not fs.is_file(temporary)

  local written, err = utils.write_file(temporary, contents)
  if not written or utils.read_file(temporary) ~= contents then
    os.remove(temporary)
    return false, err or 'Could not verify temporary file'
  end

  if expectedContents ~= nil and utils.read_file(path) ~= expectedContents then
    os.remove(temporary)
    return false, 'Destination changed during update. Please retry.'
  end

  local moved, why = process.move(temporary, path, true)
  if not moved then
    os.remove(temporary)
    return false, why or 'Could not replace destination file'
  end

  return true
end

function M.writeJson(path, value)
  if type(value) ~= 'table' then
    return false, 'Invalid JSON value'
  end

  local ok, contents = pcall(json.encode, value)
  if not ok or type(contents) ~= 'string' then
    return false, 'Could not encode JSON data'
  end

  return M.writeFile(path, contents)
end

local logComponents = {
  diagnostic = true,
  epic = true,
  gog = true,
  music = true
}

function M.appendLog(component, contents, limit)
  if not logComponents[component] or type(contents) ~= 'string' then
    return false, 'Invalid log entry'
  end

  limit = tonumber(limit) or 1024 * 1024
  if limit < 1024 or limit > 10 * 1024 * 1024 then
    return false, 'Invalid log size limit'
  end

  local path = M.path('logs', component .. '.log')
  if not M.ensureDirectory(M.path('logs')) then
    return false, 'Could not create log directory'
  end

  local previous = fs.is_file(path) and utils.read_file(path) or ''
  if type(previous) ~= 'string' then previous = '' end
  local entry = os.date('%Y-%m-%d %H:%M:%S ') .. contents
  if entry:sub(-1) ~= '\n' then entry = entry .. '\n' end

  local combined = previous .. entry
  if #combined > limit then
    combined = combined:sub(#combined - limit + 1)
    local firstLine = combined:find('\n', 1, true)
    if firstLine and firstLine < #combined then combined = combined:sub(firstLine + 1) end
    if #combined > limit then combined = combined:sub(#combined - limit + 1) end
  end

  return M.writeFile(path, combined)
end

local userDocuments = {
  ['manual-achievements'] = true,
  ['activity-posts'] = true,
  ['game-time'] = true,

  ['preferences'] = true
}

local documentLimit = 16 * 1024 * 1024

local function documentPath(account, category)
  if not M.validAccount(account) then
    return nil, 'Invalid Steam account'
  end
  if type(category) ~= 'string' or not userDocuments[category] then
    return nil, 'Invalid storage category'
  end
  return M.accountPath(account, category .. '.json')
end

function M.readUserDocument(account, category)
  local path, err = documentPath(account, category)
  if not path then return nil, err end
  if not fs.is_file(path) then return {} end

  local raw = utils.read_file(path)
  if type(raw) ~= 'string' or #raw > documentLimit then
    return nil, 'Could not read user document'
  end

  if not raw:match('^%s*{') then
    return nil, 'Invalid user document'
  end

  local ok, value = pcall(json.decode, raw)
  if not ok or type(value) ~= 'table'
      or value.version ~= 1 or type(value.entries) ~= 'table' then
    return nil, 'Invalid user document'
  end

  return value.entries
end

function M.writeUserEntry(account, category, key, value)
  local path, err = documentPath(account, category)
  if not path then return false, err end

  if type(key) ~= 'string' or #key > 128
      or not key:match('^[%w_%.%-]+$') then
    return false, 'Invalid entry key'
  end

  local entries, why = M.readUserDocument(account, category)
  if not entries then return false, why end

  entries[key] = value

  local ok, raw = pcall(json.encode, {
    version = 1,
    entries = entries
  })

  if not ok or type(raw) ~= 'string' then
    return false, 'Could not encode user document'
  end
  if #raw > documentLimit then
    return false, 'User document exceeds storage limit'
  end

  return M.writeFile(path, raw)
end

-- Disposable frontend caches. Never store permanent user data here.
local cachePolicies = {
  achievements = {ttl = 30 * 86400, limit = 8 * 1024 * 1024, count = 2048},
  definitions = {ttl = 30 * 86400, limit = 8 * 1024 * 1024, count = 1024},
  activity = {ttl = 30 * 86400, limit = 2 * 1024 * 1024, count = 1024},
  igdb = {ttl = 30 * 86400, limit = 8 * 1024 * 1024, count = 1024},
  metadata = {ttl = 30 * 86400, limit = 2 * 1024 * 1024, count = 1024},
  library = {ttl = 7 * 86400, limit = 4 * 1024 * 1024, count = 32}
}

local function frontendCachePath(account, namespace)
  local policy = cachePolicies[namespace]
  if not policy then return nil, 'Invalid cache namespace' end
  if namespace == 'igdb' then
    if account ~= 'global' then
      return nil, 'Invalid global cache scope'
    end
    return M.path('cache', 'frontend', namespace .. '.json'), policy
  end
  if not M.validAccount(account) then
    return nil, 'Invalid Steam account'
  end
  return M.accountCachePath(account, 'frontend', namespace .. '.json'), policy
end

local function pruneCache(entries, policy, now)
  local clean, ordered = {}, {}
  for key, entry in pairs(entries) do
    if type(key) == 'string' and #key <= 1024
        and type(entry) == 'table'
        and type(entry.at) == 'number'
        and entry.at <= now
        and now - entry.at < policy.ttl
        and entry.value ~= nil then
      ordered[#ordered + 1] = {key = key, entry = entry}
    end
  end
  table.sort(ordered, function(a, b)
    if a.entry.at == b.entry.at then return a.key < b.key end
    return a.entry.at > b.entry.at
  end)
  for i = 1, math.min(#ordered, policy.count) do
    local item = ordered[i]
    clean[item.key] = item.entry
  end
  return clean, ordered
end

function M.readFrontendCache(account, namespace)
  local path, policy = frontendCachePath(account, namespace)
  if not path then return nil, policy end
  if not fs.is_file(path) then return {} end
  local raw = utils.read_file(path)
  if type(raw) ~= 'string' or #raw > policy.limit then return {} end
  local ok, document = pcall(json.decode, raw)
  if not ok or type(document) ~= 'table'
      or document.version ~= 1
      or type(document.entries) ~= 'table' then
    return {}
  end
  local entries = pruneCache(document.entries, policy, os.time())
  return entries
end

function M.clearFrontendCache(account, namespace)
  local path, err = frontendCachePath(account, namespace)
  if not path then return false, err end
  if not fs.is_file(path) then return true end
  return M.writeJson(path, {version = 1, entries = {}})
end

function M.invalidateRetroFrontendCache(account)
  local path, policy = frontendCachePath(account, 'achievements')
  if not path then return false, policy end
  if not fs.is_file(path) then return true end

  local entries, err = M.readFrontendCache(account, 'achievements')
  if not entries then return false, err end

  for key, entry in pairs(entries) do
    local value = entry.value
    if type(value) == 'table'
        and type(value.row) == 'table'
        and value.row.source == 'retroachievements' then
      entries[key] = nil
    end
  end

  return M.writeJson(path, {version = 1, entries = entries})
end

function M.updateFrontendCache(account, namespace, changes)
  local path, policy = frontendCachePath(account, namespace)
  if not path then return false, policy end
  if type(changes) ~= 'table' then
    return false, 'Invalid cache changes'
  end

  local entries = M.readFrontendCache(account, namespace)
  local now, count = os.time(), 0

  for key, change in pairs(changes) do
    count = count + 1
    if count > 256 or type(key) ~= 'string'
        or #key == 0 or #key > 1024
        or key:find('%c') or type(change) ~= 'table' then
      return false, 'Invalid cache entry'
    end
    if change.remove == true then
      entries[key] = nil
    elseif change.value ~= nil then
      entries[key] = {at = now, value = change.value}
    else
      return false, 'Invalid cache value'
    end
  end

  local clean, ordered = pruneCache(entries, policy, now)
  local ok, raw = pcall(json.encode, {version = 1, entries = clean})
  if not ok or type(raw) ~= 'string' then
    return false, 'Could not encode cache'
  end

  local remaining = math.min(#ordered, policy.count)
  while #raw > policy.limit and remaining > 0 do
    local removeCount = math.max(1, math.floor(remaining / 4))
    for i = remaining, remaining - removeCount + 1, -1 do
      clean[ordered[i].key] = nil
    end
    remaining = remaining - removeCount
    ok, raw = pcall(json.encode, {version = 1, entries = clean})
    if not ok or type(raw) ~= 'string' then
      return false, 'Could not encode cache'
    end
  end

  if #raw > policy.limit then return false, 'Cache exceeds storage limit' end
  if fs.is_file(path) and utils.read_file(path) == raw then return true end
  return M.writeFile(path, raw)
end

return M
