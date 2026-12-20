local sqlite = (function()
--- GOG Galaxy achievement detection reads galaxy-2.0.db through read-only SQLite via LuaJIT's FFI.
--- Heroic Games Launcher is also supported through its cached GOG achievements. Amazon Games and itch.io are not implemented here.
--- Windows ships winsqlite3.dll (Windows 10+); elsewhere libsqlite3.so.0.
---
--- Rules (plan § 8 "FFI into SQLite"): only the functions declared below; a fresh read-only connection per read (the files are
--- live and in WAL mode) with a 250 ms busy timeout; every pointer checked; never called from on_load (a C error there kills
--- the host even under pcall). One `[sqlite] lib=<name|none> open=<bool> busy=<bool> rows=<n>` line per read.

local logger = require("logger")

local M = {}

M.deps = {
  ffi = nil,        -- the ffi module ; nil = require("ffi") (nil off LuaJIT)
  is_windows = nil, -- boolean ; nil = platform.is_windows()
}

local SQLITE_OK, SQLITE_ROW, SQLITE_DONE, SQLITE_BUSY = 0, 100, 101, 5
local OPEN_READONLY, OPEN_READWRITE, OPEN_CREATE = 0x00000001, 0x00000002, 0x00000004
local T_INTEGER, T_FLOAT, T_TEXT, T_BLOB, T_NULL = 1, 2, 3, 4, 5
local BUSY_MS = 250

local lib, lib_name, tried = nil, "none", false
local declared = false

local function ffi()
  if M.deps.ffi ~= nil then return M.deps.ffi or nil end
  local ok, f = pcall(require, "ffi")
  return ok and f or nil
end

local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end

local function declare(f)
  if declared then return true end
  local ok = pcall(f.cdef, [[
    typedef struct sqlite3 sqlite3;
    typedef struct sqlite3_stmt sqlite3_stmt;
    int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs);
    int sqlite3_close_v2(sqlite3 *db);
    int sqlite3_busy_timeout(sqlite3 *db, int ms);
    const char *sqlite3_errmsg(sqlite3 *db);
    int sqlite3_prepare_v2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail);
    int sqlite3_bind_text(sqlite3_stmt *stmt, int idx, const char *text, int n, void *destructor);
    int sqlite3_bind_int64(sqlite3_stmt *stmt, int idx, long long value);
    int sqlite3_step(sqlite3_stmt *stmt);
    int sqlite3_column_count(sqlite3_stmt *stmt);
    const char *sqlite3_column_name(sqlite3_stmt *stmt, int col);
    int sqlite3_column_type(sqlite3_stmt *stmt, int col);
    long long sqlite3_column_int64(sqlite3_stmt *stmt, int col);
    double sqlite3_column_double(sqlite3_stmt *stmt, int col);
    const unsigned char *sqlite3_column_text(sqlite3_stmt *stmt, int col);
    int sqlite3_column_bytes(sqlite3_stmt *stmt, int col);
    int sqlite3_finalize(sqlite3_stmt *stmt);
    int sqlite3_exec(sqlite3 *db, const char *sql, void *cb, void *arg, char **errmsg);
  ]])
  -- a second cdef of the same names errors; an earlier load in this process already declared them
  declared = true
  return ok or declared
end

--- The library, loaded once: { lib, name } or nil.
local function load()
  if tried then return lib end
  tried = true
  local f = ffi()
  if not f then return nil end
  declare(f)
  local names = windows() and { "winsqlite3", "sqlite3" } or { "libsqlite3.so.0", "sqlite3", "libsqlite3.dylib" }
  for _, n in ipairs(names) do
    local ok, l = pcall(f.load, n)
    if ok and l then
      lib, lib_name = l, n
      break
    end
  end
  return lib
end

function M._reset() lib, lib_name, tried = nil, "none", false end

--- Which library would serve, without reading anything ("winsqlite3", "libsqlite3.so.0", or "none").
function M.available()
  load()
  return lib_name
end

