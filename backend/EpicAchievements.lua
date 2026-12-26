local millennium=require('millennium')
local utils=require('utils')
local fs=require('fs')
local json=require('json')
local config=require('phalk_config')

local tokenUrl='https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token'
local libraryUrl='https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true&platform=Windows'
local graphUrl='https://launcher.store.epicgames.com/graphql'
local loginUrl='https://www.epicgames.com/id/api/redirect?clientId=34a02cf8f4414e29b15921876da36f9a&responseType=code'
local basic='MzRhMDJjZjhmNDQxNGUyOWIxNTkyMTg3NmRhMzZmOWE6ZGFhZmJjY2M3Mzc3NDUwMzlkZmZlNTNkOTRmYzc2Y2Y='
local accountStates,assetCache,installedNameCache,epicPlaytimeCache={},{},{},{}
local negativeAchievementCache
local function negatives()
  if negativeAchievementCache then return negativeAchievementCache end
  negativeAchievementCache={}
  local file=config.path('epic-no-achievements.json')
  if not fs.is_file(file) then return negativeAchievementCache end
  local raw=utils.read_file(file)
  if type(raw)~='string' or not raw:match('^%s*{.*}%s*$') then return negativeAchievementCache end
  local ok,data=pcall(json.decode,raw)
  if ok and type(data)=='table' then negativeAchievementCache=data end
  return negativeAchievementCache
end
local function saveNegatives(entries)
  if not fs.is_directory(config.dir) then fs.create_directories(config.dir) end
  if utils.write_file(config.path('epic-no-achievements.json'),json.encode(entries))~=true then
    return false
  end
  negativeAchievementCache=entries
  return true
end

local function rememberNegative(namespace,appid)
  local entries=negatives()
  local shortcuts=entries[namespace]
  if type(shortcuts)~='table' then shortcuts={} end
  if shortcuts[appid] then return end
  shortcuts[appid]=true
  entries[namespace]=shortcuts
  saveNegatives(entries)
end

function ResetEpicAchievementSearch(appid,account)
  if type(account)=='string' and account:match('^%d+$') then assetCache[account]=nil end
  local entries,updated=negatives(),{}
  local legacy,matched=false,false
  for namespace,shortcuts in pairs(entries) do
    if type(shortcuts)=='table' and shortcuts[appid] then
      matched=true
    else
      updated[namespace]=shortcuts
      if shortcuts==true and not namespace:match('^reset:') then legacy=true end
    end
  end
  -- Older records only have a namespace. Apply the reset when this shortcut next matches.
  if legacy and not matched then updated['reset:'..appid]=true end
  if not matched and not legacy then return true end
  return saveNegatives(updated)
end

local function validAccount(value)return type(value)=='string' and value:match('^%d+$') and #value<=20 end
local function path(account)return config.path('epic-'..account..'.json')end
local function read(account)
  if not validAccount(account)then return{}end
  local file=path(account)
  if not fs.is_file(file) then return {} end
  local raw=utils.read_file(file)
  if type(raw)=='string' and raw:match('^%s*{.*}%s*$') then
    local ok,data=pcall(json.decode,raw)
    if ok and type(data)=='table' then return data end
  end
  return{}
end
local function save(account,data)
  if not validAccount(account)then return false end
  if not fs.is_directory(config.dir)then fs.create_directories(config.dir)end
  return utils.write_file(path(account),json.encode(data))==true
end
local function request(method,url,body,headers)
  local ok,http=pcall(require,'http');if not ok then return nil,'HTTP service unavailable'end
  local opts={method=method,timeout=15,headers=headers or{}}
  if body then opts.data=body end
  local good,res
  if type(http.request)=='function'then good,res=pcall(http.request,url,opts)
  elseif method=='GET'and type(http.get)=='function'then good,res=pcall(http.get,url,opts)
  elseif method=='POST'and type(http.post)=='function'then good,res=pcall(http.post,url,opts)end
  if not good or type(res)~='table'then return nil,'Epic request failed'end
  return res
