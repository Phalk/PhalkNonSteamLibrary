local utils = require('utils')
local fs = require('fs')
local json = require('json')

local config=require('phalk_config')
local storage=require('Storage')
local function catalogPath(console)
  return storage.path('cache','retroachievements',tostring(console)..'.json')
end
local catalogs, sessions = {}, {}
local function read(path)
  if not fs.is_file(path) then return nil end
  local raw=utils.read_file(path)
  if type(raw)=='string' and raw:match('^%s*{.*}%s*$') then local ok,data=pcall(json.decode,raw);if ok and type(data)=='table' then return data end end
end
local validAccount = config.validAccount
local settings, saveSettings = config.accountFiles('retroachievements')
local encode = config.encode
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
  local value=req.clear and {} or {username=user,key=key}
  local invalidated=storage.invalidateRetroFrontendCache(req.account)
  if not invalidated then
    return '{"error":"Could not invalidate the previous RetroAchievements cache."}'
  end
  if not saveSettings(req.account,value) then return '{"error":"Could not save RetroAchievements settings."}' end
  sessions[req.account]=nil
  if ClearRetroScanCache then ClearRetroScanCache(req.account) end
  if InvalidateAchievementSourceDiscovery then InvalidateAchievementSourceDiscovery(req.account) end
  return GetRetroAchievementsSettings(req.account)
end

local function api(state, endpoint, query)
  if os.time()<(state.retry or 0) then return nil end
  local ok,http=pcall(require,'http');if not ok or type(http.get)~='function' then return nil end
  local good,res=pcall(http.get,'https://retroachievements.org/API/API_'..endpoint..'.php?y='..encode(state.key)..'&'..query,{timeout=8,user_agent='PhalkLibrary',headers={Accept='application/json'}})
  if good and type(res)=='table' and tonumber(res.status)==200 and type(res.body)=='string' and #res.body<=16*1024*1024 and res.body:match('^%s*[%[{]') then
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
local extensions={nes=7,fc=7,sfc=3,smc=3,gb=4,gbc=6,gba=5,n64=2,z64=2,v64=2,nds=18,gen=1,md=1,sms=11,gg=15,pce=8,a26=25,a78=51,lynx=13,rvz=16,gcm=16}
local hints={{'snes',3},{'super nintendo',3},{'super famicom',3},{'snes9x',3},{'bsnes',3},{'nintendo 64',2},{'mupen64',2},{'project64',2},{'game boy advance',5},{'mgba',5},{'game boy color',6},{'game boy',4},{'nintendo ds',18},{'melonds',18},{'desmume',18},{'gamecube',16},{'playstation 2',21},{'pcsx2',21},{'playstation portable',41},{'ppsspp',41},{'duckstation',12},{'pcsx',12},{'playstation',12},{'dreamcast',40},{'mega drive',1},{'genesis',1},{'master system',11},{'game gear',15},{'nintendo entertainment system',7},{'fceumm',7},{'mesen',7},{'saturn',39}}
local function consoleHint(game)
  local paths=table.concat({game.exe or '',game.launch_options or ''},' '):lower()
  for ext in paths:gmatch('%.([%w]+)') do if extensions[ext] then return extensions[ext] end end
  local text=paths..' '..tostring(game.start_dir or ''):lower()
  for _,hint in ipairs(hints) do if text:find(hint[1],1,true) then return hint[2] end end
end
local function uniqueMatch(items,name,console)
  local found
  for _,item in ipairs(items) do
    local id=tonumber(item.ID or item.GameID)
    if id and id>0 and titleKey(item.Title)==name and (not console or tonumber(item.ConsoleID)==console) then
      if found and found~=id then return nil end
      found=id
    end
  end
  return found
