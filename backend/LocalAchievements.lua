package.preload['local_achievements'] = function()
-- Local achievement discovery and parsing, following PhalkProfiles-Companion.
local fs, utils, json = require('fs'), require('utils'), require('json')
local M = {}
local function join(...) return require('platform').join(...) end
local function read(path)
  if not path or path == '' then return nil end
  local ok, data = pcall(utils.read_file, path)
  if ok and type(data)=='string' and #data<=8*1024*1024 then return data end
end
local function decode(raw)
  if type(raw)~='string' or not raw:match('^%s*[%[{]') then return nil end
  local ok, value=pcall(json.decode,raw); if ok and type(value)=='table' then return value end
end
local function field(t, ...)
  if type(t)~='table' then return nil end
  for _, wanted in ipairs({...}) do for k,v in pairs(t) do if tostring(k):lower()==wanted:lower() then return v end end end
end
local function localized(v,language)
  if type(v)=='string' then return v end
  if type(v)=='table' then local name,locale=require('phalk_language')(language)
    for _,key in ipairs({name,locale,locale:sub(1,2),'english','en-US','en'}) do
      local value=field(v,key)
      if type(value)=='string' and value~='' and value~='""' then return value end
    end end
end
local function trim(s) return tostring(s or ''):match('^%s*(.-)%s*$') end
local function lines(raw) return (tostring(raw or '')..'\n'):gmatch('(.-)\r?\n') end
local function sections(raw)
  local result, current={},nil
  for line in lines(raw) do
    line=trim(line):gsub('^\239\187\191','')
    local section=line:match('^%[(.-)%]$')
    if section then section=trim(section); local k=section:lower(); result[k]=result[k] or {name=section,values={}}; current=result[k].values
    elseif current and line:sub(1,1)~=';' and line:sub(1,1)~='#' then
      local key,value=line:match('^([^=]+)=(.*)$'); if key then current[trim(key):gsub('^"',''):gsub('"$',''):lower()] = trim(value) end
    end
  end
  return result
end
local function definitions(path,language)
  local raw=read(path); if not raw then return {} end
  local out={}
  if path:lower():match('%.ini$') then
    local s=sections(raw)
    for key,section in pairs(s) do
      local id=key:match('^achievements%.(.*)%.name$')
      if id then
        local name=localized(section.values,language); local desc=s['achievements.'..id..'.desc']
        if name and name~='' then out[id]={id=section.name:sub(14,-6),name=tostring(name):gsub('^"',''):gsub('".*$',''),description=desc and tostring(localized(desc.values,language) or ''):gsub('^"',''):gsub('".*$','') or ''} end
      end
    end
  else
    local data=decode(raw); local list=data and (data.achievements or (data.game and data.game.availableGameStats and data.game.availableGameStats.achievements) or data)
    for _,item in pairs(type(list)=='table' and list or {}) do
      local id=field(item,'name','apiname','id'); local name=localized(field(item,'displayName','display_name','title'),language)
      if type(id)=='string' and type(name)=='string' and name~='' then out[id:lower()]={id=id,name=name,description=localized(field(item,'description'),language) or '',icon=field(item,'icon'),icon_locked=field(item,'icongray','icon_gray')} end
    end
  end
  return out
end
local function little(hex)
  if type(hex)~='string' or #hex<8 then return 0 end
  return tonumber(hex:sub(7,8)..hex:sub(5,6)..hex:sub(3,4)..hex:sub(1,2),16) or 0
end
local function states(path)
  local raw=read(path); if not raw then return nil end
  local out={}
  local function record(id, status, when)
    if not id then return end
    local s=tostring(status or ''):lower(); if s=='true' or s=='1' then out[tostring(id):lower()]={unlocked=true,time=tonumber(when) or 0}
    elseif s=='false' or s=='0' then out[tostring(id):lower()]={unlocked=false,time=0} end
  end
  if path:lower():match('%.json$') then
    local root=decode(raw); if not root then return nil end
    for k,v in pairs(root) do if type(v)=='table' then record(type(k)=='number' and field(v,'name','id') or k,field(v,'earned','achieved','unlocked'),field(v,'earned_time','unlocktime','timestamp')) end end
    return out,next(root)==nil
  else
    local s=sections(raw)
    for key,sec in pairs(s) do
      local v=sec.values; local status=field(v,'Achieved','HaveAchieved','Unlocked'); local when=field(v,'UnlockTime','HaveAchievedTime','TimeUnlocked','timestamp')
      record(key,status,when)
      if v.state=='01000000' then record(key,1,little(v.time)) elseif v.state=='00000000' then record(key,0,0) end
      if key=='achievements' then for id,value in pairs(v) do
        local flag=value:match('^(%d)@'); local timestamp=value:match('@(%d+)%s*$')
        if flag then record(id,flag,timestamp) else
          local flag2=value:lower():match('unlocked%s*=%s*(%w+)'); local ts=value:lower():match('time%s*=%s*(%d+)'); record(id,flag2,ts)
        end
      end end
      if key=='state' then for id,value in pairs(v) do
        if value=='0101' or value=='0000' then record(id,value=='0101' and 1 or 0,little(s.time and s.time.values[id])) end
      end end
    end
    for line in lines(raw) do local id,flag,when=line:match('^%s*(%S+)%s+(%d)%s+(%d+)'); if id then record(id,flag,when) end end
  end
  return out
