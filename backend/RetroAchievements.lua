local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')

local config=require('phalk_config')
local dir=config.dir
local catalogs, sessions = {}, {}
local function read(path)
  local raw=utils.read_file(path)
  if type(raw)=='string' then local ok,data=pcall(json.decode,raw);if ok and type(data)=='table' then return data end end
end
local function validAccount(account) return type(account)=='string' and account:match('^%d+$') and #account<=20 end
local function configPath(account) return fs.join(dir,'retroachievements-'..account..'.json') end
local function settings(account)
  if not validAccount(account) then return {} end
  return read(config.path('retroachievements-'..account..'.json')) or {}
end
function GetRetroAchievementsSettings(account)
  local c=settings(account)
  return json.encode({username=c.username or '',configured=type(c.key)=='string' and c.key~='' and type(c.username)=='string' and c.username~=''})
end
function SaveRetroAchievementsSettings(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or not validAccount(req.account) then return '{"error":"Invalid Steam account."}' end
  local old=settings(req.account)
  local user=type(req.username)=='string' and req.username:match('^%s*(.-)%s*$') or ''
  local key=type(req.apiKey)=='string' and req.apiKey:match('^%s*(.-)%s*$') or ''
  if key=='' then key=old.key or '' end
  if not req.clear and (not user:match('^[%w_%-]+$') or #user>64 or not key:match('^[%w]+$') or #key<16 or #key>128) then
    return '{"error":"Enter your RetroAchievements username and Web API key."}'
  end
  if not fs.is_directory(dir) then fs.create_directories(dir) end
  local value=req.clear and {} or {username=user,key=key}
  if not utils.write_file(configPath(req.account),json.encode(value)) then return '{"error":"Could not save RetroAchievements settings."}' end
  sessions[req.account]=nil
  return GetRetroAchievementsSettings(req.account)
end

local function encode(s) return (tostring(s):gsub('([^%w%-%_%.%~])',function(c)return string.format('%%%02X',c:byte()) end)) end
local function api(state, endpoint, query)
  if os.time()<(state.retry or 0) then return nil end
  local ok,http=pcall(require,'http');if not ok or type(http.get)~='function' then return nil end
  local good,res=pcall(http.get,'https://retroachievements.org/API/API_'..endpoint..'.php?y='..encode(state.key)..'&'..query,{timeout=8,user_agent='PhalkLibrary',headers={Accept='application/json'}})
  if good and type(res)=='table' and tonumber(res.status)==200 and type(res.body)=='string' and #res.body<=16*1024*1024 then
    local parsed,data=pcall(json.decode,res.body)
    if parsed and type(data)=='table' and not data.Error and not data.error then return data end
  end
  state.rateLimited=good and type(res)=='table' and tonumber(res.status)==429
  local retry=state.rateLimited and type(res.headers)=='table' and tonumber(res.headers['retry-after'] or res.headers['Retry-After'])
  state.retry=os.time()+math.max(60,retry or 0) -- Never log a URL containing credentials.
end
local function titleKey(title)
  local s=tostring(title or ''):lower():gsub('([^:]+),%s*the(%s*:)', 'the %1%2'):gsub('^(.-),%s*the$', 'the %1')
  return (s:gsub('[^%w\128-\255]',''))
end
local function catalog(state,console)
  local now=os.time();local old=catalogs[console]
  if not old then old=read(config.path('ra-catalog-'..console..'.json'));catalogs[console]=old end
  if old and type(old.items)=='table' and now-(tonumber(old.at) or 0)<86400 then return old.items end
  local data=api(state,'GetGameList','i='..console..'&f=1')
  if not data then return old and old.items end
  local items={};for _,v in ipairs(data) do if v.ID and v.Title then items[#items+1]={ID=v.ID,Title=v.Title,ConsoleID=v.ConsoleID or console} end end
  old={at=now,items=items};catalogs[console]=old
  if fs.is_directory(dir) then pcall(utils.write_file,fs.join(dir,'ra-catalog-'..console..'.json'),json.encode(old)) end
  return items
end
local function definitions(data)
  if type(data.Achievements)~='table' then return nil end
  local items={};local players=tonumber(data.NumDistinctPlayers or data.NumDistinctPlayersCasual)
  for _,a in pairs(data.Achievements) do
    if type(a)=='table' and tonumber(a.ID) and type(a.Title)=='string' and a.Title~='' then
      local id=tostring(a.ID);local badge=tostring(a.BadgeName or '');local icon=badge:match('^%d+$') and 'https://media.retroachievements.org/Badge/'..badge or nil
      local awarded=tonumber(a.NumAwarded);local pct=players and players>0 and awarded and math.min(100,math.max(0,100*awarded/players)) or nil
      items[#items+1]={id=id,name=a.Title,description=a.Description or '',icon=icon and icon..'.png',icon_locked=icon and icon..'_lock.png',global_pct=pct}
    end
  end
  table.sort(items,function(a,b)return a.id<b.id end)
  if #items>0 then return items end
end
local function accountSession(account)
  local c=settings(account);if type(c.key)~='string' or type(c.username)~='string' or c.key=='' or c.username=='' then return nil end
  local state=sessions[account]
  if not state or state.key~=c.key or state.username~=c.username then state={key=c.key,username=c.username};sessions[account]=state end
  return state
end
local function positiveId(value)
  local id=tonumber(value)
  if id and id>0 and id<=2147483647 and id==math.floor(id) then return id end
end
local platforms
local function titleMatch(state,name)
  local now=os.time()
  if not platforms or now-platforms.at>=86400 then
    local data=api(state,'GetConsoleIDs','a=1&g=1')
    if not data then return nil,'unavailable' end
    local ids={}
    for _,item in ipairs(data) do
      local id=positiveId(item.ID)
      if id then ids[#ids+1]=id end
    end
    if #ids==0 then return nil,'unavailable' end
    platforms={at=now,ids=ids}
  end
  local result,remaining
  local fetched=0
  for _,id in ipairs(platforms.ids) do
    local cached=catalogs[id] or read(config.path('ra-catalog-'..id..'.json'))
    if cached then catalogs[id]=cached end
    local fresh=cached and type(cached.items)=='table' and now-(tonumber(cached.at) or 0)<86400
    if not fresh and fetched<2 then
      local list=catalog(state,id)
      fetched=fetched+1
      cached=catalogs[id]
      fresh=list and cached and now-(tonumber(cached.at) or 0)<86400
      if not fresh then return nil,'unavailable' end
    end
    if fresh then
      for _,item in ipairs(cached.items) do
        local game=positiveId(item.ID)
        if game and titleKey(item.Title)==name then
          if result and result~=game then return nil,'ambiguous' end
          result=game
        end
      end
    else remaining=true end
  end
  if remaining then return nil,'pending' end
  return result,result and 'matched' or 'missing'
end
function FindRetroAchievementsByName(account,term)
  local state=accountSession(account)
  if not state then return json.encode({state='unconfigured'}) end
  local name=type(term)=='string' and #term<=300 and titleKey(term) or ''
  if name=='' then return json.encode({state='missing'}) end
  state.byName=state.byName or {}
  local match=state.byName[name]
  if not match or os.time()>=match.untilAt then
    local id,status=titleMatch(state,name)
    if status=='pending' or status=='unavailable' then
      local wait=state.rateLimited and math.max(0,(state.retry or 0)-os.time())
      return json.encode({state=wait and wait>0 and 'pending' or status,retryAfter=wait})
    end
    match={id=id,status=status,untilAt=os.time()+3600};state.byName[name]=match
  end
  if not match.id then return json.encode({state=match.status}) end
  state.definitions=state.definitions or {}
  local items=state.definitions[match.id]
  if not items then
    local data=api(state,'GetGameExtended','i='..match.id)
    if not data or tonumber(data.ID)~=match.id then return json.encode({state='unavailable'}) end
    items=definitions(data)
    if not items then return json.encode({state='missing'}) end
    state.definitions[match.id]=items
  end
  return json.encode({state='matched',id=match.id,items=items})
end
-- BEGIN FRONTEND
local frontend = [==========[
  let retroSettingsGeneration=0;
  function clearRetroRows(){
    retroSettingsGeneration++;
    for(const [id,row] of rows)if(row.source==='ra-template'){
      unpublishManualRow(id);
      restoredRows.add(id);
    }
    scanDue.clear();publishLibraryData();scan(true);
  }
  function RetroAchievementsSettings(){
    const React=window.SP_REACT,h=React.createElement;
    const user=String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
    const [username,setUsername]=React.useState(''),[key,setKey]=React.useState(''),[configured,setConfigured]=React.useState(false),[saving,setSaving]=React.useState(false),[status,setStatus]=React.useState('');
    React.useEffect(()=>{let active=true;if(user)rpc('GetRetroAchievementsSettings',{account:user}).then(data=>{if(active){setUsername(data?.username||'');setConfigured(data?.configured===true);setKey('');}}).catch(()=>{if(active)setStatus('Could not load RetroAchievements settings.');});return()=>{active=false;};},[user]);
    async function save(clear=false){
      setSaving(true);setStatus('');
      try{const data=await rpc('SaveRetroAchievementsSettings',{payload:JSON.stringify({account:user,username,apiKey:key,clear})});if(!data||data.error)throw Error(data?.error||'Could not save settings.');setUsername(data.username||'');setConfigured(data.configured===true);setKey('');setStatus(clear?'RetroAchievements disabled.':'RetroAchievements settings saved.');clearRetroRows();}catch(e){setStatus(e.message||'Could not save settings.');}finally{setSaving(false);}
    }
    const ui=useSettingsUI();
    return ui.section('RetroAchievements',
      ui.status('Use RetroAchievements when no other achievement source is available. Find your Web API key in your RetroAchievements account settings.'),
      ui.button('Open RetroAchievements API settings',{onClick:()=>{try{window.open('https://retroachievements.org/settings?tab=applications','_blank','noopener');}catch{setStatus('Could not open RetroAchievements settings.');}}}),
      ui.text('Username',username,setUsername),
      ui.text('Web API key',key,setKey,{type:'password',autoComplete:'off',placeholder:configured?'Saved API key':'Enter your Web API key'}),
      h('div',{style:formStyles.actions},ui.button('Save',{primary:true,disabled:!user||saving,onClick:()=>save()}),configured?ui.button('Disable',{disabled:saving,onClick:()=>save(true)}):null),
      ui.status(status,{role:'status'}));
  }
]==========]
-- END FRONTEND

return true