end
local function catalog(state,console)
  local now=os.time();local old=catalogs[console]
  if not old then old=read(catalogPath(console));catalogs[console]=old end
  if old and type(old.items)=='table' and now-(tonumber(old.at) or 0)<86400 then return old.items end
  local data=api(state,'GetGameList','i='..console..'&f=1')
  if not data then return old and old.items end
  local items={};for _,v in ipairs(data) do if v.ID and v.Title then items[#items+1]={ID=v.ID,Title=v.Title,ConsoleID=v.ConsoleID or console} end end
  old={at=now,items=items};catalogs[console]=old
  storage.writeJson(catalogPath(console),old)
  return items
end
local function played(state)
  if state.played and os.time()-state.played.at<300 then return state.played.items end
  local items,offset={},0
  repeat
    local data=api(state,'GetUserCompletionProgress','u='..encode(state.username)..'&c=500&o='..offset)
    if not data or type(data.Results)~='table' then return state.played and state.played.items end
    for _,v in ipairs(data.Results) do items[#items+1]=v end
    offset=offset+#data.Results
    if #data.Results==0 or offset>=(tonumber(data.Total) or offset) then break end
  until offset>=10000
  state.played={at=os.time(),items=items};return items
end
-- The API returns UTC dates, without a timezone suffix on this endpoint.
local function timestamp(value)
  if type(value)~='string' then return nil end
  local y,m,d,h,min,s=value:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[ T](%d%d):(%d%d):(%d%d)')
  if not y then return nil end
  y,m,d,h,min,s=tonumber(y),tonumber(m),tonumber(d),tonumber(h),tonumber(min),tonumber(s)
  if m<3 then y=y-1;m=m+12 end
  local days=365*y+math.floor(y/4)-math.floor(y/100)+math.floor(y/400)+math.floor((153*(m-3)+2)/5)+d-719469
  return days*86400+h*3600+min*60+s
end
local function definitions(data,unlocks)
  if type(data.Achievements)~='table' then return nil end
  local items={};local players=tonumber(data.NumDistinctPlayers or data.NumDistinctPlayersCasual)
  for _,a in pairs(data.Achievements) do
    if type(a)=='table' and tonumber(a.ID) and type(a.Title)=='string' and a.Title~='' then
      local id=tostring(a.ID);local badge=tostring(a.BadgeName or '');local icon=badge:match('^%d+$') and 'https://media.retroachievements.org/Badge/'..badge or nil
      if unlocks then
        local earned=timestamp(a.DateEarnedHardcore) or timestamp(a.DateEarned)
        if earned then unlocks[id]=earned end
      end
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
  if not state or state.key~=c.key or state.username~=c.username then state={key=c.key,username=c.username,matches={},progress={}};sessions[account]=state end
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
    local cached=catalogs[id] or read(catalogPath(id))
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
function FindRetroAchievements(game,account,running,knownId,force)
  local state=accountSession(account)
  if not state then return nil end
  local name=titleKey(game.name)
  if name=='' then return nil end
  local now=os.time()
  local id=positiveId(knownId)
  if not id then
    local console=consoleHint(game)
    local key=name..':'..tostring(console)
    local match=state.matches[key]
    if not match or now>=match.expires then
      local list=console and catalog(state,console) or played(state)
      if not list then return nil end
      match={id=uniqueMatch(list,name,console),expires=now+300}
      state.matches[key]=match
    end
    id=match.id
  end
  if not id then return nil end
  local progress=state.progress[id]
  if force or not progress or now-progress.at>=(running and 60 or 300) then
    local data=api(state,'GetGameInfoAndUserProgress','g='..id..'&u='..encode(state.username))
    if data and tonumber(data.ID)==id then
      local unlocks={}
      local items=definitions(data,unlocks)
      if items then
        progress={at=now,items=items,unlocks=unlocks,title=data.Title}
        state.progress[id]=progress
      end
    end
  end
  if not progress or not next(progress.unlocks) then return nil end
  return {appid=string.format('%.0f',game.appid),source='retroachievements',key=tostring(id),
    title=progress.title or game.name,achievements=progress.items,unlocks=progress.unlocks}
end
function ResetRetroAchievementSearch(account,game)
  local state=accountSession(account)
  if not state then return true end
  state.played=nil
  if type(game)=='table' then
    local name=titleKey(game.name)
    local key=name..':'..tostring(consoleHint(game))
    local match=state.matches[key]
    state.matches[key]=nil
    if match and match.id then state.progress[match.id]=nil end
  end
  return true
end

-- BEGIN FRONTEND
local frontend = [==========[
  let retroSettingsGeneration=0;
  async function clearRetroRows(){
    const user=currentSteamAccount();
    if(!user||String(account)!==user)return;
    const generation=++retroSettingsGeneration;
    const state=await loadFrontendCache('achievements');
    if(stopped||currentSteamAccount()!==user||
        generation!==retroSettingsGeneration)return;
    if(state&&frontendCacheActive(state)){
      for(const [key,entry] of state.entries){
        if(entry.value?.row?.source==='retroachievements')
          removeFrontendCache('achievements',key);
      }
    }
    for(const [id,row] of rows)if(row.source==='ra-template'||row.source==='retroachievements'){
      unpublishManualRow(id,true,true);
      runningSessions.delete(id);
      if(row.source==='retroachievements')
        removeFrontendCache('achievements',rowKey(account,id));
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
      try{
        const data=await rpc('SaveRetroAchievementsSettings',{payload:JSON.stringify({account:user,username,apiKey:key,clear})});
        if(!data||data.error)throw Error(data?.error||'Could not save settings.');
        if(stopped||currentSteamAccount()!==user)return;
        setUsername(data.username||'');
        setConfigured(data.configured===true);
        setKey('');
        setStatus(clear?'RetroAchievements disabled.':'RetroAchievements settings saved.');
        await clearRetroRows();
      }catch(e){setStatus(e.message||'Could not save settings.');}
      finally{setSaving(false);}
    }
    const ui=useSettingsUI();
    return ui.section('RetroAchievements',
      ui.status('Status: '+(configured?'Connected':'Not Connected'),{style:{color:configured?'#65c466':'#e06c75'}}),
      ui.status('These credentials are used by this plugin to load and update your RetroAchievements progress.'),
      ui.status('Use your RetroAchievements username and Web API key. The key is available in your account API settings.'),
      ui.button('Open RetroAchievements API settings',{onClick:()=>{try{window.open('https://retroachievements.org/settings?tab=applications','_blank','noopener');}catch{setStatus('Could not open RetroAchievements settings.');}}}),
      ui.text('Username',username,setUsername),
      ui.text('Web API key',key,setKey,{type:'password',autoComplete:'off',placeholder:configured?'Saved API key':'Enter your Web API key'}),
      h('div',{style:formStyles.actions},ui.button('Save',{primary:true,disabled:!user||saving,onClick:()=>save()}),configured?ui.button('Disable',{disabled:saving,onClick:()=>save(true)}):null),
      ui.status(status,{role:'status'}));
  }
]==========]
-- END FRONTEND

return true
