local utils=require('utils')
local fs=require('fs')
local json=require('json')
local config=require('phalk_config')

local tokenUrl='https://account-public-service-prod03.ol.epicgames.com/account/api/oauth/token'
local libraryUrl='https://library-service.live.use1a.on.epicgames.com/library/api/public/items?includeMetadata=true&includeTitles=true&includeCategories=games&platform=Windows'
local graphUrl='https://launcher.store.epicgames.com/graphql'
local basic='MzRhMDJjZjhmNDQxNGUyOWIxNTkyMTg3NmRhMzZmOWE6ZGFhZmJjY2M3Mzc3NDUwMzlkZmZlNTNkOTRmYzc2Y2Y='
local accountStates,assetCache,installedNameCache,epicPlaytimeCache={},{},{},{}
local storage=require('Storage')
local negativePath=storage.path('cache','epic','no-achievements.json')
local negativeAchievementCache
local function negatives()
  if negativeAchievementCache then return negativeAchievementCache end
  negativeAchievementCache={}
  local file=negativePath
  if not fs.is_file(file) then return negativeAchievementCache end
  local raw=utils.read_file(file)
  if type(raw)~='string' or not raw:match('^%s*{.*}%s*$') then return negativeAchievementCache end
  local ok,data=pcall(json.decode,raw)
  if ok and type(data)=='table' then negativeAchievementCache=data end
  return negativeAchievementCache
end
local function saveNegatives(entries)
  if not storage.writeJson(negativePath,entries) then
    return false
  end
  negativeAchievementCache=entries
  return true
end

local function rememberNegative(namespace,appid)
  local entries=negatives()
  local shortcuts=entries[namespace]
  if type(shortcuts)~='table' then shortcuts={} end
  shortcuts[appid]=os.time()
  entries[namespace]=shortcuts
  saveNegatives(entries)
end

function ResetEpicAchievementSearch(appid,account)
  if accountStates[account] then accountStates[account].achievementSchemas=nil end
  if type(account)=='string' and account:match('^%d+$') then assetCache[account]=nil end
  local entries,updated=negatives(),{}
  local changed=false
  for namespace,shortcuts in pairs(entries) do
    if type(shortcuts)=='table' and not shortcuts[appid] then
      updated[namespace]=shortcuts
    else
      changed=true
    end
  end
  if not changed then return true end
  return saveNegatives(updated)
end