end
local function formEncode(value)
  return(tostring(value or''):gsub('([^%w%-%_%.%~])',function(c)return string.format('%%%02X',c:byte())end))
end
local function urlEncode(value)return formEncode(value)end
local function decode(res)
  if not res or tonumber(res.status)~=200 or type(res.body)~='string'or #res.body>12*1024*1024 then return nil end
  if not res.body:match('^%s*{.*}%s*$') then return nil end
  local ok,data=pcall(json.decode,res.body);if ok and type(data)=='table'then return data end
end
local function applyToken(account,payload)
  if type(payload)~='table'or type(payload.access_token)~='string'or type(payload.account_id)~='string'then return false end
  local old=read(account)
  old.accountId=payload.account_id
  old.accessToken=payload.access_token
  old.refreshToken=payload.refresh_token or old.refreshToken
  old.accessExpires=os.time()+(tonumber(payload.expires_in)or 3600)-60
  old.refreshExpires=os.time()+(tonumber(payload.refresh_expires)or 0)
  if old.refreshExpires<=os.time()then old.refreshExpires=os.time()+30*86400 end
  return save(account,old)
end
local function tokenPost(form)
  local res=request('POST',tokenUrl,form,{Authorization='basic '..basic,['Content-Type']='application/x-www-form-urlencoded',Accept='application/json'})
  return decode(res)
end
function GetEpicSettings(account)
  local c=read(account)
  return json.encode({connected=type(c.refreshToken)=='string'and c.refreshToken~='',accountId=c.accountId or''})
end
local function jsonAuthorizationCode(value,depth)
  if type(value)~='table' or (depth or 0)>8 then return nil end
  for key,item in pairs(value) do
    local normalized=tostring(key):lower():gsub('[^%w]','')
    if (normalized=='authorizationcode' or normalized=='code') and type(item)=='string' and item~='' then return item end
  end
  for _,item in pairs(value) do
    if type(item)=='table' then local found=jsonAuthorizationCode(item,(depth or 0)+1);if found then return found end end
  end
end
function ConnectEpic(payload)
  local ok,req=pcall(json.decode,payload or'');if not ok or type(req)~='table'or not validAccount(req.account)then return '{"error":"Invalid Steam account."}'end
  local code=type(req.code)=='string'and req.code:match('^%s*(.-)%s*$')or''
  local jsonOk,jsonValue=pcall(json.decode,code)
  if jsonOk then code=jsonAuthorizationCode(jsonValue)or code end
  code=code:match('[?&]code=([^&]+)')or code:match('[?&]authorizationCode=([^&]+)')or code:match('authorizationCode[%s"=:]+([%w_%.%-]+)')or code
  if code==''or #code>4096 then return '{"error":"Paste the authorization code shown by Epic."}'end
  local tokens=tokenPost('grant_type=authorization_code&code='..formEncode(code)..'&token_type=eg1')
  if not tokens or not applyToken(req.account,tokens)then return '{"error":"Epic could not authorize this code. Try connecting again."}'end
  accountStates[req.account]=nil;assetCache[req.account]=nil
  if InvalidateAchievementSourceDiscovery then InvalidateAchievementSourceDiscovery(req.account) end
  return GetEpicSettings(req.account)
end
function DisconnectEpic(account)
  if not validAccount(account)then return '{"error":"Invalid Steam account."}'end
  save(account,{});accountStates[account]=nil;assetCache[account]=nil
  if InvalidateAchievementSourceDiscovery then InvalidateAchievementSourceDiscovery(account) end
  return GetEpicSettings(account)
end

