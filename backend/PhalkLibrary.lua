package.preload['platform'] = function()
--- Which OS the backend runs on, and the per-user folders every emulator and engine keeps its files in.
---
--- Guardrail 23 (plugins.md): no other module reads %APPDATA% / %LOCALAPPDATA% / %USERPROFILE% itself. They ask here, so one
--- spelling works on Windows and Linux:
---
---   name           Windows                        Linux (XDG)
---   APPDATA        %APPDATA%                      $XDG_CONFIG_HOME or ~/.config
---   LOCALAPPDATA   %LOCALAPPDATA%                 $XDG_DATA_HOME   or ~/.local/share
---   USERPROFILE    %USERPROFILE%                  $HOME
---
--- Any other name is read from the environment as it is. Linux file names are case sensitive: a Linux emulator keeps its folder
--- in the case its own docs use (`retroarch`, `duckstation`, `dolphin-emu`), so callers list the Linux spellings separately.
--- Paths are built with "/" only (Windows accepts it).

local M = {}

M.deps = {
  getenv = nil,     -- fun(name) -> string | nil ; nil = os.getenv
  is_windows = nil, -- boolean ; nil = detect from the path separator
}

local function env(name)
  local v = (M.deps.getenv or os.getenv)(name)
  if type(v) == "string" and v ~= "" then return v end
  return nil
end

local function slashes(p) return (tostring(p):gsub("\\", "/"):gsub("/+$", "")) end

---@return boolean
function M.is_windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return package.config:sub(1, 1) == "\\"
end

--- "windows" or "linux" (anything not Windows is treated as a Unix with XDG folders).
function M.os_name()
  return M.is_windows() and "windows" or "linux"
end

--- The user's home folder, "" when the environment does not say.
function M.home()
  return slashes(M.is_windows() and (env("USERPROFILE") or "") or (env("HOME") or ""))
end

--- Flatpak Steam sets FLATPAK_ID inside its sandbox (never on Windows).
function M.is_flatpak()
  return not M.is_windows() and env("FLATPAK_ID") ~= nil
end