local validAccount = config.validAccount
local read, save = config.accountFiles('epic')
local formEncode, decode = config.encode, config.decodeResponse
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
  if not s or s.refreshToken~=c.refreshToken then s={refreshToken=c.refreshToken};accountStates[account]=s end
  if type(c.accessToken)~='string'or c.accessToken==''or os.time()>=(tonumber(c.accessExpires)or 0)then
    if type(c.refreshToken)~='string'or c.refreshToken==''or os.time()>=(tonumber(c.refreshExpires)or 0)then return nil end
    local result=tokenPost('grant_type=refresh_token&refresh_token='..formEncode(c.refreshToken)..'&token_type=eg1')
    if not result or not applyToken(account,result)then return nil end
    c=read(account);s.refreshToken=c.refreshToken;assetCache[account]=nil
  end
  s.accountId=c.accountId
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
    local res=epicRequest(url,token,s.accountId)
    local data=decode(res);if not data then return nil end
    for _,item in ipairs(data.records or{})do items[#items+1]=item end
    local cursor=data.responseMetadata and data.responseMetadata.nextCursor
    if type(cursor)~='string'or cursor==''then break end
    url=libraryUrl..'&cursor='..formEncode(cursor)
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
  local provider,name=config.storeShortcut(game)
  if provider=='epic' then return name end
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
      local metadata=type(item.metadata)=='table' and item.metadata or {}
      local name=item.appName or metadata.appName or metadata.app_name
      if type(name)=='string' and name:lower()==appName:lower()then
        if found and found.namespace~=item.namespace then return nil end
        found=item
      end
    end
    if found then return found end
    if config.storeShortcut(game)=='epic' then return nil end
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
function GetEpicAcquisitionDate(game,steamAccount)
  local provider,name=config.storeShortcut(game)
  if provider~='epic' then return end
  local cached=assetCache[steamAccount]
  local items=cached and cached.items
  if not items then return end
  local shared=require('phalk_store')
  for _,record in ipairs(items) do
    local metadata=type(record.metadata)=='table' and record.metadata or {}
    if (record.appName or metadata.appName or metadata.app_name)==name then
      return shared.acquisitionDate(record) or shared.acquisitionDate(metadata)
    end
  end
end

function GetEpicPlaytime(game,steamAccount)
  if type(game)~='table'or not validAccount(steamAccount)or config.storeShortcut(game)=='gog' then return nil end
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
    local url='https://library-service.live.use1a.on.epicgames.com/library/api/public/playtime/account/'..formEncode(token.accountId)..'/all'
    local response=epicRequest(url,token.accessToken,token.accountId)
    if not response or tonumber(response.status)~=200 or type(response.body)~='string'or #response.body>12*1024*1024 then return nil end
    local ok,data=pcall(json.decode,response.body);if not ok or type(data)~='table'then return nil end
    local records=type(data.records)=='table'and data.records or type(data.items)=='table'and data.items or data
    totals={}
    for _,record in ipairs(records)do
      if type(record)=='table'and type(record.artifactId)=='string'then
        local seconds=tonumber(record.totalTime)
        if seconds and seconds>0 then
          local firstPlayed=record.firstPlayed or record.firstPlayedAt or record.first_played or record.first_played_at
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
            if not previous.firstPlayed then previous.firstPlayed=firstPlayed end
          else totals[record.artifactId]={seconds=seconds,lastPlayed=lastPlayed,firstPlayed=firstPlayed} end
        end
      end
    end
    epicPlaytimeCache[steamAccount]={token=token.accessToken,at=now,totals=totals}
  end
  local record=totals[appName]
  if not record then for id,value in pairs(totals)do if id:lower()==appName:lower()then record=value;break end end end
  if type(record)=='number' then return math.floor(record/60) end
  return math.floor(((record and record.seconds)or 0)/60),record and record.lastPlayed or nil,record and record.firstPlayed or nil
end
local schemaQuery=[[query Achievement($SandboxId: String!, $Locale: String!) { Achievement { productAchievementsRecordBySandbox(sandboxId: $SandboxId, locale: $Locale) { productId achievements { achievement { name hidden unlockedDisplayName unlockedDescription unlockedIconLink lockedIconLink XP rarity { percent } } } } } }]]
local playerQuery=[[query playerProfileAchievementsByProductId($EpicAccountId: String!, $ProductId: String!) { PlayerProfile { playerProfile(epicAccountId: $EpicAccountId) { productAchievements(productId: $ProductId) { ... on PlayerProductAchievementsResponseSuccess { data { playerAchievements { playerAchievement { achievementName unlocked unlockDate } } } } } } } }]]
local function graph(token,account,query,variables,session)
  if os.time()<(session.achievementRetryAt or 0) then return nil end
  local body=json.encode({query=query,variables=variables})
  local res=epicRequest(graphUrl,token,account,'POST',body)
  if res and tonumber(res.status)==429 then
    local headers=type(res.headers)=='table' and res.headers or {}
    local wait=math.max(60,tonumber(headers['retry-after'] or headers['Retry-After']) or 0)
    session.achievementRetryAt=os.time()+wait
    config.log('Epic achievements: HTTP 429; retry after '..wait..'s')
    return nil
  end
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
function FindEpicAchievements(game,steamAccount,running)
  if type(game)~='table'or not validAccount(steamAccount)then return nil end
  local appid=string.format('%.0f',tonumber(game.appid) or 0)
  local entries=negatives()
  local token,s=state(steamAccount);if not token then return nil end
  local assets=assetsFor(steamAccount,token.accessToken,s);if not assets then return nil end
  local asset=matchAsset(assets,game)
  if not asset or type(asset.namespace)~='string'or asset.namespace==''then return nil end
  local gameKey=asset.namespace
  local negative=type(entries[gameKey])=='table' and entries[gameKey][appid]
  if type(negative)=='number' and os.time()-negative<86400 then return nil end
  local function fetchSchema(locale)
    local data=graph(token.accessToken,token.accountId,schemaQuery,{SandboxId=asset.namespace,Locale=locale},s)
    return data,data and data.Achievement and data.Achievement.productAchievementsRecordBySandbox
  end
  local _,locale=require('phalk_language')(game.language)
  s.achievementSchemas=s.achievementSchemas or {}
  local cached=s.achievementSchemas[gameKey]
  local schemaData,schema
  if running and cached and cached.locale==locale and os.time()-cached.at<3600 then
    schemaData,schema=true,cached.schema
  else
    schemaData,schema=fetchSchema(locale)
  end
  if locale~='en-US' and (type(schema)~='table' or type(schema.achievements)~='table' or not next(schema.achievements)) then
    schemaData,schema=fetchSchema('en-US')
  end
  if not schemaData then return nil end
  if type(schema)=='table' and type(schema.achievements)=='table' and next(schema.achievements)==nil then
    rememberNegative(gameKey,appid)
    return nil
  end
  if type(schema)~='table' or type(schema.achievements)~='table' then return nil end
  if schemaData~=true then s.achievementSchemas[gameKey]={at=os.time(),locale=locale,schema=schema} end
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
    local progress=graph(token.accessToken,token.accountId,playerQuery,{EpicAccountId=token.accountId,ProductId=productId},s)
    local profile=progress and progress.PlayerProfile and progress.PlayerProfile.playerProfile
    local pdata=profile and profile.productAchievements and profile.productAchievements.data
    if type(pdata)~='table' or type(pdata.playerAchievements)~='table' then return nil end
    for _,entry in ipairs(pdata.playerAchievements)do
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
    return ui.section('Epic Games Account',
      ui.accountInfo('Connect your Epic Games account to sync achievements and manage your game library.',connected,
        'Sign in to Epic Games and paste the JSON response or just the authorizationCode value.'),
      ui.text('Epic JSON or authorizationCode',code,setCode,{autoComplete:'off',placeholder:'Paste JSON or code'}),
      h('div',{style:formStyles.actions},ui.button(connected?'Reconnect Epic':'Connect Epic',{primary:true,disabled:!account||busy,onClick:connect}),connected?ui.button('Disconnect',{disabled:busy,onClick:disconnect}):null),
      status?ui.status(status,{role:'status','aria-live':'polite'}):null);
  }
]==========]
-- END FRONTEND

return true