local function bind(f, stmt, params)
  for i, v in ipairs(params or {}) do
    if type(v) == "number" then
      lib.sqlite3_bind_int64(stmt, i, v)
    else
      local s = tostring(v)
      -- SQLITE_TRANSIENT (-1): SQLite copies the text
      lib.sqlite3_bind_text(stmt, i, s, #s, f.cast("void *", -1))
    end
  end
end

local function column(f, stmt, i)
  local t = lib.sqlite3_column_type(stmt, i)
  if t == T_INTEGER then return tonumber(lib.sqlite3_column_int64(stmt, i)) end
  if t == T_FLOAT then return tonumber(lib.sqlite3_column_double(stmt, i)) end
  if t == T_TEXT or t == T_BLOB then
    local p = lib.sqlite3_column_text(stmt, i)
    if p == nil then return nil end
    return f.string(p, lib.sqlite3_column_bytes(stmt, i))
  end
  return nil -- T_NULL
end

local function with_db(path, flags, fn)
  local f = ffi()
  if not f or not load() then return nil, "no sqlite library" end
  local pdb = f.new("sqlite3 *[1]")
  local okc, rc = pcall(lib.sqlite3_open_v2, tostring(path), pdb, flags, nil)
  if not okc then return nil, "open" end
  local db = pdb[0]
  if rc ~= SQLITE_OK or db == nil then
    if db ~= nil then lib.sqlite3_close_v2(db) end
    return nil, "open"
  end
  lib.sqlite3_busy_timeout(db, BUSY_MS)
  local ok, a, b = pcall(fn, f, db)
  lib.sqlite3_close_v2(db)
  if not ok then return nil, tostring(a) end
  return a, b
end

--- Every row of a query, read-only: { { [column] = value } } or nil and the failing step ("open", "prepare", "busy", "step").
--- `params`: values bound to ?1, ?2, ... in order.
function M.rows(path, sql, params)
  local busy = false
  local rows, err = with_db(path, OPEN_READONLY, function(f, db)
    local pst = f.new("sqlite3_stmt *[1]")
    if lib.sqlite3_prepare_v2(db, sql, #sql, pst, nil) ~= SQLITE_OK or pst[0] == nil then return nil, "prepare" end
    local stmt = pst[0]
    bind(f, stmt, params)
    local out, cols = {}, lib.sqlite3_column_count(stmt)
    local names = {}
    for i = 0, cols - 1 do names[i] = f.string(lib.sqlite3_column_name(stmt, i)) end
    while true do
      local rc = lib.sqlite3_step(stmt)
      if rc == SQLITE_ROW then
        local row = {}
        for i = 0, cols - 1 do row[names[i]] = column(f, stmt, i) end
        out[#out + 1] = row
      elseif rc == SQLITE_DONE then
        break
      else
        lib.sqlite3_finalize(stmt)
        if rc == SQLITE_BUSY then busy = true; return nil, "busy" end
        return nil, "step"
      end
    end
    lib.sqlite3_finalize(stmt)
    return out
  end)
  logger:info(string.format("[sqlite] lib=%s open=%s busy=%s rows=%d", lib_name, tostring(err ~= "open" and err ~= "no sqlite library"), tostring(busy), rows and #rows or 0))
  return rows, err
end

--- Tests only: create a database (read-write) and run statements, so a test reads a real file through the same binding.
function M._create_for_tests(path, statements)
  return with_db(path, OPEN_READWRITE + OPEN_CREATE, function(_, db)
    for _, sql in ipairs(statements) do
      if lib.sqlite3_exec(db, sql, nil, nil, nil) ~= SQLITE_OK then return nil, "exec" end
    end
    return true
  end)
end

return M

end)()

local fs = require('fs')
local utils = require('utils')
local json = require('json')
local M = {}
local function join(...) return require('platform').join(...) end
local function product(game)
  local options=tostring(game.launch_options or '')
  local lower=options:lower()
  if lower:find('heroic://launch?',1,true) and lower:find('runner=gog',1,true) then
    local id=lower:match('[?&]appname=(%d+)'); if id then return id end
  end
  local id=lower:match('/gameid=(%d+)') or lower:match('goggalaxy://opengameview/(%d+)') or lower:match('goggalaxy://launch/(%d+)')
  if id then return id end
  local path=tostring(game.start_dir or ''):gsub('"',''):gsub('\\','/'):gsub('/+$','')
  for _=1,4 do
    local base=(path:match('([^/]+)$') or ''):lower()
    if path=='' or path:match('^%a:/*$') or ({games=true,jogos=true,common=true,steam=true,['program files']=true,['program files (x86)']=true})[base] or not fs.is_directory(path) then break end
    local ok,files=pcall(fs.list,path); local found
    if ok and type(files)=='table' then for _,file in ipairs(files) do
      local value=tostring(file.name or ''):lower():match('^goggame%-(%d+)%.info$')
      if value then if found and found~=value then return nil end; found=value end
    end end
    if found then return found end
    path=path:match('^(.*)/[^/]+$') or ''
  end
end
local function heroic(game,id)
  local root=os.getenv('APPDATA')
  if not root or root=='' then return nil end
  local raw=utils.read_file(join(root,'heroic','store_cache','gog_achievements.json'))
  if type(raw)~='string' then return nil end
  local ok,cache=pcall(json.decode,raw)
  if not ok or type(cache)~='table' then return nil end
  local entry=cache[id]
  if type(entry)~='table' or type(entry.achievements)~='table' or #entry.achievements==0 then return nil end
  local items,unlocks,seen={},{},{}
  for _,a in ipairs(entry.achievements) do
    if type(a)=='table' then
      local key=tostring(a.achievement_key or a.achievement_id or '')
      local name=type(a.name)=='string' and a.name or ''
      if key~='' and name~='' and not seen[key] then
        seen[key]=true
        items[#items+1]={id=key,name=name,description=type(a.description)=='string' and a.description or '',
          icon=a.image_url_unlocked,icon_locked=a.image_url_locked,hidden=a.visible==false,global_pct=tonumber(a.rarity)}
        if type(a.date_unlocked)=='string' and a.date_unlocked~='' then
          local stamp=a.date_unlocked:gsub('T',' '):gsub('Z$',''):gsub('[+-]%d%d:?%d%d$','')
          local parsed=os.time({year=tonumber(stamp:sub(1,4)),month=tonumber(stamp:sub(6,7)),day=tonumber(stamp:sub(9,10)),
            hour=tonumber(stamp:sub(12,13)) or 0,min=tonumber(stamp:sub(15,16)) or 0,sec=tonumber(stamp:sub(18,19)) or 0})
          if parsed then unlocks[key]=parsed end
        end
      end
    end
  end
  if #items==0 then return nil end
  table.sort(items,function(a,b) return a.id<b.id end)
  return {appid=string.format('%.0f',game.appid),source='gog',key=id,title=game.name,achievements=items,unlocks=unlocks}
end
function M.find(game, known_product)
  local id=known_product or product(game); if not id then return nil end
  local from_heroic=heroic(game,id)
  local root=os.getenv('PROGRAMDATA') or 'C:/ProgramData'; local db=join(root,'GOG.com','Galaxy','storage','galaxy-2.0.db')
  if not fs.is_file(db) then return from_heroic end
  local sql=[[SELECT a.apikey AS id,l.name,l.description,u.isUnlocked AS unlocked,
      CAST(strftime('%s',u.unlockTime) AS INTEGER) AS unlock_time,a.rarity AS global_pct,
      a.imageUnlockedUrl AS icon,a.imageLockedUrl AS icon_locked,a.isVisible AS visible
    FROM Achievements a JOIN UserAchievements u ON u.gameReleaseKey=a.gameReleaseKey AND u.apikey=a.apikey
    JOIN LocalizedAchievements l ON l.gameReleaseKey=a.gameReleaseKey AND l.apikey=a.apikey AND l.languageId=(SELECT la.languageId FROM LocalizedAchievements la LEFT JOIN Languages lang ON lang.id=la.languageId WHERE la.gameReleaseKey=a.gameReleaseKey AND la.apikey=a.apikey ORDER BY CASE WHEN lang.code='pt-BR' THEN 0 WHEN lang.code='en-US' THEN 1 ELSE 2 END,la.languageId LIMIT 1)
    WHERE a.gameReleaseKey=?1 AND (SELECT COUNT(*) FROM Users)=1 AND u.userId=(SELECT id FROM Users LIMIT 1)]]
  local records=sqlite.rows(db,sql,{'gog_'..id}); if not records or #records==0 then return from_heroic end
  local items,unlocks,seen={},{},{}
  for _,r in ipairs(records) do
    if type(r.id)~='string' or r.id=='' or type(r.name)~='string' or r.name=='' or seen[r.id] or (r.unlocked~=0 and r.unlocked~=1) then return from_heroic end
    seen[r.id]=true
    items[#items+1]={id=r.id,name=r.name,description=r.description or '',icon=r.icon,icon_locked=r.icon_locked,hidden=r.visible==0,global_pct=tonumber(r.global_pct)}
    if r.unlocked==1 then unlocks[r.id]=tonumber(r.unlock_time) or 0 end
  end
  table.sort(items,function(a,b) return a.id<b.id end)
  if from_heroic then
    local by_id={};for _,a in ipairs(items) do by_id[a.id]=a end
    for _,a in ipairs(from_heroic.achievements) do
      local current=by_id[a.id]
      if current then
        if not current.icon then current.icon=a.icon end
        if not current.icon_locked then current.icon_locked=a.icon_locked end
        if current.global_pct==nil then current.global_pct=a.global_pct end
      else items[#items+1]=a;by_id[a.id]=a end
    end
    for key,value in pairs(from_heroic.unlocks) do if not unlocks[key] then unlocks[key]=value end end
    table.sort(items,function(a,b) return a.id<b.id end)
  end
  return {appid=string.format('%.0f',game.appid),source='gog',key=id,title=game.name,achievements=items,unlocks=unlocks}
end
return M