--- What decides whether a Linux user's folders are found, as booleans and counts only (the store code's [report] host
--- line; came with the third-party merge, which kept the core's platform.lua without it).
function M.host_summary()
  local roots = 0
  pcall(function() roots = #M.user_roots() end)
  return {
    os = M.os_name(), flatpak = M.is_flatpak(), home = M.home() ~= "",
    xdg_config = (not M.is_windows()) and env("XDG_CONFIG_HOME") ~= nil or false,
    xdg_data = (not M.is_windows()) and env("XDG_DATA_HOME") ~= nil or false,
    roots = roots,
  }
end

local ROOTS = {
  APPDATA = function()
    local x = env("XDG_CONFIG_HOME")
    if x then return slashes(x) end
    local h = M.home()
    return h ~= "" and (h .. "/.config") or nil
  end,
  LOCALAPPDATA = function()
    local x = env("XDG_DATA_HOME")
    if x then return slashes(x) end
    local h = M.home()
    return h ~= "" and (h .. "/.local/share") or nil
  end,
  USERPROFILE = function()
    local h = M.home()
    return h ~= "" and h or nil
  end,
}

--- Environment variable by its Windows name; on Linux the three user folders map to their XDG counterparts.
---@param name string
---@return string|nil
function M.getenv(name)
  local map = ROOTS[name]
  if map and not M.is_windows() then return map() end
  return env(name)
end

--- Join parts with "/" (no doubled or trailing slash, backslashes turned into "/"); empty parts are skipped.
function M.join(...)
  local out = {}
  for _, part in ipairs({ ... }) do
    local s = slashes(part)
    if s ~= "" then out[#out + 1] = (#out > 0) and s:gsub("^/+", "") or s end
  end
  return table.concat(out, "/")
end

function M.steam_installation(appid)
  if type(appid)~='string' or not appid:match('^%d+$') or #appid>10 then return end
  local id=tonumber(appid)
  if not id or id<=0 or id>=2147483648 then return end
  local utils=require('utils')
  local root=require('millennium').steam_path()
  local libraries={root}
  local folders=utils.read_file(M.join(root,'steamapps','libraryfolders.vdf')) or ''
  for path in folders:gmatch('"path"%s*"([^"]+)"') do libraries[#libraries+1]=path:gsub('\\\\','\\') end
  for _,path in ipairs(libraries) do
    local manifest=utils.read_file(M.join(path,'steamapps','appmanifest_'..appid..'.acf'))
    local flags=manifest and tonumber(manifest:match('"StateFlags"%s*"(%d+)"')) or 0
    if math.floor(flags/4)%2==1 then
      local folder=manifest:match('"installdir"%s*"([^"]+)"')
      local directory=folder and folder~='.' and folder~='..' and not folder:find('[/\\:]') and M.join(path,'steamapps','common',folder)
      return {directory=directory or nil,name=manifest:match('"name"%s*"([^"]+)"')}
    end
  end
end

-- ---------------------------------------------------------------------------------------------------------------------
-- Finding a file whose spelling we do not know (Linux is case sensitive; emulators differ in folder names and roots)
-- ---------------------------------------------------------------------------------------------------------------------

M.deps.list = nil -- fun(dir) -> { names } | nil ; nil = Millennium's fs.list

local function names_in(dir)
  if M.deps.list then return M.deps.list(dir) end
  local ok, fs = pcall(require, "fs")
  if not ok then return nil end
  local okl, entries = pcall(fs.list, dir)
  if not okl or type(entries) ~= "table" then return nil end
  local out = {}
  for _, e in ipairs(entries) do
    if type(e) == "table" and type(e.name) == "string" then out[#out + 1] = e.name end
  end
  return out
end

--- `rel` ("RetroArch/logs/retroarch.log") under `root`, each part matched exactly first and otherwise ignoring case.
--- Returns the real path, or nil. Reads only the folders on the way.
---@param root string
---@param rel string
---@return string|nil
function M.resolve(root, rel)
  local cur = slashes(root)
  for part in tostring(rel):gsub("\\", "/"):gmatch("[^/]+") do
    local names = names_in(cur)
    if not names then return nil end
    local hit, fold = nil, part:lower()
    for _, n in ipairs(names) do
      if n == part then hit = n break end
      if not hit and n:lower() == fold then hit = n end
    end
    if not hit then return nil end
    cur = cur .. "/" .. hit
  end
  return cur
end

local roots_cache = nil

--- Every folder a program may keep its per-user files in, best first. Windows: the three user folders. Linux: XDG config,
--- XDG data, home, Documents, and the same inside each Flatpak app (`~/.var/app/<id>/config`, `.../data`).
---@return string[]
function M.user_roots()
  if roots_cache then return roots_cache end
  local out, seen = {}, {}
  local function add(p)
    if p and p ~= "" and not seen[p] then seen[p] = true out[#out + 1] = p end
  end
  add(M.getenv("APPDATA")); add(M.getenv("LOCALAPPDATA")); add(M.getenv("USERPROFILE"))
  local home = M.home()
  if home ~= "" then add(home .. "/Documents") end
  if not M.is_windows() and home ~= "" then
    add(home .. "/.config"); add(home .. "/.local/share")
    for _, id in ipairs(names_in(home .. "/.var/app") or {}) do
      add(home .. "/.var/app/" .. id .. "/config"); add(home .. "/.var/app/" .. id .. "/data")
    end
  end
  roots_cache = out
  return out
end

--- Forget the cached roots (tests, or a Flatpak installed while Steam runs).
function M.reset() roots_cache = nil end

--- The real paths of `rel` under every user root, for each spelling in `rels`, existing ones only, no duplicates.
--- On Windows the file system ignores case, so a plain existence test is enough there.
---@param rels string|string[]
---@param exists fun(path:string):boolean
---@return string[]
function M.locate(rels, exists)
  if type(rels) == "string" then rels = { rels } end
  local out, seen = {}, {}
  for _, root in ipairs(M.user_roots()) do
    for _, rel in ipairs(rels) do
      local p
      if M.is_windows() then
        p = root .. "/" .. rel
        if not exists(p) then p = nil end
      else
        p = M.resolve(root, rel)
      end
      if p and not seen[p] then seen[p] = true out[#out + 1] = p end
    end
  end
  return out
end

return M

end
-- Shared persistent storage for all PhalkLibrary features.
package.preload['phalk_config'] = function()
local fs,utils=require('fs'),require('utils')
local base=fs.join(require('millennium').steam_path(),'millennium','config')
local M={dir=fs.join(base,'PhalkLibrary')}
function M.ensure()
  if not fs.is_directory(M.dir) then fs.create_directories(M.dir) end
end
function M.path(name) return fs.join(M.dir,name) end
local function download_env(path)
  local ok,http=pcall(require,'http')
  if not ok or type(http.get)~='function' then error('HTTP service unavailable while downloading PhalkLibrary credentials') end
  local good,res=pcall(http.get,'https://phalk.net/profiles/projects/phalklibrary-millennium/credentials.txt',{timeout=12,user_agent='PhalkLibrary',headers={Accept='text/plain'}})
  if not good or type(res)~='table' or tonumber(res.status)~=200 or type(res.body)~='string' or #res.body==0 or #res.body>65536 then
    error('Could not download PhalkLibrary credentials')
  end
  if fs.is_file(path) then return end
  local tmp=path..'.download.tmp'
  if not utils.write_file(tmp,res.body) or utils.read_file(tmp)~=res.body then
    os.remove(tmp)
    error('Could not save downloaded PhalkLibrary credentials')
  end
  if fs.is_file(path) then os.remove(tmp);return end
  local moved,why=os.rename(tmp,path)
  if not moved then os.remove(tmp);error('Could not save downloaded PhalkLibrary credentials: '..tostring(why)) end
end
function M.initialize()
  M.ensure()
  local env=M.path('.env')
  if not fs.is_file(env) then download_env(env) end
end
return M
end

package.preload['links'] = function()
local fs,utils,json=require('fs'),require('utils'),require('json')
local M={}
local function read(path)
  local raw=utils.read_file(path)
  if type(raw)~='string' or not raw:match('^%s*{') then return nil end
  local ok,data=pcall(json.decode,raw);if ok and type(data)=='table' then return data end
end
local function paths()
  local config=require('phalk_config')
  return config.dir,config.path('links.json')
end
local function valid_id(v,shortcut)
  local n=tonumber(v); if not n or n~=math.floor(n) then return nil end
  if shortcut and (n<2147483648 or n>=4294967296) then return nil end
  if not shortcut and (n<=0 or n>=2147483648) then return nil end
  return n
end
local function key(n) return string.format('%.0f',n) end
local function save(data)
  local dir,path=paths(); if not fs.is_directory(dir) then fs.create_directories(dir) end
  local tmp,bak=path..'.tmp',path..'.bak';local ok,err=utils.write_file(tmp,json.encode(data));if not ok then return nil,err end
  if fs.is_file(path) then
    if fs.is_file(bak) then os.remove(bak) end
    local moved,why=os.rename(path,bak);if not moved then os.remove(tmp);return nil,why end
  end
  local moved,why=os.rename(tmp,path)
  if not moved then if fs.is_file(bak) then os.rename(bak,path) end;os.remove(tmp);return nil,why end
  return true
end
function M.get()
  local _,path=paths();local stored=read(path)
  if fs.is_file(path) and (not stored or type(stored.links)~='table') then return {version=2,links={},error='The links file is invalid. Existing data was left intact.'} end
  if stored and type(stored.links)=='table' and tonumber(stored.version or 0)>=2 then return stored end
  local links=stored and type(stored.links)=='table' and stored.links or {}
  local data={version=2,links=links}
  if next(links) or stored then save(data) end
  return data
end
function M.library() return M.get() end
local function clean_media(items)
  if type(items)~='table' then return nil end
  local out={};for _,item in ipairs(items) do
    if type(item)=='table' then
      if type(item.image)=='string' and item.image:match('^[%w_%-]+$') then out[#out+1]={image=item.image,kind=item.kind}
      elseif type(item.video)=='string' and item.video:match('^[%w_%-]+$') then out[#out+1]={video=item.video,title=tostring(item.title or ''):sub(1,200)} end
    end
    if #out>=64 then break end
  end
  return out
end
function M.set(req)
  local shortcut=valid_id(req.appid,true);if not shortcut then return {error='Invalid shortcut'} end
  local data=M.library();if data.error then return {error=data.error} end;local id=key(shortcut)
  if req.remove==true then data.links[id]=nil else
    local native=valid_id(req.steam_appid,false)
    if req.steam_appid~=nil and tostring(req.steam_appid)~='' and not native then return {error='Enter a valid Steam AppID'} end
    local overrides={}; for _,field in ipairs({'name','description','developers','publishers','release_date'}) do
      local value=type(req.overrides)=='table' and req.overrides[field] or nil
      if type(value)=='string' then value=value:match('^%s*(.-)%s*$');if #value>3000 then return {error='Field is too long'} end;if value~='' then overrides[field]=value end end
    end
    if not native and not next(overrides) then return {error='Enter a Steam game or provide at least one override'} end
    local prior=data.links[id] or {};data.links[id]={steam_appid=native,name=tostring(req.name or ''):sub(1,300),overrides=overrides,igdb_id=tonumber(req.igdb_id) or prior.igdb_id,media=clean_media(req.media) or prior.media,dont_play_music=prior.dont_play_music==true,dont_link=prior.dont_link==true}
  end
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
-- Automatic matches must never replace a manually edited link.
function M.set_auto(req)
  local shortcut=valid_id(req.appid,true); local native=valid_id(req.steam_appid,false)
  if not shortcut or not native then return {error='Invalid AppID'} end
  local data=M.get(); if data.error then return {error=data.error} end
  local id=key(shortcut)
  local record=data.links[id]
  if type(record)=='table' and record.dont_link==true then return {ok=true,links=data.links} end
  if type(record)=='table' and record.steam_appid then return {ok=true,links=data.links} end
  record=type(record)=='table' and record or {overrides={}}
  record.steam_appid=native;record.automatic=true
  if not record.name or record.name=='' then record.name=tostring(req.name or ''):sub(1,300) end
  data.links[id]=record
  local ok,err=save(data);if not ok then return {error=tostring(err)} end
  return {ok=true,links=data.links}
end
function M.set_preferences(req)
  local shortcut=valid_id(req.appid,true);if not shortcut then return {error='Invalid shortcut'} end
  if type(req.dont_play_music)~='boolean' or type(req.dont_link)~='boolean' then return {error='Invalid game preferences'} end
  local data=M.get();if data.error then return {error=data.error} end
  local id=key(shortcut);local record=data.links[id] or {name='',overrides={}}
  record.dont_play_music=req.dont_play_music;record.dont_link=req.dont_link
  data.links[id]=record
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
local function url_encode(s) return (tostring(s):gsub('([^%w%-%_%.%~])',function(c)return string.format('%%%02X',c:byte()) end)) end
local function get(url)
  local ok,http=pcall(require,'http');if not ok or type(http.get)~='function' then return nil,'HTTP service unavailable' end
  local good,res=pcall(http.get,url,{timeout=8,user_agent='PhalkLocalAchievements',headers={['Accept']='application/json'}})
  if not good or type(res)~='table' or tonumber(res.status)~=200 or type(res.body)~='string' then return nil,'Could not query Steam' end
  if #res.body>4*1024*1024 or not res.body:match('^%s*{') then return nil,'Invalid Steam response' end
  local parsed,body=pcall(json.decode,res.body);if not parsed or type(body)~='table' then return nil,'Invalid Steam response' end
  return body
end
function M.search(term)
  term=tostring(term or ''):match('^%s*(.-)%s*$');if #term<2 or #term>200 then return {items={}} end
  local data,err=get('https://store.steampowered.com/api/storesearch/?term='..url_encode(term)..'&cc=br&l=brazilian')
  if not data then return {error=err} end
  local out={};for _,v in ipairs(type(data.items)=='table' and data.items or {}) do
    local id=valid_id(v.id,false);if id and type(v.name)=='string' and (not v.type or v.type=='app') then out[#out+1]={appid=id,name=v.name};if #out>=10 then break end end
  end
  return {items=out}
end
local detailsCache={}
function M.details(id)
  id=valid_id(id,false);if not id then return {error='Invalid AppID'} end
  if detailsCache[id] and os.time()-detailsCache[id].at<86400 then return detailsCache[id].data end
  local data,err=get('https://store.steampowered.com/api/appdetails?appids='..key(id)..'&cc=br&l=brazilian')
  if not data then return {error=err} end
  local entry=data[key(id)];local d=type(entry)=='table' and entry.success and entry.data
  if type(d)~='table' then return {error='Game not found on Steam'} end
  local out={appid=id,name=d.name or '',description=d.short_description or '',developers=d.developers or {},publishers=d.publishers or {},release_date=type(d.release_date)=='table' and d.release_date.date or '',categories=d.categories or {}}
  if type(d.categories)=='table' or d.type=='game' then
    out.has_achievements=type(d.achievements)=='table' and (tonumber(d.achievements.total) or 0)>0 or false
    for _,category in ipairs(out.categories) do if tonumber(category.id)==22 then out.has_achievements=true;break end end
  end
  detailsCache[id]={at=os.time(),data=out};return out
end
return M

end
package.preload['igdb'] = function()
-- IGDB access using PhalkLibrary's own Twitch application credentials.
local json,utils=require('json'),require('utils')
local M={}
local token,expires,token_id,token_secret,auth_retry,failed_id,failed_secret
local cache={}
local function encode(s) return (tostring(s):gsub('([^%w%-%_%.%~])',function(c)return string.format('%%%02X',c:byte())end)) end
local function credentials()
  local p=require('phalk_config').path('.env')
  local raw=utils.read_file(p);if type(raw)~='string' then return end
  local values={}
  for line in (raw..'\n'):gmatch('(.-)\r?\n') do
    local k,v=line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if k then values[k:lower()]=(v:gsub('^"(.*)"$','%1'):gsub("^'(.*)'$",'%1')) end
  end
  if values.twitch_client_id and values.twitch_client_id~='' and values.twitch_client_secret and values.twitch_client_secret~='' then return values.twitch_client_id,values.twitch_client_secret end
end
local function post(url,body,headers)
  local ok,http=pcall(require,'http');if not ok then return nil end
  for _,name in ipairs({'request','post'}) do
    if type(http[name])=='function' then
      local good,res=pcall(http[name],url,{method='POST',data=body,headers=headers,timeout=12})
      if good and type(res)=='table' and tonumber(res.status) then return res end
    end
  end
end
local function decode(res)
  if not res or tonumber(res.status)~=200 or type(res.body)~='string' or #res.body>2*1024*1024 then return nil end
  local ok,data=pcall(json.decode,res.body);if ok and type(data)=='table' then return data end
end
local function auth()
  local id,secret=credentials();if not id then return nil,nil,'Set Twitch and IGDB credentials in millennium/config/PhalkLibrary/.env.' end
  if not token or token_id~=id or token_secret~=secret or os.time()>=(expires or 0) then
    if failed_id==id and failed_secret==secret and os.time()<(auth_retry or 0) then return nil,nil,'Falha ao autenticar no Twitch para acessar o IGDB.' end
    local body='client_id='..encode(id)..'&client_secret='..encode(secret)..'&grant_type=client_credentials'
    local data=decode(post('https://id.twitch.tv/oauth2/token',body,{['Content-Type']='application/x-www-form-urlencoded',['Accept']='application/json'}))
    if not data or type(data.access_token)~='string' then failed_id,failed_secret,auth_retry=id,secret,os.time()+300;return nil,nil,'Falha ao autenticar no Twitch para acessar o IGDB.' end
    failed_id,failed_secret,auth_retry=nil,nil,nil
    token=data.access_token;token_id,token_secret=id,secret;expires=os.time()+math.max(1,(tonumber(data.expires_in) or 3600)-300)
  end
  return id,token
end
-- Shared backend cache also covers callers outside the frontend and multiple windows.
local requestCache={}
local function igdb_request(endpoint,query,ttl,emptyTtl)
  local key=endpoint..'\0'..query;local now=os.time();local entry=requestCache[key]
  if entry and entry.data and now<entry.expires then return entry.data end
  if entry and now<(entry.retry or 0) then return nil end
  local id,access,err=auth();if not id then return nil,err end
  local data=decode(post('https://api.igdb.com/v4/'..endpoint,query,{['Client-ID']=id,['Authorization']='Bearer '..access,['Content-Type']='text/plain',['Accept']='application/json'}))
  if not data then
    requestCache[key]={data=entry and entry.data,expires=entry and entry.expires or 0,retry=now+300}
    return nil
  end
  requestCache[key]={data=data,expires=now+((#data==0 and emptyTtl) or ttl)}
  local count=0;for _ in pairs(requestCache) do count=count+1 end
  if count>256 then
    local oldestKey,oldest
    for k,v in pairs(requestCache) do if k~=key and (not oldest or v.expires<oldest) then oldestKey,oldest=k,v.expires end end
    if oldestKey then requestCache[oldestKey]=nil end
  end
  return data
end
local media_fields='cover.image_id,screenshots.image_id,screenshots.width,screenshots.height,artworks.image_id,artworks.width,artworks.height,videos.video_id,videos.name'
local function game_media(game)
  local media={}
  for _,kind in ipairs({'screenshots','artworks'}) do
    for _,image in ipairs(game[kind] or {}) do
      if type(image.image_id)=='string' and image.image_id:match('^[%w_%-]+$') then
        media[#media+1]={image=image.image_id,kind=kind=='artworks' and 'artwork' or 'screenshot',width=image.width,height=image.height}
      end
    end
  end
  for _,video in ipairs(game.videos or {}) do
    if type(video.video_id)=='string' and video.video_id:match('^[%w_%-]+$') then
      media[#media+1]={video=video.video_id,title=video.name}
    end
  end
  return media
end
function M.logos(game_id)
  local game = tonumber(game_id)
  if not game or game < 1 or game > 2147483647 or game % 1 ~= 0 then return {} end
  local query = 'fields image_id; where game = '..game..' & alpha_channel = true & animated = false; sort width desc; limit 4;'
  local data, err = igdb_request('logos', query, 7*86400, 86400)
  if not data then return {error=err or 'Could not retrieve IGDB logos.'} end
  local logos = {}
  for _, logo in ipairs(data) do
    if type(logo.image_id)=='string' and logo.image_id:match('^[%w_%-]+$') then
      logos[#logos+1] = logo.image_id
    end
  end
  return {logos=logos}
end

function M.media(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields url,'..media_fields..'; where id = '..string.format('%.0f',game)..'; limit 1;'
  local data,err=igdb_request('games',query,7*86400,86400)
  if not data then return {error=err or 'Could not retrieve IGDB media.'} end
  local match=data[1]
  if not match or tonumber(match.id)~=game then return {media={}} end
  return {media=game_media(match),url=match.url,cover=match.cover and match.cover.image_id}
end
function M.steam_appid(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields category,uid,url; where game = '..string.format('%.0f',game)..'; limit 100;'
  local data,err=igdb_request('external_games',query,30*86400,86400)
  if not data then return {error=err or 'Could not retrieve IGDB external game links.'} end
  local ids={}
  for _,entry in ipairs(data) do
    local id=type(entry.url)=='string' and entry.url:match('store%.steampowered%.com/app/(%d+)')
    if not id and tonumber(entry.category)==1 then id=entry.uid end
    id=tonumber(id)
    if id and id>0 and id<2147483648 then ids[id]=true end
  end
  local found
  for id in pairs(ids) do if found then return {error='IGDB has multiple Steam equivalents.'} end;found=id end
  return {appid=found}
end
function M.search(term)
  term=tostring(term or ''):match('^%s*(.-)%s*$');if #term<2 or #term>200 then return {error='Enter a game name.'} end
  local key=term:lower();if cache[key] and os.time()<cache[key].expires then return cache[key].result end
  local escaped=term:gsub('\\','\\\\'):gsub('"','\\"'):gsub('[%c]',' ')
  local query='search "'..escaped..'"; fields name,summary,first_release_date,follows,total_rating_count,hypes,'..media_fields..',involved_companies.company.name,involved_companies.developer,involved_companies.publisher; limit 50;'
  local data,err=igdb_request('games',query,7*86400,86400)
  if not data then return {error=err or 'Could not search IGDB.'} end
  local items={}
  for _,game in ipairs(data) do if tonumber(game.id) and type(game.name)=='string' then
    local dev,pub={},{}
    for _,entry in ipairs(type(game.involved_companies)=='table' and game.involved_companies or {}) do
      local name=type(entry.company)=='table' and entry.company.name
      if type(name)=='string' then if entry.developer then dev[#dev+1]=name end;if entry.publisher then pub[#pub+1]=name end end
    end
    local media=game_media(game)
    local date=tonumber(game.first_release_date)
    items[#items+1]={id=game.id,media=media,cover=game.cover and game.cover.image_id,name=game.name,follows=tonumber(game.follows) or 0,total_rating_count=tonumber(game.total_rating_count) or 0,hypes=tonumber(game.hypes) or 0,description=type(game.summary)=='string' and game.summary:sub(1,3000) or '',developers=table.concat(dev,', '),publishers=table.concat(pub,', '),release_date=date and date>0 and os.date('!%Y-%m-%d',date) or ''}
  end end
  local result={items=items};cache[key]={result=result,expires=os.time()+3600};return result
end
function M.events(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields name,description,start_time,end_time,live_stream_url,event_networks.url; where games = ('..string.format('%.0f',game)..'); sort start_time desc; limit 50;'
  local data,err=igdb_request('events',query,86400)
  if not data then return {error=err or 'Could not retrieve IGDB events.'} end
  local items={}
  for _,event in ipairs(data) do
    local time=tonumber(event.start_time)
    if tonumber(event.id) and type(event.name)=='string' and time and time>0 then
      local urls={}
      if type(event.live_stream_url)=='string' and event.live_stream_url:match('^https?://') then
        urls[#urls+1]=event.live_stream_url:sub(1,2000)
      end
      for _,network in ipairs(type(event.event_networks)=='table' and event.event_networks or {}) do
        if type(network)=='table' and type(network.url)=='string' and network.url:match('^https?://') then
          urls[#urls+1]=network.url:sub(1,2000)
        end
      end
      items[#items+1]={id=event.id,name=event.name:sub(1,300),description=type(event.description)=='string' and event.description:sub(1,3000) or '',time=time,url=urls[1] or '',urls=urls}
    end
  end
  return {items=items}
end
-- Summary ratings are aggregate snapshots, not individual user reviews.
function M.highlights(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local gamekey=string.format('%.0f',game)
  local details=igdb_request('games','fields url; where id = '..gamekey..';',86400)
  local awards,awardsErr=igdb_request('award_entries','fields winner,award_category.name,award_category.award_ceremony.event.name,award_category.award_ceremony.event.start_time,award_category.award_ceremony.event.live_stream_url; where game = '..gamekey..'; limit 100;',86400)
  if not awards then return {error=awardsErr or 'Could not retrieve IGDB awards.'} end
  local items={}
  local winners,latest={},0
  for _,entry in ipairs(awards) do
    local category=type(entry.award_category)=='table' and entry.award_category or {}
    local ceremony=type(category.award_ceremony)=='table' and category.award_ceremony or {}
    local event=type(ceremony.event)=='table' and ceremony.event or {}
    local time=tonumber(event.start_time)
    if entry.winner==true and tonumber(entry.id) and type(category.name)=='string' and category.name~='' and time and time>0 then
      local name=type(event.name)=='string' and event.name~='' and event.name or 'Award ceremony'
      winners[#winners+1]={time=time,text=category.name:sub(1,200)..' ('..name:sub(1,200)..')'}
      latest=math.max(latest,time)
    end
  end
  table.sort(winners,function(a,b) if a.time==b.time then return a.text<b.text end return a.time>b.time end)
  if #winners>0 then
    local lines={}
    for _,line in ipairs(winners) do lines[#lines+1]=line.text end
    local url=type(details)=='table' and type(details[1])=='table' and type(details[1].url)=='string' and details[1].url:match('^https?://') and details[1].url or ''
    items[#items+1]={id='highlights',name='Awards',description=table.concat(lines,' - '),time=latest,url=url}
  end
  return {items=items}
end
return M

end
local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')
local logger = require('logger')
local ok,err=pcall(require('phalk_config').initialize)
if not ok then logger.warn('PhalkLibrary configuration initialization failed: '..tostring(err)) end
local function log(message)
  pcall(function()
    local config=require('phalk_config')
    config.ensure()
    local path=config.path('diagnostic.log')
    local file = io.open(path, 'a')
    if file then file:write(os.date('%Y-%m-%d %H:%M:%S '), message, '\n'); file:close() end
  end)
end

function GetSteamLinks() return json.encode(require('links').library()) end

local artworkFiles = {
  [0] = 'library_600x900.jpg',
  [1] = 'library_hero.jpg',
  [2] = 'logo.png',
  [3] = 'header.jpg'
}

local artworkJobs = {}
local artworkSequence = 0

local function startArtworkJob(executable, args, file)
  local config = require('phalk_config')
  config.ensure()
  artworkSequence = artworkSequence + 1
  local token = tostring(os.time()) .. '-' .. artworkSequence
  local path = config.path('artwork-' .. token .. '.tmp')
  local output = path..'.log'
  args[#args+1] = '--output'
  args[#args+1] = path
  local handle, err = require('bgm_process').spawn(executable, args, output)
  if not handle then
    os.remove(output)
    log('Artwork process: '..tostring(err))
    return '{}'
  end
  artworkJobs[token] = {handle=handle,path=path,file=file}
  return json.encode({token=token})
end

local function downloadArtwork(url, file)
  local curl = fs.join(os.getenv('SystemRoot') or 'C:\\Windows','System32','curl.exe')
  return startArtworkJob(curl, {
    '-q','--fail','--silent','--max-time','15','--max-filesize','10485760',url
  }, file)
end

function GetIgdbArtwork(image)
  if type(image) ~= 'string' or not image:match('^[%w_%-]+$') then return '{}' end
  return downloadArtwork('https://images.igdb.com/igdb/image/upload/t_original/'..image..'.jpg', 'igdb')
end

function GetSteamArtwork(payload)
  local request = json.decode(payload)
  local id, file = tonumber(request.appid), artworkFiles[tonumber(request.slot)]
  if not file or not id or id < 1 or id >= 2147483648 or id % 1 ~= 0 then return '{}' end
  local url = 'https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/' .. id .. '/' .. file
  return downloadArtwork(url, file)
end

function PollSteamArtwork(token)
  local job = artworkJobs[token]
  if not job then return '{}' end
  local success, code = require('bgm_process').poll(job.handle)
  if success == nil then return '{"pending":true}' end
  artworkJobs[token] = nil
  local input = success and io.open(job.path,'rb')
  local image = input and input:read(10485761)
  if input then input:close() end
  os.remove(job.path)
  os.remove(job.path..'.log')
  if not image or #image < 1024 or #image > 10485760 then
    log('Artwork failed: '..job.file..' curl='..tostring(code))
    return '{}'
  end
  local format = image:sub(1,8)=='\137PNG\r\n\26\n' and 'png' or 'jpg'
  local signature = format == 'png' and '\137PNG\r\n\26\n' or '\255\216\255'
  if image:sub(1,#signature) ~= signature then return '{}' end
  log('Artwork downloaded: '..job.file..' ('..#image..' bytes)')
  return json.encode({format=format, data=utils.base64_encode(image)})
end

function ShortcutArtworkMask(payload)
  local request = json.decode(payload)
  local account, id = tostring(request.account), tostring(request.appid)
  if not account:match('^%d+$') or not id:match('^%d+$') then return '{}' end
  local grid = fs.join(millennium.steam_path(), 'userdata', account, 'config', 'grid')
  local mask = 0
  if fs.is_directory(grid) then
    local entries = fs.list(grid)
    if type(entries) ~= 'table' then return '{}' end
    local names = {}
    for _, entry in ipairs(entries) do
      if type(entry.name)=='string' then names[entry.name:lower()] = true end
    end
    for index, suffix in ipairs({'p','_hero','_logo',''}) do
      local base = id..suffix
      if names[base..'.jpg'] or names[base..'.png'] or names[base..'.jpeg'] or
         names[base..'.webp'] or names[base..'.gif'] or names[base..'.avif'] then
        mask = mask + 2^(index-1)
      end
    end
  end
  return json.encode({mask=mask})
end

function ReportArtwork(message)
  log('Artwork: '..tostring(message):sub(1,500))
  return '{}'
end

function SetSteamLink(payload)
  if type(payload)~='string' or not payload:match('^%s*{') then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set(data))
end
function SetAutomaticSteamLink(payload)
  if type(payload)~='string' or #payload>4096 then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set_auto(data))
end
function SetShortcutPreferences(payload)
  if type(payload)~='string' or #payload>4096 then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set_preferences(data))
end
local steamAchievementSchemas={}
function GetSteamAchievementSchema(appid)
  local native=tonumber(appid)
  if not native or native~=math.floor(native) or native<=0 or native>=2147483648 then return '{"error":"Invalid Steam AppID."}' end
  local cached=steamAchievementSchemas[native]
  if cached and os.time()-cached.at<86400 then return cached.value end
  local ok,http=pcall(require,'http')
  if not ok or type(http.get)~='function' then return '{"error":"Steam community HTTP service is unavailable."}' end
  local good,response=pcall(http.get,'https://steamcommunity.com/stats/'..string.format('%.0f',native)..'/achievements/?l=english',{timeout=12,user_agent='PhalkLibrary',headers={Accept='text/html'}})
  if not good or type(response)~='table' or tonumber(response.status)~=200 or type(response.body)~='string' or #response.body>8*1024*1024 then
    return '{"error":"Could not download the public Steam achievement schema."}'
  end
  local marker=response.body:find('id="valve-ssr-data"',1,true)
  local start=marker and response.body:find('>',marker,true)
  local finish=start and response.body:find('</script>',start+1,true)
  if not finish then return '{"error":"Steam community did not return its achievement data."}' end
  local parsed,initial=pcall(json.decode,response.body:sub(start+1,finish-1))
  local queryData=parsed and type(initial)=='table' and initial.renderContext and initial.renderContext.queryData
  local decoded,queries=false,nil
  if type(queryData)=='string' then decoded,queries=pcall(json.decode,queryData) end
  if not decoded or type(queries)~='table' or type(queries.queries)~='table' then return '{"error":"Steam achievement data could not be decoded."}' end
  for _,query in ipairs(queries.queries) do
    local key=query.queryKey;local data=query.state and query.state.data
    if type(key)=='table' and key[1]=='achievements' and tonumber(key[2])==native and (key[3]=='schema_v2' or key[3]=='schema') and type(data)=='table' and type(data.groups)=='table' then
      data.appid=native
      local value=json.encode(data);steamAchievementSchemas[native]={at=os.time(),value=value};return value
    end
  end
  return '{"error":"Steam did not publish an achievement schema for this game."}'
end
function SearchSteamGames(term) return json.encode(require('links').search(term)) end
function SteamGameDetails(appid) return json.encode(require('links').details(appid)) end
function SearchIgdbGames(term) local result=require('igdb').search(term);if result.error then log('IGDB: '..result.error) end;return json.encode(result) end
function GetIgdbSteamAppId(game_id) return json.encode(require('igdb').steam_appid(game_id)) end
function GetIgdbLogos(game_id) return json.encode(require('igdb').logos(game_id)) end
function GetIgdbMedia(game_id) return json.encode(require('igdb').media(game_id)) end
function GetIgdbEvents(game_id) local result=require('igdb').events(game_id);if result.error then log('IGDB events: '..result.error) end;return json.encode(result) end
function GetIgdbHighlights(game_id) local result=require('igdb').highlights(game_id);if result.error then log('IGDB highlights: '..result.error) end;return json.encode(result) end


function LogOffWindows()
  if not require('platform').is_windows() then return json.encode({error='Available only on Windows'}) end
  local ok = os.execute('shutdown.exe /l')
  return json.encode({ok=ok==true or ok==0})
end

-- BEGIN FRONTEND
local frontend = [==========[
const MILLENNIUM_IS_CLIENT_MODULE = true, pluginName = 'PhalkNonSteamLibrary';
(window.PLUGIN_LIST ||= {})[pluginName] ||= {};
const PluginEntryPointMain = () => ({default: function start() {
  window.PhalkNonSteamLibrary?.onDismount?.();
  let stopped = false, scanTimer, nativeTimer, busy = false, cursor = 0, account, webpack;
  let clientScanAt=0, linkTimer, autoLinkTimer, currentLink, linkBusy=false;
  let panelTimer, lastSelection, linksReady=false, priorityPending=false;
  const autoInflight=new Map(), metadataInflight=new Map(), mediaInflight=new Map(), mediaRetry=new Map();
  const cachedLinksKey='PhalkLocalAchievements.links.v3';
  const backgroundRetry=new Map();
  const itemsOf=result=>Array.isArray(result?.items)?result.items:Object.values(result?.items || {});
  function matchIgdb(result,name){
    const wanted=matchName(name);
    return itemsOf(result).filter(game=>matchName(game.name)===wanted);
  }
  function rankIgdbPopularity(a,b){
    const dateA=String(a.release_date||''),dateB=String(b.release_date||'');
    return dateB.localeCompare(dateA)||
      (Number(b.follows)||0)-(Number(a.follows)||0)||
      (Number(b.total_rating_count)||0)-(Number(a.total_rating_count)||0)||
      (Number(b.hypes)||0)-(Number(a.hypes)||0)||Number(a.id)-Number(b.id);
  }
  const gallery = new Map(), restoredRows=new Set(), igdbSearchInflight=new Map();
  const cacheDay=86400000, rowPrefix='PhalkLocalAchievements.rows.v2.', igdbPrefix='PhalkLocalAchievements.igdb.v2.';
  // One-time reset requested by the user; leave saved links and other caches intact.
  try{
    const marker='PhalkLocalAchievements.igdb.reset.20261215';
    if(!localStorage.getItem(marker)){
      const keys=[];for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(key?.startsWith('PhalkLocalAchievements.igdb.'))keys.push(key);}
      for(const key of keys)localStorage.removeItem(key);
      localStorage.setItem(marker,'1');
    }
  }catch(e){console.warn('[PhalkLocalAchievements] IGDB cache reset failed',e);}

  function cacheRead(key){try{return JSON.parse(localStorage.getItem(key)||'null');}catch{return null;}}
  function cacheWrite(key,value){
    let raw;try{raw=JSON.stringify(value);localStorage.setItem(key,raw);return true;}catch(e){if(e?.name!=='QuotaExceededError'&&e?.code!==22)return false;}
    if(!raw||!(key.startsWith(rowPrefix)||key.startsWith(igdbPrefix)))return false;
    try{
      const candidates=[];
      for(let i=0;i<localStorage.length;i++){const k=localStorage.key(i);if(k&&k!==key&&(k.startsWith(rowPrefix)||k.startsWith(igdbPrefix)))candidates.push([k,Number(cacheRead(k)?.at)||0]);}
      candidates.sort((a,b)=>a[1]-b[1]);
      for(const [k] of candidates){localStorage.removeItem(k);try{localStorage.setItem(key,raw);return true;}catch{}}
    }catch{}
    return false;
  }
  function searchIgdb(term){
    const key=igdbPrefix+'search.popularity.v1.'+encodeURIComponent(matchName(term)),old=cacheRead(key);
    if(old&&Date.now()-old.at<(itemsOf(old.value).length?7*cacheDay:cacheDay))return Promise.resolve(old.value);
    if(igdbSearchInflight.has(key))return igdbSearchInflight.get(key);
    const task=Promise.resolve().then(()=>rpc('SearchIgdbGames',{term})).then(value=>{
      if(value&&!value.error&&value.items&&typeof value.items==='object'){cacheWrite(key,{at:Date.now(),value});return value;}
      return old?.value||value;
    }).finally(()=>igdbSearchInflight.delete(key));
    igdbSearchInflight.set(key,task);return task;
  }
  const scanDue=new Map(), schemaCache=new Map(), iconCache=new Map(), activityAttempted=new Set();
  const officialIcons=new Map(), officialInflight=new Map(), officialRetry=new Map();
  let officialSchemaModule;
  const officialCachePrefix='PhalkLocalAchievements.officialIcons.v1.';
  const templateCachePrefix='PhalkLocalAchievements.steamTemplates.v1.';
  let selectedScan;
  const releaseTime=value=>Date.parse(/^\d{4}-\d{2}-\d{2}$/.test(value||'')?value+'T12:00:00':value||'');
  let runningTimer, toastStore;
  const runningSessions=new Map();
  const rows = new Map(), clients = new Set(), subscriptions = new Map(), pinned = new Map();
  let steamLinks={};try{steamLinks=JSON.parse(localStorage.getItem(cachedLinksKey)||'{}')||{};}catch{} const metadata=new Map(), metadataOriginal=new Map(), metadataRetry=new Map();
  let activityDispose,publishNativeActivity;
  const log = (...args) => console.info('[PhalkLocalAchievements]', ...args);
  const rpc = (method, args = {}) => {
    const api = typeof Millennium !== 'undefined' ? Millennium : (window.Millennium || window.MILLENNIUM_API?.Millennium);
    if (!api?.callServerMethod) throw Error('Millennium.callServerMethod unavailable');
    return Promise.resolve(api.callServerMethod(pluginName, method, args)).then(value => {
      if (value && typeof value === 'object' && 'returnValue' in value) value = value.returnValue;
      if (typeof value === 'string') { try { value = JSON.parse(value); if (typeof value === 'string') value = JSON.parse(value); } catch {} }
      return value;
    });
  };
  const shortcutClassificationPatches=new Map();
  const shortcutNativeMethods=new Map(), shortcutIdentityDepth=new WeakMap();
  const isShortcutApp=app=>(Number(app?.appid)>>>0)>=0x80000000;
  // These synchronous Steam methods require the real shortcut identity for
  // launching and icon loading. Keep the exception scoped to the exact app.
  function preserveShortcutMethod(target,key,selectApp) {
    let owner=target;
    while (owner && !Object.hasOwn(owner,key)) owner=Object.getPrototypeOf(owner);
    if (!owner || shortcutNativeMethods.get(owner)?.has(key)) return;
    const descriptor=Object.getOwnPropertyDescriptor(owner,key),original=descriptor?.value;
    if (typeof original!=='function' || (!descriptor.writable && !descriptor.configurable)) return;
    function nativeShortcutMethod(...args) {
      const app=selectApp(this,args);
      if (!isShortcutApp(app)) return original.apply(this,args);
      const depth=shortcutIdentityDepth.get(app)||0;
      shortcutIdentityDepth.set(app,depth+1);
      try { return original.apply(this,args); }
      finally {
        if (depth) shortcutIdentityDepth.set(app,depth);
        else shortcutIdentityDepth.delete(app);
      }
    }
    Object.defineProperty(owner,key,{...descriptor,value:nativeShortcutMethod});
    if (!shortcutNativeMethods.has(owner)) shortcutNativeMethods.set(owner,new Map());
    shortcutNativeMethods.get(owner).set(key,()=>{
      if (owner[key]===nativeShortcutMethod) Object.defineProperty(owner,key,descriptor);
    });
  }
  function customArtworkMask(overview) {
    // Steam stores JPG slots in bits 0–3 and PNG slots in bits 4–7.
    const flags = Number(overview?.custom_images_found);
    return (flags | (flags >>> 4)) & 15;
  }

  let restoreShortcutLogo;
  function installShortcutLogoPosition() {
    const store = window.appDetailsStore;
    const original = store?.GetLogoImages;
    if (typeof original !== 'function' || restoreShortcutLogo) return;
    function getLogoImages(overview, ...args) {
      const images = original.call(this, overview, ...args);
      // Steam uses undefined for default positioning and null to hide the logo.
      // Our shortcut classification bypasses its conversion from null to undefined.
      if (isShortcutApp(overview) && images?.logoPosition === null &&
          images.rgLogoImages?.length && (customArtworkMask(overview) & 4)) {
        return {...images, logoPosition: undefined};
      }
      return images;
    }
    store.GetLogoImages = getLogoImages;
    restoreShortcutLogo = () => {
      if (store.GetLogoImages === getLogoImages) store.GetLogoImages = original;
      restoreShortcutLogo = undefined;
    };
  }
  function restoreShortcutClassification() {
    restoreShortcutLogo?.();
    for (const undo of shortcutClassificationPatches.values()) undo();
    shortcutClassificationPatches.clear();
    for (const methods of shortcutNativeMethods.values()) for (const undo of methods.values()) undo();
    shortcutNativeMethods.clear();
  }
  function installShortcutClassification(app) {
    if (!app) return;
    preserveShortcutMethod(app,'GetGameID',self=>self);
    preserveShortcutMethod(app,'GetPreservedState',self=>self);
    let owner=app;
    while (owner && !Object.hasOwn(owner,'BIsModOrShortcut')) owner=Object.getPrototypeOf(owner);
    if (!owner || shortcutClassificationPatches.has(owner)) return;
    const descriptor=Object.getOwnPropertyDescriptor(owner,'BIsModOrShortcut');
    const original=descriptor?.value;
    if (typeof original!=='function' || (!descriptor.writable && !descriptor.configurable)) return;
    function classify(...args) {
      if (isShortcutApp(this) && !shortcutIdentityDepth.has(this)) return false;
      return original.apply(this,args);
    }
    Object.defineProperty(owner,'BIsModOrShortcut',{...descriptor,value:classify});
    shortcutClassificationPatches.set(owner,()=>{
      if (owner.BIsModOrShortcut===classify) Object.defineProperty(owner,'BIsModOrShortcut',descriptor);
    });
  }
  function classifyLibraryShortcuts(apps) {
    installShortcutLogoPosition();
    preserveShortcutMethod(window.appStore,'GetIconURLForApp',(_self,args)=>args[0]);
    if (!apps?.values) return;
    for (const app of apps.values()) {
      if (isShortcutApp(app)) installShortcutClassification(app);
    }
  }
  // @HOME_PLAYTIME@
  function acceptLinks(value){if(!value||typeof value!=='object')return;let changed=false;for(const id of new Set([...Object.keys(steamLinks),...Object.keys(value)])){if(JSON.stringify(steamLinks[id])!==JSON.stringify(value[id])){changed=true;restoreMetadata(Number(id));metadata.delete(Number(id));metadataRetry.delete(Number(id));}}steamLinks=value;for(const [id,row] of rows){if(row.source==='ra-template'&&(row.steamApp||0)!==officialApp(id))unpublishManualRow(id);}cacheWrite(cachedLinksKey,value);refreshOfficialIcons();if(linksReady){syncSelectedController(viewedApp());scheduleControllerSync();}if(changed)refreshFriendsGameplayInfo();const id=Number(viewedApp())>>>0;if(changed&&id>=0x80000000&&linked(id)?.steam_appid){scanDue.delete(String(id));scan(true);}}
  async function loadLinks(){const state=await rpc('GetSteamLinks');if(state?.error)throw Error(state.error);acceptLinks(state?.links);return steamLinks;}
  function publishLibraryData(){publishNativeActivity?.(viewedApp());}
  function mediaKey(link){return igdbPrefix+'media.native.'+encodeURIComponent(String(link.igdb_id||matchName(link.overrides?.name||link.name)));}
  function getMedia(id){const link=linked(id);if(!link||link.steam_appid)return [];if(Array.isArray(link.media)&&link.media.length)return link.media;const key=mediaKey(link);if(!gallery.has(key))gallery.set(key,cacheRead(key)||null);return gallery.get(key)?.value||[];}
  async function fetchMedia(id,link){
    if(!link||link.steam_appid)return;
    const key=mediaKey(link),old=gallery.get(key)||cacheRead(key);
    if(old&&Date.now()-old.at<7*cacheDay&&(!link.igdb_id||old.urlChecked))return;
    if(!link.igdb_id&&Array.isArray(link.media)&&link.media.length)return;
    if(mediaInflight.has(key))return mediaInflight.get(key);
    if(Date.now()<(mediaRetry.get(key)||0))return;
    mediaRetry.set(key,Date.now()+30000);
    const task=(async()=>{try{
      let game;
      if (link.igdb_id) {
        game=await rpc('GetIgdbMedia',{game_id:String(link.igdb_id)});
      } else {
        const term=link.overrides?.name||link.name;
        const result=await searchIgdb(term);
        if (!result || result.error) return;
        const hits=matchIgdb(result,term);
        if (hits.length===1) game=hits[0];
      }
      const current=linked(id);if(!game||stopped||!current||current.steam_appid||mediaKey(current)!==key)return;
      if(!Array.isArray(game.media))return;
      const entry={at:Date.now(),value:game.media,url:igdbGameUrl(game.url),urlChecked:!!link.igdb_id};gallery.set(key,entry);cacheWrite(key,entry);
      if(JSON.stringify(old?.value||[])!==JSON.stringify(entry.value)){publishLibraryData();retryCommunityData(id);}
    }catch(e){log('IGDB media',e);}finally{mediaInflight.delete(key);}})();
    mediaInflight.set(key,task);return task;
  }
  function igdbGameUrl(value) {
    if (typeof value!=='string') return;
    try {
      const url=new URL(value);
      if (url.origin==='https://www.igdb.com' && /^\/games\/[a-z0-9-]+\/?$/i.test(url.pathname)) {
        return url.origin+url.pathname;
      }
    } catch {}
  }
  function shortcutIgdbDestination(id) {
    const link=linked(id);
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0);
    const name=link?.overrides?.name||link?.name||app?.display_name;
    return name?'https://www.phalk.net/profiles/game?name='+encodeURIComponent(name):'https://www.phalk.net/profiles/game';
  }
  function openShortcutProfile(id){
    const destination=shortcutIgdbDestination(id),ui=window.SteamUIStore;
    const navigator=ui?.ActiveWindowInstance?.Navigator||ui?.WindowStore?.MainWindowInstance?.Navigator||window.tempNavStore?.GetNavigator?.();
    if(typeof navigator?.SteamWeb==='function'){navigator.SteamWeb(destination);return;}
    window.open?.(destination,'_blank','noopener');
  }
  const libraryCommunityLinkTypes=new Set(['GameHub','GameHubDiscussions','GameHubGuides','HelpAppPage']);
  let installedLibraryUrlStore,restoreLibraryUrls;
  function installLibraryUrls() {
    const store=window.urlStore;
    if (!store || installedLibraryUrlStore===store ||
        typeof store.BuildStoreAppURL!=='function'||typeof store.ResolveURL!=='function'||
        typeof store.BuildSteamURL!=='function') return;
    restoreLibraryUrls?.();
    const saved=[];
    function hook(key,wrap) {
      const descriptor=Object.getOwnPropertyDescriptor(store,key);
      const original=store[key];
      const method=wrap(original);
      store[key]=method;
      saved.push(()=>{
        if (store[key]!==method)return;
        if (descriptor) Object.defineProperty(store,key,descriptor);
        else delete store[key];
      });
    }
    restoreLibraryUrls=()=>{
      for(const undo of saved.reverse())undo();
      installedLibraryUrlStore=undefined;restoreLibraryUrls=undefined;
    };
    try {
      hook('BuildStoreAppURL',original=>function(appid,source,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||source!=='primarylinks')return original.call(this,appid,source,...args);
        const native=officialApp(id);
        return native?original.call(this,native,source,...args):shortcutIgdbDestination(id);
      });
      for(const key of ['ResolveURL','BuildSteamURL'])hook(key,original=>function(kind,appid,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||!libraryCommunityLinkTypes.has(kind))return original.call(this,kind,appid,...args);
        const native=officialApp(id);
        return native?original.call(this,kind,native,...args):shortcutIgdbDestination(id);
      });
      installedLibraryUrlStore=store;
    } catch(error) {
      restoreLibraryUrls();
      log('Library link resolver',error);
    }
  }
  function infoFromLink(link,details={}){const o=link.overrides||{},split=x=>String(x||'').split(',').map(s=>s.trim()).filter(Boolean);return {name:o.name||details?.name||link.name||'',description:o.description||String(details?.description||'').replace(/<[^>]*>/g,' '),developers:o.developers?split(o.developers):Array.isArray(details?.developers)?details.developers:split(details?.developers),publishers:o.publishers?split(o.publishers):Array.isArray(details?.publishers)?details.publishers:split(details?.publishers),release_date:o.release_date||details?.release_date||''};}
  function immediateInfo(id){const link=linked(id);if(!link)return;const old=metadata.get(id);if(old)return old;const info=infoFromLink(link);if(!link.steam_appid||info.description){metadata.set(id,info);return info;}}
  const linked=id=>steamLinks[String(Number(id)>>>0)];
  const autoLinkRetry=new Map();let autoLinkCursor=0;
  const matchName=name=>String(name||'').normalize('NFKC').trim().replace(/\s+/g,' ').toLocaleLowerCase();
  async function autoLinkViewed(priority=false){
    clearTimeout(autoLinkTimer);
    if(stopped||!qolSettings.autoLink)return;
    let claimed;try{
      const selected=viewedApp(),apps=window.appStore?.m_mapApps;if(!apps)return;
      let id=selected;
    if(!id||id<0x80000000||linked(id)?.dont_link||linked(id)?.steam_appid||Date.now()<(autoLinkRetry.get(id)||0)){
        if(priority)return;
        const candidates=[...apps.values()].filter(a=>(Number(a?.appid)>>>0)>=0x80000000&&!linked(a.appid)?.dont_link&&Date.now()>=(backgroundRetry.get(Number(a.appid)>>>0)||0)&&!linked(a.appid)?.steam_appid&&Date.now()>=(autoLinkRetry.get(Number(a.appid)>>>0)||0));
        if(!candidates.length)return;id=Number(candidates[autoLinkCursor++%candidates.length].appid)>>>0;
      }
      const app=apps.get(id)||apps.get(id|0),name=String(app?.display_name||'').trim(),wanted=matchName(name);
      if(wanted.length<2||autoInflight.has(id))return;autoInflight.set(id,true);claimed=id;
      (id===selected?autoLinkRetry:backgroundRetry).set(id,Date.now()+300000);
      const local=[];
      for(const [key,value] of apps){const native=Number(value?.appid??key)>>>0;if(native>0&&native<0x80000000&&matchName(value?.display_name)===wanted)local.push({appid:native,name:value.display_name});}
      let matches=local;
      if(!matches.length && id===selected){
        if(linked(id)?.overrides?.description){fetchMedia(id,linked(id));return;}
        const result=await rpc('SearchSteamGames',{term:name});
        if(result?.error){autoLinkRetry.delete(id);return;}
        matches=itemsOf(result).filter(item=>matchName(item.name)===wanted);
      }
      const unique=[...new Map(matches.map(item=>[item.appid,item])).values()];
      if(stopped||!qolSettings.autoLink||linked(id)?.dont_link||linked(id)?.steam_appid)return;
      if(unique.length===0&&id===selected&&!linked(id)?.overrides?.description){
        const found=await searchIgdb(name);
        if(found?.error){log('IGDB',found.error);autoLinkRetry.set(id,Date.now()+30000);return;}
        const games=matchIgdb(found,name).sort(rankIgdbPopularity);
        if(stopped||!qolSettings.autoLink||linked(id)?.dont_link||linked(id)?.steam_appid||linked(id)?.overrides?.description||games.length===0)return;
        const game=games[0],overrides={};
        for(const k of ['name','description','developers','publishers','release_date'])if(game[k])overrides[k]=game[k];
        if(!Object.keys(overrides).length)return;
        Object.assign(overrides,linked(id)?.overrides || {});
        const saved=await rpc('SetSteamLink',{payload:JSON.stringify({appid:id,name:game.name,overrides,igdb_id:game.id,media:game.media})});
        if(saved?.ok){acceptLinks(saved.links);metadata.delete(id);metadataRetry.delete(id);publishLibraryData();if(viewedApp()===id){clearTimeout(linkTimer);refreshViewedMetadata();}}
        return;
      }
      if(unique.length!==1)return;
      const result=await rpc('SetAutomaticSteamLink',{payload:JSON.stringify({appid:id,steam_appid:unique[0].appid,name:unique[0].name})});
      if(result?.ok){acceptLinks(result.links);metadata.delete(id);metadataRetry.delete(id);publishLibraryData();if(viewedApp()===id){clearTimeout(linkTimer);refreshViewedMetadata();}}
    }catch(e){console.warn('[PhalkLocalAchievements] automatic link',e);}
    finally{if(claimed!==undefined)autoInflight.delete(claimed);if(!stopped){clearTimeout(autoLinkTimer);autoLinkTimer=setTimeout(autoLinkViewed,2000);}}
  }
  const artworkRetry = new Map();
  let artworkFocus, artworkSince, artworkBusy = false;

  async function fillArtwork(id, app, native) {
    const accountId = () => String(window.appStore?.m_cm?.steamid?.GetAccountID?.() ||
      window.friendStore?.currentUserSteamID?.GetAccountID?.() || '');
    const account = accountId();
    if (!account) return;
    const current = () => !stopped && artworkFocus === id && artworkTarget() === id && accountId() === account;
    const readMask = async () => {
      const state = await rpc('ShortcutArtworkMask', {payload: JSON.stringify({account, appid: String(id)})});
      if (!Number.isInteger(state?.mask)) throw Error('Steam grid unavailable');
      return state.mask;
    };
    let occupied = await readMask();
    const missing = slot => {
      const overview = window.appStore?.m_mapApps?.get(id) || window.appStore?.m_mapApps?.get(id|0);
      return overview && !((occupied | customArtworkMask(overview)) & (1 << slot));
    };
    let searched = false, igdb;
    for (const slot of [0, 1, 2, 3]) {
      if (!current()) return;
      if (!missing(slot)) continue;
      try {
        let image;
        if (!native && !searched) {
          searched = true;
          const result = await rpc('SearchSteamGames', {term: app.display_name});
          const matches = itemsOf(result).filter(item => matchName(item.name) === matchName(app.display_name));
          if (matches.length === 1) native = Number(matches[0].appid);
        }
        if (native) {
          image = await artworkResult('GetSteamArtwork', {payload: JSON.stringify({appid: native, slot})});
        }
        if (!image?.data && current() && missing(slot)) {
          if (!igdb) igdb = artworkIgdbGame(id, app.display_name);
          const game = await igdb;
          let candidates;
          if (slot === 2) {
            const result = game?.id && await rpc('GetIgdbLogos', {game_id: String(game.id)});
            candidates = Array.isArray(result?.logos) ? result.logos : Object.values(result?.logos || {});
          } else {
            candidates = slot === 0 ? [game?.cover] : (game?.media || [])
            .filter(item => item.kind === 'artwork' || item.kind === 'screenshot')
            .sort((a, b) => Number(b.kind === 'artwork') - Number(a.kind === 'artwork'))
              .map(item => item.image);
          }
          if (!candidates.some(Boolean)) log('IGDB artwork unavailable', id, slot);
          for (const name of candidates.slice(0, 4)) {
            if (!current() || !missing(slot)) return;
            if (!name || !/^[a-z0-9_-]+$/i.test(name)) continue;
            image = await prepareIgdbArtwork(name, slot);
            if (image) break;
          }
        }
        if (image?.data?.length > 1365 && current() && missing(slot)) {
          occupied |= await readMask();
          if (!current() || !missing(slot)) continue;
          await SteamClient.Apps.SetCustomArtworkForApp(Number(app.appid), image.data, image.format, slot);
          occupied |= 1 << slot;
          await rpc('ReportArtwork', {message: id + ' slot ' + slot + ' submitted'});
        }
      } catch (error) {
        log('Steam artwork', error);
        await rpc('ReportArtwork', {message: id + ' slot ' + slot + ' ' + String(error)});
      }
    }
  }

  async function artworkIgdbGame(id, name) {
    const link = linked(id);
    let game;
    if (link?.igdb_id) {
      game = await rpc('GetIgdbMedia', {game_id: String(link.igdb_id)});
    } else {
      const result = await searchIgdb(name);
      const matches = matchIgdb(result, name).sort(rankIgdbPopularity);
      game = matches[0];
    }
    if (game?.error) log('IGDB artwork', game.error);
    return {id: link?.igdb_id || game?.id, cover: game?.cover, media: game?.media?.length ? game.media : link?.media};
  }

  async function artworkResult(method, args) {
    const job = await rpc(method, args);
    if (!job?.token) return;
    let result;
    do {
      await new Promise(resolve => setTimeout(resolve, 250));
      result = await rpc('PollSteamArtwork', {token: job.token});
    } while (result?.pending);
    return result;
  }

  async function prepareIgdbArtwork(name, slot) {
    const image = await artworkResult('GetIgdbArtwork', {image: name});
    if (!image?.data) return;
    const [width, height] = slot === 0 ? [600, 900] : slot === 1 ? [3840, 1240] : [920, 430];
    const response = await fetch('data:image/' + image.format + ';base64,' + image.data);
    const bitmap = await createImageBitmap(await response.blob());
    try {
      if (slot === 2) {
        if (image.format !== 'png') return;
        const scale = Math.min(1, 1280 / bitmap.width, 720 / bitmap.height);
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(bitmap.width * scale));
        canvas.height = Math.max(1, Math.round(bitmap.height * scale));
        canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
        return {format: 'png', data: canvas.toDataURL('image/png').split(',')[1]};
      }
      const ratio = bitmap.width / bitmap.height;
      if (bitmap.width < width / (slot === 1 ? 5 : 3)) return;
      if (slot === 0 ? ratio >= 1 : ratio < 1.2) return;
      const canvas = document.createElement('canvas');
      canvas.width = width;
      canvas.height = height;
      const ctx = canvas.getContext('2d');
      const scale = Math.max(width / bitmap.width, height / bitmap.height);
      if (slot === 1 && ratio < 2) {
        // Keep the entire screenshot visible on an ultrawide header.
        ctx.filter = 'blur(48px) brightness(65%)';
        ctx.drawImage(bitmap, -100, -100, width + 200, height + 200);
        ctx.filter = 'none';
        const fittedWidth = height * ratio;
        ctx.drawImage(bitmap, (width - fittedWidth) / 2, 0, fittedWidth, height);
      } else {
        ctx.drawImage(bitmap, (width - bitmap.width * scale) / 2,
          (height - bitmap.height * scale) / 2, bitmap.width * scale, bitmap.height * scale);
      }
      return {format: 'jpg', data: canvas.toDataURL('image/jpeg', 0.93).split(',')[1]};
    } finally { bitmap.close(); }
  }

  function artworkTarget() {
    const selected = viewedApp();
    if (window.SteamUIStore?.MainInstanceUIMode === 4) return selected;
    const surface = window.SteamUIStore?.MainWindow?.BrowserWindow || window;
    const element = surface.document?.activeElement?.closest?.('[data-appid],[data-app-id],a[href*="/app/"]');
    const value = element?.dataset?.appid || element?.dataset?.appId ||
      element?.getAttribute('href')?.match(/\/app\/(\d+)/)?.[1];
    return (Number(value) >>> 0) || selected;
  }

  function watchArtwork(id) {
    if (id !== artworkFocus) {
      artworkFocus = id;
      artworkSince = Date.now();
    }
    if (!id || id < 0x80000000 || artworkBusy || Date.now() - artworkSince < 450 ||
        !window.SteamClient?.Apps?.SetCustomArtworkForApp) return;
    const apps = window.appStore?.m_mapApps;
    const app = apps?.get(id) || apps?.get(id|0);
    if (!app?.display_name || customArtworkMask(app) === 15) return;
    const native = Number(linked(id)?.steam_appid);
    const key = id + ':' + (native || matchName(app.display_name));
    if (Date.now() < (artworkRetry.get(key) || 0)) return;
    artworkRetry.set(key, Date.now() + 300000);
    artworkBusy = true;
    fillArtwork(id, app, native).catch(error => log('Steam artwork', error))
      .finally(() => { artworkBusy = false; });
  }

  function watchSelectedShortcut(){
    if(stopped)return;clearTimeout(panelTimer);
    installShortcutLogoPosition();
    try { watchArtwork(artworkTarget()); } catch (error) { log("Artwork focus", error); }
    try{installActivityLinks();installFriendsGameplayInfo();watchControllerPanelDetails();const id=viewedApp(),changed=lastSelection!==id;watchExternalPlaytimeFocus(id);if(changed)lastSelection=id;syncSelectedController(id);syncControllerPanel(id);if(changed){if(id>0)prepareSelected(id,true);if(id>=0x80000000){const info=immediateInfo(id);if(info&&!officialApp(id))applyMetadata(id,info,false);installNativeActivity();installCommunityLoader();retryCommunityData(id);publishLibraryData();priorityPending=true;refreshOfficialIcons();scan();refreshViewedMetadata();if(linksReady)autoLinkViewed(true);}}}
    catch(e){log('Selected shortcut',e);}finally{if(!stopped)panelTimer=setTimeout(watchSelectedShortcut,100);}
  }
  function queryClients() {
    if (!clients.size || Date.now()-clientScanAt>=30000) {
    clientScanAt=Date.now();
    const documents = [];
    try { for (const w of globalThis.SteamUIStore?.WindowStore?.SteamUIWindows || []) if (w?.BrowserWindow?.document) documents.push(w.BrowserWindow.document); } catch {}
    if (typeof document !== 'undefined') documents.push(document);
    for (const doc of documents) try {
      let inspected = 0;
      for (const el of doc.querySelectorAll('div')) {
        const key = Object.keys(el).find(k => k.startsWith('__reactFiber')); if (!key) continue;
        let fiber = el[key];
        for (let n=0; fiber && n<400; n++, fiber=fiber.return) {
          const props = fiber.memoizedProps;
          for (const value of [props?.client, props?.value]) if (typeof value?.getQueryCache === 'function' && typeof value?.setQueryData === 'function') clients.add(value);
        }
        if (++inspected >= 20) break;
      }
    } catch {}
    }
    for (const client of clients) if (!subscriptions.has(client)) try {
      const off = client.getQueryCache().subscribe(event => {
        if(event?.type==='observerRemoved'){achievementIconObservers.get(event.observer)?.();return;}
        if(event?.type==='observerAdded'){
          const key=event.query?.queryKey;
          if(key?.[0]==='achievements'&&['schema','schema_v2'].includes(key[2])&&rows.has(Number(key[1])>>>0)){
            queueMicrotask(()=>{if(!stopped&&(event.query.observers||[]).includes(event.observer))watchAchievementIconObserver(event.observer);});
          }
          return;
        }
        if (event?.type !== 'updated') return;
        const queryKey=event.query?.queryKey;
        if(Array.isArray(queryKey)&&queryKey[0]==='StoreItem'&&queryKey[2]==='default_info'){
          const id=Number(String(queryKey[1]).replace(/^app_/,''))>>>0;
          if(id>=0x80000000&&id===viewedApp()&&event.query?.state?.data?.visible!==true){
            queueMicrotask(()=>{if(!stopped&&id===viewedApp())seedNativeStoreItem(id,client,queryKey[3]);});
          }
          return;
        }
        if (!Array.isArray(queryKey)||queryKey[0]!=='achievements') return;
        const key = JSON.stringify(queryKey), value = pinned.get(key);
        if (!value || !rows.has(value.id)) return;
        if (event.query?.state?.data===value.data || JSON.stringify(event.query?.state?.data) === value.text) return;
        const now = Date.now(); if (now - value.start > 10000) { value.start = now; value.count = 0; }
        if (++value.count <= 5) queueMicrotask(() => { try { if (!stopped && pinned.get(key)===value && rows.has(value.id)) client.setQueryData(value.key, value.data); } catch {} });
      });
      subscriptions.set(client, off);
    } catch {}
    return [...clients];
  }
  function nativeActivityDay(dayBegin,events){
    const sorted=[...events].sort((a,b)=>Number(b.rtEventTime)-Number(a.rtEventTime));
    return {m_rtDayBegin:dayBegin,m_rgEvents:sorted,get dayBegin(){return this.m_rtDayBegin;},get allEvents(){return this.m_rgEvents;},get events(){return this.m_rgEvents.filter(e=>{try{return e?.BCanRender?.()??e?.BIsValid?.()??true;}catch{return false;}});},BHasEvents(){return this.events.length>0;},get isValid(){return this.BHasEvents();},GetLatestEventTime(){return this.m_rgEvents[0]?.rtEventTime??dayBegin;},GetEarliestEventTime(){return this.m_rgEvents.at(-1)?.rtEventTime??dayBegin;},SortEvents(){this.m_rgEvents.sort((a,b)=>b.rtEventTime-a.rtEventTime);},AddEvent(e){this.m_rgEvents.push(e);}};
  }
  const localActivityCache=new Map(), igdbEvents=new Map(), igdbEventsInflight=new Map(), igdbEventsRetry=new Map(), igdbHighlights=new Map(), igdbHighlightsInflight=new Map(), igdbHighlightsRetry=new Map();
  const activityLinkNavigators=new Map();
  const newsSourceDocuments=new Set();
  let localNewsModel,newsStore,libraryNewsTracker;
  const activityNewsHooks=new Map();
  const newsSourceRoute='steam://openurlforpid/0/';
  function hookActivityNews(store,key,handler){
    const original=store[key];
    if(typeof original!=='function')return;
    const hook=function(...args){return handler.apply(this,[original,...args]);};
    store[key]=hook;
    if(!activityNewsHooks.has(store))activityNewsHooks.set(store,[]);
    activityNewsHooks.get(store).push(()=>{
      if(store[key]===hook)store[key]=original;
    });
  }
  function installActivityNewsData(){
    const store=window.partnerEventStore,tracker=window.libraryEventStore;
    if(store!==newsStore){
      for(const restore of activityNewsHooks.get(newsStore)||[])restore();
      activityNewsHooks.delete(newsStore);
      newsStore=store;localNewsModel=undefined;
      if(store){
        hookActivityNews(store,'GetClanEventModel',function(original,gid){
          return localNewsModel&&localNewsModel.GID===gid?localNewsModel:original.call(this,gid);
        });
        hookActivityNews(store,'LoadAdjacentPartnerEventsByEvent',function(original,event,...args){
          if(typeof event?.GID==='string'&&event.GID.startsWith('phalk_igdb_'))return Promise.resolve([]);
          return original.call(this,event,...args);
        });
      }
    }
    if(tracker!==libraryNewsTracker){
      for(const restore of activityNewsHooks.get(libraryNewsTracker)||[])restore();
      activityNewsHooks.delete(libraryNewsTracker);
      libraryNewsTracker=tracker;
      if(tracker)for(const key of ['TrackEventShownToUserByGID','TrackEventClickedByUserByGID']){
        hookActivityNews(tracker,key,function(original,gid,...args){
          if(typeof gid!=='string'||!gid.startsWith('phalk_igdb_'))return original.call(this,gid,...args);
        });
      }
    }
  }
  function newsWebUrl(value){
    if(typeof value!=='string'||!value.trim())return;
    try{
      const url=new URL(value.replaceAll('&amp;','&'));
      if((url.protocol==='http:'||url.protocol==='https:')&&!url.username&&!url.password)return url;
    }catch{}
  }
  function newsYoutubeId(value){
    if(typeof value!=='string')return;
    const url=newsWebUrl(value.startsWith('//')?'https:'+value:value);
    if(!url)return;
    const host=url.hostname.replace(/^(?:www|m)\./,'');
    let id;
    if(host==='youtu.be')id=url.pathname.split('/')[1];
    else if(host==='youtube.com'||host==='youtube-nocookie.com'){
      id=url.pathname==='/watch'?url.searchParams.get('v'):
        url.pathname.match(/^\/(?:embed|shorts|live)\/([\w-]+)\/?$/)?.[1];
    }
    if(typeof id==='string'&&/^[\w-]{11}$/.test(id))return id;
  }
  function prepareLocalNews(id,gid,event){
    if(typeof newsStore?.RegisterClanEvents!=='function')return;
    const {preview,phalkIgdb:item}=event;
    const source=(newsWebUrl(item.url)||newsWebUrl(shortcutIgdbDestination(id)))?.href;
    const description=preview.strSummary;
    const body=description.replace(/<iframe\b[^>]*\bsrc\s*=\s*(["'])(.*?)\1[^>]*>\s*<\/iframe\s*>/gi,
      (frame,_quote,url)=>newsYoutubeId(url)?'':frame).trim().replaceAll('[','\\[');
    const links=[item.url,...Object.values(item.urls||{}),
      ...(description.match(/(?:https?:)?\/\/[^\s<>"'\[\]()]+/gi)||[]).map(url=>url.replace(/[.,!?;]+$/,''))];
    const videos=[...new Set(links.map(newsYoutubeId).filter(Boolean))];
    // The news reader renders its own YouTube player for this BBCode tag.
    const notes=[body,...videos.map(video=>'[previewyoutube='+video+';full][/previewyoutube]')].filter(Boolean).join('\n\n');
    // Use Steam's model factory in an isolated store so local IDs never enter
    // the official event indexes or trigger requests for adjacent announcements.
    const local=new newsStore.constructor();
    local.RegisterClanEvents([{
      gid,appid:0,clan_steamid:String(103582791429521408n+BigInt(id)),
      event_name:preview.strTitle,event_notes:notes,
      event_type:12,rtime32_start_time:preview.rtPostTime,published:true,unlisted:true,
      jsondata:JSON.stringify({localized_subtitle:['IGDB'],read_more_link:source&&newsSourceRoute+source})
    }]);
    const model=local.GetClanEventModel(gid);
    if(!model)return;
    // Keep the shortcut on the library route only, so the news reader
    // has no game or clan artwork to show in its header.
    model.clanSteamID?.SetAccountID?.(0);
    // Local entries have no Steam announcement to vote on or mark as read.
    model.AnnouncementGID=undefined;
    model.bOldAnnouncement=true;
    return model;
  }
  function onNewsSourceClick(event){
    const link=localNewsModel?.jsondata.read_more_link;
    if(!link||event.target?.closest?.('a[href]')?.getAttribute('href')!==link)return;
    const source=newsWebUrl(link.slice(newsSourceRoute.length));
    if(!source)return;
    const ui=window.SteamUIStore,store=ui?.WindowStore;
    const navigator=store?.GetWindowInstanceFromWindow?.(event.currentTarget.defaultView)?.Navigator||
      store?.MainWindowInstance?.Navigator||ui?.ActiveWindowInstance?.Navigator||window.tempNavStore?.GetNavigator?.();
    const open=navigator?.type==='desktop'?navigator.SteamWeb:navigator?.ExternalWeb;
    if(typeof open!=='function')return;
    // Steam's generic link handler sends this URL through WebChat. Open the
    // current local item's source directly with the native browser navigator.
    event.preventDefault();
    event.stopImmediatePropagation();
    open.call(navigator,source.href);
  }
  function syncNewsSourceDocuments(documents){
    for(const doc of newsSourceDocuments)if(!documents.has(doc)){
      doc.removeEventListener('click',onNewsSourceClick,true);
      newsSourceDocuments.delete(doc);
    }
    for(const doc of documents)if(typeof doc?.addEventListener==='function'&&!newsSourceDocuments.has(doc)){
      doc.addEventListener('click',onNewsSourceClick,true);
      newsSourceDocuments.add(doc);
    }
  }
  function installActivityLinks(){
    installActivityNewsData();
    const ui=window.SteamUIStore,main=ui?.WindowStore?.MainWindowInstance;
    const active=ui?.ActiveWindowInstance;
    const candidates=new Map([[main?.Navigator,main],[active?.Navigator,active||main]]);
    const fallback=window.tempNavStore?.GetNavigator?.();
    if(fallback&&!candidates.has(fallback))candidates.set(fallback,active||main);
    const popupName=ui?.MainInstanceUIMode===4?'SP BPM_uid0':'SP Desktop_uid0';
    syncNewsSourceDocuments(new Set([
      main?.BrowserWindow?.document,active?.BrowserWindow?.document,
      window.g_PopupManager?.GetExistingPopup?.(popupName)?.window?.document,
      window.document
    ]));
    for(const [navigator,restore] of activityLinkNavigators)if(!candidates.has(navigator))restore();
    for(const [navigator,instance] of candidates){
      if(typeof navigator?.App!=='function'||activityLinkNavigators.has(navigator))continue;
      const original=navigator.App,steamWeb=navigator.SteamWeb,externalWeb=navigator.ExternalWeb;
      const history=()=>instance?.History||window.tempNavStore?.m_history;
      const selected=()=>Number(history()?.location?.pathname?.match(/\/library\/app\/(\d+)/)?.[1]||viewedApp())>>>0;
      function app(...args){
        const id=Number(args[0])>>>0,gid=args[1]?.gidPartnerEvent;
        const shortcut=selected(),router=history(),location=router?.location;
        if(typeof gid==='string'&&gid.startsWith('phalk_igdb_'+id+'_')){
          const days=localActivityCache.get(id)?.value.appActivityByDay||[];
          for(const day of days){
            const event=day.allEvents.find(event=>event.announcementGID===gid&&event.phalkIgdb);
            if(!event)continue;
            localNewsModel=prepareLocalNews(id,gid,event);
            if(localNewsModel){
              if(shortcut===id&&location?.pathname?.startsWith('/library/app/')){
                return router.replace({...location,state:{...location.state,event_to_show:{appid:id,eventid:gid}}});
              }
              return original.apply(this,args);
            }
            return;
          }
          return;
        }
        if(gid&&id&&id===officialApp(shortcut)&&location?.pathname?.startsWith('/library/app/')){
          // Keep the shortcut route and give Steam's news modal the official AppID.
          return router.replace({...location,state:{...location.state,event_to_show:{appid:id,eventid:gid}}});
        }
        return original.apply(this,args);
      }
      function libraryWeb(originalWeb){
        return function(url,...args){
          const id=selected(),destination=typeof url==='string'?url.replace(/^steam:\/\/openurl(?:_external|forpid\/0)?\//,''):'';
          const source=localNewsModel?.jsondata.read_more_link?.slice(newsSourceRoute.length);
          if(destination&&((source&&newsWebUrl(destination)?.href===source)||
              id>=0x80000000&&!officialApp(id)&&destination===shortcutIgdbDestination(id))){
            if(navigator.type!=='desktop')return externalWeb?.call(this,destination);
            return steamWeb?.call(this,destination);
          }
          return originalWeb.call(this,url,...args);
        };
      }
      const openSteamWeb=typeof steamWeb==='function'?libraryWeb(steamWeb):steamWeb;
      const openExternalWeb=typeof externalWeb==='function'?libraryWeb(externalWeb):externalWeb;
      navigator.App=app;navigator.SteamWeb=openSteamWeb;navigator.ExternalWeb=openExternalWeb;
      activityLinkNavigators.set(navigator,()=>{
        if(navigator.App===app)navigator.App=original;
        if(navigator.SteamWeb===openSteamWeb)navigator.SteamWeb=steamWeb;
        if(navigator.ExternalWeb===openExternalWeb)navigator.ExternalWeb=externalWeb;
        activityLinkNavigators.delete(navigator);
      });
    }
  }
  function restoreActivityLinks(){
    syncNewsSourceDocuments(new Set());
    for(const restore of activityLinkNavigators.values())restore();
    for(const hooks of activityNewsHooks.values())for(const restore of hooks)restore();
    activityNewsHooks.clear();
    localNewsModel=undefined;newsStore=undefined;libraryNewsTracker=undefined;
  }
  async function fetchIgdbEvents(id,link){
    if(!link?.igdb_id||link.steam_appid||officialApp(id))return;
    const key=igdbPrefix+'events.'+String(link.igdb_id),memory=igdbEvents.get(id),prior=String(memory?.game)===String(link.igdb_id)?memory:cacheRead(key);
    if(prior&&String(prior.game)===String(link.igdb_id)){if(igdbEvents.get(id)!==prior){igdbEvents.set(id,prior);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();}if(prior.withUrls&&Date.now()-prior.at<cacheDay)return;}
    if(igdbEventsInflight.has(id)||Date.now()<(igdbEventsRetry.get(id)||0))return;
    igdbEventsRetry.set(id,Date.now()+300000);
    const fingerprint=String(link.igdb_id),task=rpc('GetIgdbEvents',{game_id:Number(link.igdb_id)}).then(result=>{
      const current=linked(id);if(result?.error){log('IGDB feed',result.error);return;}if(stopped||!current||current.steam_appid||String(current.igdb_id)!==fingerprint||!result?.items||typeof result.items!=='object')return;
      const entry={at:Date.now(),game:fingerprint,items:itemsOf(result),withUrls:true};igdbEvents.set(id,entry);cacheWrite(key,entry);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();
    }).catch(e=>log('IGDB events',e)).finally(()=>igdbEventsInflight.delete(id));
    igdbEventsInflight.set(id,task);return task;
  }

  async function fetchIgdbHighlights(id,link){
    if(!link?.igdb_id||link.steam_appid||officialApp(id))return;
    const key=igdbPrefix+'highlights.v3.'+String(link.igdb_id),memory=igdbHighlights.get(id),prior=String(memory?.game)===String(link.igdb_id)?memory:cacheRead(key);
    if(prior&&String(prior.game)===String(link.igdb_id)){if(igdbHighlights.get(id)!==prior){igdbHighlights.set(id,prior);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();}if(Date.now()-prior.at<cacheDay)return;}
    if(igdbHighlightsInflight.has(id)||Date.now()<(igdbHighlightsRetry.get(id)||0))return;
    igdbHighlightsRetry.set(id,Date.now()+300000);
    const fingerprint=String(link.igdb_id),task=rpc('GetIgdbHighlights',{game_id:Number(link.igdb_id)}).then(result=>{
      const current=linked(id);if(result?.error){log('IGDB feed',result.error);return;}if(stopped||!current||current.steam_appid||String(current.igdb_id)!==fingerprint||!result?.items||typeof result.items!=='object')return;
      const entry={at:Date.now(),game:fingerprint,items:itemsOf(result)};igdbHighlights.set(id,entry);cacheWrite(key,entry);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();
    }).catch(e=>log('IGDB highlights',e)).finally(()=>igdbHighlightsInflight.delete(id));
    igdbHighlightsInflight.set(id,task);return task;
  }

  function activityTime(value){
    if(value==null||value==='')return 0;
    let t=Number(value);
    if(!Number.isFinite(t))t=Date.parse(String(value).replace(' ','T'))/1000;
    if(t>1e12)t/=1000;
    return Number.isFinite(t)&&t>0?Math.floor(t):0;
  }
  function nativeActivityData(id,base){
    const row=rows.get(id),actor=window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid;
    const user=actor?.ConvertTo64BitString?.(),valid=!!user&&row?.achievements?.length;
    const link=linked(id),isLocal=!officialApp(id)&&link?.igdb_id,matching=map=>isLocal&&String(map.get(id)?.game)===String(link.igdb_id)?map.get(id).items||[]:[],events=[...matching(igdbEvents),...matching(igdbHighlights)];
    if(!valid&&!events.length&&base)return base;
    const days=new Map(),source=base?.m_mapActivityByDay;
    if(source?.entries)for(const [key,day] of source.entries())days.set(Number(key),[...(day.events||day.allEvents||day.m_rgEvents||[])]);
    const sameActor=e=>e.eEventType===2&&e.steamIDActor?.ConvertTo64BitString?.()===user;
    const existingIds=new Set([...days.values()].flat().filter(sameActor).flatMap(e=>(e.achievements||e.m_rgAchievements||[]).map(a=>apiKey(a.strID))));
    let compiled;
    if(valid){
      compiled=compiledRow(id,user,row);
      const schema=compiled.schema.groups[0]?.achievements||[];
      const unlocks=new Map(),rarity=new Map(row.achievements.map(a=>[a.id,a.global_pct]));
      for(const a of schema){
        const time=activityTime(row.unlocks?.[a.api_name]);if(!time||existingIds.has(apiKey(a.api_name)))continue;
        const day=new Date(time*1000);day.setHours(0,0,0,0);const key=day.getTime()/1000;let group=unlocks.get(key);if(!group)unlocks.set(key,group=[]);
        group.push({strID:a.api_name,strName:a.name,strDescription:a.description,strImage:a.icon_achieved,flAchieved:rarity.get(a.api_name),rtUnlocked:time,bAchieved:true,bHidden:!!a.hidden});
      }
      for(const [key,items] of unlocks){
        const list=days.get(key)||[],own=list.filter(sameActor),combined=[...own.flatMap(e=>e.achievements||e.m_rgAchievements||[]),...items].sort((a,b)=>Number(b.rtUnlocked||0)-Number(a.rtUnlocked||0));
        const times=combined.map(a=>Number(a.rtUnlocked)).filter(t=>t>0),latest=Math.max(...times,...own.map(e=>Number(e.rtEventTime)||0)),oldest=Math.min(...times);
        const e={gameid:String(id),appid:id,unUniqueID:'phalk_ach_'+id+'_'+key,rtEventTime:latest,steamIDActor:actor,steamIDTarget:actor,eEventType:2,bIsGameActivity:false,commentThreads:[],activeThread:0,m_rtOldestAchievement:oldest,m_rgAchievements:combined,get achievements(){return this.m_rgAchievements;},GetAppIds(){return [this.appid];},BIsValid:()=>true,BCanRender:()=>true,GetParentalFeature:()=>own[0]?.GetParentalFeature?.()??0,BSupportsCommentThreads:()=>false,BUserCanDelete:()=>false,GetActiveCommentThread:()=>null,GetCacheEntries:()=>[],LoadDetails:async()=>false};
        days.set(key,[...list.filter(x=>!sameActor(x)),e]);
      }
    }
    for(const item of events){
      const time=activityTime(item.time);if(!time||!item.name)continue;
      const day=new Date(time*1000);day.setHours(0,0,0,0);const key=day.getTime()/1000,list=days.get(key)||[];
      const gid='phalk_igdb_'+id+'_'+item.id;
      // Steam's type 12 text card reads strCategory directly instead of
      // building a localization key from the event type.
      const description=String(item.description||'').replace(/&nbsp;|&#160;/gi,' ');
      const preview={eType:12,strCategory:'IGDB',strTitle:String(item.name),strSubTitle:description,strSummary:description,rgCapsuleImages:[],gid,clanAccountID:0,appid:id,rtPostTime:time};
      const event={gameid:String(id),appid:id,unUniqueID:gid,announcementGID:gid,rtEventTime:time,eEventType:1002,steamIDActor:actor,preview,phalkIgdb:item,BCanRender:()=>true,BIsValid:()=>true,IsEventLoaded:()=>false,GetEvent:async()=>null,GetParentalFeature:()=>0,GetCacheEntries:()=>[],LoadDetails:async()=>false};
      days.set(key,[...list,event]);
    }
    const signature=JSON.stringify([id,user,valid,events,base?.m_bNoMoreHistoryAvailable,[...days].map(([k,v])=>[k,v.map(e=>[e.unUniqueID,e.rtEventTime,e.eEventType,(e.achievements||e.m_rgAchievements||[]).map(a=>[a.strID,a.rtUnlocked,a.strName,a.strDescription,a.strImage,a.flAchieved])])])]);
    const cached=localActivityCache.get(id);if(cached?.signature===signature&&cached.base===base&&cached.row===row&&cached.compiled===compiled)return cached.value;
    const map=new Map([...days].map(([k,e])=>[k,nativeActivityDay(k,e)])),ordered=[...map.values()].sort((a,b)=>b.dayBegin-a.dayBegin).filter(d=>d.BHasEvents());
    const value={m_unAppID:id,m_mapActivityByDay:map,m_AchievementMap:base?.m_AchievementMap||new Map(),m_rgCachedUserNewsEvents:[],m_rgCachedGameActivityEvents:[],m_bNoMoreHistoryAvailable:base?.m_bNoMoreHistoryAvailable??true,m_rtEarliestUserNewsTime:base?.earliest_user_news_time??4294967295,m_rtEarliestGameActivityTime:base?.earliest_game_activity_time??4294967295,m_rtLatestUserNewsTime:base?.latest_user_news_time??0,m_rtLatestGameActivityTime:base?.latest_game_activity_time??0,get earliest_user_news_time(){return this.m_rtEarliestUserNewsTime;},get earliest_game_activity_time(){return this.m_rtEarliestGameActivityTime;},get latest_user_news_time(){return this.m_rtLatestUserNewsTime;},get latest_game_activity_time(){return this.m_rtLatestGameActivityTime;},get appActivityByDay(){return ordered;},get lastAddedEventType(){return ordered[0]?.events[0]?.eEventType||0;},get lastAddedPartnerEvent(){return base?.lastAddedPartnerEvent||null;},BHasEvents(){return ordered.length>0;},GetActivityCache:()=>[],GetAchievementMapCache:()=>'[]',GetUserNewsCache:()=>[],GetGameActivityCache:()=>[],GetNewestActivityTime(){return ordered[0]?.GetLatestEventTime()||0;},GetOldestActivityTime(){return ordered.at(-1)?.GetEarliestEventTime()||4294967295;},LoadDetails:async()=>false,SortEvents(){for(const day of map.values())day.SortEvents();}};
    localActivityCache.set(id,{signature,base,row,compiled,value});if(localActivityCache.size>64)localActivityCache.delete(localActivityCache.keys().next().value);return value;
  }
  function shortcutStoreItem(id){
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id),info=immediateInfo(id),name=info?.name||app?.display_name||linked(id)?.name||'';
    if(!name)return;
    return {item_type:0,id,success:1,visible:true,name,store_url_path:'',store_url_slug:'',appid:id,type:0,included_types:[],included_appids:[],content_descriptorids:[]};
  }
  function seedNativeStoreItem(id,client,scope){
    const data=shortcutStoreItem(id);if(!data)return;
    for(const c of client?[client]:queryClients())try{
      const base=['StoreItem','app_'+id,'default_info'],keys=[scope?[...base,scope]:base,...(c.getQueryCache?.().getAll?.()||[]).filter(q=>q.queryKey?.[0]===base[0]&&q.queryKey?.[1]===base[1]&&q.queryKey?.[2]===base[2]).map(q=>q.queryKey)];
      for(const key of keys){const previous=c.getQueryState?.(key)?.data;if(previous?.visible!==true||previous?.name!==data.name)c.setQueryData(key,data);}
    }catch{}
  }
  let friendsGameplayInfoDispose;
  function refreshFriendsGameplayInfo(){
    const id=Number(viewedApp())>>>0;if(id<0x80000000)return;
    for(const client of queryClients())try{
      for(const query of client.getQueryCache().getAll()){
        const key=query.queryKey;
        if(Array.isArray(key)&&key[0]==='FriendsGameplayInfo'&&(Number(key[2])>>>0)===id)
          client.invalidateQueries({queryKey:key,exact:true});
      }
    }catch(e){log('Friends gameplay refresh',e);}
  }
  function installFriendsGameplayInfo(){
    if(friendsGameplayInfoDispose)return;
    const service=window.MILLENNIUM_API?.findModuleExport?.(value=>value&&typeof value.GetFriendsGameplayInfo==='function'&&typeof value.GetNicknameList==='function');
    if(!service)return;
    const original=service.GetFriendsGameplayInfo;
    function linkedGameplayInfo(transport,request,...args){
      try{
        const body=request?.Body?.(),id=Number(body?.toObject?.()?.appid)>>>0;
        if(id>=0x80000000){const native=officialApp(id);if(native)body.set_appid(native);}
      }catch(e){log('Friends gameplay link',e);}
      return original.call(this,transport,request,...args);
    }
    service.GetFriendsGameplayInfo=linkedGameplayInfo;
    friendsGameplayInfoDispose=()=>{if(service.GetFriendsGameplayInfo===linkedGameplayInfo)service.GetFriendsGameplayInfo=original;};
    refreshFriendsGameplayInfo();
  }
  function installNativeActivity(){
    if(activityDispose)return;
    const api=window.MILLENNIUM_API;let store;
    if(webpack)try{store=webpack(15983)?.yX;}catch{}
    store=store||window.appActivityStore||globalThis.appActivityStore;
    if(!store&&api?.findModuleExport)try{store=api.findModuleExport(v=>v&&typeof v.GetAppActivity==='function'&&typeof v.RestoreActivity==='function');}catch{}
    if(!store||typeof store.GetAppActivity!=='function')return;
    const old=store.GetAppActivity,guards=[],originalEntries=new Map(),published=new Map(),restored=new Set();let disposed=false;
    function patched(appid,...args){
      const id=Number(appid)>>>0;
      if(id<0x80000000){
        const current=old.call(this,appid,...args);
        if(!isManualRow(rows.get(id))&&rows.get(id)?.source!=='phalk-local'){
          if(!published.has(id))return current;
          const base=originalEntries.get(id);
          if(this.m_mapAppActivity?.get(id)===published.get(id)){
            if(base===undefined)this.m_mapAppActivity.delete(id);
            else this.m_mapAppActivity.set(id,base);
          }
          published.delete(id);originalEntries.delete(id);localActivityCache.delete(id);
          return this.m_mapAppActivity?.get(id)??base;
        }
        if(current!==published.get(id)||!originalEntries.has(id))originalEntries.set(id,current);
        const value=nativeActivityData(id,originalEntries.get(id));
        if(value&&this.m_mapAppActivity&&current!==value){this.m_mapAppActivity.set(id,value);published.set(id,value);}
        return value;
      }
      const native=officialApp(id),map=this.m_mapAppActivity,current=map?.get(id);
      const link=linked(id);
      if (linksReady && !native && link?.igdb_id) {
        // The native feed supplies its own AppID, even when Big Picture has no route.
        fetchIgdbEvents(id,link);
        fetchIgdbHighlights(id,link);
      }
      if(current!==published.get(id)||!originalEntries.has(id))originalEntries.set(id,current);
      if(!native&&!restored.has(id)&&typeof this.RestoreCachedActivity==='function'){
        restored.add(id);Promise.resolve().then(()=>disposed?undefined:this.RestoreCachedActivity(id)).then(()=>{if(!disposed){patched.call(this,id);}},e=>log('Restore shortcut activity',e));
      }
      const base=native?old.call(this,native,...args):originalEntries.get(id),value=nativeActivityData(id,base);
      if(map?.set&&current!==value){map.set(id,value);published.set(id,value);}return value;
    }
    store.GetAppActivity=patched;
    publishNativeActivity=id=>{const key=Number(id)>>>0;if(key>=0x80000000||isManualRow(rows.get(key))||rows.get(key)?.source==='phalk-local'||published.has(key))try{patched.call(store,id);}catch(e){log('Activity publish',e);}};
    for(const name of ['FetchLatestActivity','FetchLatestActivityFromServer','FetchActivityHistory','RequestRestoreActivity','RestoreActivity','MergeLatestActivityFromServer','MergeActivityHistory','SaveActivity']){const fn=store[name];if(typeof fn!=='function')continue;const wrapper=function(appid,...args){const id=Number(appid)>>>0;if(id<0x80000000)return fn.call(this,appid,...args);if(name==='SaveActivity'){openShortcutProfile(id);return Promise.resolve();}const native=officialApp(id);return native?fn.call(this,native,...args):Promise.resolve();};store[name]=wrapper;guards.push([name,fn,wrapper]);}
    activityDispose=()=>{disposed=true;publishNativeActivity=undefined;if(store.GetAppActivity===patched)store.GetAppActivity=old;for(const [name,fn,wrapper] of guards)if(store[name]===wrapper)store[name]=fn;for(const [id,value] of published){const map=store.m_mapAppActivity;if(map?.get(id)===value){const original=originalEntries.get(id);if(original===undefined)map.delete(id);else map.set(id,original);}}localActivityCache.clear();};publishNativeActivity(viewedApp());log('Native activity data adapter installed');
  }
  function communityGameIcon(id) {
    const store=window.appStore;
    const app=store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
    const icon=gameIcon(id);
    if (icon) return icon;
    try {
      return achievementIcon(store?.GetIconURLForApp?.(app));
    } catch {}
  }
  async function communityCreatorAvatar(id) {
    let icon=communityGameIcon(id);
    if (icon || typeof window.SteamClient?.Apps?.RequestIconDataForApp!=='function') return icon||'';
    // Steam can publish a shortcut's icon data asynchronously after the first request.
    for (let retry=0;retry<4&&!stopped;retry++) {
      await new Promise(resolve=>setTimeout(resolve,125));
      icon=communityGameIcon(id);
      if (icon) return icon;
    }
    return '';
  }
  function communityPayload(id,page,avatar=''){
    if(Number(page)>1)return {vecContent:[],mapVotes:new Map()};
    const vecContent=getMedia(id).slice(0,1000).flatMap((item,i)=>{
      const image=/^[\w-]+$/.test(item.image||'')?item.image:null,video=/^[\w-]+$/.test(item.video||'')?item.video:null;
      if(!image&&!video)return [];
      const thumb=video?'https://i.ytimg.com/vi/'+video+'/hqdefault.jpg':'https://images.igdb.com/igdb/image/upload/t_screenshot_big/'+image+'.jpg';
      return [{published_file_id:String(900000000000000+id*10000+i),type:video?4:(item.type||item.kind)==='artwork'?3:5,title:item.title||'IGDB',description:item.description||'',preview_image_url:thumb,full_image_url:video?thumb:'https://images.igdb.com/igdb/image/upload/t_1080p/'+image+'.jpg',image_width:Number(item.width)||960,image_height:Number(item.height)||540,youtube_video_id:video,comment_count:null,votes_for:null,content_descriptorids:[],spoiler_tag:false,rating_stars:0,maybe_inappropriate_sex:0,maybe_inappropriate_violence:0,creator:{name:'IGDB',steamid:'76561200107748829',avatar,online_state:0},reactions:[]}];
    });return {vecContent,mapVotes:new Map()};
  }
  const communityLoaders=new Map();
  function findCommunityDataLoader() {
    const api=window.MILLENNIUM_API;
    try {
      const type=api?.findModuleExport?.(value=>
        typeof value?.prototype?.LoadCommunityContentAndVotes==='function');
      if (type?.prototype?.LoadCommunityContentAndVotes) return type.prototype;
    } catch {}
    for (const fiber of steamDataFibers()) {
      const loader=fiber.stateNode?.m_loader;
      const proto=loader&&Object.getPrototypeOf(loader);
      if (typeof proto?.LoadCommunityContentAndVotes==='function') return proto;
    }
  }
  // Read the native data consumers from the desktop and Big Picture windows.
  function* steamDataFibers(includePopups=false) {
    const documents=new Set();
    if (typeof document!=='undefined') documents.add(document);
    try {
      for (const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[]) {
        if (entry?.BrowserWindow?.document) documents.add(entry.BrowserWindow.document);
      }
    } catch {}
    for (const name of ['SP Desktop_uid0','SP BPM_uid0']) {
      try {
        const doc=window.g_PopupManager?.GetExistingPopup?.(name)?.window?.document;
        if (doc) documents.add(doc);
      } catch {}
    }
    if (includePopups) {
      try {
        for (const popup of window.g_PopupManager?.GetPopups?.()||[]) {
          if (popup?.window?.document) documents.add(popup.window.document);
        }
      } catch {}
    }
    for (const doc of documents) {
      const visited=new Set();
      for (const element of doc.querySelectorAll?.('div')||[]) {
        const key=Object.keys(element).find(name=>name.startsWith('__reactFiber$'));
        for (let fiber=key&&element[key];fiber&&!visited.has(fiber);fiber=fiber.return) {
          visited.add(fiber);
          yield fiber;
        }
      }
    }
  }
  const retriedCommunityLoaders=new WeakSet();
  function retryCommunityData(id) {
    if (!linked(id)) return;
    for (const fiber of steamDataFibers()) {
      const loader=fiber.stateNode?.m_loader;
      if (!loader || (Number(loader.m_unAppID)>>>0)!==id ||
          typeof loader.LoadAdditionalContent!=='function' ||
          !communityLoaders.has(Object.getPrototypeOf(loader)) ||
          retriedCommunityLoaders.has(loader) || ![3,4].includes(loader.m_loadingState) ||
          loader.m_vecCards?.length) continue;
      if (!officialApp(id) && !getMedia(id).length) continue;
      retriedCommunityLoaders.add(loader);
      loader.m_nNextPage=1;
      loader.m_loadingState=0;
      loader.LoadAdditionalContent();
    }
  }
  function installCommunityLoader() {
    const proto=findCommunityDataLoader();
    if (!proto || communityLoaders.has(proto)) return;
    const original=proto.LoadCommunityContentAndVotes;
    async function load(appid,page,...args) {
      const id=Number(appid)>>>0;
      if (id<0x80000000) return original.call(this,appid,page,...args);
      const native=officialApp(id);
      if (native) return original.call(this,native,page,...args);
      const link=linked(id);
      if (!link || Number(page)>1) return communityPayload(id,page);
      if (!getMedia(id).length) await fetchMedia(id,link);
      const avatar=getMedia(id).length?await communityCreatorAvatar(id):'';
      return communityPayload(id,page,avatar);
    }
    proto.LoadCommunityContentAndVotes=load;
    communityLoaders.set(proto,()=>{
      if (proto.LoadCommunityContentAndVotes===load) proto.LoadCommunityContentAndVotes=original;
    });
  }
  // @ACHIEVEMENTS_1@
  function viewedApp() {
    try {
      if(window.SteamUIStore?.MainInstanceUIMode===4){
        const surface=window.g_PopupManager?.GetExistingPopup('SP BPM_uid0')?.window;
        const bpmPath=surface?.location?.pathname||'', route=bpmPath.match(/\/library\/app\/(\d+)/);
        if(route)return Number(route[1])>>>0;
        let el=surface?.document?.activeElement;
        for(let n=0;el&&n<8;n++,el=el.parentElement){
          for(const value of [el.getAttribute?.('data-appid'),el.getAttribute?.('data-app-id'),el.getAttribute?.('href')]){
            const match=String(value||'').match(/^(\d{1,10})$/)||String(value||'').match(/\/app\/(\d{1,10})/);if(match)return Number(match[1])>>>0;
          }
          for(const key of Object.keys(el))if(key.startsWith('__reactFiber')||key.startsWith('__reactProps')){
            let fiber=el[key];for(let depth=0;fiber&&depth<8;depth++,fiber=fiber.return){const p=fiber.memoizedProps||fiber,id=p?.appid??p?.appId??p?.overview?.appid??p?.app?.appid;if(Number.isInteger(Number(id))&&Number(id)!==0)return Number(id)>>>0;}
          }
        }
        return undefined;
      }
      const surface=window.SteamUIStore?.MainWindow?.BrowserWindow;
      const path=window.MainWindowBrowserManager?.m_lastLocation?.pathname || surface?.location?.pathname || window.location?.pathname || '';
      const match=path.match(/\/library\/app\/(\d+)/);return match?Number(match[1])>>>0:undefined;
    }catch{return undefined;}
  }
  function restoreMetadata(id){
    const saved=metadataOriginal.get(id);if(!saved)return;
    try{if(saved.data.descriptionsData===saved.writtenDescriptions)saved.data.descriptionsData=saved.descriptions;if(saved.data.associationData===saved.writtenAssociations)saved.data.associationData=saved.associations;if(saved.overview&&saved.overview.display_name===saved.writtenName)saved.overview.display_name=saved.name;if(saved.overview&&saved.overview.rt_original_release_date===saved.writtenDate)saved.overview.rt_original_release_date=saved.originalDate;if(saved.overview&&saved.overview.rt_steam_release_date===saved.writtenDate)saved.overview.rt_steam_release_date=saved.steamDate;}catch{}
    metadataOriginal.delete(id);
  }
  function applyMetadata(id,info,notify=true,providedData){
    if(officialApp(id))return false;
    const store=window.appDetailsStore,app=providedData||store?.GetAppData?.(id)||store?.GetAppData?.(id|0);if(!app)return false;
    const overview=window.appStore?.GetAppOverviewByAppID?.(id),old=metadataOriginal.get(id);
    if(old&&old.data===app&&old.signature===JSON.stringify(info)&&app.descriptionsData===old.writtenDescriptions&&app.associationData===old.writtenAssociations)return true;
    if(old&&old.data!==app)restoreMetadata(id);
    const saved=metadataOriginal.get(id)||{data:app,descriptions:app.descriptionsData,associations:app.associationData,overview,name:overview?.display_name,originalDate:overview?.rt_original_release_date,steamDate:overview?.rt_steam_release_date};
    const descriptions={strSnippet:info.description||'',strFullDescription:info.description||''},associations={rgDevelopers:(info.developers||[]).map(strName=>({strName,strURL:null})),rgPublishers:(info.publishers||[]).map(strName=>({strName,strURL:null})),rgFranchises:[]};
    app.descriptionsData=descriptions;app.associationData=associations;
    // Keep the actual shortcut name and identity intact.
    const date=releaseTime(info.release_date),writtenDate=Number.isFinite(date)?Math.floor(date/1000):undefined;
    if(overview&&writtenDate){overview.rt_original_release_date=writtenDate;overview.rt_steam_release_date=writtenDate;}
    Object.assign(saved,{signature:JSON.stringify(info),writtenDescriptions:descriptions,writtenAssociations:associations,writtenName:info.name,writtenDate});metadataOriginal.set(id,saved);
    if(notify)publishLibraryData();return true;
  }
  async function refreshViewedMetadata(){
    if(stopped)return;clearTimeout(linkTimer);
    try{const id=viewedApp(),link=linked(id);if(!link)return;
      if(officialApp(id)){restoreMetadata(id);return;}
      const cached=immediateInfo(id);if(cached)applyMetadata(id,cached);if(linksReady){fetchMedia(id,link);fetchIgdbEvents(id,link);fetchIgdbHighlights(id,link);}
      // Existing IGDB links may have only a subset of the fields saved. Preserve edits
      // and fill the missing fields from the exact IGDB record in memory.
      const o=link.overrides||{},needs=link.igdb_id&&['description','developers','publishers','release_date'].some(k=>!o[k]);
      if(linksReady&&needs&&!metadataInflight.has(id)&&Date.now()>=(metadataRetry.get(id)||0)){
        metadataRetry.set(id,Date.now()+300000);const fingerprint=JSON.stringify(link);
        const task=searchIgdb(o.name||link.name).then(result=>{
          if(stopped||JSON.stringify(linked(id))!==fingerprint||result?.error)return;
          const game=itemsOf(result).find(item=>String(item.id)===String(link.igdb_id));if(!game)return;
          const info=infoFromLink(link,game);metadata.set(id,info);applyMetadata(id,info);
        }).catch(e=>log('IGDB metadata',e)).finally(()=>metadataInflight.delete(id));
        metadataInflight.set(id,task);
      }
    }finally{if(!stopped){clearTimeout(linkTimer);linkTimer=setTimeout(refreshViewedMetadata,3000);}}
  }
  // @ACHIEVEMENTS_2@
  // @RETRO_ACHIEVEMENTS@
  // @EPIC_ACHIEVEMENTS@
  // @GOG_ACHIEVEMENTS@
  function steamId(input){const text=String(input||'').trim(), match=text.match(/(?:store\.steampowered\.com\/app\/|steamcommunity\.com\/app\/|steamdb\.info\/app\/|s\.team\/a\/)(\d+)/i);const n=Number(match?.[1]||text);return Number.isInteger(n)&&n>0&&n<0x80000000?n:undefined;}
  // Settings use Steam's own dialog controls. Resolve the loaded ES module by
  // its component signatures, since both filenames and exports can change.
  const formStyles={
    page:{padding:'16px',minWidth:0},
    section:{display:'grid',gap:'12px',marginBottom:'24px',minWidth:0},
    field:{display:'grid',gap:'6px',minWidth:0},
    input:{width:'100%',boxSizing:'border-box',minWidth:0},
    actions:{display:'grid',gridTemplateColumns:'repeat(auto-fit,minmax(min(100%, 180px),1fr))',gap:'8px'},
    status:{margin:0,whiteSpace:'pre-line',overflowWrap:'anywhere'}
  };
  let nativeSettingsControls,nativeSettingsPending;
  function settingsControlExports(source){
    if(!source.includes('DialogToggleField_NewUIContainer')||!source.includes('DialogSettingsSection')||!source.includes('DialogInput DialogInputPlaceholder'))return null;
    const exports=new Map();
    for(const block of source.matchAll(/\bexport\s*\{([^{}]+)\}(?!\s*from\b)/g)){
      for(const item of block[1].split(',')){
        const match=item.trim().match(/^([\w$]+)(?:\s+as\s+([\w$]+))?$/);
        if(match)exports.set(match[1],match[2]||match[1]);
      }
    }
    const names={
      toggle:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{let [\w$]+=[\w$]+\(`ToggleField`/)?.[1],
      section:source.match(/function ([\w$]+)\([^)]*\)\{[^{}]*\{label:[^}]+\}=[^;]+;return[^;]{0,260}`DialogSettingsSection`/)?.[1],
      button:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{return[^{}]+\{type:`button`,[^}]+`DialogButton`,`_DialogLayout`,`Secondary`/)?.[1],
      primary:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{return[^{}]+\{preferredFocus:!0,[^}]+`DialogButton`,`_DialogLayout`,`Primary`/)?.[1],
      input:source.match(/([\w$]+)\.prototype,`OnInputRef`,null/)?.[1],
      textarea:source.match(/([\w$]+)\.prototype,`InternalOnInput`,null/)?.[1],
      label:source.match(/([\w$]+)=[\w$]+\(`DialogLabel _DialogLayout`\)/)?.[1],
      heading:source.match(/([\w$]+)=[\w$]+\(`DialogControlsSectionHeader`/)?.[1],
      body:source.match(/([\w$]+)=[\w$]+\(`DialogBodyText`\)/)?.[1]
    };
    const resolved=Object.fromEntries(Object.entries(names).map(([key,name])=>[key,exports.get(name)]));
    return resolved.toggle&&resolved.section&&resolved.button&&resolved.input?resolved:null;
  }
  async function discoverSettingsControls(){
    if(typeof fetch!=='function')return null;
    const isModule=url=>{
      if(!/\/(?:chunk~[^/?]+|library)\.js(?:\?|$)/i.test(url))return false;
      try{
        if(!window.location?.href)return true;
        const candidate=new URL(url,window.location.href),current=new URL(window.location.href);
        return candidate.protocol===current.protocol&&candidate.host===current.host;
      }catch{return false;}
    };
    const urls=[...new Set([...(window.performance?.getEntriesByType?.('resource')||[]).map(entry=>entry.name),
      ...Array.from(document.scripts||[],script=>script.src)].filter(isModule))];
    // The current build's dialog module is tried first. Other loaded modules
    // are inspected only if its filename changes in a Steam update.
    urls.sort((a,b)=>Number(b.includes('chunk~1fa4b8f2ff.js'))-Number(a.includes('chunk~1fa4b8f2ff.js')));
    async function inspect(url){
      try{
        const response=await fetch(url);if(!response.ok)return null;
        const keys=settingsControlExports(await response.text());if(!keys)return null;
        const module=await import(url);
        const controls=Object.fromEntries(Object.entries(keys).map(([key,name])=>[key,name&&module[name]]));
        return controls.toggle&&controls.section&&controls.button&&controls.input?controls:null;
      }catch{return null;}
    }
    const known=urls.find(url=>url.includes('chunk~1fa4b8f2ff.js'));
    if(known){const found=await inspect(known);if(found)return found;}
    const library=urls.find(url=>/\/library\.js(?:\?|$)/i.test(url));
    let dependencies=[];
    if(library){
      try{
        const response=await fetch(library);
        if(response.ok){
          const source=await response.text();
          dependencies=[...new Set([...source.matchAll(/["'](\.\/chunk~[^"'\s]+\.js(?:\?[^"'\s]+)?)["']/g)]
            .map(match=>new URL(match[1],library).href).filter(isModule))];
        }
      }catch{}
    }
    const preferred=dependencies.find(url=>url.includes('chunk~1fa4b8f2ff.js')&&url!==known);
    if(preferred){const found=await inspect(preferred);if(found)return found;}
    const candidates=[...new Set([...urls,...dependencies])].filter(url=>url!==known&&url!==preferred&&url!==library);
    for(let i=0;i<candidates.length;i+=6){
      const results=await Promise.all(candidates.slice(i,i+6).map(inspect));
      const found=results.find(Boolean);if(found)return found;
    }
    return null;
  }
  function loadSettingsControls(){
    if(nativeSettingsControls)return Promise.resolve(nativeSettingsControls);
    if(!nativeSettingsPending)nativeSettingsPending=discoverSettingsControls().then(controls=>{
      if(controls)nativeSettingsControls=controls;return controls;
    }).catch(()=>null).finally(()=>{nativeSettingsPending=null;});
    return nativeSettingsPending;
  }
  function createSettingsUI(React,controls={}){
    const h=React.createElement;
    const heading=(label,tag='h3')=>h(controls.heading||tag,controls.heading?null:{className:'DialogControlsSectionHeader'},label);
    return {
      heading,
      section(label,...children){return controls.section?h(controls.section,{label,style:formStyles.section},...children):
        h('section',{className:'DialogSettingsSection DialogControlsSection',style:formStyles.section},heading(label),...children);},
      button(label,{primary=false,...props}={}){const Native=(primary&&controls.primary)||controls.button;
        return h(Native||'button',{type:'button',...(!Native?{className:'DialogButton _DialogLayout '+(primary?'Primary':'Secondary')}:{}),...props},label);},
      text(label,value,onChange,{tag='input',key=label,...props}={}){
        const inputProps={value:value??'',onChange:event=>onChange(event.target.value),...props};
        if(tag==='input'&&controls.input)return h(controls.input,{key,label,...inputProps});
        const Native=tag==='textarea'?controls.textarea:null;
        return h('label',{key,className:'DialogInputLabelGroup _DialogLayout',style:formStyles.field},label,
          h(Native||tag,{className:'DialogInput DialogInputPlaceholder DialogTextInputBase',style:formStyles.input,...inputProps}));
      },
      toggle(label,checked,onChange,props={}){return controls.toggle?h(controls.toggle,{label,checked:!!checked,onChange,controlled:true,useToggleRail:true,...props}):
        h('label',{className:'DialogToggleField _DialogLayout',style:{display:'flex',alignItems:'center',gap:'8px'}},
          h('input',{type:'checkbox',role:'switch',checked:!!checked,onChange:event=>onChange(event.target.checked),...props}),label);},
      status(value,props={}){return h(controls.body||'p',{style:formStyles.status,...(!controls.body?{className:'DialogBodyText'}:{}),...props},value);}
    };
  }
  function useSettingsUI(){
    const React=window.SP_REACT;
    const [,setLoaded]=React.useState(0);
    React.useEffect(()=>{
      let active=true;
      if(!nativeSettingsControls)loadSettingsControls().then(controls=>{if(active&&controls)setLoaded(1);});
      return()=>{active=false;};
    },[]);
    return createSettingsUI(React,nativeSettingsControls);
  }
  function GamePropertiesPanel({appid}) {
    const React=window.SP_REACT,h=React.createElement;
    const entry=linked(appid)||{},shortcut=appid>=0x80000000;
    const game=window.appStore?.GetAppOverviewByAppID?.(appid)||window.appStore?.m_mapApps?.get(appid|0);
    const [fields,setFields]=React.useState(()=>({...entry.overrides}));
    const [steamApp,setSteamApp]=React.useState(String(entry.steam_appid||''));
    const [igdb,setIgdb]=React.useState(()=>({id:entry.igdb_id,media:entry.media,name:entry.name}));
    const [search,setSearch]=React.useState(game?.display_name||entry.name||'');
    const [results,setResults]=React.useState([]);
    const [linkStatus,setLinkStatus]=React.useState('');
    const [musicStatus,setMusicStatus]=React.useState('');
    const [track,setTrack]=React.useState(null);
    const [playing,setPlaying]=React.useState(false);
    const [dontPlayMusic,setDontPlayMusic]=React.useState(entry.dont_play_music===true);
    const [dontLink,setDontLink]=React.useState(entry.dont_link===true);
    const [playtime,setPlaytime]=React.useState({minutes:'',recent:'',lastPlayed:''});
    const [playtimeStatus,setPlaytimeStatus]=React.useState('Loading playtime override...');
    const [playtimeBusy,setPlaytimeBusy]=React.useState(false);
    const playtimeAccount=window.appStore?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.();
    const previewOwner=React.useRef({});
    const trackRefresh=React.useRef(null);
    const trackingDownload=React.useRef(false);
    React.useEffect(()=>{
      let active=true,timer;
      const api=window.BigPictureGameMusic;
      api?.gameOptions?.(String(appid)).then(options=>{if(active)setDontPlayMusic(options?.dont_play_music===true);})
        .catch(error=>{if(active)setMusicStatus(error.message||String(error));});
      async function refreshTrack() {
        clearTimeout(timer);
        try {
          const result=await api?.trackInfo?.(String(appid));
          if(!active)return;
          setTrack(result||{available:false});
          if(result?.downloading){
            trackingDownload.current=true;
            timer=setTimeout(refreshTrack,1500);
          }else if(trackingDownload.current){
            trackingDownload.current=false;
            setMusicStatus(result?.downloadError||(result?.stage==='done'&&result.available?'Download complete. The new track is saved.':''));
          }
        }catch(error){
          if(active)setMusicStatus(error.message||String(error));
        }
      }
      trackRefresh.current=refreshTrack;
      refreshTrack();
      return ()=>{
        active=false;clearTimeout(timer);
        trackRefresh.current=null;
        api?.stopPreview?.(previewOwner.current);
      };
    },[appid]);
    React.useEffect(()=>{
      let active=true;
      if(!shortcut||!playtimeAccount){setPlaytimeStatus('Steam account is not available.');return()=>{active=false;};}
      rpc('GetPlaytimeOverride',{account:String(playtimeAccount),appid}).then(data=>{
        if(!active)return;
        const saved=loadPlaytimeOverrides(playtimeAccount)[appid|0];
        if(saved)data={minutes:saved.minutes,recent:saved.recent,last_played:saved.lastPlayed};
        if(!data||data.error)throw Error(data?.error||'Could not read localconfig.vdf.');
        const date=Number(data?.last_played)>0?new Date(Number(data.last_played)*1000):null;
        const localDate=date&&!Number.isNaN(date.getTime())?new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,16):'';
        setPlaytime({minutes:String(data?.minutes||0),recent:String(data?.recent||0),lastPlayed:localDate});
        setPlaytimeStatus(saved?'Values read from the saved playtime override.':'Values read from localconfig.vdf.');
      }).catch(error=>{if(active)setPlaytimeStatus(error.message||'Could not read localconfig.vdf.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    const [query,setQuery]=React.useState('');
    const [panelBusy,setPanelBusy]=React.useState(false);
    const lock=React.useRef(false);
    const {page,field,actions}=formStyles;
    const ui=useSettingsUI();
    const run=async (setStatus,work)=>{
      if (lock.current) return;
      lock.current=true;setPanelBusy(true);setStatus('');
      try { await work(); } catch(error) { setStatus(error.message||String(error)); }
      finally { lock.current=false;setPanelBusy(false); }
    };
    const action=(label,callback)=>ui.button(label,{disabled:panelBusy,onClick:callback});
    const text=(label,value,onChange,tag='input')=>ui.text(label,value,onChange,{tag});
    const sourceCacheKey='PhalkLocalAchievements.sources.v1.'+String(playtimeAccount||'')+'.'+appid;
    const initialSourceCache=cacheRead(sourceCacheKey)||{};
    const initialSources=Array.isArray(initialSourceCache.sources)?initialSourceCache.sources:[];
    const [achievementSources,setAchievementSources]=React.useState(()=>initialSources);
    const [achievementSourceRows,setAchievementSourceRows]=React.useState(()=>initialSourceCache.sourceRows||{});
    const [sourceChoice,setSourceChoice]=React.useState(()=>initialSourceCache.selected||'');
    const [sourceBusy,setSourceBusy]=React.useState(false);
    const [sourceStatus,setSourceStatus]=React.useState('');
    const [sourceLoaded,setSourceLoaded]=React.useState(()=>initialSourceCache.known===true||initialSources.length>0);
    React.useEffect(()=>{
      let active=true;
      if(!shortcut||!playtimeAccount)return()=>{active=false;};
      rpc('GetCachedAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})}).then(data=>{
        if(!active||data?.error)return;
        const cached=cacheRead(sourceCacheKey)||{};
        const sourceRows={...(cached.sourceRows||{})},current=rows.get(appid);
        if(current?.source&&!sourceRows[current.source])sourceRows[current.source]={id:current.source,row:current};
        const sources=(Array.isArray(data.sources)?data.sources:[]).map(item=>({...item,...(sourceRows[item.id]?.row?{row:sourceRows[item.id].row}:{})}));
        const currentSource=sources.some(item=>item.id===current?.source)?current.source:'';
        const selected=data.selected||cached.selected||currentSource||sources[0]?.id||(data.known?'none':'');
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);
        if(selected)setSourceChoice(selected);
        setSourceLoaded(data.known===true||sources.length>0||cached.known===true);
        cacheWrite(sourceCacheKey,{...cached,known:data.known===true||cached.known===true,sources,sourceRows,selected:selected||cached.selected||''});
      }).catch(error=>{if(active)setSourceStatus(error.message||'Could not load saved achievement sources.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    function clearAutomaticAchievementRow(){
      unpublishManualRow(appid,true,false,true);runningSessions.delete(appid);restoredRows.add(appid);
      try{localStorage.removeItem(rowKey(playtimeAccount,appid));}catch{}
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
    }
    function publishAchievementSource(source,sourceRows=achievementSourceRows){
      if(source==='none'){clearAutomaticAchievementRow();return true;}
      const row=sourceRows[source]?.row;
      if(!row?.achievements?.length)return false;
      const next={...row,appid:String(appid),unlocks:row.unlocks||{}};
      unpublishManualRow(appid,true,false,true);
      observeLocalAchievementSource(appid,next);
      rows.set(appid,next);runningSessions.delete(appid);
      persistRow(String(playtimeAccount),appid,next);
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
      return true;
    }
    async function selectAchievementSource(source){
      if(sourceBusy)return;
      const previous=sourceChoice;
      const previousRow=rows.get(appid);
      setSourceChoice(source);setSourceBusy(true);setSourceStatus('');
      if(!publishAchievementSource(source))clearAutomaticAchievementRow();
      cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:source});
      try{
        while(busy&&!stopped)await new Promise(resolve=>setTimeout(resolve,50));
        if(stopped||String(account)!==String(playtimeAccount)){setSourceChoice(previous);return;}
        const response=await rpc('SetAchievementSourceSelection',{payload:JSON.stringify({account:String(playtimeAccount),appid,source})});
        if(response?.error)throw Error(response.error);
        await scan(true,appid);
        setSourceStatus('Achievement source updated.');
      }catch(error){
        setSourceChoice(previous);
        cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:previous});
        const currentRow=rows.get(appid);
        if(previousRow&&currentRow!==previousRow){rows.delete(appid);runningSessions.delete(appid);
          if(isManualRow(previousRow))saveManualRow(appid,previousRow,account);
          else{rows.set(appid,previousRow);persistRow(String(playtimeAccount),appid,previousRow);clearTimeout(nativeTimer);updateNative();publishLibraryData();}}
        else if(!previousRow)clearAutomaticAchievementRow();
        setSourceStatus(error.message||'Could not change the achievement source.');
      }
      finally{setSourceBusy(false);}
    }
    async function rescanAchievementSources(){
      if(sourceBusy)return;
      setSourceBusy(true);setSourceStatus('Rescanning achievement sources...');
      try{
        while(busy&&!stopped)await new Promise(resolve=>setTimeout(resolve,50));
        if(stopped||String(account)!==String(playtimeAccount))return;
        const reset=await rpc('SetAchievementSourceSelection',{payload:JSON.stringify({account:String(playtimeAccount),appid,source:''})});
        if(reset?.error)throw Error(reset.error);
        await scan(true,appid);
        const data=await rpc('DiscoverAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})});
        if(data?.error)throw Error(data.error);
        const sources=Array.isArray(data?.sources)?data.sources:[];
        const sourceRows=Object.fromEntries(sources.map(item=>[item.id,item]));
        const selected=data?.selected||(sources[0]?.id||'none');
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);setSourceChoice(selected);setSourceLoaded(true);
        cacheWrite(sourceCacheKey,{known:true,sources,sourceRows,selected});
        publishAchievementSource(selected,sourceRows);
        setSourceStatus(sources.length?'Achievement sources rescanned.':'No achievement sources found.');
      }catch(error){setSourceStatus(error.message||'Could not rescan achievement sources.');}
      finally{setSourceBusy(false);}
    }
    const accordion=(label,open,...children)=>h('details',{className:'DialogSettingsSection DialogControlsSection',open,style:{...formStyles.section,padding:'12px 16px',borderRadius:'4px'}},
      h('summary',{className:'DialogControlsSectionHeader',style:{cursor:'pointer',fontWeight:600,userSelect:'none'}},label),
      h('div',{style:{display:'grid',gap:'12px',paddingTop:'12px'}},...children));
    async function savePreference(key,value){
      if(key==='dont_play_music'){
        const response=await window.BigPictureGameMusic?.setGameOptions?.(String(appid),value);
        if(!response?.ok)throw Error(response?.error||'Could not save game music preference.');
        setDontPlayMusic(value);
        setMusicStatus(value?'Music playback disabled for this game.':'Music playback enabled for this game.');
        return;
      }
      const response=await rpc('SetShortcutPreferences',{payload:JSON.stringify({appid,dont_play_music:dontPlayMusic,dont_link:value})});
      if(!response?.ok)throw Error(response?.error||'Could not save game preferences.');
      acceptLinks(response.links||{});setDontLink(value);
      setLinkStatus(value?'Automatic linking disabled for this game.':'Automatic linking enabled for this game.');
    }
    function lookup(source) {
      return run(setLinkStatus,async()=>{
        setResults([]);
        const response=source==='steam'?await rpc('SearchSteamGames',{term:search}):await searchIgdb(search);
        if(response?.error) throw Error(response.error);
        const entries=itemsOf(response);
        setResults(entries.map(item=>({source,item})));
        if(!entries.length)setLinkStatus('No matching games found.');
      });
    }
    function choose(source,item) {
      if(source==='steam'){
        setSteamApp(String(item.appid));
        setIgdb({name:item.name});
      }else{
        setSteamApp('');
        setIgdb({id:item.id,media:item.media,name:item.name});
        setFields(Object.fromEntries(['name','description','developers','publishers','release_date']
          .map(key=>[key,item[key]||''])));
      }
      setResults([]);
      setLinkStatus('Selected '+item.name+'. Save to apply the link.');
    }
    function save(remove=false) {
      return run(setLinkStatus,async()=>{
        const native=steamId(steamApp);
        if(!remove&&steamApp.trim()&&!native)throw Error('Enter a valid Steam AppID or store URL.');
        const request=remove?{appid,remove:true}:{appid,steam_appid:native,name:igdb.name||game?.display_name||'',
          overrides:fields,igdb_id:igdb.id,media:igdb.media};
        const response=await rpc('SetSteamLink',{payload:JSON.stringify(request)});
        if(!response?.ok)throw Error(response?.error||'Could not save game details.');
        acceptLinks(response.links||{});
        metadata.delete(appid);metadataRetry.delete(appid);
        if(remove){setFields({});setSteamApp('');setIgdb({});}
        refreshViewedMetadata();
        setLinkStatus(remove?'Link and overrides removed.':'Game link saved.');
      });
    }
    function music(replace) {
      return run(setMusicStatus,async()=>{
        const api=window.BigPictureGameMusic;
        if(!api)throw Error('Game music is not ready yet.');
        if(replace) await api.replaceMusic(String(appid),query);
        else await api.redownload(String(appid));
        trackingDownload.current=true;
        setMusicStatus('Download started. The previous track is kept if the download fails.');
        await trackRefresh.current?.();
      });
    }
    function removeSavedTrack() {
      return run(setMusicStatus,async()=>{
        await removeGameMusic(appid);
        setPlaying(false);trackingDownload.current=false;setTrack({available:false});
        setMusicStatus('Saved track removed.');
      });
    }
    async function savePlaytime(){
      if(playtimeBusy)return;
      setPlaytimeBusy(true);setPlaytimeStatus('');
      try{
        const date=playtime.lastPlayed?new Date(playtime.lastPlayed):null;
        const minutes=Number(playtime.minutes),recent=Number(playtime.recent),lastPlayed=date?Math.floor(date.getTime()/1000):0;
        if(!playtime.minutes.trim()||!playtime.recent.trim()||![minutes,recent,lastPlayed].every(n=>Number.isInteger(n)&&n>=0&&n<=2147483647))
          throw Error('Enter whole minutes and a valid date.');
        const response=await rpc('SavePlaytimeOverride',{payload:JSON.stringify({account:String(playtimeAccount),appid,minutes,recent,last_played:lastPlayed})});
        if(!response?.ok)throw Error(response?.error||'Could not save playtime.');
        if(!publishPlaytimeOverride(playtimeAccount,appid,minutes,recent,lastPlayed))
          throw Error('Saved to localconfig.vdf, but the active account changed. Reopen properties.');
        setPlaytimeStatus('Playtime saved.');
      }catch(error){setPlaytimeStatus(error.message||'Could not save playtime override.');}
      finally{setPlaytimeBusy(false);}
    }
    function listen() {
      const api=window.BigPictureGameMusic;
      if(playing){api?.stopPreview(previewOwner.current);return;}
      return run(setMusicStatus,async()=>{
        if(!api)throw Error('Game music is not ready yet.');
        const started=await api.playPreview(String(appid),previewOwner.current,()=>setPlaying(false));
        setPlaying(started);
      });
    }
    const trackName=track?.title||(track?.video?'YouTube video '+track.video:'Untitled saved track');
    const stages={queued:'Waiting to download',searching:'Searching YouTube',downloading:'Downloading',
      processing:'Trimming silence and normalizing audio',saving:'Saving audio'};
    const stage=stages[track?.stage]||'Preparing download';
    const percent=Number.isFinite(track?.progress)?Math.min(100,Math.max(0,track.progress)):
      ['downloading','processing'].includes(track?.stage)?0:null;
    const sourceSection=shortcut?accordion('Achievement source',false,
      ui.button(sourceBusy?'Rescanning...':'Rescan Achievement Sources',{disabled:sourceBusy,onClick:rescanAchievementSources}),
      sourceLoaded?h('div',{style:{display:'grid',gap:'8px'}},
        ...achievementSources.map(item=>ui.toggle(item.label,sourceChoice===item.id,checked=>{if(checked)selectAchievementSource(item.id);},{key:item.id,disabled:sourceBusy})),
        ui.toggle('Disable achievements for this game',sourceChoice==='none',checked=>{if(checked)selectAchievementSource('none');},{disabled:sourceBusy})):null,
      sourceStatus?ui.status(sourceStatus,{role:'status'}):null):null;
    return h('div',{style:page},
      accordion('Game preferences',true,
        ui.toggle("Don't play music for this game",dontPlayMusic,value=>run(setMusicStatus,()=>savePreference('dont_play_music',value))),
        shortcut&&ui.toggle("Don't link this game",dontLink,value=>run(setLinkStatus,()=>savePreference('dont_link',value)))),
      sourceSection,
      accordion('Game music',false,
        ui.status(!track?'Loading saved track...':track.available?'Saved track: '+trackName:'No saved track'),
        track?.available?action(playing?'Stop preview':'Listen to saved track',listen):null,
        track?.available&&!track?.downloading?action('Remove saved track',removeSavedTrack):null,
        text('Replacement URL or search term (optional)',query,setQuery),
        h('div',{style:actions},action('Replace music',()=>music(true)),action('Redownload music',()=>music(false))),
        track?.downloading?h('div',{style:field},
          ui.status(stage+(percent===null?'...':' - '+Math.floor(percent)+'%'),{role:'status'}),
          h('progress',{max:100,...(percent===null?{}:{value:percent}),'aria-label':stage})):
          ui.status(track?.downloadError||musicStatus||'',{role:'status'})),
      shortcut&&accordion('Game link',false,
        text('Find a game',search,setSearch),
        h('div',{style:actions},action('Search Steam',()=>lookup('steam')),action('Search IGDB',()=>lookup('igdb'))),
        results.length?h('div',{style:actions},...results.map(({source,item})=>
          ui.button(item.name,{key:source+':'+(item.appid||item.id),disabled:panelBusy,onClick:()=>choose(source,item)}))):null,
        text('Steam AppID or store URL',steamApp,setSteamApp),
        igdb.id?ui.status('IGDB game ID: '+igdb.id):null,
        ...Object.entries({name:'Name override',description:'Description override',developers:'Developers (comma-separated)',
          publishers:'Publishers (comma-separated)',release_date:'Release date override'}).map(([key,label])=>
          text(label,fields[key],value=>setFields({...fields,[key]:value}),key==='description'?'textarea':'input')),
        h('div',{style:actions},action('Save link',()=>save()),linked(appid)?action('Remove link and overrides',()=>save(true)):null),
        ui.status(linkStatus,{role:'status'})),
      shortcut&&accordion('Playtime',false,
        text('Total minutes',playtime.minutes,value=>setPlaytime({...playtime,minutes:value})),
        text('Minutes in the last two weeks',playtime.recent,value=>setPlaytime({...playtime,recent:value})),
        ui.text('Last played',playtime.lastPlayed,value=>setPlaytime({...playtime,lastPlayed:value}),{type:'datetime-local'}),
        ui.button('Save playtime',{disabled:playtimeBusy||!playtimeAccount||!playtime.minutes||!playtime.recent,onClick:savePlaytime}),
        ui.status(playtimeStatus,{role:'status'})));
  }

  const propertyPageLists=new Map();
  let propertyTimer;
  const gamePropertiesPath=/^\/app\/([+-]?\d+)\/properties(?:\/|$)/;
  function* mountedPropertyRouters() {
    const roots=new Set(), inspected=new Set();
    function readPages(fiber) {
      const pages=fiber?.memoizedProps?.pages;
      if (!Array.isArray(pages)) return;
      const appPage=pages.find(page=>typeof page?.link==='string'&&gamePropertiesPath.test(page.link));
      if (appPage) return {pages,appid:Number(appPage.link.match(gamePropertiesPath)[1])>>>0};
    }
    function readPager(fiber,source) {
      const props=fiber?.memoizedProps;
      if (typeof props?.onPageRequested!=='function'||typeof props.page!=='string') return;
      const page=source.pages.find(item=>item?.link===props.page||item?.route===props.page);
      if (page?.link) return {...source,page:page.link,navigate:props.onPageRequested};
    }
    function* inspect(fiber) {
      if(inspected.has(fiber))return;
      inspected.add(fiber);
      const source=readPages(fiber);
      if(!source)return;
      // Capability and route checks also work when Big Picture inserts
      // wrapper fibers between the properties router and its pager.
      const queue=[];
      if (fiber.child) queue.push([fiber.child,0]);
      while(queue.length){
        const [child,depth]=queue.shift();
        const pager=readPager(child,source);
        if(pager){yield pager;return;}
        if(child.sibling)queue.push([child.sibling,depth]);
        if(child.child&&depth<5)queue.push([child.child,depth+1]);
      }
    }
    for(const fiber of steamDataFibers(true)){
      let root=fiber;
      while(root.return)root=root.return;
      const current=root.stateNode?.current;
      if(current){roots.add(current);continue;}
      const source=readPages(fiber.return);
      const pager=source&&readPager(fiber,source);
      if(pager)yield pager;
    }
    // DOM nodes can point at the previous alternate after a route change.
    // Follow the committed root, including React portals in pop-up windows.
    for(const root of roots){
      const stack=[root];
      while(stack.length){
        const fiber=stack.pop();
        yield* inspect(fiber);
        if(fiber.sibling)stack.push(fiber.sibling);
        if(fiber.child)stack.push(fiber.child);
      }
    }
  }
  function extendGameProperties() {
    const React=window.SP_REACT;
    if (!React?.createElement) return;
    const currentLists=new Set();
    for (const {pages:tabs,appid,page:nativePage,navigate} of mountedPropertyRouters()) {
      currentLists.add(tabs);
      if (propertyPageLists.has(tabs)) {
        const record=propertyPageLists.get(tabs);
        record.navigate=navigate;
        record.page=nativePage;
        continue;
      }
      const route='/app/:appid/properties/phalklibrary';
      const link=nativePage.match(gamePropertiesPath)[0].replace(/\/$/,'')+'/phalklibrary';
      const manualRoute='/app/:appid/properties/phalklibrary-manual-achievements';
      const added=[];
      if(!tabs.some(tab=>tab?.route===route)){
        const tab={title:'PhalkLibrary',route,link,content:React.createElement(GamePropertiesPanel,{key:appid,appid})};
        tabs.push(tab);added.push(tab);
      }
      if(appid>0&&!tabs.some(tab=>tab?.route===manualRoute)){
        const manualTab={title:'Manual Achievements',route:manualRoute,
          link:nativePage.match(gamePropertiesPath)[0].replace(/\/$/,'')+'/phalklibrary-manual-achievements',
          content:React.createElement(ManualAchievementPropertiesPanel,{key:appid,appid})};
        const baseIndex=tabs.findIndex(tab=>tab?.route===route);
        tabs.splice(baseIndex>=0?baseIndex+1:tabs.length,0,manualTab);added.push(manualTab);
      }
      if(!added.length)continue;
      propertyPageLists.set(tabs,{tabs:added,navigate,page:nativePage});
      navigate(nativePage);
    }
    for (const [tabs,{tabs:added}] of propertyPageLists) {
      if (currentLists.has(tabs)) continue;
      for(const tab of added){const index=tabs.indexOf(tab);if(index>=0)tabs.splice(index,1);}
      propertyPageLists.delete(tabs);
    }
  }
  function removeGameProperties() {
    clearTimeout(propertyTimer);
    for (const [tabs,{tabs:added,navigate,page}] of propertyPageLists) {
      for(const tab of added){const index=tabs.indexOf(tab);if(index>=0)tabs.splice(index,1);}
      const target=added.some(tab=>page===tab.link)?tabs.find(item=>item?.link)?.link:page;
      if (target) try{navigate(target);}catch{}
    }
    propertyPageLists.clear();
  }
  const musicMenuPatches=new Map();
  const musicMenuKey='phalk-nonsteam-library-menu';
  let menuOrderPatch;
  function installPluginContextMenuOrder(){
    if(menuOrderPatch)return;
    try{
      const w=getWebpack(),api=window.MILLENNIUM_API;
      if(!w?.m||!api?.beforePatch)return;
      const runtime=Object.values(w.c||{}).map(module=>module?.exports).find(exports=>typeof exports?.jsxs==='function');
      if(!runtime)return;
      const React=window.SP_REACT;
      menuOrderPatch=api.beforePatch(runtime,'jsxs',args=>{
        const props=args[1],children=props?.children;
        if(!Array.isArray(children))return;
        let group;
        for(const child of children){
          const list=Array.isArray(child)?child:[child];
          group=list.find(item=>item?.key===musicMenuKey);
          if(group)break;
        }
        if(!group)return;
        const next=children.map(child=>Array.isArray(child)?child.filter(item=>item?.key!==musicMenuKey):child).filter(child=>child?.key!==musicMenuKey);
        const properties=next.findIndex(child=>child?.type===React?.Fragment&&
          (Array.isArray(child.props?.children)?child.props.children:[]).some(item=>String(item?.props?.onSelected||'').includes('AppProperties')));
        next.splice(properties<0?next.length:properties,0,group);
        args[1]={...props,children:next};
      });
    }catch(error){log('Library context menu order',error);}
  }
  function restoreMusicMenu(menu,patch) {
    for(const [target,key,old,value] of patch.fields.reverse()){
      if(target[key]===value)target[key]=old;
    }
  }
  function clearMusicMenus() {
    for(const [menu,patch] of musicMenuPatches)restoreMusicMenu(menu,patch);
    musicMenuPatches.clear();
  }
  function nativeMusicMenuItem(fiber) {
    const component=window.MILLENNIUM_API?.MenuItem;
    if(component)return component;
    const stack=fiber.child?[fiber.child]:[];
    while(stack.length){
      const child=stack.pop();
      const props=child.memoizedProps;
      if(typeof child.type!=='string'&&child.type&&typeof props?.onSelected==='function'&&
          props.children!=null)return child.type;
      if(child.child)stack.push(child.child);
      if(child.sibling)stack.push(child.sibling);
    }
  }
  async function removeGameMusic(id){
    const api=window.BigPictureGameMusic;
    if(typeof api?.removeTrack!=='function')throw Error('Game music is not ready yet.');
    const response=await api.removeTrack(String(id));
    if(!response?.ok)throw Error(response?.error||'Could not remove the saved track.');
  }
  function extendBigPictureMusicMenu() {
    installPluginContextMenuOrder();
    const React=window.SP_REACT;
    const api=window.BigPictureGameMusic;
    if(!React?.createElement)return;
    const active=new Set();
    for(const fiber of steamDataFibers(true)){
      const menu=fiber.stateNode;
      if(!menu?.props?.bInGamepadUI||typeof menu.GetTargetApps!=='function'||
          typeof menu.GetPrimaryActionMenuItem!=='function'||typeof menu.forceUpdate!=='function')continue;
      active.add(menu);
      const apps=menu.GetTargetApps();
      const id=apps?.length===1?Number(apps[0]?.appid)>>>0:0;
      const current=menu.props.additionalActions;
      const actions=Array.isArray(current)?current:current==null?[]:[current];
      if(!id||actions.some(action=>action?.key===musicMenuKey))continue;
      const Item=nativeMusicMenuItem(fiber),Group=window.MILLENNIUM_API?.MenuGroup;
      if(!Item||!Group)continue;
      const children=[];
      if(api?.redownload)children.push(React.createElement(Item,{key:'phalk-redownload-music',onSelected:async()=>{
        try{await api.redownload(String(id));}
        catch(error){log('Redownload music',error);window.alert?.(error.message||String(error));}
      }},'Redownload Music'));
      if(api?.removeTrack)children.push(React.createElement(Item,{key:'phalk-remove-music',onSelected:async()=>{
        try{await removeGameMusic(id);}
        catch(error){log('Remove music',error);window.alert?.(error.message||String(error));}
      }},'Remove Music'));
      children.push(React.createElement(Item,{key:'phalk-windows-signout',onSelected:()=>{
        rpc('LogOffWindows').catch(error=>log('Windows sign out',error));
      }},'Sign out of Windows'));
      const action=React.createElement(Group,{key:musicMenuKey,label:'Phalk Non-Steam Library'},children);
      const patch=musicMenuPatches.get(menu)||{fields:[]};
      const decorated=new WeakMap();
      function update(target,key){
        const old=target?.[key];
        if(!old||typeof old!=='object')return;
        let value=decorated.get(old);
        if(!value){
          const existing=old.additionalActions;
          const list=Array.isArray(existing)?existing:existing==null?[]:[existing];
          if(list.some(entry=>entry?.key===musicMenuKey))return;
          value={...old,additionalActions:[...list,action]};
          decorated.set(old,value);
        }
        target[key]=value;
        patch.fields.push([target,key,old,value]);
      }
      // The menu's MobX render is read-only. Pass the command through the
      // native additionalActions prop and let Steam render and focus it.
      musicMenuPatches.set(menu,patch);
      update(fiber,'memoizedProps');
      update(fiber,'pendingProps');
      update(fiber.alternate,'memoizedProps');
      update(fiber.alternate,'pendingProps');
      update(menu,'props');
      menu.forceUpdate();
    }
    for(const [menu,patch] of musicMenuPatches){
      if(active.has(menu))continue;
      restoreMusicMenu(menu,patch);
      musicMenuPatches.delete(menu);
    }
  }
  function watchGameProperties() {
    if(stopped)return;
    try{
      if(window.SteamUIStore?.MainInstanceUIMode===4){
        if(propertyPageLists.size)removeGameProperties();
        extendBigPictureMusicMenu();
      }else{
        if(musicMenuPatches.size)clearMusicMenus();
        extendGameProperties();
      }
    }catch(error){log('Game properties and music menu',error);}
    propertyTimer=setTimeout(watchGameProperties,350);
  }
  // Adapt only shortcut controller metadata; restore the original values on unload.
  let controllerTimer,controllerMap,controllerMapUndo;
  let controllerPanelStore,controllerPanelStoreUndo;
  const controllerPanelRecords=new Map();
  function restoreControllerPanel(){
    for(const [data,record] of controllerPanelRecords){
      record.dispose?.();
      if(record.modified&&data.details?.bStorePagePublished===true){
        data.details={...data.details,bStorePagePublished:record.original};
      }
    }
    controllerPanelRecords.clear();
  }
  function prepareControllerDetails(record,details){
    if(!details||stopped)return;
    if(details.bStorePagePublished!==true){
      record.original=details.bStorePagePublished;
      details.bStorePagePublished=true;
      record.modified=true;
    }
  }
  function attachControllerObserver(id,data){
    if(!data||stopped||(Number(id)>>>0)<0x80000000||controllerPanelRecords.has(data))return;
    const record={modified:false};
    controllerPanelRecords.set(data,record);
    // Steam and playtime overrides both replace this MobX property. Intercept
    // the assignment before observers run, including existing subscriptions.
    const admin=Object.getOwnPropertySymbols(data).map(key=>data[key])
      .find(value=>value?.values_?.has?.('details')&&typeof value.intercept_==='function');
    record.dispose=admin?.intercept_(change=>{
      if(change.name==='details'&&change.newValue){
        try{prepareControllerDetails(record,change.newValue);}
        catch(e){log('Controller panel update',e);}
      }
      return change;
    });
  }
  function syncControllerPanel(id,data){
    const key=Number(id)>>>0;
    if(key<0x80000000||stopped)return;
    const map=window.appDetailsStore?.m_mapAppData;
    data=data||map?.get(key)||map?.get(key|0);
    if(!data)return;
    if(!controllerPanelRecords.has(data))attachControllerObserver(key,data);
    if(data.details&&data.details.bStorePagePublished!==true){
      // Replace the reference so an already mounted panel renders again.
      const next={...data.details};
      prepareControllerDetails(controllerPanelRecords.get(data),next);
      data.details=next;
    }
  }
  function watchControllerPanelDetails(){
    const store=window.appDetailsStore;
    if(store===controllerPanelStore)return;
    controllerPanelStoreUndo?.();
    restoreControllerPanel();
    controllerPanelStoreUndo=undefined;
    controllerPanelStore=store;
    if(typeof store?.GetAppData!=='function')return;
    const original=store.GetAppData;
    function getControllerData(id,...args){
      const data=original.call(this,id,...args);
      try{if(data&&!controllerPanelRecords.has(data))syncControllerPanel(id,data);}
      catch(e){log('Controller panel details',e);}
      return data;
    }
    store.GetAppData=getControllerData;
    controllerPanelStoreUndo=()=>{
      if(store.GetAppData===getControllerData)store.GetAppData=original;
    };
    for(const [id,data] of store.m_mapAppData||[])syncControllerPanel(id,data);
  }
  const controllerSaved=new WeakMap(), controllerCache=new Map(), controllerPending=new Set(), controllerRetry=new Map();
  const controllerCategoryIds=[28,18,55,56,57,58,59,60];
  function sameControllerCategories(a,b){return a.size===b.size&&[...a].every(id=>b.has(id));}
  function controllerValues(app){
    const categories=app?.m_setStoreCategories;
    if(!categories||typeof categories.has!=='function'||typeof categories[Symbol.iterator]!=='function')return;
    return {categories:new Set(categories),support:app.xbox_controller_support};
  }
  function controllerTarget(app){
    const id=Number(app?.appid)>>>0;if(id<0x80000000)return;
    if(!stopped)installShortcutClassification(app);
    const current=controllerValues(app);if(!current)return;
    const old=controllerSaved.get(app),original={categories:new Set(current.categories),support:current.support};
    if(old){
      for(const key of controllerCategoryIds){
        if(current.categories.has(key)!==old.written.categories.has(key))continue;
        if(old.original.categories.has(key))original.categories.add(key);else original.categories.delete(key);
      }
      if(current.support===old.written.support)original.support=old.original.support;
    }
    if(stopped||!linksReady)return {current,original,written:original,restore:true};
    const native=Number(linked(id)?.steam_appid)||0;
    const source=native&&window.appStore?.GetAppOverviewByAppID?.(native);
    const real=source&&Number(source.appid)===native?source:null;
    const cached=native&&!real?cachedControllerDetails(native):null;
    if(native&&!real&&(!cached||Date.now()-cached.at>=86400000))controllerDetails(native);
    const has=key=>native?(real?!!real.BHasStoreCategory?.(key):cached?cached.categories.has(key):key===28):key===28;
    const categories=new Set(original.categories);
    for(const key of controllerCategoryIds){if(has(key))categories.add(key);else categories.delete(key);}
    const support=native&&real&&Number.isFinite(real.xbox_controller_support)&&real.xbox_controller_support>=0?real.xbox_controller_support:categories.has(28)?2:categories.has(18)?1:0;
    return {current,original,written:{categories,support}};
  }
  function writeController(app,target){
    const {current,original,written,restore}=target;
    if(!sameControllerCategories(current.categories,written.categories))app.m_setStoreCategories=written.categories;
    if(current.support!==written.support)app.xbox_controller_support=written.support;
    if(restore)controllerSaved.delete(app);else controllerSaved.set(app,{original,written});
  }
  function controllerChanged(target){return target.current.support!==target.written.support||!sameControllerCategories(target.current.categories,target.written.categories);}
  function publishController(apps,key,app,target){
    if(!target)return;
    if(!controllerChanged(target)){writeController(app,target);return;}
    // Steam itself publishes a new overview through its shallow observable map
    // when non-observable fields change. Keep native class and observable state.
    const next=app.BHasObservables?.()?Object.assign(new app.constructor(),app):Object.create(Object.getPrototypeOf(app),Object.getOwnPropertyDescriptors(app));
    writeController(next,target);
    // Preserve the original values tracked by the other data providers.
    const play=playOriginal.get(Number(app.appid)|0),metadata=metadataOriginal.get(Number(app.appid)>>>0);
    if(play?.app===app)play.app=next;
    if(metadata?.overview===app)metadata.overview=next;
    apps.set(key,next);
    controllerSaved.delete(app);
  }
  function watchControllerMap(apps){
    if(apps===controllerMap)return;
    controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=apps;
    if(typeof apps?.intercept_==='function')controllerMapUndo=apps.intercept_(change=>{
      // New native overviews must carry the metadata before Steam publishes them.
      try{if(change.newValue&&!stopped&&linksReady){const target=controllerTarget(change.newValue);if(target)writeController(change.newValue,target);}}
      catch(e){log('Incoming controller metadata',e);}
      return change;
    });
  }
  function stopControllers(){
    clearTimeout(controllerTimer);restoreControllerPanel();controllerPanelStoreUndo?.();controllerPanelStoreUndo=undefined;controllerPanelStore=undefined;controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=undefined;
    const apps=window.appStore?.m_mapApps;if(!apps)return;
    for(const [key,app] of [...apps])if(controllerSaved.has(app)){
      const target=controllerTarget(app);if(target)publishController(apps,key,app,target);
    }
  }
  const controllerCachePrefix='PhalkLocalAchievements.controller.v1.';
  function scheduleControllerSync(){if(stopped)return;clearTimeout(controllerTimer);controllerTimer=setTimeout(syncControllers,0);}
  function syncSelectedController(id){
    const key=Number(id)>>>0,apps=window.appStore?.m_mapApps;
    if(key<0x80000000||!apps||!linksReady)return;
    watchControllerMap(apps);
    const mapKey=apps.has(key)?key:key|0,app=apps.get(mapKey);
    if(app)publishController(apps,mapKey,app,controllerTarget(app));
  }
  function cachedControllerDetails(native){
    if(!controllerCache.has(native)){
      const saved=cacheRead(controllerCachePrefix+native);
      if(saved&&Number.isFinite(saved.at)&&Array.isArray(saved.categories)&&saved.categories.every(Number.isInteger))
        controllerCache.set(native,{at:saved.at,categories:new Set(saved.categories)});
    }
    return controllerCache.get(native);
  }
  function controllerDetails(native){
    if(controllerPending.has(native)||Date.now()<(controllerRetry.get(native)||0))return;
    controllerPending.add(native);controllerRetry.set(native,Date.now()+300000);
    Promise.resolve().then(()=>rpc('SteamGameDetails',{appid:native})).then(data=>{
      if(stopped||data?.error||!Array.isArray(data?.categories))return;
      const categories=data.categories.map(x=>Number(x.id)).filter(Number.isInteger),at=Date.now();
      controllerCache.set(native,{at,categories:new Set(categories)});
      cacheWrite(controllerCachePrefix+native,{at,categories});
      syncSelectedController(viewedApp());scheduleControllerSync();
    }).catch(e=>log('Controller metadata',e)).finally(()=>controllerPending.delete(native));
  }
  function syncControllers(){
    try{
      const apps=window.appStore?.m_mapApps;watchControllerMap(apps);
      if(!apps||!linksReady)return;
      for(const [key,app] of [...apps]){const target=controllerTarget(app);if(target)publishController(apps,key,app,target);}
    }catch(e){log('Controller compatibility',e);}
    finally{if(!stopped){clearTimeout(controllerTimer);controllerTimer=setTimeout(syncControllers,window.appStore?.m_mapApps?.size&&linksReady?5000:250);}}
  }
  const qolSettingsKey='PhalkLocalAchievements.settings.v1';
  const storedQolSettings=cacheRead(qolSettingsKey);
  const qolSettings={
    autoLink:storedQolSettings?.autoLink!==false,
    achievementToasts:storedQolSettings?.achievementToasts!==false
  };
  let settingsPanel;
  function registerLibrarySettings() {
    const React=window.SP_REACT;
    if (!React?.createElement) return;
    const h=React.createElement;
    function Settings() {
      const [settings,setSettings]=React.useState({...qolSettings});
      const [testing,setTesting]=React.useState(false);
      const [status,setStatus]=React.useState('');
      const [cleaning,setCleaning]=React.useState(false);
      const [cleanupStatus,setCleanupStatus]=React.useState('');
      const inProgress=React.useRef(false);
      function change(key,value) {
        const next={...qolSettings,[key]:value};
        if (!cacheWrite(qolSettingsKey,next)) {
          setStatus('Could not save the setting.');
          return;
        }
        Object.assign(qolSettings,next);
        setSettings(next);
        setStatus('');
        if (key==='autoLink' && value && linksReady) autoLinkViewed();
      }
      async function cleanUp() {
        if(cleaning)return;
        setCleaning(true);setCleanupStatus('');
        try {
          const prefixes=[
            'PhalkLocalAchievements.rows.v1.','PhalkLocalAchievements.rows.v2.',
            'PhalkLocalAchievements.sources.v1.',
            'PhalkLocalAchievements.igdb.','PhalkLocalAchievements.officialIcons.',
            'PhalkLocalAchievements.steamTemplates.','PhalkLocalAchievements.controller.',
            'HomePlaytime.'
          ];
          const keys=[];
          for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(key&&prefixes.some(prefix=>key.startsWith(prefix)))keys.push(key);}
          for(const key of keys)localStorage.removeItem(key);
          setCleanupStatus('Steam cache cleared. Cached data will rebuild as you browse your library.');
        } catch(error) {
          setCleanupStatus(error.message||String(error));
        } finally { setCleaning(false); }
      }
      async function test() {
        if (inProgress.current) return;
        inProgress.current=true;
        setTesting(true);
        setStatus('');
        try {
          const result=await testLocalAchievement();
          setStatus('Notification sent to Steam: '+result.achievement+(result.game?' - '+result.game:'')+'.');
        } catch(error) {
          setStatus(error.message||String(error));
        } finally {
          inProgress.current=false;
          setTesting(false);
        }
      }
      const ui=useSettingsUI();
      const checkbox=(key,label)=>ui.toggle(label,settings[key],value=>change(key,value));
      const accordion=(label,description,...children)=>h('details',{open:label==='Library preferences',className:'DialogSettingsSection DialogControlsSection',style:{...formStyles.section,padding:'12px 16px',borderRadius:'4px'}},
        h('summary',{className:'DialogControlsSectionHeader',style:{cursor:'pointer',fontWeight:600,userSelect:'none'}},label),
        description?ui.status(description):null,...children);
      const Music=window.BigPictureGameMusic?.SettingsPanel;
      return h('div',{style:formStyles.page},
        ui.heading('Phalk Library','h2'),
        ui.section('Library preferences',
          checkbox('autoLink','Automatically link shortcuts to Steam games')),
        accordion('Achievement notifications','',
          checkbox('achievementToasts','Show achievement notifications during gameplay'),
          ui.button(testing?'Finding an achievement...':'Test popup',{primary:true,disabled:testing,onClick:test}),
          ui.status(status,{role:'status','aria-live':'polite'})),
        accordion('External accounts','',
          h(EpicAchievementsSettings),h(GOGAchievementsSettings),h(RetroAchievementsSettings)),
        accordion('Game music','',
          Music?h(Music):ui.status('Game music is unavailable.')),
        window.PhalkEpicGames?.settingsSection?.(),
        accordion('Maintenance','',
          ui.status('Clear cached achievements, IGDB lookups, icons, controller details, and playtime data. Plugin settings, connected accounts, and game links are kept. Cached data will rebuild as you browse your library.'),
          ui.button(cleaning?'Cleaning up...':'Clean Up',{disabled:cleaning,onClick:cleanUp}),
          ui.status(cleanupStatus,{role:'status','aria-live':'polite'})));
    }
    window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS ||= {};
    settingsPanel={title:'Phalk Non-Steam Library',icon:window.SP_REACT.createElement(window.MILLENNIUM_API.IconsModule.Settings,null),content:h(Settings)};
    window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS[pluginName]=settingsPanel;
  }
  function removeLibrarySettings() {
    const panels=window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS;
    if (panels && panels[pluginName]===settingsPanel) delete panels[pluginName];
    settingsPanel=undefined;
  }
  window.PhalkNonSteamLibrary={refresh:()=>scan(true),setPlaytimeOverride:publishPlaytimeOverride,formStyles,useSettingsUI,createSettingsUI,settingsControlExports,onDismount(){stopped=true;for(const restore of achievementIconObservers.values())restore();for(const id of rows.keys())unpublishManualRow(id);removeLibrarySettings();stopControllers();restoreShortcutClassification();window.BigPictureGameMusic?.onDismount?.();removeGameProperties();clearMusicMenus();menuOrderPatch?.unpatch?.();menuOrderPatch=undefined;clearTimeout(runningTimer);runningSessions.clear();clearTimeout(panelTimer);clearTimeout(scanTimer);clearTimeout(nativeTimer);clearTimeout(linkTimer);clearTimeout(autoLinkTimer);friendsGameplayInfoDispose?.();activityDispose?.();restoreActivityLinks?.();restoreLibraryUrls?.();restoreIconUrlResolver();for(const undo of communityLoaders.values())undo();communityLoaders.clear();stopHomePlaytime();for(const id of metadataOriginal.keys())restoreMetadata(id);for(const off of subscriptions.values())try{off?.()}catch{};}};
  installLibraryUrls();
  classifyLibraryShortcuts(window.appStore?.m_mapApps);
  try{watchControllerPanelDetails();}catch(e){log('Controller panel initialization',e);}
  log('Standalone frontend started');
  scheduleControllerSync();
  panelTimer=setTimeout(watchSelectedShortcut,0);
  nativeTimer=setTimeout(updateNative,0); scanTimer=setTimeout(scan,0);
  runningTimer=setTimeout(scanRunning,0);
  playTimer=setTimeout(refreshPlaytime,0);
  panelTimer=setTimeout(watchSelectedShortcut,0);
  loadLinks().then(()=>{if(!stopped){linksReady=true;syncSelectedController(viewedApp());scheduleControllerSync();publishLibraryData();refreshViewedMetadata();autoLinkViewed(true);}}).catch(e=>console.warn('[PhalkLocalAchievements] links',e));
  linkTimer=setTimeout(refreshViewedMetadata,0);
  propertyTimer=setTimeout(watchGameProperties,0);
  startGameMusic();
  registerLibrarySettings();
  return window.PhalkNonSteamLibrary;
}});
(async()=>{const module=PluginEntryPointMain();Object.assign(window.PLUGIN_LIST[pluginName],module,{__millennium_internal_plugin_name_do_not_use_or_change__:pluginName});await module.default();if(typeof MILLENNIUM_BACKEND_IPC!=='undefined')MILLENNIUM_BACKEND_IPC.postMessage(1,{pluginName});})();

]==========]
-- END FRONTEND

return true