end
local function progress_files(id)
  if not tostring(id or ''):match('^%d+$') then return {} end
  local roaming,localapp,public,docs,common=os.getenv('APPDATA') or '',os.getenv('LOCALAPPDATA') or '',os.getenv('PUBLIC') or 'C:/Users/Public',join(os.getenv('USERPROFILE') or '', 'Documents'),os.getenv('PROGRAMDATA') or 'C:/ProgramData'
  local candidates={join(roaming,'Goldberg SteamEmu Saves',id,'achievements.json'),join(roaming,'GSE Saves',id,'achievements.json'),join(public,'Documents','Steam','CODEX',id,'achievements.ini'),join(roaming,'Steam','CODEX',id,'achievements.ini'),join(public,'Documents','Steam','RUNE',id,'achievements.ini'),join(public,'Documents','OnlineFix',id,'Stats','Achievements.ini'),join(public,'Documents','OnlineFix',id,'Achievements.ini'),join(roaming,'EMPRESS','remote',id,'achievements.json'),join(public,'Documents','EMPRESS',id,'remote',id,'achievements.json'),join(common,'RLD!',id,'achievements.ini'),join(common,'Steam','Player',id,'stats','achievements.ini'),join(common,'Steam','RLD!',id,'stats','achievements.ini'),join(common,'Steam','dodi',id,'stats','achievements.ini'),join(roaming,'CreamAPI',id,'stats','CreamAPI.Achievements.cfg'),join(roaming,'SmartSteamEmu',id,'User','Achievements.ini'),join(docs,'SKIDROW',id,'SteamEmu','UserStats','achiev.ini'),join(docs,'Player',id,'SteamEmu','UserStats','achiev.ini'),join(localapp,'SKIDROW',id,'SteamEmu','UserStats','achiev.ini'),join(roaming,'.1911',id,'achievement')}
  local out={}; for _,p in ipairs(candidates) do if fs.is_file(p) then out[#out+1]=p end end; return out
end
local function result(game, definition, progress, allowEmpty)
  local defs=definitions(definition,game.language); local observed,empty=states(progress); local tenoke=definition:lower():match('tenoke%.ini$') and progress:lower():gsub('\\','/'):match('/steamdata/user_stats%.ini$'); if not observed and not tenoke then return nil end; observed=observed or {}; if not next(defs) then return nil end
  local list,unlock={},{}
  local overlap=false; for key,d in pairs(defs) do local s=observed[key]; if s then overlap=true end; list[#list+1]=d; if s and s.unlocked then unlock[d.id]=s.time end end
  if not tenoke and not overlap and not (allowEmpty and empty) then return nil end
  for key,s in pairs(observed) do if not defs[key] then list[#list+1]={id=key,name=key,description=''}; if s.unlocked then unlock[key]=s.time end end end
  if #list==0 then return nil end
  table.sort(list,function(a,b) return a.id<b.id end)
  return {appid=string.format('%.0f',game.appid),source='phalk-local',key=string.format('%.0f',game.appid),title=game.name,achievements=list,unlocks=unlock,_progress=progress,_definition=definition}
end
local function local_template(game,definition,hasProgress)
  if not definition or not definition:lower():match('[/\\]achievements%.json$') then return nil end
  local list={}
  for _,item in pairs(definitions(definition,game.language)) do list[#list+1]=item end
  if #list==0 then return nil end
  table.sort(list,function(a,b)return a.id<b.id end)
  local id=string.format('%.0f',game.appid)
  return {appid=id,key=id,title=game.name,source=hasProgress and 'local-progress' or 'local-template',
    manualEligible=not hasProgress,achievements=hasProgress and {} or list,unlocks={}}
end
local function root_for(game)
  local exe=tostring(game.exe or ''):gsub('"',''):gsub('\\','/'):lower():match('([^/]+)$') or ''
  if ({['conhost.exe']=true,['explorer.exe']=true,['heroic.exe']=true,['legendary.exe']=true,['steam.exe']=true,['galaxyclient.exe']=true})[exe] then return nil end
  local dir=tostring(game.start_dir or ''):gsub('"',''):gsub('\\','/'):gsub('/+$','')
  if dir=='' or not fs.is_directory(dir) then dir=tostring(game.exe or ''):gsub('"',''):gsub('\\','/'):match('^(.*)/[^/]+$') or '' end
  local base=dir:match('([^/]+)$') or ''
  local broad={games=true,jogos=true,steam=true,common=true,desktop=true,downloads=true,['program files']=true,['program files (x86)']=true,windows=true,system32=true}
  if dir=='' or dir:match('^%a:/*$') or broad[base:lower()] or not fs.is_directory(dir) then return nil end
  for _=1,3 do
    local parent=dir:match('^(.*)/[^/]+$'); if not parent or parent:match('^%a:/*$') then break end
    local parentbase=(parent:match('([^/]+)$') or ''):lower(); if broad[parentbase] then break end
    local name=(dir:match('([^/]+)$') or ''):lower()
    if not ({bin=true,bin32=true,bin64=true,binaries=true,win32=true,win64=true,x64=true,x86=true,game=true})[name] and not fs.is_directory(join(parent,'steam_settings')) then break end
    dir=parent
  end
  return dir
end
local IDFILES={['steam_appid.txt']=true,['steam_emu.ini']=true,['steam_api.ini']=true,['coldclientloader.ini']=true,['smartsteamemu.ini']=true,['ali213.ini']=true,['valve.ini']=true,['steamconfig.ini']=true,['hlm.ini']=true,['ds.ini']=true,['cpy.ini']=true,['coldapi.ini']=true,['configs.app.ini']=true,['tenoke.ini']=true}
function M.find(game, config)
  local configuredProgress=config and config.StateFile
  local configuredDefinition=config and config.DefinitionsFile
  local explicitProgress=type(configuredProgress)=='string' and configuredProgress~='' and fs.is_file(configuredProgress)
  if config and config.AutoDiscovered and config.AppId and config.AppId~='' then
    local existing=progress_files(config.AppId)
    if #existing>1 then return local_template(game,configuredDefinition,true) end
    if config.StateFile and config.StateFile~='' and not fs.is_file(config.StateFile) and #existing>0 and
        not (type(configuredDefinition)=='string' and configuredDefinition:lower():match('[/\\]achievements%.json$')) then return nil end
  end
  if explicitProgress and configuredDefinition then
    local found=result(game,configuredDefinition,configuredProgress,true); if found then return found end
  end
  local root=root_for(game); if not root then return local_template(game,configuredDefinition,explicitProgress) end
  local pending,ids,defs,localfiles={{root,0}}, {}, {}, {}; local budget=1800; local start=os.clock(); local incomplete=false
  if game.steam_appid then ids[game.steam_appid]=true end
  if config and config.AppId and config.AppId~='' then ids[config.AppId]=true end
  if explicitProgress then localfiles[#localfiles+1]=configuredProgress end
  if configuredDefinition and fs.is_file(configuredDefinition) then defs[#defs+1]=configuredDefinition end
  local standard=join(root,'steam_settings','achievements.json')
  local rootJson=join(root,'achievements.json')
  local preferred=configuredDefinition and fs.is_file(configuredDefinition) and configuredDefinition
    or fs.is_file(standard) and standard or fs.is_file(rootJson) and rootJson or nil
  if preferred and preferred~=configuredDefinition then defs[#defs+1]=preferred end
  if preferred~=rootJson and fs.is_file(rootJson) and not next(definitions(rootJson)) then localfiles[#localfiles+1]=rootJson end
  while #pending>0 and budget>0 and os.clock()-start<2 do
    local node=table.remove(pending); local ok, entries=pcall(fs.list,node[1]); if not ok or type(entries)~='table' then incomplete=true; break end
    for _,e in ipairs(entries) do
      budget=budget-1; if budget<=0 or os.clock()-start>=2 then incomplete=true; break end
      local path=e.path or join(node[1],e.name or ''); local name=tostring(e.name or path:match('[^/\\]+$') or ''):lower(); local dir=fs.is_directory(path)
      if dir and node[2]<7 and name:sub(1,1)~='.' and not name:find('backup',1,true) and not ({cache=true,logs=true,node_modules=true,_commonredist=true,redist=true,shadercache=true})[name] then pending[#pending+1]={path,node[2]+1}
      elseif not dir then
        local parent=(node[1]:gsub('\\','/'):match('([^/]+)$') or ''):lower()
        if name=='achievements.json' and parent=='steam_settings' then defs[#defs+1]=path end
        if name=='achievement_progress.json' or name=='achievements_progress.json' then localfiles[#localfiles+1]=path end
        if (name=='user_stats.ini' and parent=='steamdata') or (name=='achievements.ini' and parent=='stats' and node[1]:lower():find('3dmgame',1,true)) or (name=='achievements.bin' and parent=='stats' and node[1]:lower():find('profile',1,true)) then localfiles[#localfiles+1]=path end
        if IDFILES[name] then local text=read(path); if text and #text<=262144 then
          if name=='steam_appid.txt' then local id=trim(text):match('^(%d+)$'); if id then ids[id]=true end end
          for line in lines(text) do local key,id=line:lower():match('^%s*([%w_]+)%s*=%s*["\']?(%d+)'); if id and (key=='appid' or key=='app_id' or key=='steamappid' or key=='steam_appid' or (name=='tenoke.ini' and key=='id')) then ids[id]=true end end
          if name=='tenoke.ini' then defs[#defs+1]=path; localfiles[#localfiles+1]=join(node[1],'SteamData','user_stats.ini') end
        end end
      end
    end
  end
  if #pending>0 or incomplete then return nil end
  local files={}; for _,p in ipairs(localfiles) do if fs.is_file(p) then files[p]=true end end; for id in pairs(ids) do for _,p in ipairs(progress_files(id)) do files[p]=true end end
  local options={}; local seen={}; for file in pairs(files) do for _,def in ipairs(defs) do local tenoke=def:lower():match('tenoke%.ini$'); local normalize=function(p) return p:lower():gsub('\\','/') end; local expected=normalize(def):gsub('tenoke%.ini$','steamdata/user_stats.ini'); if not tenoke or normalize(file)==expected then local k=normalize(def)..'|'..normalize(file); if not seen[k] then seen[k]=true; local r=result(game,def,file); if r then options[#options+1]=r end end end end end
  if #options==1 then return options[1] end
  if #options==0 and preferred then
    local first=next(files)
    if first and not next(files,first) then
      local found=result(game,preferred,first,true); if found then return found end
    end
  end
  if preferred then return local_template(game,preferred,next(files)~=nil) end
  local unique
  for _,definition in ipairs(defs) do
    if definition:lower():match('[/\\]achievements%.json$') then
      if unique and unique~=definition then return nil end
      unique=definition
    end
  end
  return local_template(game,unique,next(files)~=nil)
end
M._result=result
return M

end

local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')
local logger = require('logger')
local function log(message)
  require('phalk_config').log(message)
end

local scanLanguage
local scanCache, scanAccount, scanConfig = {}, nil, nil
local function localConfig()
  local path=fs.join(os.getenv('APPDATA') or '', 'PhalkProfilesStandalone', 'local-achievements.json')
  local raw=fs.is_file(path) and utils.read_file(path) or nil
  local config={}
  if type(raw)=='string' and raw:match('^%s*{') then
    local ok,data=pcall(json.decode,raw)
    if ok and type(data)=='table' and type(data.Games)=='table' then config=data.Games end
  end
  return config,raw
end

local storage=require('Storage')
local achievementSourceMapCache={}

local function readAchievementSourceMap(account)
  if not storage.validAccount(account) then return {} end
  if achievementSourceMapCache[account] then return achievementSourceMapCache[account] end
  local file=storage.accountPath(account,'achievement-sources.json')
  local data=storage.readJson(file) or {}
  achievementSourceMapCache[account]=data
  return data
end

local function writeAchievementSourceMap(account,data)
  if not storage.validAccount(account) then return false end
  local saved,err=storage.writeJson(storage.accountPath(account,'achievement-sources.json'),data)
  if saved then achievementSourceMapCache[account]=data end
  return saved,err
end

local function readSourceDiscovery(account)
  if not storage.validAccount(account) then return {} end
  return storage.readJson(storage.accountCachePath(account,'achievement-source-discovery.json')) or {}
end

local function writeSourceDiscovery(account,data)
  if not storage.validAccount(account) then return false end
  return storage.writeJson(storage.accountCachePath(account,'achievement-source-discovery.json'),data)
end
local function selectedAchievementSource(account,appid)
  return readAchievementSourceMap(account)[appid]
end

function DiscoverAchievementSources(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or type(req.account)~='string' or not req.account:match('^%d+$') or not tostring(req.appid):match('^%d+$') then return '{"error":"Invalid game."}' end
  local appid=string.format('%.0f',tonumber(req.appid));local all=readSourceDiscovery(req.account);local cached=all[appid]
  local chosen=selectedAchievementSource(req.account,appid)
  local existing=scanAccount==req.account and scanLanguage==req.language and scanCache[appid] and scanCache[appid].row
  local function detectedSource(sources)
    local row=existing
    if type(row)=='table' then for _,item in ipairs(sources or {}) do if item.id==row.source then return row.source end end end
    return ''
  end
  if type(cached)=='table' and cached.language==req.language and type(cached.sources)=='table' and (chosen=='none' or #cached.sources>0 and os.time()-(tonumber(cached.at) or 0)<21600) then
    local selected=selectedAchievementSource(req.account,appid)
    return json.encode({sources=cached.sources,selected=selected or detectedSource(cached.sources)})
  end
  local shortcutsPath=fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')
  local game
  for _,entry in ipairs(require('shortcuts').parse(shortcutsPath) or {}) do if string.format('%.0f',tonumber(entry.appid) or 0)==appid then game=entry;break end end
  if not game then return '{"error":"Game shortcut was not found."}' end
  game.language=req.language
  local rows,foundRows={},{}
  local function add(row)
    if type(row)=='table' and row.achievements and #row.achievements>0 and
      (row.source=='phalk-local' or row.source=='gog' or row.source=='epic' or row.source=='retroachievements') then
      rows[row.source]=true;foundRows[row.source]=row
    end
  end
  add(existing)
  if not rows['phalk-local'] then
    local config=localConfig()
    local good,row=pcall(function() return require('local_achievements').find(game,config['steamshortcut_'..appid]) end)
    if good then add(row) end
  end
  if not game.steam_appid then
    local provider=require('phalk_config').storeShortcut(game)
    if provider~='epic' and not rows.gog then local good,row=pcall(FindGOGAchievements,game,req.account);if good then add(row) end end
    if provider~="gog" and not rows.epic then local good,row=pcall(FindEpicAchievements,game,req.account);if good then add(row) end end
    if not rows.retroachievements then local good,row=pcall(FindRetroAchievements,game,req.account,false,nil,true);if good then add(row) end end
  end
  local sources={};local labels={['phalk-local']='Local',gog='GOG',epic='Epic Games',retroachievements='RetroAchievements (legit)'}
  for _,source in ipairs({'phalk-local','gog','epic','retroachievements'}) do
    if rows[source] then
      local row,public={},foundRows[source]
      for key,value in pairs(public) do if key~='_progress' and key~='_definition' then row[key]=value end end
      sources[#sources+1]={id=source,label=labels[source],row=row}
    end
  end
  local selections=readAchievementSourceMap(req.account);local selected=selections[appid]
  local selectedAvailable=selected=='none' or selected==nil
  if selected and selected~='none' then for _,item in ipairs(sources) do if item.id==selected then selectedAvailable=true;break end end end
  if not selectedAvailable then selections[appid]=nil;writeAchievementSourceMap(req.account,selections) end
  local savedSources={};for _,item in ipairs(sources) do savedSources[#savedSources+1]={id=item.id,label=item.label} end
  all[appid]={language=req.language,at=os.time(),sources=savedSources};writeSourceDiscovery(req.account,all)
  return json.encode({sources=sources,selected=selectedAchievementSource(req.account,appid) or detectedSource(sources)})
end

function InvalidateAchievementSourceDiscovery(account)
  if type(account)~='string' or not account:match('^%d+$') then return false end
  return writeSourceDiscovery(account,{})
end

function GetCachedAchievementSources(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or type(req.account)~='string' or not req.account:match('^%d+$') or not tostring(req.appid):match('^%d+$') then return '{"error":"Invalid game."}' end
  local appid=string.format('%.0f',tonumber(req.appid));local cached=readSourceDiscovery(req.account)[appid]
  local selected=selectedAchievementSource(req.account,appid)
  local row=scanAccount==req.account and scanLanguage==req.language and scanCache[appid] and scanCache[appid].row
  local labels={['phalk-local']='Local',gog='GOG',epic='Epic Games',retroachievements='RetroAchievements (legit)'}
  if not selected and type(row)=='table' and labels[row.source] then selected=row.source end
  local sources={}
  if type(cached)=='table' and cached.language==req.language and type(cached.sources)=='table' then for _,item in ipairs(cached.sources) do sources[#sources+1]=item end end
  local present={};for _,item in ipairs(sources) do present[item.id]=true end
  if type(row)=='table' and labels[row.source] and not present[row.source] then
    sources[#sources+1]={id=row.source,label=labels[row.source]}
  end
  return json.encode({known=type(cached)=='table' or selected~=nil or type(row)=='table',sources=sources,selected=selected or ''})
end

function LocalAchievementFiles(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or type(req.account)~='string' or not req.account:match('^%d+$') or
      not tostring(req.appid):match('^%d+$') then return '{"error":"Invalid game."}' end
  local id=string.format('%.0f',tonumber(req.appid))
  local selected=selectedAchievementSource(req.account,id)
  local row=scanAccount==req.account and scanCache[id] and scanCache[id].row
  if selected and selected~='phalk-local' then return '{"error":"Local achievements are not selected."}' end
  if not row or row.source~='phalk-local' then
    local path=fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')
    for _,game in ipairs(require('shortcuts').parse(path) or {}) do
      if string.format('%.0f',tonumber(game.appid) or 0)==id then
        local config=localConfig()
        game.language=scanLanguage
        row=require('local_achievements').find(game,config['steamshortcut_'..id])
        break
      end
    end
  end
  if not row or row.source~='phalk-local' then return '{"error":"No local achievement files were found."}' end
  local files={definition=row._definition,progress=row._progress}
  if req.open==nil then return json.encode({files=files}) end
  local path=files[req.open]
  if type(path)~='string' or not fs.is_file(path) then return '{"error":"Achievement file is unavailable. Rescan achievement sources."}' end
  local opened,success=pcall(function() return require('phalk_process').openAchievementFile(path) end)
  if not opened or not success then return '{"error":"Could not open the achievement file."}' end
  return '{"ok":true}'
end

function SetAchievementSourceSelection(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or type(req.account)~='string' or not req.account:match('^%d+$') or not tostring(req.appid):match('^%d+$') then return '{"error":"Invalid game."}' end
  local appid=string.format('%.0f',tonumber(req.appid));local source=type(req.source)=='string' and req.source or ''
  if source~='' and source~='none' then
    local known=false;for _,item in ipairs((readSourceDiscovery(req.account)[appid] or {}).sources or {}) do if item.id==source then known=true;break end end
    if not known then return '{"error":"That achievement source is not available for this game."}' end
  end
  local selections=readAchievementSourceMap(req.account)
  if source=='' then selections[appid]=nil else selections[appid]=source end
  if not writeAchievementSourceMap(req.account,selections) then return '{"error":"Could not save the achievement source."}' end
  if source=='' then
    local game
    local shortcutsPath=fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')
    for _,entry in ipairs(require('shortcuts').parse(shortcutsPath) or {}) do
      if string.format('%.0f',tonumber(entry.appid) or 0)==appid then game=entry;break end
    end
    if type(ResetEpicAchievementSearch)=='function' then pcall(ResetEpicAchievementSearch,appid,req.account) end
    if type(ResetGOGAchievementSearch)=='function' then pcall(ResetGOGAchievementSearch,appid,game) end
    if type(ResetRetroAchievementSearch)=='function' then pcall(ResetRetroAchievementSearch,req.account,game) end
    local discovery=readSourceDiscovery(req.account);discovery[appid]=nil;writeSourceDiscovery(req.account,discovery)
  end
  scanCache[appid]=nil
  return '{"ok":true}'
end

function ClearRetroScanCache(account)
  if account~=scanAccount then return end
  for id,entry in pairs(scanCache) do
    if not entry.row or entry.row.source=='retroachievements' or entry.row.source=='local-template' then
      scanCache[id]=nil
    end
  end
end
local function refreshRunningProgress(provider, lookup, game, account, running)
  local started=os.time()
  local ok,row=pcall(lookup,game,account,running)
  if running then
    local finished=os.time()
    local result='unavailable'
    if ok and row then
      local count,latest=0,0
      for _,time in pairs(row.unlocks or {}) do
        count=count+1
        latest=math.max(latest,tonumber(time) or 0)
      end
      result='unlocked='..count
      if latest>0 then result=result..' latest_age='..(finished-latest)..'s' end
    end
    log(string.format('running achievements %s app=%.0f elapsed=%ds %s',provider,game.appid,
      finished-started,result))
  end
  if ok then return row end
end

function ScanLocal(payload)
  local started=os.clock()
  if type(payload) ~= 'string' or #payload > 200000 then return '[]' end
  local ok, request = pcall(json.decode, payload)
  if not ok or type(request) ~= 'table' then return '[]' end
  if type(request.account)~='string' or not request.account:match('^%d+$') or type(request.ids)~='table' then return '[]' end
  local running=request.running==true
  if not running then log('scan requested') end
  local wanted={}; for _,id in ipairs(request.ids) do if tostring(id):match('^%d+$') then wanted[tostring(id)]=true end end
  local path=fs.join(millennium.steam_path(),'userdata',request.account,'config','shortcuts.vdf')
  local shortcuts={}
  for _,game in ipairs(require('shortcuts').parse(path) or {}) do shortcuts[#shortcuts+1]=game end
  if request.includeInstalled==true then
    for id in pairs(wanted) do
      local installed=require('platform').steam_installation(id)
      if installed and installed.directory then
        shortcuts[#shortcuts+1]={appid=tonumber(id),steam_appid=id,start_dir=installed.directory,name=installed.name}
      end
    end
  end
  local config,raw=localConfig()
  if scanLanguage~=request.language or scanAccount~=request.account or scanConfig~=raw then scanLanguage=request.language;scanCache={};scanAccount=request.account;scanConfig=raw end
  local rows={}; local success,err=pcall(function()
      local local_reader=require('local_achievements')
    for _,game in ipairs(shortcuts) do
      local id=string.format('%.0f',tonumber(game.appid) or 0)
      if wanted[id] and (game.steam_appid or tonumber(id)>=2147483648) then
        game.language=request.language
        local provider=require('phalk_config').storeShortcut(game)
        local signature=table.concat({game.name or '',game.exe or '',game.start_dir or '',game.launch_options or ''},'\0')
        local cached=scanCache[id]
        local now=os.time()
        if cached and cached.signature~=signature then cached=nil end
        local previous=cached and cached.row
        local source=previous and previous.source
        local valid,found=true,previous
        local force=request.force==true
        local localOnly=request.localOnly==true
        local preferred=selectedAchievementSource(request.account,id)
        if localOnly then preferred=nil end
        local sourceSuppressed=preferred=='none'
        local choiceAttempted=false
        local choiceLoaded=false
        if cached and not running then cached.cometMissingSince=nil end
        if sourceSuppressed then
          cached={signature=signature,row=nil,expires=now+300,running=running,localOnly=localOnly}
          scanCache[id]=cached;previous=nil;source=nil;found=nil
        end
        if not sourceSuppressed then
        local liveGog=running and not localOnly and
          (preferred=='gog' or not preferred and (source=='gog' or provider=='gog' and not source))
        if liveGog then
          local ok,row=pcall(FindCometAchievements,game,request.account,previous)
          if ok and row then
            found=row
            if cached then cached.cometMissingSince=nil end
          else
            cached=cached or {signature=signature,expires=0}
            scanCache[id]=cached
            cached.cometMissingSince=cached.cometMissingSince or now
            found=source=='gog' and previous or nil
            if now>=cached.cometMissingSince+30 and now>=(cached.lastGog or 0)+30 then
              cached.lastGog=now
              local remote=refreshRunningProgress('gog',FindGOGAchievements,game,request.account,true)
              if remote then cached.row=remote;found=remote end
            end
          end
          choiceAttempted=true
        elseif preferred and source~=preferred then
          choiceAttempted=true
          local ok,row=pcall(function()
            if preferred=='phalk-local' then return local_reader.find(game,config['steamshortcut_'..id]) end
            if preferred=='gog' then return FindGOGAchievements(game,request.account) end
            if preferred=='epic' then return FindEpicAchievements(game,request.account,running) end
            if preferred=='retroachievements' then return FindRetroAchievements(game,request.account,running,nil,true) end
          end)
          cached=cached or {signature=signature}
          cached.signature=signature;cached.row=ok and row or nil;cached.expires=now+300;cached.running=running;cached.localOnly=localOnly
          if preferred=='gog' then cached.lastGog=now elseif preferred=='epic' then cached.lastEpic=now elseif preferred=='retroachievements' then cached.lastRetro=now end
          scanCache[id]=cached;previous=cached.row;source=previous and previous.source;found=previous
          choiceLoaded=previous~=nil
        end
        if not choiceAttempted then
        if source=='retroachievements' then
          if localOnly then
            found=nil
          elseif not choiceLoaded and (request.focused or now>=cached.lastRetro+(running and 60 or 300)) then
            cached.lastRetro=now
            local ok,row=pcall(FindRetroAchievements,game,request.account,running,previous.key,request.focused)
            if ok and row then cached.row=row;found=row end
          end
        elseif source=='epic' then
          if localOnly then
            found=nil
          elseif not choiceLoaded and (force or now>=cached.lastEpic+(running and 30 or 300)) then
            cached.lastEpic=now
            local row=refreshRunningProgress('epic',FindEpicAchievements,game,request.account,running)
            if row then cached.row=row;found=row end
          end
        elseif source=='gog' then
          if not choiceLoaded and (force or not cached.lastGog or now>=cached.lastGog+(running and 60 or 300)) then
            cached.lastGog=now
            local row=refreshRunningProgress('gog',FindGOGAchievements,game,request.account,running)
            if row then cached.row=row;found=row end
          end
        elseif source=='phalk-local' and previous._definition and previous._progress and local_reader._result then
          if not choiceLoaded and (running or force or now>=cached.expires) then
            local ok,row=pcall(local_reader._result,game,previous._definition,previous._progress,true)
            if ok and row then cached.row=row;found=row end
            cached.expires=now+300
          end
        elseif not cached or force or now>=cached.expires or (running and not cached.running) or (cached.localOnly and not localOnly) then
          valid,found=pcall(function()
            local row=local_reader.find(game,config['steamshortcut_'..id])
            if (row and row.source=='phalk-local') or source=='phalk-local' or game.steam_appid then return row end
            if provider=='epic' then return row end
            return FindGOGAchievements(game,request.account) or row
          end)
          if valid then
            if source=='phalk-local' and not found then found=previous end
            local waiting=found and (found.source=='local-template' or found.source=='local-progress')
            local interval=waiting and 3 or (running and not found and 10 or 300)
            cached={signature=signature,row=found,expires=now+interval,running=running,localOnly=localOnly,
              lastEpic=cached and cached.lastEpic,lastRetro=cached and cached.lastRetro}
            scanCache[id]=cached
          end
        end
        local fallback=valid and not game.steam_appid and not localOnly and
          (not found or found.source=='local-template' or found.source=='local-progress')
        if fallback and provider~='gog' and (force or not cached.lastEpic or now>=cached.lastEpic+(running and 30 or 300)) then
          cached.lastEpic=now
          local row=refreshRunningProgress('epic',FindEpicAchievements,game,request.account,running)
          if row then cached.row=row;found=row end
        end
        if fallback and (not found or found.source=='local-template' or found.source=='local-progress') and
            (force or not cached.lastRetro or now>=cached.lastRetro+(running and 60 or 300)) then
          cached.lastRetro=now
          local ok,row=pcall(FindRetroAchievements,game,request.account,running,nil,request.focused)
          if ok and row then cached.row=row;found=row end
        end
        end
        end
        if valid and found then rows[#rows+1]=found elseif not valid then log('game scan failed: '..tostring(found)) end
      end
    end
  end)
  if not success then log('scan failed: '..tostring(err)); return '[]' end
  local owners={}; for _,row in ipairs(rows) do if row._progress then local key=row._progress:lower(); owners[key]=(owners[key] or 0)+1 end end
  local unique={}; for _,row in ipairs(rows) do if not row._progress or owners[row._progress:lower()]==1 then local copy={};for k,v in pairs(row) do if k~='_progress' and k~='_definition' then copy[k]=v end end;unique[#unique+1]=copy end end
  if not running then log(string.format('scan finished; sets=%d; cpu_ms=%.0f',#unique,(os.clock()-started)*1000)) end
  if #unique==0 then return '[]' end
  return json.encode(unique)
end


-- BEGIN FRONTEND
local frontend = [==========[
  const requestedIcons = new Map(), fallbackIcons = new Map();
  const retroFallbackIcon='data:image/svg+xml,'+encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64"><path fill="#e9edf0" d="M32 15l5 11 12 2-9 8 2 12-10-6-10 6 2-12-9-8 12-2z"/></svg>');
  function gameIcon(id) {
    const appid=Number(id)>>>0;
    const store=window.appStore;
    const app=store?.GetAppOverviewByAppID?.(appid)||store?.m_mapApps?.get(appid)||store?.m_mapApps?.get(appid|0);
    const storeIcon=storeShortcutIcon(app);
    if(storeIcon)return storeIcon;
    const raw=app?.icon_data, format=app?.icon_data_format;
    const cached=iconCache.get(appid);
    if(cached && cached.raw===raw && cached.format===format && cached.url)return cached.url;
    if (typeof raw==='string' && raw) {
      if (/^data:image\/(?:png|jpeg|jpg|webp);base64,[A-Za-z0-9+/=\s]+$/i.test(raw)) {const url=raw.replace(/\s/g,'');iconCache.set(appid,{raw,format,url});return url;}
      const fmt=String(app?.icon_data_format || 'png').toLowerCase();
      if (/^(png|jpeg|jpg|webp)$/.test(fmt) && /^[A-Za-z0-9+/=\s]+$/.test(raw)) {const url=`data:image/${fmt};base64,${raw.replace(/\s/g,'')}`;iconCache.set(appid,{raw,format,url});return url;}
    }
    const last=requestedIcons.get(appid)||0;
    if (Date.now()-last>30000) { requestedIcons.set(appid,Date.now()); try { window.SteamClient?.Apps?.RequestIconDataForApp?.(appid); } catch {} }
    return achievementIcon(store?.GetIconURLForApp?.(app));
  }
  function achievementIcon(value) {
    return typeof value==='string' && /^(?:https:\/\/|http:\/\/steamloopback\.host\/|data:image\/)/i.test(value) ? value : undefined;
  }
  let iconUrlResolver;
  function restoreIconUrlResolver() {
    if (!iconUrlResolver) return;
    const {store,original,resolve,descriptor}=iconUrlResolver;
    if (store.BuildCachedAchievementIconURL===resolve) {
      if (descriptor) Object.defineProperty(store,'BuildCachedAchievementIconURL',descriptor);
      else delete store.BuildCachedAchievementIconURL;
    }
    iconUrlResolver=undefined;
  }
  function installIconUrlResolver() {
    const store=window.urlStore;
    if (iconUrlResolver?.store===store) return;
    restoreIconUrlResolver();
    const original=store?.BuildCachedAchievementIconURL;
    if (typeof original!=='function') return;
    const descriptor=Object.getOwnPropertyDescriptor(store,'BuildCachedAchievementIconURL');
    function resolve(appid,icon,...args) {
      const id=Number(appid)>>>0;
      if ((id>=0x80000000||rows.has(id))&&achievementIcon(icon)) return icon;
      return original.call(this,appid,icon,...args);
    }
    store.BuildCachedAchievementIconURL=resolve;
    iconUrlResolver={store,original,resolve,descriptor};
  }
  function officialApp(id){const native=Number(linked(id)?.steam_appid);return Number.isInteger(native)&&native>0&&native<0x80000000?native:0;}
  const apiKey=value=>String(value||'').trim().toLowerCase();
  function uniqueIndex(items,key){const result=new Map();for(const item of items){const k=key(item);if(k)result.set(k,result.has(k)?null:item);}return result;}
  function officialRecord(at,items){
    const entries=items.filter(a=>Array.isArray(a)&&a.length===4).map(([id,name,icon,locked])=>({id:String(id||''),name:String(name||''),icon:achievementIcon(icon),locked:achievementIcon(locked)}));
    return {at,entries,hasIcons:entries.some(a=>a.icon||a.locked),byId:uniqueIndex(entries,a=>apiKey(a.id)),byName:uniqueIndex(entries,a=>matchName(a.name))};
  }
  function officialIconKey(native){
    return 'PhalkLocalAchievements.definitions.v1.official-icons.'+languageKey()+native;
  }
  function getOfficial(native){
    if(!native)return;
    const state=frontendCache('definitions');
    if(!state)return;
    const key=officialIconKey(native);
    const memory=officialIcons.get(native);
    if(memory?.state===state&&memory.key===key)return memory.record;
    if(!state.loaded)return;
    const saved=readFrontendCache('definitions',key);
    if(!Array.isArray(saved?.items)||!Number.isFinite(saved.at)||
        Date.now()-saved.at>=7*86400000||saved.at>Date.now()+1000)return;
    const record=officialRecord(saved.at,saved.items);
    if(!record.hasIcons)return;
    officialIcons.set(native,{state,key,record});
    return record;
  }
  function officialFromSchema(schema){
    if(!Array.isArray(schema?.groups))throw Error('Invalid Steam achievement schema');
    const icon=value=>{
      const url=achievementIcon(value);
      if (url) return url;
      const appid=Number(schema.appid);
      if (!(appid>0 && appid<0x80000000) || !/^[a-f0-9]{40}(?:\.(?:jpe?g|png))?$/i.test(value||'')) return '';
      const file=value.includes('.')?value:value+'.jpg';
      return 'https://cdn.akamai.steamstatic.com/steamcommunity/public/images/apps/'+appid+'/'+file;
    };
    return schema.groups.flatMap(g=>Array.isArray(g.achievements)?g.achievements:[]).map(a=>[a.api_name||'',a.name||'',icon(a.icon_achieved),icon(a.icon_unachieved)]);
  }
  function getWebpack(){
    if(!webpack){const chunks=globalThis.webpackChunksteamui;if(!Array.isArray(chunks))return;const name='phalk_icons_'+Date.now();chunks.push([[name],{[name]:(m,e,r)=>{webpack=r;}},r=>r(r.s=name)]);}
    return webpack;
  }
  function nativeSchemaFetcher(){
    const w=getWebpack(),transport=window.appStore?.m_cm?.GetServiceTransport?.();
    if (!w?.m || !transport) {
      for (const fiber of steamDataFibers()) {
        for (let dep=fiber.dependencies?.firstContext;dep;dep=dep.next) {
          const settings=dep.memoizedValue;
          if (typeof settings?.fnFetchLocalGameAchievements==='function') {
            return appid=>settings.fnFetchLocalGameAchievements(appid);
          }
        }
      }
      return;
    }
    // Steam's own authenticated GetGameAchievements schema function (sp.js).
    if(!officialSchemaModule){const id=w.m[51848]&&String(w.m[51848]).includes('GetGameAchievements')?'51848':Object.keys(w.m).find(id=>{const src=String(w.m[id]);return src.includes('GetGameAchievements')&&src.includes('icon_achieved')&&src.includes('schema_version');});if(!id)return;const module=w(id);if(typeof module?.zt!=='function')return;officialSchemaModule=module;}
    return async native=>{
      const language=await languageReady;
      const fetch=locale=>officialSchemaModule.zt(transport,native,locale);
      if(language==='english')return fetch(language);
      const schema=await Promise.resolve().then(()=>fetch(language)).catch(()=>undefined);
      return schema?.groups?.length?schema:fetch('english');
    };
  }
  function publishOfficialRow(id,available){
    const row=rows.get(id),user=window.friendStore?.currentUserSteamID?.ConvertTo64BitString?.();if(!row||!user)return;
    const old=schemaCache.get(id),q=compiledRow(id,user,row);if(old===q)return;
    for(const client of available)for(const entry of q.entries)setQuery(client,entry);
  }
  function refreshOfficialIcons(available){
    if(stopped)return;
    const id=viewedApp(),row=rows.get(id);if(!row||!row.achievements.length)return;
    const native=['ra-template','retroachievements'].includes(row.source)?undefined:officialApp(id),record=getOfficial(native),old=schemaCache.get(id);
    if(old&&(old.native!==native||old.official!==record))publishOfficialRow(id,available||queryClients());
    if(!native)return;
    const state=frontendCache('definitions');
    if(!state)return;
    if(!state.loaded){
      if(Date.now()>=state.retryAfter){
        loadFrontendCache('definitions').then(loaded=>{
          if(loaded&&frontendCacheActive(loaded))refreshOfficialIcons();
        });
      }
      if(state.loading||Date.now()>=state.retryAfter)return;
    }
    const key=officialIconKey(native);
    const requestKey=state.account+':'+key;
    if(officialInflight.has(requestKey)||Date.now()<(officialRetry.get(requestKey)||0))return;
    if(record&&Date.now()-record.at<(record.hasIcons?7*86400000:3600000))return;
    const task=Promise.resolve().then(async()=>{
      if(stopped||viewedApp()!==id||officialApp(id)!==native)return;
      const clients=available||queryClients();let schema;
      for (const suffix of ['schema_v2','schema']) {
        const key=['achievements',native,suffix];
        for(const client of clients){
          const state=client.getQueryState?.(key);
          const cached=state?.data??client.getQueryData?.(key);
          if((!cached?.language||cached.language===installLanguage)&&Array.isArray(cached?.groups)&&(!state?.dataUpdatedAt||Date.now()-state.dataUpdatedAt<86400000)){schema=cached;break;}
        }
        if (schema) break;
      }
      if(!schema){
        const fetch=nativeSchemaFetcher();
        if(fetch)try{schema=await fetch(native);}catch(error){log('Native Steam achievement schema unavailable',native,error);}
      }
      if(!schema||!Array.isArray(schema.groups)){
        const fallback=await rpc('GetSteamAchievementSchema',{appid:native});
        if(fallback&&!fallback.error&&Array.isArray(fallback.groups))schema=fallback;
      }
      if(stopped)return;
      if(!schema||!Array.isArray(schema.groups))throw Error('Steam achievement schema unavailable');
      if(schema.appid!=null&&Number(schema.appid)!==native)throw Error('Unexpected Steam achievement AppID');
      const items=officialFromSchema({...schema,appid:schema?.appid??native}),next=officialRecord(Date.now(),items);
      if(!frontendCacheActive(state)||key!==officialIconKey(native))return;
      officialIcons.set(native,{state,key,record:next});
      officialRetry.delete(requestKey);
      if(next.hasIcons&&writeFrontendCache('definitions',key,{at:next.at,items})){
        flushFrontendCache(state);
      }
      for(const [shortcut] of rows)if(officialApp(shortcut)===native)publishOfficialRow(shortcut,clients);
      log('Official achievement icons',native,items.filter(a=>a[2]||a[3]).length);
    }).catch(e=>{officialRetry.set(requestKey,Date.now()+30000);log('Official achievement icons unavailable',native,e);}).finally(()=>officialInflight.delete(requestKey));
    officialInflight.set(requestKey,task);
  }
  async function steamTemplateRow(id,stillRelevant){
    if(id<0x80000000)return;
    let native=officialApp(id);
    if(!native){
      const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id|0);
      const term=String(linked(id)?.overrides?.name||linked(id)?.name||app?.display_name||app?.strDisplayName||'').trim();
      if(!term){log('Cannot search Steam achievements without a game title',id);return;}
      const matches=await findSteamMatches(term,stillRelevant).catch(error=>{
        log('Steam game search failed for achievement template',term,error);
        return [];
      });
      if(!stillRelevant()||matches.length>1)return;
      if(matches.length===1)native=Number(matches[0].appid);
      if(!native){
        let igdbId=Number(linked(id)?.igdb_id)||0;
        if(!igdbId){
          const found=await searchIgdb(term),equivalents=matchIgdb(found,term);
          if(equivalents.length===1)igdbId=Number(equivalents[0].id)||0;
        }
        if(igdbId&&stillRelevant()){
          const equivalent=await rpc('GetIgdbSteamAppId',{game_id:igdbId});
          if(equivalent?.error)log('IGDB Steam equivalent lookup',term,equivalent.error);
          if(equivalent?.appid&&stillRelevant()){
            const details=await confirmedSteamGame(equivalent.appid);
            if(details)native=Number(details.appid)||0;
          }
        }
      }
      if(!native){log('No unique Steam equivalent found for achievement template',term);return;}
    }
    if(!stillRelevant())return;
    let items;
    {
      try{
        let schema;
        for(const suffix of ['schema_v2','schema']){
          const query=['achievements',native,suffix];
          for(const client of queryClients()){
            const state=client.getQueryState?.(query),value=state?.data??client.getQueryData?.(query);
            if(Array.isArray(value?.groups)){schema=value;break;}
          }
          if(schema)break;
        }
        if(!schema){
          try{const fetch=nativeSchemaFetcher();if(fetch)schema=await fetch(native);}catch(error){log('Steam client schema request failed',native,error);}
        }
        if(!Array.isArray(schema?.groups)||!schema.groups.some(group=>Array.isArray(group.achievements)&&group.achievements.length)){
          try{const downloaded=await rpc('GetSteamAchievementSchema',{appid:native});if(!downloaded?.error)schema=downloaded;else log('Public Steam schema request failed',native,downloaded.error);}catch(error){log('Public Steam schema request failed',native,error);}
        }
        if(stopped||!Array.isArray(schema?.groups)||!schema.groups.some(group=>Array.isArray(group.achievements)&&group.achievements.length)){log('Steam returned no achievement schema',native);return items?.length?steamTemplateFromItems(id,native,items):undefined;}
        const names=officialFromSchema({...schema,appid:schema.appid??native});
        items=schema.groups.flatMap(group=>Array.isArray(group.achievements)?group.achievements:[]).map(a=>{
          const official=names.find(item=>apiKey(item[0])===apiKey(a.api_name));
          return {id:String(a.api_name||''),name:String(a.name||''),description:String(a.description||''),hidden:!!a.hidden,
            icon:official?.[2],icon_locked:official?.[3]};
        }).filter(item=>item.id&&item.name);
        if(!items.length)log('Steam achievement schema contains no named achievements',native);
      }catch(error){log('Steam achievement template unavailable',native,error);}
    }
    return items?.length?steamTemplateFromItems(id,native,items):undefined;
  }
  function steamTemplateFromItems(id,native,items){
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id|0);
    return {appid:String(id),source:'steam-template',key:String(native),title:app?.display_name||app?.strDisplayName||linked(id)?.name||'Steam achievements',
      manualEligible:true,manualOptIn:false,achievements:items.map(item=>({...item})),unlocks:{}};
  }
  function fallbackIcon(id, rarity, locked, icon) {
    if (!icon) return undefined;
    const percent=typeof rarity==='number' && Number.isFinite(rarity) && rarity>=0 && rarity<=100 ? rarity : null;
    const tier=percent!==null && percent<10 ? 'gold' : percent!==null && percent<30 ? 'silver' : 'bronze';
    const cacheKey=`${Number(id)>>>0}:${tier}:${locked?'locked':'unlocked'}`, cached=fallbackIcons.get(cacheKey);
    if (cached?.icon===icon) return cached.url;
    const palette={bronze:['#60321b','#dd9659',[0.83,0.51,0.30]],silver:['#4a5260','#d9e0e9',[0.78,0.82,0.88]],gold:['#665010','#f6d266',[1,0.79,0.30]]}[tier];
    const rgb=locked?[0.7,0.7,0.7]:palette[2], color=rgb.map(c=>[0.2126*c,0.7152*c,0.0722*c,0,0].map(x=>Number(x.toFixed(4))).join(' ')).join(' ');
    const dark=locked?'#383c40':palette[0], light=locked?'#92979b':palette[1];
    const svg=`<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 64 64"><defs><linearGradient id="g" x2="1" y2="1"><stop stop-color="${light}"/><stop offset="1" stop-color="${dark}"/></linearGradient><filter id="t"><feColorMatrix type="matrix" values="${color} 0 0 0 1 0"/></filter><clipPath id="c"><rect x="6" y="6" width="52" height="52" rx="7"/></clipPath></defs><rect width="64" height="64" rx="10" fill="url(#g)"/><rect x="3" y="3" width="58" height="58" rx="8" fill="#20252b"/><image x="6" y="6" width="52" height="52" preserveAspectRatio="xMidYMid slice" clip-path="url(#c)" filter="url(#t)" xlink:href="${icon}"/></svg>`;
    const url='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(svg); fallbackIcons.set(cacheKey,{icon,url}); return url;
  }
  function schemaFor(id, steamid, row, gameIconUrl, official) {
    const list = [...row.achievements].filter(a=>a && a.id && a.name).sort((a,b)=>String(a.id).localeCompare(String(b.id)));
    const localNames=official&&uniqueIndex(list,a=>matchName(a.name));
    const percentages={}, achievements={}; let unlocked=0, latest=0;
    const schema=list.map((a,i)=>{
      const key=i+1, earned=Object.hasOwn(row.unlocks || {}, a.id), time=earned ? Number(row.unlocks[a.id])||0 : 0;
      if (earned) { unlocked++; latest=Math.max(latest,time); }
      if (Number.isFinite(a.global_pct)) percentages[key]=a.global_pct;
      achievements[key]={internal_key:key,unlocked:earned,unlock_time:time};
      const icon=achievementIcon(a.icon), lockedIcon=achievementIcon(a.icon_locked);
      const fallback=!(icon||lockedIcon);
      const fallbackSource=gameIconUrl||(['ra-template','retroachievements'].includes(row.source)?retroFallbackIcon:undefined);
      const name=matchName(a.name),steam=official?.byId.get(apiKey(a.id))||(localNames?.get(name)===a?official?.byName.get(name):undefined);
      return {internal_key:key,api_name:a.id,name:a.name,description:a.description||'',hidden:!!a.hidden,archived:false,icon_achieved:steam?.icon||icon||lockedIcon||(fallback?fallbackIcon(id,a.global_pct,false,fallbackSource):undefined),icon_unachieved:steam?.locked||lockedIcon||icon||(fallback?fallbackIcon(id,a.global_pct,true,fallbackSource):undefined),groupid:0};
    });
    const done=list.length>0 && unlocked===list.length;
    return {schema:{appid:id,language:installLanguage||'english',groups:list.length?[{id:0,archived:false,developeronly:false,ispublic:true,dlcappid:0,order:-1,achievements:schema}]:[],schema_hash:0,schema_version:0},percentages:{percentages},user:{appid:id,steamid,achievements,groups:{0:{groupid:0,is_achievable:list.length>0,completed_achievements:unlocked,is_completed:done,time_completed:done&&latest||undefined}},schema_hash:0},unlocked,total:list.length};
  }
  function compiledRow(id,user,row){
    const native=['ra-template','retroachievements'].includes(row.source)?undefined:officialApp(id),official=getOfficial(native);
    const old=schemaCache.get(id), needsIcon=old?.row===row?old.needsIcon:row.achievements.some(a=>a&&!achievementIcon(a.icon)&&!achievementIcon(a.icon_locked));
    const icon=needsIcon?gameIcon(id):undefined;
    if(old?.row===row&&old.user===user&&old.icon===icon&&old.native===native&&old.official===official)return old;
    const unsigned=id>>>0,signed=id|0,q=schemaFor(unsigned,user||'',row,icon,official);
    const entries=[];
    if(user)for(const n of new Set([unsigned,signed])){
      const schema=n===unsigned?q.schema:{...q.schema,appid:n}, data=n===unsigned?q.user:{...q.user,appid:n};
      for(const [suffix,value] of [['schema',schema],['schema_v2',schema],['globalpercentages',q.percentages],['user_achievements',data]]){
        const key=['achievements',n,suffix];if(suffix==='user_achievements')key.push(user);
        entries.push({key,k:JSON.stringify(key),data:value,text:JSON.stringify(value),id,start:Date.now(),count:0});
      }
    }
    const result={row,user,icon,needsIcon,native,official,entries,schema:q.schema,unlocked:q.unlocked,total:q.total};schemaCache.set(id,result);return result;
  }
  const achievementIconObservers=new Map();
  function watchAchievementIconObserver(observer){
    if(typeof observer?.setOptions!=='function'||achievementIconObservers.has(observer))return;
    const original=observer.setOptions,selectors=new WeakMap(),wrappers=new WeakSet();
    function setOptions(options,...args){
      const key=options?.queryKey,select=options?.select;
      if(Array.isArray(key)&&key[0]==='achievements'&&['schema','schema_v2'].includes(key[2])&&
          typeof select==='function'&&!wrappers.has(select)){
        let wrapped=selectors.get(select);
        if(!wrapped){
          wrapped=data=>{
            const result=select(data),id=Number(data?.appid)>>>0;
            if(!rows.has(id)||!Array.isArray(result?.groups)||!Array.isArray(data?.groups))return result;
            return {...result,groups:result.groups.map((group,g)=>({...group,achievements:group.achievements.map((item,i)=>{
              const source=data.groups[g]?.achievements?.[i];
              if(source?.api_name!==item.api_name)return item;
              return {...item,icon_achieved:achievementIcon(source.icon_achieved)||item.icon_achieved,
                icon_unachieved:achievementIcon(source.icon_unachieved)||item.icon_unachieved};
            })}))};
          };
          selectors.set(select,wrapped);wrappers.add(wrapped);
        }
        options={...options,select:wrapped};
      }
      return original.call(this,options,...args);
    }
    const options=observer.options;
    observer.setOptions=setOptions;
    achievementIconObservers.set(observer,()=>{
      if(observer.setOptions===setOptions)observer.setOptions=original;
      achievementIconObservers.delete(observer);
    });
    if(options)setOptions.call(observer,options);
  }
  const nativeQueryWrites=new Map();

  function nativeQueryData(client,key){
    if(typeof client.getQueryState==='function')return client.getQueryState(key)?.data;
    if(typeof client.getQueryData==='function')return client.getQueryData(key);
    return client.getQueryCache?.().find?.({queryKey:key,exact:true})?.state?.data;
  }

  function writeNativeQuery(client,key,data){
    if(stopped)return;
    let records=nativeQueryWrites.get(client);
    if(!records)nativeQueryWrites.set(client,records=new Map());
    const k=JSON.stringify(key),current=nativeQueryData(client,key);
    const currentText=JSON.stringify(current),nextText=JSON.stringify(data);
    if(currentText===nextText)return;
    let record=records.get(k);
    if(!record||currentText!==record.writtenText){
      record={key,original:current,writtenText:nextText};
      records.set(k,record);
    }else record.writtenText=nextText;
    client.setQueryData(key,data);
    record.writtenText=JSON.stringify(nativeQueryData(client,key));
  }

  function restoreNativeQuery(client,key){
    const records=nativeQueryWrites.get(client),k=JSON.stringify(key);
    const record=records?.get(k);
    if(!record)return;
    records.delete(k);
    if(!records.size)nativeQueryWrites.delete(client);
    try{
      if(JSON.stringify(nativeQueryData(client,key))!==record.writtenText)return;
      if(record.original!==undefined)client.setQueryData(key,record.original);
      else client.removeQueries?.({queryKey:key,exact:true});
    }catch(error){log('Native query restore',k,error);}
  }

  function restoreAllNativeQueries(){
    for(const [client,records] of nativeQueryWrites){
      for(const record of records.values())restoreNativeQuery(client,record.key);
    }
  }

  function setQuery(client,value,index) {
    const {key,k,data,text}=value,old=pinned.get(k);
    if(old!==value)pinned.set(k,value);
    try {
      if(key[2]==='schema'||key[2]==='schema_v2'){
        for(const observer of client.getQueryCache?.().find?.({queryKey:key,exact:true})?.observers||[])watchAchievementIconObserver(observer);
      }
      const prior=typeof client.getQueryState==='function'?client.getQueryState(key)?.data:index?.get(k)?.state?.data;
      if(prior!==data&&JSON.stringify(prior)!==text)writeNativeQuery(client,key,data);
    } catch {}
  }
  const nativeProgressWrites=new Map();

  function writeNativeProgress(progress,key,value){
    let records=nativeProgressWrites.get(progress);
    if(!records)nativeProgressWrites.set(progress,records=new Map());
    const current=progress.get(key);
    let record=records.get(key);
    if(!record||current!==record.written||JSON.stringify(current)!==record.writtenText){
      record={original:current,hadOriginal:progress.has(key)};
      records.set(key,record);
    }
    progress.set(key,value);
    record.written=progress.get(key);
    record.writtenText=JSON.stringify(record.written);
  }

  function restoreNativeProgress(id){
    for(const [progress,records] of nativeProgressWrites){
      for(const [key,record] of records){
        if(id!==undefined&&(Number(key)>>>0)!==(Number(id)>>>0))continue;
        records.delete(key);
        try{
          const current=progress.get(key);
          if(current!==record.written||JSON.stringify(current)!==record.writtenText)continue;
          if(record.hadOriginal)progress.set(key,record.original);
          else progress.delete(key);
        }catch(error){log('Native progress restore',key,error);}
      }
      if(!records.size)nativeProgressWrites.delete(progress);
    }
  }

  function updateNative() {
    if (stopped) return;
    try {
      installLibraryUrls();
      installIconUrlResolver();
      installNativeActivity();
      installCommunityLoader();
      retryCommunityData(viewedApp());
      publishNativeActivity?.(viewedApp());
      if(!rows.size)return;
      const user=window.friendStore?.currentUserSteamID?.ConvertTo64BitString?.(), available=queryClients();
      const indexes=new Map(); for (const client of available) if(typeof client.getQueryState!=='function')try { indexes.set(client,new Map(client.getQueryCache().getAll().filter(q=>q.queryKey?.[0]==='achievements').map(q=>[JSON.stringify(q.queryKey),q]))); } catch {}
      const activeIds=new Set([viewedApp(),...runningAchievementApps()]);
      for(const id of activeIds){
        const row=rows.get(id);
        if(!row?.achievements?.length)continue;
        const q=compiledRow(id,user,row);
        for(const client of available)for(const value of q.entries)setQuery(client,value,indexes.get(client));
        const progress=window.appAchievementProgressCache?.m_achievementProgress?.mapCache;
        if(progress?.set){
          const t=Math.floor(Date.now()/1000);
          for(const n of new Set([id>>>0,id|0])){
            const old=progress.get?.(n);
            if(old?.unlocked===q.unlocked&&old?.total===q.total&&old?.vetted===true)continue;
            writeNativeProgress(progress,n,{
              appid:n,unlocked:q.unlocked,total:q.total,
              percentage:q.total?q.unlocked/q.total*100:0,
              all_unlocked:q.total>0&&q.unlocked===q.total,
              cache_time:t,vetted:true
            });
          }
        }
      }
      refreshOfficialIcons(available);
    } catch (e) { console.warn('[PhalkLocalAchievements] native cache',e); }
    finally{if(!stopped)nativeTimer=setTimeout(updateNative,activityDispose && (!linked(viewedApp()) || communityLoaders.size)?30000:1000);}
  }
  function manualUnlockedAt(value){
    const date=new Date((Number(value)||0)*1000);if(!Number.isFinite(date.getTime()))return '';
    const pad=n=>String(n).padStart(2,'0');
    return `${date.getFullYear()}-${pad(date.getMonth()+1)}-${pad(date.getDate())}T${pad(date.getHours())}:${pad(date.getMinutes())}`;
  }
  const steamManualChecks=new Map();
  const localTemplates=new Map();
  let manualDocument;
  function loadManualDocument(user){
    if(stopped||!user||user!==account)return Promise.reject(Error('Steam account changed.'));
    if(manualDocument?.user===user)return manualDocument.ready;
    const state={user,entries:{},loaded:false};
    manualDocument=state;
    state.ready=rpc('GetUserDocument',{payload:JSON.stringify({
      account:String(user),category:'manual-achievements'
    })}).then(result=>{
      if(!result?.ok)throw Error(result?.error||'Could not load manual achievements.');
      if(stopped||account!==user||manualDocument!==state)throw Error('Steam account changed.');
      state.entries={...(result.entries||{})};
      state.loaded=true;
      restoredRows.clear();
      return state;
    }).catch(error=>{
      if(manualDocument===state)manualDocument=undefined;
      throw error;
    });
    return state.ready;
  }
  function manualProgress(user,id){
    if(!manualDocument?.loaded||String(manualDocument.user)!==String(user))return;
    return manualDocument.entries[String(id)];
  }
  const manualDefinitionKey=(user,id)=>'PhalkLocalAchievements.definitions.v1.'+languageKey()+user+'.'+id;
  function cacheManualDefinition(user,id,row){
    const {unlocks,manualOptIn,...definition}=row;
    return cacheWrite(manualDefinitionKey(user,id),definition);
  }
  function isManualRow(row){
    return ['local-template','ra-template','steam-template'].includes(row?.source)&&row.manualEligible===true&&Array.isArray(row.achievements);
  }
  function savedManualRow(id,user=account){
    if(!user)return;
    const progress=manualProgress(user,id);
    if(!progress)return;
    const definition=cacheRead(manualDefinitionKey(user,id));
    if((Number(definition?.appid)>>>0)!==id||!isManualRow(definition))return;
    if(definition.source!==progress.source||String(definition.key)!==progress.key
        ||Number(definition.steamApp||0)!==Number(progress.steamApp||0))return;
    const ids=new Set(definition.achievements.map(item=>item.id));
    return {...definition,manualOptIn:progress.manualOptIn===true,
      unlocks:Object.fromEntries(Object.entries(progress.unlocks||{}).filter(([key])=>ids.has(key)))};
  }
  function steamManualStatus(id){
    const current=steamManualChecks.get(id);
    if(current?.pending)return current.pending;
    if(current&&Date.now()<current.until)return Promise.resolve(current.value);
    const pending=(async()=>{
      let available;
      try{
        const data=await loadSteamDetails(id);
        if(typeof data?.has_achievements==='boolean')available=!data.has_achievements;
        if(available===undefined){
          const schema=await rpc('GetSteamAchievementSchema',{appid:id});
          if(Array.isArray(schema?.groups))available=!schema.groups.some(group=>group?.achievements?.length);
        }
        if(available===undefined){
          const schema=await nativeSchemaFetcher()?.(id);
          if(Array.isArray(schema?.groups))available=!schema.groups.some(group=>group?.achievements?.length);
        }
      }catch(error){log('Steam manual achievement availability',id,error);}
      if(!stopped){
        steamManualChecks.set(id,{value:available,until:Date.now()+(available===undefined?15000:300000)});
        if(available===false){
          localTemplates.delete(id);
          if(isManualRow(rows.get(id))||rows.get(id)?.source==='phalk-local')unpublishManualRow(id,true);
        }
      }
      return available;
    })();
    steamManualChecks.set(id,{pending,value:current?.value});
    return pending;
  }
  function unpublishManualRow(id,includeLocal=false,reset=false,force=false){
    const row=rows.get(id);
    const automatic=row&&['phalk-local','local-progress','gog','epic','retroachievements'].includes(row.source);
    if(!row&&!force||row&&!reset&&!isManualRow(row)&&!(includeLocal&&automatic))return;
    let rowEntries=[];
    if(row?.achievements?.length){
      const user=window.friendStore?.currentUserSteamID?.ConvertTo64BitString?.();
      try{rowEntries=compiledRow(id,user,row).entries;}catch(error){log('Manual achievement query refresh',id,error);}
    }
    rows.delete(id);schemaCache.delete(id);restoredRows.delete(id);
    for(const client of queryClients())for(const entry of rowEntries){
      restoreNativeQuery(client,entry.key);
      try{client.invalidateQueries?.({queryKey:entry.key,exact:true});}catch{}
    }
    for(const [key,entry] of pinned)if(entry.id===id){
      pinned.delete(key);
    }
    for(const [client,records] of nativeQueryWrites){
      for(const record of records.values()){
        if(record.key[0]==='achievements'&&(Number(record.key[1])>>>0)===id){
          restoreNativeQuery(client,record.key);
        }
      }
    }
    restoreNativeProgress(id);
    publishLibraryData();
  }
  async function writeManualProgress(user,id,row){
    try{
      const state=await loadManualDocument(user);
      if(stopped||account!==user||manualDocument!==state)return false;
      const result=await rpc('SetUserDocumentEntry',{payload:JSON.stringify({
        account:String(user),category:'manual-achievements',key:String(id),action:'set',
        value:{source:row.source,key:String(row.key),steamApp:Number(row.steamApp)||0,
          manualOptIn:row.manualOptIn===true,unlocks:row.unlocks||{}}
      })});
      if(!result?.ok)throw Error(result?.error||'Could not save manual achievements.');
      if(stopped||account!==user||manualDocument!==state)return false;
      state.entries[String(id)]=result.value;
      return true;
    }catch(error){
      log('Manual achievement storage',error);
      return false;
    }
  }
  async function saveManualRow(id,row,user=account){
    const current=rows.get(id);
    if(stopped||!user||user!==account||(current&&!isManualRow(current)))return false;
    if(id<0x80000000&&steamManualChecks.get(id)?.value!==true)return false;
    if(row.source==='local-template'&&!localTemplates.has(id))return false;
    if(!await writeManualProgress(user,id,row))return false;
    if(stopped||account!==user)return false;
    const saved=manualProgress(user,id);
    if(!saved||saved.source!==row.source||saved.key!==String(row.key))return false;
    row={...row,manualOptIn:saved.manualOptIn===true,unlocks:{...saved.unlocks}};
    cacheManualDefinition(user,id,row);
    if(row.manualOptIn){
      rows.set(id,row);schemaCache.delete(id);runningSessions.delete(id);
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
    }else{unpublishManualRow(id);clearTimeout(nativeTimer);updateNative();}
    return true;
  }
  async function setManualAchievement(id,achievementId,unlocked,when){
    const user=account,row=rows.get(id);
    if(stopped||!user||!isManualRow(row)||!row.manualOptIn
        ||!row.achievements.some(item=>item.id===achievementId))return false;
    try{
      const state=await loadManualDocument(user);
      if(stopped||account!==user||manualDocument!==state)return false;
      const time=when?new Date(when).getTime():Date.now();
      const result=await rpc('SetUserDocumentEntry',{payload:JSON.stringify({
        account:String(user),category:'manual-achievements',key:String(id),
        action:'unlock',source:row.source,sourceKey:String(row.key),
        achievementId:String(achievementId),unlocked:!!unlocked,
        time:Number.isFinite(time)?Math.floor(time/1000):Math.floor(Date.now()/1000)
      })});
      if(!result?.ok)throw Error(result?.error||'Could not save achievement.');
      if(stopped||account!==user||manualDocument!==state)return false;
      state.entries[String(id)]=result.value;
      const current=rows.get(id);
      if(isManualRow(current)&&current.source===result.value.source
          &&String(current.key)===result.value.key){
        rows.set(id,{...current,manualOptIn:result.value.manualOptIn,
          unlocks:{...result.value.unlocks}});
        schemaCache.delete(id);
        runningSessions.delete(id);
        clearTimeout(nativeTimer);updateNative();publishLibraryData();
      }
      return true;
    }catch(error){
      log('Manual achievement unlock',error);
      return false;
    }
  }
  const manualLookups=new Map();
  async function observeLocalAchievementSource(id,row){
    const user=account;
    if(stopped||!user)return false;
    await loadManualDocument(user);
    if(stopped||account!==user)return false;
    if(row.source==='local-template'){
      const previous=localTemplates.get(id),saved=manualProgress(account,id);
      const ids=new Set(row.achievements.map(item=>item.id));
      const matches=saved?.source==='local-template'&&saved.key===String(row.key);
      const template={...row,manualOptIn:matches&&saved.manualOptIn===true,
        unlocks:matches?Object.fromEntries(Object.entries(saved.unlocks||{}).filter(([id])=>ids.has(id))):{}};
      localTemplates.set(id,template);
      if(!previous||!sameRow(previous,template))manualLookups.delete(id);
      const current=rows.get(id);
      if(current?.source==='phalk-local'||isManualRow(current)&&current.source!=='local-template')unpublishManualRow(id,true);
      if(rows.get(id)?.source==='local-progress')rows.delete(id);
      cacheManualDefinition(user,id,template);
      if(template.manualOptIn&&!sameRow(rows.get(id),template)){
        rows.set(id,template);
        schemaCache.delete(id);
        runningSessions.delete(id);
        return true;
      }
      return false;
    }
    if(['gog','epic','retroachievements'].includes(row.source)){
      localTemplates.delete(id);
      manualLookups.delete(id);
      if(isManualRow(rows.get(id)))unpublishManualRow(id);
      return false;
    }
    if(row.source!=='phalk-local'&&row.source!=='local-progress')return false;
    const prior=localTemplates.delete(id),saved=manualProgress(account,id);
    if(prior||saved?.source==='local-template'&&saved.manualOptIn){
      manualLookups.delete(id);
      if(isManualRow(rows.get(id)))unpublishManualRow(id);
      if(saved?.source==='local-template'&&saved.manualOptIn){
        await writeManualProgress(user,id,{...saved,manualOptIn:false});
      }
    }
    if(row.source==='local-progress'){
      const current=rows.get(id);
      if(current?.source==='local-progress')return false;
      unpublishManualRow(id,true);
      rows.set(id,row);
      return true;
    }
    return false;
  }
  function manualTitle(id){
    const store=window.appStore,app=store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
    return String(app?.display_name||app?.strDisplayName||linked(id)?.name||'').trim();
  }
  function manualTemplate(id,interactive=false){
    const user=account,title=manualTitle(id),generation=retroSettingsGeneration;
    if(!user||!title)return Promise.resolve({state:'missing'});
    if(localTemplates.has(id))return Promise.resolve({state:'matched',row:localTemplates.get(id)});
    const key=JSON.stringify([user,id,title,officialApp(id),generation]);
    const cached=manualLookups.get(id);
    if(cached?.key===key&&(cached.pending||!interactive&&cached.until>Date.now())){
      cached.interactive ||= interactive;
      return cached.task;
    }
    const current=()=>!stopped&&account===user&&retroSettingsGeneration===generation&&manualTitle(id)===title&&manualLookups.get(id)===record;
    const record={key,pending:true,until:0,interactive};
    manualLookups.set(id,record);
    record.task=Promise.resolve().then(async()=>{
      await loadManualDocument(user);
      if(!current())return {state:'unavailable'};
      const row=rows.get(id);
      if(row&&!isManualRow(row))return {state:'other'};
      const saved=manualProgress(user,id);
      if(id<0x80000000){
        const allowed=await steamManualStatus(id);
        if(allowed!==true)return {state:allowed===false?'official':'unavailable'};
      }
      if(record.interactive||id<0x80000000&&!row){
        const local=await rpc('ScanLocal',{payload:JSON.stringify({account:String(user),ids:[String(id)],includeInstalled:true,force:record.interactive})});
        if(!current()||!Array.isArray(local))return {state:'unavailable'};
        const found=local.find(item=>(Number(item?.appid)>>>0)===id);
        if(found){
          await observeLocalAchievementSource(id,found);
          if(!current())return {state:'unavailable'};
          if(found.source==='local-template')return {state:'matched',row:localTemplates.get(id)};
          if(['phalk-local','gog','epic','retroachievements'].includes(found.source)){
            rows.set(id,found);persistRow(user,id,found);
            clearTimeout(nativeTimer);updateNative();publishLibraryData();
          }
          return {state:'other'};
        }
      }
      if(id>=0x80000000){
        const steam=await steamTemplateRow(id,current);
        if(steam?.achievements.length){
          if(!current())return {state:'unavailable'};
          if(rows.get(id)?.source==='ra-template')unpublishManualRow(id);
          const ids=new Set(steam.achievements.map(item=>item.id));
          const progress=manualProgress(user,id);
          const matches=progress?.source==='steam-template'&&progress.key===String(steam.key);
          const resolved={...steam,manualOptIn:matches&&progress.manualOptIn===true,
            unlocks:matches?Object.fromEntries(Object.entries(progress.unlocks||{}).filter(([id])=>ids.has(id))):{}};
          cacheManualDefinition(user,id,resolved);
          if(resolved.manualOptIn){
            rows.set(id,resolved);schemaCache.delete(id);
            clearTimeout(nativeTimer);updateNative();publishLibraryData();
          }
          return {state:'matched',row:resolved};
        }
      }
      while(current()&&(record.interactive||viewedApp()===id)){
        const result=await rpc('FindRetroAchievementsByName',{account:String(user),term:title});
        if(!current())break;
        if(result?.state==='pending'){
          await new Promise(resolve=>setTimeout(resolve,Math.max(500,(Number(result.retryAfter)||0)*1000)));
          continue;
        }
        const items=itemsOf(result);
        if(result?.state!=='matched'||!items.length)return {state:result?.state||'unavailable'};
        const achievements=items.filter(item=>item?.id&&item?.name).map(item=>({...item,id:'ra:'+item.id}));
        const ids=new Set(achievements.map(item=>item.id));
        const progress=manualProgress(user,id);
        const matches=progress?.source==='ra-template'&&progress.key===String(result.id);
        const resolved={appid:String(id),source:'ra-template',key:String(result.id),steamApp:officialApp(id),title,manualEligible:true,
          manualOptIn:matches&&progress.manualOptIn===true,achievements,
          unlocks:matches?Object.fromEntries(Object.entries(progress.unlocks||{}).filter(([id])=>ids.has(id))):{}};
        if(!await saveManualRow(id,resolved,user))return {state:'unavailable'};
        return {state:'matched',row:resolved};
      }
      return {state:'unavailable'};
    }).catch(error=>{log('Manual achievement definitions',id,error);return {state:'unavailable'};}).then(result=>{
      record.pending=false;record.until=Date.now()+(result.state==='unavailable'?15000:300000);
      return result;
    });
    return record.task;
  }
  function ManualAchievementPropertiesPanel({appid}){
    const React=window.SP_REACT,h=React.createElement,id=Number(appid)>>>0;
    const steamUser=(window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.();
    const [,refresh]=React.useState(0),[message,setMessage]=React.useState(''),[search,setSearch]=React.useState('');
    const ui=useSettingsUI();
    React.useEffect(()=>{
      let active=true;
      const user=prepareSelected(id,true);
      if(user)manualTemplate(id,true);
      const interval=setInterval(()=>refresh(value=>value+1),500);
      return()=>{active=false;clearInterval(interval);};
    },[id,steamUser,retroSettingsGeneration]);
    const row=rows.get(id),enabled=isManualRow(row)&&row.manualOptIn===true;
    if(row?.source==='local-progress'){
      return ui.section('Manual Achievements',ui.status('A local progress file was detected. Manual achievements are disabled.'));
    }
    if(row&&!isManualRow(row)){
      return ui.section('Manual Achievements',ui.status(row.source==='phalk-local'?
        'This game uses its local progress file.':row.source==='retroachievements'?
        'This game uses progress from your RetroAchievements account.':'This game already has achievements from another source.'));
    }
    if(!enabled)return ui.section('Manual Achievements',ui.status('Enable manual achievements in the game properties under Achievement source.'));
    const items=enabled?[...row.achievements].sort((a,b)=>String(a.name).localeCompare(String(b.name))):[];
    const query=search.trim().toLocaleLowerCase();
    const visibleItems=query?items.filter(item=>`${item.name||''} ${item.description||''}`.toLocaleLowerCase().includes(query)):items;
    return ui.section('Manual Achievements',
      enabled?ui.status(row.source==='local-template'?'Using achievements.json. The game’s progress file will take over once it exists.':
        row.source==='ra-template'?'RetroAchievements unlocks are saved locally.':'Achievement unlocks are saved locally.'):null,
      enabled?ui.text('Search achievements',search,setSearch,{placeholder:'Search by name or description'}):null,
      message?ui.status(message,{role:'status'}):null,
      enabled&&query&&!visibleItems.length?ui.status('No achievements match your search.'):null,
      ...visibleItems.map(item=>{
        const earned=Object.hasOwn(row.unlocks||{},item.id),value=earned?manualUnlockedAt(row.unlocks[item.id]):'';
        return h('div',{key:item.id},
          ui.toggle(item.name,earned,async checked=>{
            if(await setManualAchievement(id,item.id,checked,value)){setMessage('');refresh(n=>n+1);}
            else setMessage('Could not save manual achievements.');
          }),
          item.description?ui.status(item.description):null,
          earned?ui.text('Unlocked at',value,async next=>{
            if(await setManualAchievement(id,item.id,true,next)){setMessage('');refresh(n=>n+1);}
            else setMessage('Could not save manual achievements.');
          },{type:'datetime-local'}):null);
      }));
  }

]==========]
-- END FRONTEND

-- BEGIN FRONTEND
local frontend = [==========[
  function sameRow(a,b){
    if(a?.comet!==b.comet)return false;
    if(!a||a.source!==b.source||a.key!==b.key||a.title!==b.title||a.achievements.length!==b.achievements.length)return false;
    const keys=['id','name','description','icon','icon_locked','hidden','global_pct'];
    for(let i=0;i<b.achievements.length;i++)if(keys.some(k=>a.achievements[i]?.[k]!==b.achievements[i]?.[k]))return false;
    const x=a.unlocks||{},y=b.unlocks||{};return Object.keys(x).length===Object.keys(y).length&&Object.keys(y).every(k=>Object.hasOwn(x,k)&&x[k]===y[k]);
  }
  function rowKey(user,id){return rowPrefix+languageKey()+user+'.'+id;}
  function preserveCometUnlocks(id,row){
    const live=rows.get(id);
    if(row.source!=='gog'||!live?.comet||live.key!==row.key||row.comet)return;
    // The GOG profile can lag behind Comet during a fallback or after exit.
    for(const [key,time] of Object.entries(live.unlocks||{})){
      if(row.unlocks[key]!==undefined)continue;
      row.unlocks[key]=time;
      row.comet=true;
    }
  }
  function persistRow(user,id,row){
    if(user&&id>=0x80000000&&row?.achievements?.length&&!isManualRow(row))
      cacheWrite(rowKey(user,id),{at:Date.now(),row});
  }
  function isStoreAchievementShortcut(id){
    return window.PhalkEpicGames?.isStoreShortcut?.(id)===true||
      window.PhalkGOG?.isStoreShortcut?.(id)===true;
  }
  function restoreRow(id){
    if(!account||!id||restoredRows.has(id))return false;
    if(!frontendCache('achievements')?.loaded)return false;
    const entry=cacheRead(rowKey(account,id)),row=entry?.row;
    if(!frontendCache('definitions')?.loaded&&!row&&!entry?.empty)return false;
    const manual=savedManualRow(id);
    if(id<0x80000000&&steamManualChecks.get(id)?.value!==true)return false;
    restoredRows.add(id);
    if(rows.has(id))return false;
    if(entry?.empty===true&&entry.scanVersion===2&&!isStoreAchievementShortcut(id)&&Number.isFinite(entry.at)&&entry.at<=Date.now()){
      scanDue.set(String(id),entry.at+300000);
    }
    if((!row?.achievements?.length||isManualRow(row))&&isManualRow(manual)&&manual.source!=='local-template'&&manual.manualOptIn&&(manual.source!=='ra-template'||(manual.steamApp||0)===officialApp(id))){
      rows.set(id,manual);
      return true;
    }
    if(!row?.achievements?.length||!['phalk-local','gog','epic','retroachievements'].includes(row.source)||(Number(row.appid)>>>0)!==id)return false;
    rows.set(id,row);
    // Restore store progress immediately, then verify it once in this session.
    if(row.source!=='epic'&&row.source!=='gog'){
      scanDue.set(String(id),Math.min(Date.now()+300000,(Number(entry.at)||0)+300000));
    }
    return true;
  }
  function prepareSelected(id=viewedApp(),silent=false){
    const apps=window.appStore?.m_mapApps,user=(window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.();
    if(!apps?.size||!user)return;
    if(account!==user){
      for(const id of [...rows.keys()])unpublishManualRow(id,true,true);
      restoreAllNativeQueries();
      restoreNativeProgress();
      retroSettingsGeneration++;
      runningSessions.clear();localExitScans.clear();rows.clear();pinned.clear();
      officialIcons.clear();officialRetry.clear();
      schemaCache.clear();scanDue.clear();restoredRows.clear();activityAttempted.clear();localTemplates.clear();
      resetNativeActivity?.();
      manualLookups.clear();
      manualDocument=undefined;
      account=user;selectedScan=undefined;
    }
    const preferenceUser=String(user);
    if(id>=0x80000000||steamManualChecks.get(id)?.value===true){
      const pending=['achievements','definitions'].filter(namespace=>{
        const state=frontendCache(namespace);
        return state&&!state.loaded&&!state.loading&&Date.now()>=state.retryAfter;
      });
      if(pending.length){
        Promise.all(pending.map(loadFrontendCache)).then(states=>{
          if(stopped||account!==user||!states.some(state=>state?.loaded&&frontendCacheActive(state)))return;
          restoredRows.delete(id);
          prepareSelected(viewedApp(),silent);
        });
      }
    }
    if(preferenceState?.user!==preferenceUser){
      loadPreferences(preferenceUser).then(()=>{
        if(!stopped&&currentSteamAccount()===preferenceUser&&linksReady&&qolSettings.autoLink)
          autoLinkViewed();
      }).catch(error=>log('Preferences storage',error));
    }
    if(manualDocument?.user!==user){
      loadManualDocument(user).then(()=>{
        if(!stopped&&account===user)prepareSelected(viewedApp(),silent);
      }).catch(error=>log('Manual achievement storage',error));
    }
    if(id>0&&id<0x80000000&&manualProgress(user,id)?.manualOptIn){
      const check=steamManualChecks.get(id);
      if(!check?.pending&&(!check||Date.now()>=check.until)){
        steamManualStatus(id).then(available=>{if(!stopped&&account===user&&available===true)prepareSelected(id,silent);});
      }
    }
    if(id>0&&(apps.has(id)||apps.has(id|0))&&restoreRow(id)){
      clearTimeout(nativeTimer);
      if(silent&&!['epic','gog'].includes(rows.get(id)?.source))nativeTimer=setTimeout(updateNative,0);
      else {updateNative();publishLibraryData();}
    }
    publishNativeActivity?.(id);
    return user;
  }
  const achievementLifetimes=new Map();
  function trackAchievementLifetime({unAppID,bRunning}){
    const id=Number(unAppID)>>>0;
    if(stopped||id<0x80000000)return;
    if(bRunning===false)achievementLifetimes.delete(id);
    if(bRunning===true)achievementLifetimes.set(id,currentSteamAccount());
  }
  function runningShortcuts(includeLocalSteam=false){
    try{return new Set((window.SteamUIStore?.RunningApps||[]).map(app=>Number(app?.appid)>>>0).filter(id=>id>=0x80000000||
      includeLocalSteam&&steamManualChecks.get(id)?.value===true&&
      (localTemplates.has(id)||['phalk-local','local-progress'].includes(rows.get(id)?.source))));}catch{return new Set();}
  }
  function runningAchievementApps(){
    const running=runningShortcuts(true);
    // Steam can clear RunningApps on reconnect while the game process is still alive.
    const user=currentSteamAccount();
    if(user)for(const [id,owner] of achievementLifetimes)if(owner===user)running.add(id);
    return running;
  }
  function notificationTarget(store) {
    if (typeof store?.GetNotificationTargets!=='function' ||
        typeof store?.OnNotification!=='function' ||
        !Number.isFinite(store.m_nNextTestNotificationID)) return;
    const target=Object.entries(store.GetNotificationTargets()).find(([,value])=>
      value?.strTest==='Achievement' && typeof value.proto?.fromObject==='function');
    if (target) return {store,type:Number(target[0]),proto:target[1].proto};
  }
  function notifyUnlock(id,row,achievement) {
    try {
      if (!toastStore) toastStore=notificationTarget(window.NotificationStore);
      if (!toastStore) {
        const w=getWebpack();
        if (w?.m) {
          const candidates=new Set([7474,...Object.keys(w.m).filter(key=>{
            const source=String(w.m[key]);
            return source.includes('GetNotificationTargets')&&source.includes('TestAchievement');
          })]);
          for (const key of candidates) {
            if (!w.m[key]) continue;
            try { toastStore=Object.values(w(key)||{}).map(notificationTarget).find(Boolean); } catch {}
            if (toastStore) break;
          }
        }
      }
      if (!toastStore) return false;
      const {store,type,proto}=toastStore;
      const schema=compiledRow(id,window.friendStore?.currentUserSteamID?.ConvertTo64BitString?.(),row).schema;
      const icon=schema.groups?.[0]?.achievements?.find(item=>item.api_name===achievement.id)?.icon_achieved;
      const payload=proto.fromObject({
        achievement_id:String(achievement.id),appid:id,name:achievement.name,
        description:achievement.description||'',image_url:icon||achievementIcon(achievement.icon)||'',
        achieved:true,rtime_unlocked:Number(row.unlocks?.[achievement.id])||Math.floor(Date.now()/1000),
        current_progress:0,max_progress:0,min_progress:0,global_achieved_pct:Number(achievement.global_pct)||0
      }).serializeBinary();
      store.OnNotification(store.m_nNextTestNotificationID++,type,payload);
      return true;
    } catch(error) {
      console.warn('[PhalkLocalAchievements] native achievement notification',error);
      return false;
    }
  }
  async function testLocalAchievement(preferredAppId) {
    const apps=window.appStore?.m_mapApps;
    const user=(window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.();
    if (!user || !apps) throw Error('The Steam library is still loading.');
    const preferred=preferredAppId===undefined?0:Number(preferredAppId)>>>0;
    const ids=[...new Set([...apps].map(([key,app])=>Number(app?.appid??key)>>>0))]
      .filter(id=>id>=0x80000000);
    function candidate(id,row) {
        if (row?.manualEligible===true || !Array.isArray(row?.achievements)) return;
      const items=row.achievements.filter(item=>item?.id&&item.name&&!item.hidden);
      if (items.length) return {id,row,items};
    }
    const running=runningShortcuts();
    const order=id=>Number(running.has(id))*2+Number(id===Number(viewedApp()));
    const orderedIds=preferred?[preferred].filter(id=>ids.includes(id)):[...ids].sort((a,b)=>order(b)-order(a));
    await loadFrontendCache('achievements');
    if(stopped||currentSteamAccount()!==String(user))
      throw Error('The active Steam account changed during the test.');
    let choices=orderedIds.map(id=>{
      const entry=cacheRead(rowKey(user,id));
      return candidate(id,account===user&&rows.get(id)||entry?.row);
    }).filter(Boolean);
    if(!preferred&&running.size){const activeChoices=choices.filter(choice=>running.has(choice.id));if(activeChoices.length)choices=activeChoices;}
    if (!choices.length && ids.length) {
      const sorted=preferred?orderedIds:[...orderedIds];
      for (let offset=0;offset<sorted.length && !choices.length;offset+=6) {
        const batch=sorted.slice(offset,offset+6);
        const result=await rpc('ScanLocal',{payload:JSON.stringify({account:String(user),ids:batch.map(String),localOnly:true})});
        if (stopped || (window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()!==user) {
          throw Error('The active Steam account changed during the test.');
        }
        if (Array.isArray(result)) choices=result.map(row=>{
          const id=Number(row?.appid)>>>0;
          return batch.includes(id)?candidate(id,row):undefined;
        }).filter(Boolean);
      }
    }
    if (!choices.length) throw Error(preferred?'No achievements were found for this game to test.':'No shortcut with achievements was found.');
    const {id,row,items}=choices[Math.floor(Math.random()*choices.length)];
    const achievement=items[Math.floor(Math.random()*items.length)];
    if (!notifyUnlock(id,row,achievement)) throw Error('The Steam notification service is unavailable.');
    return {achievement:achievement.name,game:(apps.get(id)||apps.get(id|0))?.display_name};
  }
  function observeRunningRow(id,row,session){
    const unlocked=new Set(Object.keys(row.unlocks||{}));
    const identity=String(row.source)+'|'+String(row.key||'');
    if(session.identity!==identity){
      session.identity=identity;
      session.seen=new Set(unlocked);
      session.known=new Set(row.achievements.map(a=>String(a.id)));
      session.pending=new Map();
      session.nextToastAt=0;
      return [];
    }
    const fresh=[];
    for(const a of row.achievements){
      const key=String(a.id);
      if(unlocked.has(key)&&session.known.has(key)&&!session.seen.has(key))fresh.push(a);
      session.known.add(key);
    }
    for(const key of unlocked)session.seen.add(key);
    return fresh.sort((a,b)=>row.unlocks[a.id]-row.unlocks[b.id]);
  }
  function sendRunningToast(id,row,session){
    if(!qolSettings.achievementToasts){session.pending.clear();return;}
    if(session.nextToastAt>Date.now())return;
    const next=session.pending.entries().next().value;
    if(!next)return;
    const [key,entry]=next;
    const sent=notifyUnlock(id,row,entry.achievement);
    entry.attempts++;
    log('Achievement notification',id,'attempt',entry.attempts,sent?'submitted':'failed');
    if(sent||entry.attempts>=5)session.pending.delete(key);
    if(!sent)toastStore=undefined;
    session.nextToastAt=Date.now()+(sent?4000:3000);
  }
  const localExitScans=new Set();
  let retryRunningScan=false;
  async function scanRunning(){
    if(stopped)return;clearTimeout(runningTimer);const started=Date.now();let delay=1000;
    try{
      const running=runningAchievementApps();
      const focused=viewedApp();
      if(running.has(focused)&&!runningSessions.has(focused))recordFirstPlay(focused,Math.floor(Date.now()/1000));
      for(const id of runningSessions.keys()){
        if(running.has(id))continue;
        runningSessions.delete(id);
        if(rows.get(id)?.source==='phalk-local'||rows.get(id)?.comet)localExitScans.add(id);
      }
      pollCloudStatus(running);
      // The game can flush local progress on exit. Re-read it without emitting
      // gameplay notifications or waiting for the normal five-minute cache.
      if(localExitScans.size&&!busy){
        const id=localExitScans.values().next().value;
        localExitScans.delete(id);
        if(!running.has(id)&&(rows.get(id)?.source==='phalk-local'||rows.get(id)?.comet))await scan(true,id);
      }
      if(!running.size)return;
      const user=prepareSelected(0,true);if(!user)return;
      await loadFrontendCache('achievements');
      if(stopped||account!==user)return;
      if(busy){delay=250;return;}
      const ids=[...running];
      const tracked=ids;
      for(const id of runningSessions.keys())if(!tracked.includes(id))runningSessions.delete(id);
      if(!tracked.length)return;
      for(const id of tracked)if(!runningSessions.has(id))runningSessions.set(id,{});
      const sessions=new Map(tracked.map(id=>[id,runningSessions.get(id)]));
      busy=true;
      try{
        const retry=retryRunningScan;
        retryRunningScan=false;
        let result;
        try{
          result=await rpc('ScanLocal',{payload:JSON.stringify({account:String(user),ids:ids.map(String),running:true,includeInstalled:true,force:retry})});
        }catch(error){
          if(!retry&&error?.message==='Backend timeout: ScanLocal')retryRunningScan=true;
          throw error;
        }
        if(stopped||account!==user||(window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()!==user||!Array.isArray(result))return;
        const active=runningAchievementApps(),toasts=[];let changed=false;
        for(const row of result){const id=Number(row?.appid)>>>0,session=sessions.get(id);
          if(!session||session!==runningSessions.get(id)||!active.has(id)||!row)continue;
          changed=(await observeLocalAchievementSource(id,row))||changed;
          if(stopped||account!==user)return;
          if(row.source==='local-template'||row.source==='local-progress'||!row.achievements?.length)continue;
          preserveCometUnlocks(id,row);
          for(const achievement of observeRunningRow(id,row,session)){
            session.pending.set(String(achievement.id),{achievement,attempts:0});
          }
          if(session.pending.size)toasts.push([id,row,session]);
          if(!sameRow(rows.get(id),row)){
            rows.set(id,row);
            persistRow(user,id,row);
            changed=true;
          }
          scanDue.set(String(id),Date.now()+300000);
        }
        if(changed){clearTimeout(nativeTimer);updateNative();publishLibraryData();}
        for(const args of toasts)sendRunningToast(...args);
      }finally{busy=false;}
    }catch(e){console.warn('[PhalkLocalAchievements] running achievements',e);}
    finally{if(!stopped)runningTimer=setTimeout(scanRunning,Math.max(0,delay-(Date.now()-started)));}
  }
  async function scan(force=false,targetId) {
    if (stopped) return; prepareSelected(); if(busy){if(force||String(viewedApp()||'')!==selectedScan)priorityPending=true;return;} busy=true;priorityPending=false;clearTimeout(scanTimer);
    let delay=500,attemptedBatch=[],attemptedAccount;
    try {
      const apps=window.appStore?.m_mapApps;
      const user=(window.friendStore?.currentUserSteamID || window.appStore?.m_cm?.steamid)?.GetAccountID?.();
      if (!apps || !user) return;
      if(account!==user)return;
      const selected=String(targetId??(viewedApp()||'')),now=Date.now(), changed=targetId===undefined&&selected!==selectedScan;
      if(targetId===undefined)selectedScan=selected;
      const candidate=Number(selected)>>>0, isShortcut=candidate>=0x80000000&&(apps.has(candidate)||apps.has(candidate|0));
      if(isShortcut){
        await Promise.all(['achievements','definitions'].map(loadFrontendCache));
        if(stopped||account!==user)return;
        if(restoreRow(candidate))updateNative();
      }
      if(!rows.has(candidate))await loadManualDocument(user);
      if(stopped||account!==user)return;
      if(candidate>0&&!rows.has(candidate)&&manualProgress(user,candidate)?.manualOptIn)manualTemplate(candidate);
      else if(candidate>0&&candidate<0x80000000&&!rows.has(candidate))manualTemplate(candidate);
      const batch=[],running=runningAchievementApps();
      const recheckStore=changed&&isStoreAchievementShortcut(candidate)&&
        !rows.has(candidate)&&!activityAttempted.has(candidate);
      if(isShortcut&&(force||recheckStore||(changed&&running.has(candidate))||now>=(scanDue.get(selected)||0)))batch.push(selected);
      if(candidate>0&&candidate<0x80000000&&steamManualChecks.get(candidate)?.value===true&&
          (localTemplates.has(candidate)||rows.get(candidate)?.source==='phalk-local'||rows.get(candidate)?.source==='local-progress')&&
          (force||changed||now>=(scanDue.get(selected)||0)))batch.push(selected);
      if(!batch.length){
        if(isShortcut&&!activityAttempted.has(candidate)){
          activityAttempted.add(candidate);
          publishLibraryData();
        }
        delay=2000;
        return;
      }
      attemptedBatch=batch;attemptedAccount=user;const started=Date.now();
      const data=await rpc('ScanLocal',{payload:JSON.stringify({account:String(user),ids:batch,includeInstalled:true,force:force===true||changed&&batch.includes(selected),focused:changed&&batch.includes(selected),running:running.has(candidate)&&batch.includes(selected)})});
      if(stopped||account!==user)return;
      if (!Array.isArray(data)) { console.warn('[PhalkLocalAchievements] invalid scanner response');return; }
      const found=new Set();let count=0;
      for(const row of data){
        if(!row)continue;
        const id=Number(row.appid)>>>0;
        if(!batch.includes(String(id)))continue;
        found.add(String(id));
        if(await observeLocalAchievementSource(id,row))count++;
        if(stopped||account!==user)return;
        if(!row.achievements?.length)continue;
        if(['phalk-local','gog','epic','retroachievements'].includes(row.source)){
          preserveCometUnlocks(id,row);
          persistRow(user,id,row);
          if(!sameRow(rows.get(id),row)){rows.set(id,row);count++;}
        }
      }
      const selectedId=Number(selected)>>>0;
      if(batch.includes(selected)&&!found.has(selected)&&(!rows.has(selectedId)||isManualRow(rows.get(selectedId)))){
        if(isShortcut&&!rows.has(selectedId))cacheWrite(rowKey(user,selectedId),{at:Date.now(),empty:true,scanVersion:2});
        manualTemplate(selectedId);
      }
      for(const id of batch)scanDue.set(id,Date.now()+(localTemplates.has(Number(id))?10000:300000));
      log('Scanned',batch.length,'shortcuts in',Date.now()-started,'ms; changed',count);
      if(count||found.has(selected)&&['epic','gog'].includes(rows.get(selectedId)?.source)){
        clearTimeout(nativeTimer);updateNative();publishLibraryData();
      }
      delay=2000;
    } catch(e) { console.warn('[PhalkLocalAchievements] scan',e);delay=5000; }
    finally { busy=false;let ready=false;for(const raw of account===attemptedAccount?attemptedBatch:[]){const id=Number(raw)>>>0;if(!activityAttempted.has(id)){activityAttempted.add(id);ready=true;}}if(ready&&!stopped)publishLibraryData();if(!stopped) scanTimer=setTimeout(scan,priorityPending?0:delay); }
  }

]==========]
-- END FRONTEND

return true
