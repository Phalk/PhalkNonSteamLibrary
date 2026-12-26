local fs,utils,json=require('fs'),require('utils'),require('json')
local config=require('phalk_config')
local M={}

local clientId='46899977096215655'
local clientSecret='9d85c43b1482497dbbce61f6e4aa173a433796eeae2ca8c5f6129f2dc4de46d9'
local redirectUri='https://embed.gog.com/on_login_success?origin=client'
local loginUrl='https://auth.gog.com/auth?client_id='..clientId..'&redirect_uri=https%3A%2F%2Fembed.gog.com%2Fon_login_success%3Forigin%3Dclient&response_type=code&layout=galaxy'
local tokenUrl='https://auth.gog.com/token'
local clientUrl='https://www.gogdb.org/data/products/%s/product.json'
local achievementUrl='https://gameplay.gog.com/clients/%s/users/%s/achievements?locale=pt-BR'
local accountStates,clientCache,negativeCache={},{},nil

local function validAccount(value)return type(value)=='string'and value:match('^%d+$')and #value<=20 end
local function path(account)return config.path('gog-'..account..'.json')end
local function read(account)
  if not validAccount(account)then return{}end
  local raw=utils.read_file(path(account))
  if type(raw)=='string'and raw:match('^%s*{.*}%s*$')then local ok,data=pcall(json.decode,raw);if ok and type(data)=='table'then return data end end
  return{}
end
local function save(account,data)
  if not validAccount(account)then return false end
  if not fs.is_directory(config.dir)then fs.create_directories(config.dir)end
  return utils.write_file(path(account),json.encode(data))==true
end
local function encode(value)
  return(tostring(value or''):gsub('([^%w%-%_%.%~])',function(c)return string.format('%%%02X',c:byte())end))
end
local function request(method,url,body,headers)
  local ok,http=pcall(require,'http');if not ok then return nil end
  local opts={method=method,timeout=15,headers=headers or{Accept='application/json',['User-Agent']='PhalkNonSteamLibrary'}}
  if body then opts.data=body end
  local good,res=pcall(http.request,url,opts)
  if not good or type(res)~='table'then return nil end
  return res
end
local function decode(res)
  if not res or tonumber(res.status)~=200 or type(res.body)~='string'or #res.body>12*1024*1024 or not res.body:match('^%s*{.*}%s*$')then return nil end
  local ok,data=pcall(json.decode,res.body);if ok and type(data)=='table'then return data end