local function state(account)
  local c=read(account);local s=accountStates[account]
  if not s or s.refreshToken~=c.refreshToken then s={};accountStates[account]=s end
  if type(c.accessToken)~='string'or c.accessToken==''or os.time()>=(tonumber(c.accessExpires)or 0)then
    if type(c.refreshToken)~='string'or c.refreshToken==''or os.time()>=(tonumber(c.refreshExpires)or 0)then return nil end
    local result=tokenPost('grant_type=refresh_token&refresh_token='..formEncode(c.refreshToken)..'&token_type=eg1')
    if not result or not applyToken(account,result)then return nil end
    c=read(account);s.refreshToken=c.refreshToken;assetCache[account]=nil
  end
  return c,s
end
local function epicRequest(url,token,account,method,body)
  local headers={Authorization='Bearer '..token,Accept='application/json',['User-Agent']='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) EpicGamesLauncher',['Epic-Account-ID']=account}
  if body then headers['Content-Type']='application/json' end
  return request(method or'GET',url,body,headers)
end
local function assetsFor(account,token,s)
  local now=os.time();local cached=assetCache[account]
  if cached and cached.token==token and now-cached.at<3600 then return cached.items end
  local url,items=libraryUrl,{}
  for _=1,30 do
    local res=epicRequest(url,token,account)
    local data=decode(res);if not data then return nil end
    for _,item in ipairs(data.records or{})do items[#items+1]=item end
    local cursor=data.responseMetadata and data.responseMetadata.nextCursor
    if type(cursor)~='string'or cursor==''then break end
    url=libraryUrl..'&cursor='..urlEncode(cursor)
  end
  assetCache[account]={token=token,at=now,items=items};s.assets=items
  return items
end
local function titleKey(value)
  local s=tostring(value or''):lower():gsub('&amp;','and'):gsub(string.char(226,132,162),''):gsub(string.char(194,174),''):gsub(string.char(194,169),'')
  s=s:gsub('([^:]+),%s*the(%s*:)', 'the %1%2'):gsub('^(.-),%s*the$', 'the %1')
  return(s:gsub('[^%w\128-\255]',''))
end
local function normalizedPath(value)
  return tostring(value or''):gsub('^%s*"',''):gsub('"%s*$',''):gsub('\\','/'):gsub('/+$',''):lower()
end
local function inInstallPath(file,install)
  file,install=normalizedPath(file),normalizedPath(install)
  return file~=''and install~=''and(file==install or file:sub(1,#install+1)==install..'/')
end
local function readJsonFile(file)
  local raw=utils.read_file(file);if type(raw)~='string'then return nil end
  local ok,data=pcall(json.decode,raw);if ok and type(data)=='table'then return data end
end
local function installedAppName(game)
  local key=titleKey(game.name)
  local exe,startDir=game.exe,game.start_dir
  local cacheKey=key..'|'..normalizedPath(exe)..'|'..normalizedPath(startDir)
  local cached=installedNameCache[cacheKey]
  if cached and os.time()-cached.at<300 then return cached.appName end
  local byPath,byTitle={},{}
  local function add(record,fallbackAppName)
    if type(record)~='table'then return end
    local app=record.app_name or record.appName or record.AppName or fallbackAppName
    if type(app)~='string'or app==''then return end
    local install=record.install_path or record.InstallLocation
    if inInstallPath(exe,install)or inInstallPath(startDir,install)then byPath[app]=true;return end
    local title=record.title or record.displayName or record.DisplayName or record.app_title
    if key~=''and type(title)=='string'and titleKey(title)==key then byTitle[app]=true end
  end

  local roaming=os.getenv('APPDATA')or''
  if roaming~=''then
    local heroic=readJsonFile(fs.join(roaming,'heroic','legendaryConfig','legendary','installed.json'))
    if heroic then for appName,record in pairs(heroic)do add(record,tostring(appName))end end
  end

  local programData=os.getenv('ProgramData')or(os.getenv('ALLUSERSPROFILE')or'C:/ProgramData')
  local manifests=fs.join(programData,'Epic','EpicGamesLauncher','Data','Manifests')
  local ok,files=pcall(fs.list,manifests)
  if ok and type(files)=='table'then for _,entry in ipairs(files)do
    local name=type(entry)=='table'and tostring(entry.name or'')or''
    if name:lower():match('%.item$')then add(readJsonFile(fs.join(manifests,name)))end
  end end

  local candidates=next(byPath)and byPath or byTitle
  local appName,count=nil,0
  for candidate in pairs(candidates)do appName=candidate;count=count+1 end
  if count~=1 then appName=nil end
  installedNameCache[cacheKey]={at=os.time(),appName=appName}
  return appName
end
local function titleOf(asset)
  local m=asset.metadata or{}
  return asset.title or m.title or m.Title or m.displayName or m.name or m.appName or asset.appName
end
local function launchAppName(game)
  local launch=tostring(game.launch_options or '')
  return launch:match('[?&]app[Nn]ame=([%w_%-]+)')
    or launch:match('com%.epicgames%.launcher://apps/([%w_%-]+)')
    or launch:match('%-epicapp=([%w_%-]+)')
    or launch:match('[Ll]egendary%.exe.-%slaunch%s+"?([%w%._%-]+)')
end
local function matchAsset(items,game)
  local appName=launchAppName(game)or installedAppName(game)
  if appName then
    local found
    for _,item in ipairs(items)do
      if type(item.appName)=='string'and item.appName:lower()==appName:lower()then
        if found and found.namespace~=item.namespace then return nil end
        found=item
      end
    end
    if found then return found end
  end
  local key=titleKey(game.name);if key==''then return nil end
  local found
  for _,item in ipairs(items)do
    if titleKey(titleOf(item))==key then
      if found and found.namespace~=item.namespace then return nil end
      found=item
    end
  end
  return found
end
function GetEpicPlaytime(game,steamAccount)
  if type(game)~='table'or not validAccount(steamAccount)then return nil end
  local token,s=state(steamAccount);if not token then return nil end
  local appName=launchAppName(game) or installedAppName(game)
  if not appName then
    local assets=assetsFor(steamAccount,token.accessToken,s);if not assets then return nil end
    local asset=matchAsset(assets,game)
    appName=asset and asset.appName
  end
  if type(appName)~='string' or appName=='' then return nil end
  local now=os.time();local cached=epicPlaytimeCache[steamAccount]
  local totals
  if cached and cached.token==token.accessToken and now-cached.at<60 then
    totals=cached.totals
  else
    local url='https://library-service.live.use1a.on.epicgames.com/library/api/public/playtime/account/'..urlEncode(token.accountId)..'/all'
    local response=epicRequest(url,token.accessToken,token.accountId)
    if not response or tonumber(response.status)~=200 or type(response.body)~='string'or #response.body>12*1024*1024 then return nil end
    local ok,data=pcall(json.decode,response.body);if not ok or type(data)~='table'then return nil end
    local records=type(data.records)=='table'and data.records or type(data.items)=='table'and data.items or data
    totals={}
    for _,record in ipairs(records)do
      if type(record)=='table'and type(record.artifactId)=='string'then
        local seconds=tonumber(record.totalTime)
        if seconds and seconds>0 then
          local rawLast=record.lastPlayed or record.last_played or record.lastPlayedAt or record.last_played_at or record.lastSession or record.last_session
          local lastPlayed=tonumber(rawLast)
          if not lastPlayed and type(rawLast)=='string' then
            local y,m,d,h,mi,s=rawLast:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
            if y then
              local ok,value=pcall(os.time,{year=tonumber(y),month=tonumber(m),day=tonumber(d),hour=tonumber(h),min=tonumber(mi),sec=tonumber(s),isdst=false})
              if ok then lastPlayed=value end
            end
          end
          if lastPlayed and lastPlayed>100000000000 then lastPlayed=math.floor(lastPlayed/1000) end
          local previous=totals[record.artifactId]
          if type(previous)=='table' then
            if seconds>previous.seconds then previous.seconds=seconds end
            if lastPlayed and lastPlayed>(previous.lastPlayed or 0) then previous.lastPlayed=math.floor(lastPlayed) end
          else totals[record.artifactId]={seconds=seconds,lastPlayed=lastPlayed} end
        end
      end
    end
    epicPlaytimeCache[steamAccount]={token=token.accessToken,at=now,totals=totals}
  end
  local record=totals[appName]
  if not record then for id,value in pairs(totals)do if id:lower()==appName:lower()then record=value;break end end end
  if type(record)=='number' then return math.floor(record/60) end
  return math.floor(((record and record.seconds)or 0)/60),record and record.lastPlayed or nil
end
local schemaQuery=[[query Achievement($SandboxId: String!, $Locale: String!) { Achievement { productAchievementsRecordBySandbox(sandboxId: $SandboxId, locale: $Locale) { productId achievements { achievement { name hidden unlockedDisplayName unlockedDescription unlockedIconLink lockedIconLink XP rarity { percent } } } } } }]]
local playerQuery=[[query playerProfileAchievementsByProductId($EpicAccountId: String!, $ProductId: String!) { PlayerProfile { playerProfile(epicAccountId: $EpicAccountId) { productAchievements(productId: $ProductId) { ... on PlayerProductAchievementsResponseSuccess { data { playerAchievements { playerAchievement { achievementName unlocked unlockDate } } } } } } } }]]
local function graph(token,account,query,variables)
  local body=json.encode({query=query,variables=variables})
  local res=epicRequest(graphUrl,token,account,'POST',body)
  local data=decode(res)
  if data and not data.errors then return data.data end
end
local function timestamp(value)
  if type(value)~='string'then return nil end
  local y,m,d,h,mi,s=value:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)')
  if not y then return nil end
  y,m,d,h,mi,s=tonumber(y),tonumber(m),tonumber(d),tonumber(h),tonumber(mi),tonumber(s)
  if m<3 then y=y-1;m=m+12 end
  return(365*y+math.floor(y/4)-math.floor(y/100)+math.floor(y/400)+math.floor((153*(m-3)+2)/5)+d-719469)*86400+h*3600+mi*60+s
end
function FindEpicAchievements(game,steamAccount)
  if type(game)~='table'or not validAccount(steamAccount)then return nil end
  local appid=string.format('%.0f',tonumber(game.appid) or 0)
  local entries=negatives()
  for _,shortcuts in pairs(entries) do
    if type(shortcuts)=='table' and shortcuts[appid] then return nil end
  end
  local token,s=state(steamAccount);if not token then return nil end
  local assets=assetsFor(steamAccount,token.accessToken,s);if not assets then return nil end
  local asset=matchAsset(assets,game)
  if not asset or type(asset.namespace)~='string'or asset.namespace==''then return nil end
  local gameKey=asset.namespace
  local pending='reset:'..appid
  if entries[pending] then
    entries[pending]=nil
    if entries[gameKey]==true then entries[gameKey]=nil end
    saveNegatives(entries)
  end
  if entries[gameKey] then
    rememberNegative(gameKey,appid)
    return nil
  end
  local schemaData=graph(token.accessToken,token.accountId,schemaQuery,{SandboxId=asset.namespace,Locale='pt-BR'})
  local schema=schemaData and schemaData.Achievement and schemaData.Achievement.productAchievementsRecordBySandbox
  if not schemaData then return nil end
  if type(schema)=='table' and type(schema.achievements)=='table' and next(schema.achievements)==nil then
    rememberNegative(gameKey,appid)
    return nil
  end
  if type(schema)~='table' or type(schema.achievements)~='table' then return nil end
  local items,unlocks={},{}
  for _,entry in ipairs(schema.achievements)do
    local a=entry and entry.achievement
    if type(a)=='table'and type(a.name)=='string'and a.name~=''then
      local pct=a.rarity and tonumber(a.rarity.percent)
      items[#items+1]={id=a.name,name=a.unlockedDisplayName or a.name,description=a.unlockedDescription or'',icon=a.unlockedIconLink,icon_locked=a.lockedIconLink,hidden=a.hidden==true,global_pct=pct}
    end
  end
  if #items==0 then return nil end
  local productId=schema.productId
  if type(productId)=='string'and productId~=''then
    local progress=graph(token.accessToken,token.accountId,playerQuery,{EpicAccountId=token.accountId,ProductId=productId})
    local profile=progress and progress.PlayerProfile and progress.PlayerProfile.playerProfile
    local pdata=profile and profile.productAchievements and profile.productAchievements.data
    for _,entry in ipairs(pdata and pdata.playerAchievements or{})do
      local a=entry and entry.playerAchievement
      if a and a.unlocked==true and a.achievementName then local when=timestamp(a.unlockDate);if when then unlocks[a.achievementName]=when end end
    end
  end
  return{appid=string.format('%.0f',tonumber(game.appid)or 0),source='epic',title=game.name or titleOf(asset),achievements=items,unlocks=unlocks}
end

-- BEGIN FRONTEND
local frontend = [==========[
  function EpicAchievementsSettings(){
    const React=window.SP_REACT,h=React.createElement;
    const account=String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
    const [connected,setConnected]=React.useState(false),[code,setCode]=React.useState(''),[busy,setBusy]=React.useState(false),[status,setStatus]=React.useState('');
    React.useEffect(()=>{let active=true;if(account)rpc('GetEpicSettings',{account}).then(data=>{if(active)setConnected(data?.connected===true);}).catch(()=>{if(active)setStatus('Could not load Epic connection status.');});return()=>{active=false;};},[account]);
    async function connect(){
      if(!code.trim()){try{window.open('https://www.epicgames.com/id/api/redirect?clientId=34a02cf8f4414e29b15921876da36f9a&responseType=code','_blank','noopener');setStatus('Sign in to Epic. Copy the JSON response from the page and paste it here, or copy just its authorizationCode value.');}catch{setStatus('Paste the Epic JSON response or its authorizationCode value, then click Connect Epic.');}return;}
      setBusy(true);setStatus('');try{const data=await rpc('ConnectEpic',{payload:JSON.stringify({account,code:code.trim()})});if(!data||data.error)throw Error(data?.error||'Could not connect Epic.');setConnected(data.connected===true);setCode('');setStatus('Epic account connected.');window.PhalkNonSteamLibrary?.refresh?.();}catch(e){setStatus(e.message||'Could not connect Epic.');}finally{setBusy(false);}
    }
    async function disconnect(){setBusy(true);try{await rpc('DisconnectEpic',{account});setConnected(false);setCode('');setStatus('Epic account disconnected.');window.PhalkNonSteamLibrary?.refresh?.();}catch(e){setStatus(e.message||'Could not disconnect Epic.');}finally{setBusy(false);}}
    const ui=useSettingsUI();
    return ui.section('Epic Games',ui.status('Status: '+(connected?'Connected':'Not Connected'),{style:{color:connected?'#65c466':'#e06c75'}}),ui.status('These credentials are also used by the Epic Games module to manage your Epic library and run games through Legendary.'),ui.status('Sign in to Epic, then paste the JSON shown on the page. You can also paste only its authorizationCode value.'),ui.text('Epic JSON or authorizationCode',code,setCode,{autoComplete:'off',placeholder:'Paste the JSON or authorizationCode'}),h('div',{style:formStyles.actions},ui.button(connected?'Reconnect Epic':'Connect Epic',{primary:true,disabled:!account||busy,onClick:connect}),connected?ui.button('Disconnect',{disabled:busy,onClick:disconnect}):null),ui.status(status,{role:'status','aria-live':'polite'}));
  }
]==========]
-- END FRONTEND

return true