end
local function tokenRequest(params)
  local query={
    'client_id='..clientId,'client_secret='..clientSecret,
    'grant_type='..encode(params.grant_type),
  }
  if params.code then query[#query+1]='redirect_uri='..encode(redirectUri);query[#query+1]='code='..encode(params.code) end
  if params.refresh_token then query[#query+1]='refresh_token='..encode(params.refresh_token);query[#query+1]='without_new_session=1' end
  return decode(request('GET',tokenUrl..'?'..table.concat(query,'&'),nil,{Accept='application/json',['User-Agent']='PhalkNonSteamLibrary'}))
end
local function applyToken(account,payload,old)
  if type(payload)~='table'or type(payload.access_token)~='string'or payload.access_token==''then return false end
  local userId=tostring(payload.user_id or'');if not userId:match('^%d+$')then return false end
  local expires=tonumber(payload.expires_in)or 3600
  local data={userId=userId,accessToken=payload.access_token,refreshToken=payload.refresh_token or(old and old.refreshToken),accessExpires=os.time()+math.max(60,expires-60)}
  if type(data.refreshToken)~='string'or data.refreshToken==''then return false end
  data.refreshExpires=os.time()+(tonumber(payload.refresh_expires)or 0)
  if data.refreshExpires<=os.time()then data.refreshExpires=os.time()+30*86400 end
  if not save(account,data)then return false end
  accountStates[account]=nil
  return true
end

function GetGOGSettings(account)
  local c=read(account)
  return json.encode({connected=type(c.refreshToken)=='string'and c.refreshToken~='',accountId=c.userId or'',loginUrl=loginUrl})
end
function ConnectGOG(payload)
  local ok,req=pcall(json.decode,payload or'');if not ok or type(req)~='table'or not validAccount(req.account)then return '{"error":"Invalid Steam account."}'end
  local code=type(req.code)=='string'and req.code:match('^%s*(.-)%s*$')or''
  code=code:match('[?&]code=([^&]+)')or code
  code=code:gsub('%%+',' '):gsub('%%(%x%x)',function(hex)return string.char(tonumber(hex,16))end)
  if code==''or #code>4096 then return '{"error":"Paste the authorization code shown by GOG."}'end
  local tokens=tokenRequest({grant_type='authorization_code',code=code})
  if not tokens or not applyToken(req.account,tokens)then return '{"error":"GOG could not authorize this code. Try connecting again."}'end
  clientCache[req.account]=nil;negativeCache=nil
  if InvalidateAchievementSourceDiscovery then InvalidateAchievementSourceDiscovery(req.account) end
  return GetGOGSettings(req.account)
end
function DisconnectGOG(account)
  if not validAccount(account)then return '{"error":"Invalid Steam account."}'end
  save(account,{});accountStates[account]=nil;clientCache[account]=nil;negativeCache=nil
  if InvalidateAchievementSourceDiscovery then InvalidateAchievementSourceDiscovery(account) end
  return GetGOGSettings(account)
end

local function state(account)
  local c=read(account);local s=accountStates[account]
  if not s or s.refreshToken~=c.refreshToken then s={refreshToken=c.refreshToken};accountStates[account]=s end
  if type(c.accessToken)~='string'or c.accessToken==''or os.time()>=(tonumber(c.accessExpires)or 0)then
    if type(c.refreshToken)~='string'or c.refreshToken==''or os.time()>=(tonumber(c.refreshExpires)or 0)then return nil end
    local result=tokenRequest({grant_type='refresh_token',refresh_token=c.refreshToken})
    if not result or not applyToken(account,result,c)then return nil end
    c=read(account);s.refreshToken=c.refreshToken;clientCache[account]=nil
  end
  return c,s
end
local function forceRefresh(account)
  local c=read(account)
  if type(c.refreshToken)~='string'or c.refreshToken==''then return nil end
  local result=tokenRequest({grant_type='refresh_token',refresh_token=c.refreshToken})
  if not result or not applyToken(account,result,c)then return nil end
  return read(account)
end
local function getClientId(productId)
  local cached=clientCache[productId]
  if cached and os.time()-cached.at<86400 then return cached.id,cached.confirmed end
  local res=request('GET',string.format(clientUrl,encode(productId)),nil,{Accept='application/json',['User-Agent']='PhalkNonSteamLibrary'})
  local data=decode(res)
  local id=data and(data.client_id or data.clientId or data.clientID)
  if id~=nil then id=tostring(id)end
  local confirmed=type(id)=='string'and id:match('^%d+$')~=nil
  if not confirmed then id=productId end
  clientCache[productId]={at=os.time(),id=id,confirmed=confirmed}
  return id,confirmed
end
local function titleFromJson(path)
  local raw=utils.read_file(path);if type(raw)~='string'then return nil end
  local ok,data=pcall(json.decode,raw);if ok and type(data)=='table'then return data.gameId or data.game_id end
end
local function product(game)
  local launch=tostring(game.launch_options or'')
  local id=launch:match('[?&]appName=(%d+)')or launch:match('goggalaxy://opengameview/(%d+)')or launch:match('goggalaxy://launch/(%d+)')or launch:match('/gameId=(%d+)')
  if id then return id end
  local path=tostring(game.start_dir or''):gsub('"',''):gsub('\\','/'):gsub('/+$','')
  for _=1,4 do
    local base=(path:match('([^/]+)$')or''):lower()
    if path==''or path:match('^%a:/*$')or({games=true,jogos=true,common=true,steam=true,['program files']=true,['program files (x86)']=true})[base]or not fs.is_directory(path)then break end
    local ok,files=pcall(fs.list,path);local found
    if ok and type(files)=='table'then for _,file in ipairs(files)do
      local value=tostring(file.name or''):lower():match('^goggame%-(%d+)%.info$')
      if value then if found and found~=value then return nil end;found=value end
    end end
    if found then return found end
    path=path:match('^(.*)/[^/]+$')or''
  end
end
local function timestamp(value)
  if type(value)~='string'then return nil end
  local y,m,d,h,mi,s=value:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
  if not y then return nil end
  y,m,d,h,mi,s=tonumber(y),tonumber(m),tonumber(d),tonumber(h),tonumber(mi),tonumber(s)
  if m<3 then y=y-1;m=m+12 end
  return(365*y+math.floor(y/4)-math.floor(y/100)+math.floor(y/400)+math.floor((153*(m-3)+2)/5)+d-719469)*86400+h*3600+mi*60+s
end
local function negatives()
  if negativeCache then return negativeCache end
  negativeCache={}
  local file=config.path('gog-no-achievements.json')
  if not fs.is_file(file)then return negativeCache end
  local raw=utils.read_file(file);if type(raw)~='string'then return negativeCache end
  local ok,data=pcall(json.decode,raw);if ok and type(data)=='table'then negativeCache=data end
  return negativeCache
end
local function rememberNegative(user,productId)
  local data=negatives();if type(data[user])~='table'then data[user]={}end
  data[user][productId]=true
  if not fs.is_directory(config.dir)then fs.create_directories(config.dir)end
  utils.write_file(config.path('gog-no-achievements.json'),json.encode(data))
end
function ResetGOGAchievementSearch(appid,game)
  local data,changed=negatives(),false
  for user,items in pairs(data)do
    if type(items)=='table'and items[appid]then items[appid]=nil;changed=true;if not next(items)then data[user]=nil end end
  end
  if type(game)=='table' then local productId=product(game);if productId then clientCache[productId]=nil end end
  if changed then if not fs.is_directory(config.dir)then fs.create_directories(config.dir)end;return utils.write_file(config.path('gog-no-achievements.json'),json.encode(data))==true end
  return true
end

function FindGOGAchievements(game,steamAccount)
  if type(game)~='table'or not validAccount(steamAccount)then return nil end
  local productId=product(game);if not productId then return nil end
  local token=state(steamAccount);if not token then return nil end
  local user=token.userId;local appid=string.format('%.0f',tonumber(game.appid)or 0);local cached=negatives()[user]
  if type(cached)=='table'and cached[appid]then return nil end
  local client,confirmedClientId=getClientId(productId)
  local url=string.format(achievementUrl,encode(client),encode(user))
  local headers={Accept='application/json',['Accept-Language']='pt-BR',Authorization='Bearer '..token.accessToken,['User-Agent']='PhalkNonSteamLibrary'}
  local res=request('GET',url,nil,headers)
  if not res then return nil end
  local status=tonumber(res.status)
  if status==401 or status==403 then
    token=forceRefresh(steamAccount);if not token then return nil end
    headers.Authorization='Bearer '..token.accessToken
    res=request('GET',url,nil,headers);status=res and tonumber(res.status)
  end
  if status==404 then if confirmedClientId then rememberNegative(user,appid)end;return nil end
  local data=decode(res);if not data then return nil end
  local source=type(data.items)=='table'and data.items or type(data.achievements)=='table'and data.achievements or{}
  if #source==0 then rememberNegative(user,appid);return nil end
  local items,unlocks,seen={},{},{}
  for _,a in ipairs(source)do
    if type(a)=='table'then
      local id=tostring(a.achievement_key or a.achievement_id or a.id or'')
      local name=a.name or a.title or a.achievement_name or id
      if id~=''and type(name)=='string'and name~=''and not seen[id]then
        seen[id]=true
        local rarity=a.rarity or a.rarity_percent or a.global_pct
        if type(rarity)=='table'then rarity=rarity.percent end
        items[#items+1]={id=id,name=name,description=a.description or'',icon=a.image_url_unlocked or a.imageUrlUnlocked or a.imageUnlockedUrl or a.icon,icon_locked=a.image_url_locked or a.imageUrlLocked or a.imageLockedUrl,hidden=a.visible==false or a.isVisible==false,global_pct=tonumber(rarity)}
        local unlockedAt=timestamp(a.date_unlocked or a.unlock_time or a.unlockTime)
        if unlockedAt then unlocks[id]=unlockedAt end
      end
    end
  end
  if #items==0 then rememberNegative(user,appid);return nil end
  table.sort(items,function(a,b)return a.id<b.id end)
  return{appid=string.format('%.0f',tonumber(game.appid)or 0),source='gog',key=productId,title=game.name,achievements=items,unlocks=unlocks}
end

function GetGOGPlaytime(game,steamAccount)
  if type(game)~='table'or not validAccount(steamAccount)then return nil end
  local productId=product(game);if not productId then return nil end
  local token=state(steamAccount);if not token then return nil end
  local url='https://gameplay.gog.com/games/'..encode(productId)..'/users/'..encode(token.userId)..'/sessions'
  local headers={Accept='application/json',Authorization='Bearer '..token.accessToken,['User-Agent']='PhalkNonSteamLibrary'}
  local response=request('GET',url,nil,headers)
  local status=response and tonumber(response.status)
  if status==401 or status==403 then
    token=forceRefresh(steamAccount);if not token then return nil end
    headers.Authorization='Bearer '..token.accessToken
    response=request('GET',url,nil,headers)
  end
  local data=decode(response);local minutes=data and tonumber(data.time_sum)
  if not minutes or minutes<0 or minutes>2147483647 then return nil end
  local lastPlayed
  local sessions=data and (data.items or data.sessions or data.records)
  if type(sessions)=='table' then
    for _,session in ipairs(sessions) do
      if type(session)=='table' then
        local raw=session.session_date or session.started_at or session.startedAt or session.start_time or session.startTime or session.date
        local stamp=tonumber(raw)
        if not stamp and type(raw)=='string' then
          local y,m,d,h,mi,s=raw:match('^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)')
          if y then
            local ok,value=pcall(os.time,{year=tonumber(y),month=tonumber(m),day=tonumber(d),hour=tonumber(h),min=tonumber(mi),sec=tonumber(s),isdst=false})
            if ok then stamp=value end
          end
        end
        if stamp and stamp>0 then
          if stamp>100000000000 then stamp=math.floor(stamp/1000) end
          if stamp> (lastPlayed or 0) then lastPlayed=math.floor(stamp) end
        end
      end
    end
  end
  return math.floor(minutes),lastPlayed
end

-- BEGIN FRONTEND
local frontend = [==========[
  function GOGAchievementsSettings(){
    const React=window.SP_REACT,h=React.createElement;
    const account=String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
    const [connected,setConnected]=React.useState(false),[code,setCode]=React.useState(''),[busy,setBusy]=React.useState(false),[status,setStatus]=React.useState('');
    React.useEffect(()=>{let active=true;if(account)rpc('GetGOGSettings',{account}).then(data=>{if(active)setConnected(data?.connected===true);}).catch(()=>{if(active)setStatus('Could not load GOG connection status.');});return()=>{active=false;};},[account]);
    async function connect(){
      if(!code.trim()){try{window.open('https://auth.gog.com/auth?client_id=46899977096215655&redirect_uri=https%3A%2F%2Fembed.gog.com%2Fon_login_success%3Forigin%3Dclient&response_type=code&layout=galaxy','_blank','noopener');setStatus('Sign in to GOG, then copy the full URL from the return page in your address bar and paste it here.');}catch{setStatus('Paste the full GOG return URL and click Connect GOG.');}return;}
      setBusy(true);setStatus('');try{const data=await rpc('ConnectGOG',{payload:JSON.stringify({account,code:code.trim()})});if(!data||data.error)throw Error(data?.error||'Could not connect GOG.');setConnected(data.connected===true);setCode('');setStatus('GOG account connected.');window.PhalkNonSteamLibrary?.refresh?.();}catch(e){setStatus(e.message||'Could not connect GOG.');}finally{setBusy(false);}
    }
    async function disconnect(){setBusy(true);try{await rpc('DisconnectGOG',{account});setConnected(false);setCode('');setStatus('GOG account disconnected.');window.PhalkNonSteamLibrary?.refresh?.();}catch(e){setStatus(e.message||'Could not disconnect GOG.');}finally{setBusy(false);}}
    const ui=useSettingsUI();
    return ui.section('GOG Achievements',ui.status('Status: '+(connected?'Connected':'Not Connected'),{style:{color:connected?'#65c466':'#e06c75'}}),ui.status('These credentials are used by this plugin to read achievements from your GOG account.'),ui.status('Sign in to GOG, then copy the full return URL from your browser address bar and paste it below.'),ui.text('GOG return URL',code,setCode,{autoComplete:'off',placeholder:'Paste the full URL from your address bar'}),h('div',{style:formStyles.actions},ui.button(connected?'Reconnect GOG':'Connect GOG',{primary:true,disabled:!account||busy,onClick:connect}),connected?ui.button('Disconnect',{disabled:busy,onClick:disconnect}):null),ui.status(status,{role:'status','aria-live':'polite'}));
  }
]==========]
-- END FRONTEND

return true
