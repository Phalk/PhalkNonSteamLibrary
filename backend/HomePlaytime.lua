local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')

local function findNamedBlock(data,name)
  local escaped=name=='Apps' and '[Aa][Pp][Pp][Ss]' or name:gsub('([^%w])','%%%1')
  local keyStart=data:find('"'..escaped..'"%s*{')
  if not keyStart then return nil end
  local open=data:find('{',keyStart,true)
  local start,finish=data:find('%b{}',open)
  if not start then return nil end
  return start,finish,data:sub(start,finish)
end

local function findAppsBlock(data)
  local offset,container=0,data
  local rootStart,_,root=findNamedBlock(data,'UserLocalConfigStore')
  if root then offset=rootStart-1;container=root end
  for _,name in ipairs({'Software','Valve','Steam','Apps'}) do
    local start,finish,block=findNamedBlock(container,name)
    if not start then return nil end
    offset=offset+start-1
    container=block
  end
  return offset+1,offset+#container,container
end

local function findPlaytimeBlock(data,key)
  local appsStart,_,appsBlock=findAppsBlock(data)
  if not appsStart then return nil end
  local escaped=key:gsub('([^%w])','%%%1')
  local start=appsBlock:find('"'..escaped..'"%s*(%b{})')
  if not start then return nil end
  local open=appsBlock:find('{',start,true)
  local _,blockFinish=appsBlock:find('%b{}',open)
  return appsStart+open-1,appsStart+blockFinish-1,appsBlock:sub(open,blockFinish)
end

function ReadPlaytimes(account)
  if type(account)~='string' or not account:match('^%d+$') then return '{}' end
  local text=utils.read_file(fs.join(millennium.steam_path(),'userdata',account,'config','localconfig.vdf'))
  if not text then return 'null' end
  local _,_,apps=findAppsBlock(text)
  if not apps then return '{}' end
  local times={}
  for id,block in apps:gmatch('"(%-%d+)"%s*(%b{})') do
    local total=tonumber(block:match('"Playtime"%s*"(%d+)"'))
    if total and total>0 then times[id]={total,tonumber(block:match('"Playtime2wks"%s*"(%d+)"')) or 0,
      tonumber(block:match('"LastPlayed"%s*"(%d+)"')) or 0} end
  end
  if not next(times) then return '{}' end
  return json.encode(times)
end

local function playtimePath(account)
  if type(account)~='string' or not account:match('^%d+$') then return nil end
  return fs.join(millennium.steam_path(),'userdata',account,'config','localconfig.vdf')
end

local function shortcutKey(appid)
  local id=tonumber(appid)
  if not id or id<0x80000000 or id>=0x100000000 or id%1~=0 then return nil end
  return tostring(id-0x100000000)
end

local function updateVdfValue(block,key,value)
  local escaped=key:gsub('([^%w])','%%%1')
  local pattern='("'..escaped..'"%s+")%d+("%s*)'
  local updated,count=block:gsub(pattern,function(before,after)return before..value..after end,1)
  if count>0 then return updated end
  local newline=block:find('\r\n',1,true) and '\r\n' or '\n'
  local indent=block:match('\n([ \t]*)"[^\n]-"%s+"') or '\t\t\t'
  local pos=block:match('()[ \t]*}$')
  if not pos then return nil end
  local prefix=block:sub(1,pos-1)
  if prefix:sub(-1)~='\n' then prefix=prefix..newline end
  return prefix..indent..'"'..key..'"\t\t"'..value..'"'..newline..block:sub(pos)
end

local function addPlaytimeBlock(data,key,values)
  local start,finish,appsBlock=findAppsBlock(data)
  if not start then return nil end
  local newline=data:find('\r\n',1,true)and'\r\n'or'\n'
  local before=data:sub(1,start-1)
  local lineStart=before:match('.*()\n')or 0
  local parentIndent=before:sub(lineStart+1):match('^[ \t]*')or''
  local itemIndent=parentIndent..'\t'
  local fieldIndent=itemIndent..'\t'
  local closeIndent=appsBlock:match('\n([ \t]*)}$')or parentIndent
  local fields={}
  for _,name in ipairs({'LastPlayed','Playtime','Playtime2wks'})do
    if values[name] then fields[#fields+1]=fieldIndent..'"'..name..'"\t\t"'..tostring(values[name])..'"' end
  end
  local entry=newline..itemIndent..'"'..key..'"'..newline..itemIndent..'{'..newline..table.concat(fields,newline)..newline..itemIndent..'}'
  local updatedApps=appsBlock:sub(1,-2)..entry..newline..closeIndent..'}'
  return data:sub(1,start-1)..updatedApps..data:sub(finish+1)
end

function GetPlaytimeOverride(account,appid)
  local key=shortcutKey(appid);local path=playtimePath(account)
  if not key or not path then return '{"error":"Invalid account or shortcut AppID."}' end
  local data=utils.read_file(path)
  if not data then return '{"error":"Could not read localconfig.vdf."}' end
  local _,_,block=findPlaytimeBlock(data,key)
  local lastPlayed=0
  local entries=require('shortcuts').parse(fs.join(millennium.steam_path(),'userdata',account,'config','shortcuts.vdf')) or {}
  if block then lastPlayed=tonumber(block:match('"LastPlayed"%s*"(%d+)"')) or 0 end
  if lastPlayed==0 then for _,entry in ipairs(entries) do if tonumber(entry.appid)==tonumber(appid) then lastPlayed=tonumber(entry.last_play_time) or 0;break end end end
  if not block then return json.encode({minutes=0,recent=0,last_played=lastPlayed}) end
  return json.encode({minutes=tonumber(block:match('"Playtime"%s*"(%d+)"')) or 0,
    recent=tonumber(block:match('"Playtime2wks"%s*"(%d+)"')) or 0,
    last_played=lastPlayed})
end

function OpenPlaytimeEditor(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or not playtimePath(req.account) or not shortcutKey(req.appid) then
    return '{"error":"Invalid account or shortcut AppID."}'
  end
  local python
  for _,path in ipairs({(os.getenv('SystemRoot') or 'C:\\Windows')..'\\pyw.exe',
      (os.getenv('LOCALAPPDATA') or '')..'\\Programs\\Python\\Launcher\\pyw.exe'}) do
    local file=io.open(path,'rb')
    if file then file:close();python=path;break end
  end
  if not python then return '{"error":"Python was not found. Install it from python.org."}' end
  local steam=millennium.steam_path()
  local script=fs.join(steam,'millennium','plugins','PhalkNonSteamLibrary','backend','edit_playtime.py')
  -- Steam kills its child processes on exit, so let Explorer start the editor.
  local storage=require('Storage')
  local directory=storage.path('temp','editor')
  if not storage.ensureDirectory(directory) then return '{"error":"Could not prepare the editor."}' end
  local launcher=storage.path('temp','editor','edit_play_times.pyw')
  local args=json.encode({script,steam,req.account,string.format('%.0f',tonumber(req.appid)),
    tostring(req.name or req.appid)}):gsub('\\/','/')
  local written,why=storage.writeFile(launcher,'import runpy, sys\nsys.argv = '..args..
    '\nrunpy.run_path(sys.argv[0], run_name="__main__")\n')
  if not written then return json.encode({error=tostring(why)}) end
  local process=require('phalk_process')
  local explorer=(os.getenv('SystemRoot') or 'C:\\Windows')..'\\explorer.exe'
  local handle,err=process.spawn(explorer,{(launcher:gsub('/','\\'))},process.capture('playtime','editor'))
  if not handle then return json.encode({error=err}) end
  process.detach(handle)
  return '{"ok":true}'
end

function SavePlaytimeOverride(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' then return '{"error":"Invalid playtime values."}' end
  local key=shortcutKey(req.appid);local path=playtimePath(req.account)
  if not key or not path then return '{"error":"Invalid account or shortcut AppID."}' end
  local values={Playtime=req.minutes,Playtime2wks=req.recent,LastPlayed=req.last_played}
  local fields=req.increaseOnly==true and {'Playtime','LastPlayed'} or {'Playtime','Playtime2wks','LastPlayed'}
  for _,name in ipairs(fields) do
    local n=values[name]
    if n~=nil and (type(n)~='number' or n<0 or n%1~=0 or n>2147483647) then return '{"error":"Playtime values must be whole numbers between 0 and 2147483647."}' end
  end
  if req.increaseOnly==true then values={Playtime=req.minutes,LastPlayed=req.last_played} end

  local data=utils.read_file(path)
  if not data then return '{"error":"Could not read localconfig.vdf."}' end
  local start,finish,block=findPlaytimeBlock(data,key)
  local currentMinutes=block and tonumber(block:match('"Playtime"%s*"(%d+)"')) or 0
  local currentLast=block and tonumber(block:match('"LastPlayed"%s*"(%d+)"')) or 0
  if currentLast==0 then
    local entries=require('shortcuts').parse(fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')) or {}
    for _,entry in ipairs(entries) do
      if tonumber(entry.appid)==tonumber(req.appid) then currentLast=tonumber(entry.last_play_time) or 0;break end
    end
  end
  if req.increaseOnly==true then
    local requestedMinutes=tonumber(req.minutes)
    if requestedMinutes and requestedMinutes>currentMinutes then values.Playtime=requestedMinutes else values.Playtime=nil end
    local requestedLast=tonumber(req.last_played)
    if requestedLast and requestedLast>currentLast then values.LastPlayed=requestedLast else values.LastPlayed=nil end
    if not values.Playtime and not values.LastPlayed then return json.encode({ok=true,minutes=currentMinutes,last_played=currentLast}) end
  end
  local updated
  if block then
    local prefix=data:sub(1,finish-#block)
    for name,value in pairs(values) do
      block=updateVdfValue(block,name,tostring(value))
      if not block then return '{"error":"Could not update the shortcut playtime entry."}' end
    end
    updated=prefix..block..data:sub(finish+1)
  else
    updated=addPlaytimeBlock(data,key,values)
    if not updated then return '{"error":"Could not find Steam local playtime data."}' end
  end
  if updated==data then return '{"ok":true}' end
  local saved,why=require('Storage').writeFile(path,updated,data)
  if not saved then return json.encode({error='Could not update Steam playtime: '..tostring(why)}) end
  local persisted=utils.read_file(path)
  local persistedBlock
  if persisted then local _,_,block=findPlaytimeBlock(persisted,key);persistedBlock=block end
  if not persistedBlock then return '{"error":"Steam did not retain the shortcut playtime entry in localconfig.vdf."}' end
  for name,value in pairs(values) do
    if tonumber(persistedBlock:match('"'..name..'"%s*"(%d+)"'))~=tonumber(value) then
      return '{"error":"Steam did not retain the '..name..' value in localconfig.vdf."}'
    end
  end
  return json.encode({ok=true,minutes=tonumber(values.Playtime) or currentMinutes,last_played=tonumber(values.LastPlayed) or currentLast})
end


local function gameTimeRequest(payload)
  local ok,req=pcall(json.decode,payload or '')
  if not ok or type(req)~='table' or not require('Storage').validAccount(req.account)
      or not shortcutKey(req.appid) then return nil end
  return req,string.format('%.0f',tonumber(req.appid))
end

local function validGameTime(value)
  return type(value)=='number' and value>0 and value<=4294967295 and value%1==0
end

function GetGameTime(payload)
  local req,key=gameTimeRequest(payload)
  if not req then return '{"error":"Invalid game time request."}' end
  local storage=require('Storage')
  local entries,err=storage.readUserDocument(req.account,'game-time')
  if not entries then return json.encode({error=err}) end
  if entries[key] then return json.encode({saved=entries[key]}) end
  local result={new=true}
  local path=fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')
  for _,game in ipairs(require('shortcuts').parse(path) or {}) do
    if game.appid==tonumber(req.appid) then
      result.steamAdded=game.added_at
      result.steamFirst=game.first_played
      local provider,name=require('phalk_config').storeShortcut(game)
      if provider=='epic' and type(GetEpicAcquisitionDate)=='function' then
        result.storeAdded=GetEpicAcquisitionDate(game,req.account)
      end
      local method=provider=='gog' and GOGRPC or provider=='epic' and EpicGamesRPC
      if not req.storeAdded and not result.storeAdded and type(method)=='function' then
        local ok,raw=pcall(method,json.encode({account=req.account,action='acquisition',app_name=name,page=req.page}))
        if ok then
          local parsed,details=pcall(json.decode,raw)
          if parsed and type(details)=='table' then
          result.storeAdded=details.added
          if provider=='gog' then result.nextPage=details.nextPage end
        end
        end
      end
      break
    end
  end
  return json.encode(result)
end

function SaveGameTime(payload)
  local req,key=gameTimeRequest(payload)
  local value=req and req.value
  if type(value)~='table' or not validGameTime(value.added)
      or (value.first~=nil and not validGameTime(value.first))
      or type(value.hideAdded)~='boolean' or type(value.hideFirst)~='boolean'
      or type(value.firstEdited)~='boolean' then
    return '{"error":"Invalid game time values."}'
  end
  local storage=require('Storage')
  local entries,err=storage.readUserDocument(req.account,'game-time')
  if not entries then return json.encode({error=err}) end
  if req.initial and entries[key] then return json.encode({saved=entries[key]}) end
  local saved={added=value.added,first=value.first,hideAdded=value.hideAdded,
    hideFirst=value.hideFirst,firstEdited=value.firstEdited}
  local ok,why=storage.writeUserEntry(req.account,'game-time',key,saved)
  if not ok then return json.encode({error=why}) end
  return json.encode({saved=saved})
end

function GetExternalPlaytime(payload)
  local ok,req=pcall(json.decode,payload or'')
  if not ok or type(req)~='table' or type(req.account)~='string' or not req.account:match('^%d+$') then return '{"error":"Invalid Steam account or shortcut."}' end
  local appid=tonumber(req.appid)
  if not appid or appid<0x80000000 or appid>=0x100000000 or appid%1~=0 then return '{"error":"Invalid Steam shortcut AppID."}' end
  local appidText=string.format('%.0f',appid)
  local shortcutPath=fs.join(millennium.steam_path(),'userdata',req.account,'config','shortcuts.vdf')
  local game
  for _,entry in ipairs(require('shortcuts').parse(shortcutPath) or{})do
    if string.format('%.0f',tonumber(entry.appid)or 0)==appidText then game=entry;break end
  end
  if not game then return '{"error":"Game shortcut was not found."}' end

  local remoteMinutes,remoteLastPlayed,remoteSource,remoteFirstPlayed
  if type(GetGOGPlaytime)=='function' then
    local good,value,lastPlayed,firstPlayed=pcall(GetGOGPlaytime,game,req.account)
    value=good and tonumber(value)or nil
    if value and value>=0 and value%1==0 then remoteMinutes=value;remoteLastPlayed=good and tonumber(lastPlayed)or nil;remoteSource='gog';remoteFirstPlayed=firstPlayed end
  end
  if remoteMinutes==nil and type(GetEpicPlaytime)=='function' then
    local good,value,lastPlayed,firstPlayed=pcall(GetEpicPlaytime,game,req.account)
    value=good and tonumber(value)or nil
    if value and value>=0 and value%1==0 then remoteMinutes=value;remoteLastPlayed=good and tonumber(lastPlayed)or nil;remoteSource='epic';remoteFirstPlayed=firstPlayed end
  end
  return json.encode({source=remoteSource,minutes=remoteMinutes or 0,last_played=remoteLastPlayed,first_played=remoteFirstPlayed})
end

-- BEGIN FRONTEND
local frontend = [==========[
  const playOriginal=new Map(),playPatches=new Map(),externalPlaytimeDetails=new Map(); let playTimes={},playAccount,playTimer,playMap,playMapUndo,playDiskAt=0,playDiskReady=false;
  // The library header reads AppDetails, independently of the overview used by home cards.
  const playDetails=new Map();
  function playtimeDetailsValue(id,details){
    const imported=externalPlaytimeDetails.get(id|0);if(!imported)return undefined;
    return {minutes:Math.max(Number(details?.nPlaytimeForever)||0,imported.minutes||0),
      recent:details?.nPlaytimeLastTwoWeeks,
      ...(imported.lastPlayed>Number(details?.rtLastTimePlayed||0)?{lastPlayed:imported.lastPlayed}:{})};
  }
  function syncPlaytimeDetails(){
    const store=window.appDetailsStore;
    for(const [id,record] of playDetails){
      if(store===record.store&&playtimeDetailsValue(id,record.data.details)){record.update();continue;}
      record.subscription?.unregister();
      if(record.written&&record.data.details===record.written){
        record.data.details={...record.written,...record.original};
      }
      playDetails.delete(id);
    }
    if(!store?.GetAppData)return;
    for(const key of externalPlaytimeDetails.keys()){
      const id=Number(key)>>>0;
      if(id<0x80000000)continue;
      const existing=playDetails.get(id);
      if(existing){existing.update();continue;}
      const data=store.GetAppData(id)||store.GetAppData(id|0);
      if(!data)continue;
      const record={store,data};
      function update(){
        const details=data.details,value=playtimeDetailsValue(id,details);
        if(stopped||!details||!value||playDetails.get(id)!==record)return;
        const {nPlaytimeForever,nPlaytimeLastTwoWeeks,rtLastTimePlayed}=details;
        if(record.written!==details)record.original={nPlaytimeForever,nPlaytimeLastTwoWeeks,rtLastTimePlayed};
        if(nPlaytimeForever===value.minutes&&nPlaytimeLastTwoWeeks===value.recent&&
          (value.lastPlayed===undefined||rtLastTimePlayed===value.lastPlayed))return;
        // Replace the observable reference just as Steam does on AppDetailsChanged.
        data.details={...details,nPlaytimeForever:value.minutes,nPlaytimeLastTwoWeeks:value.recent,
          ...(value.lastPlayed===undefined?{}:{rtLastTimePlayed:value.lastPlayed})};
        record.written=data.details;
      }
      record.update=update;
      playDetails.set(id,record);
      update();
      record.subscription=store.RegisterForAppData?.(id,update);
    }
  }
  function applyPlaytime(app) {
    const id=app.appid|0; if(id>=0)return false;
    const old=playOriginal.get(id),saved=playTimes[id];
    if(!saved&&!old)return false;
    const original={},written={};
    let changed=false;
    function field(name,value,fallback){
      const current=app[name];
      const native=old?.app===app&&Object.hasOwn(old.written,name)&&current===old.written[name]?old.original[name]:current;
      const next=value??(native||fallback||native);
      if(next!==native){original[name]=native;written[name]=next;}
      if(next!==current){app[name]=next;changed=true;}
    }
    const imported=externalPlaytimeDetails.get(id);
    const total=imported?Math.max(Number(app.minutes_playtime_forever)||0,imported.minutes||0):undefined;
    field('minutes_playtime_forever',total,saved?.[0]);
    field('minutes_playtime_last_two_weeks',undefined,saved?.[1]);
    const lastPlayed=imported?.lastPlayed>Number(app.rt_last_time_played||0)?imported.lastPlayed:undefined;
    field('rt_last_time_played',lastPlayed);
    field('rt_last_time_played_or_installed',lastPlayed);
    if(Object.keys(written).length)playOriginal.set(id,{app,original,written});
    else playOriginal.delete(id);
    return changed;
  }
  function installPlaytime(first){
    if(!first)return;
    let proto=Object.getPrototypeOf(first);while(proto&&!Object.hasOwn(proto,'SetLastTimePlayed'))proto=Object.getPrototypeOf(proto);
    if(!proto||playPatches.has(proto))return;
    const old=proto.SetLastTimePlayed;if(typeof old!=='function')return;
    function patched(...args){
      applyPlaytime(this);
      return old.apply(this,args);
    }
    proto.SetLastTimePlayed=patched;playPatches.set(proto,()=>{if(proto.SetLastTimePlayed===patched)proto.SetLastTimePlayed=old;});
  }
  function syncPlaytimes(apps,data){
    const keys=new Set([...Object.keys(data),...Object.keys(playTimes),...playOriginal.keys()].map(Number));
    playTimes=data;
    syncPlaytimeDetails();
    if(!apps)return;
    for(const key of keys){
      const id=key>>>0, mapKey=apps.has(id)?id:id|0, app=apps.get(mapKey);
      if(!app){playOriginal.delete(id|0);continue;}
      if(!stopped)installPlaytime(app);
      const saved=playTimes[id|0], previous=playOriginal.get(id|0);
      const needsPlaytime=externalPlaytimeDetails.has(id|0)||saved&&(!app.minutes_playtime_forever&&saved[0]||
        !app.minutes_playtime_last_two_weeks&&saved[1]);
      // Steam's full overview update initially inserts plain objects. Once
      // the home card has read one, editing its fields doesn't invalidate it.
      // Publish a replacement overview through Steam's shallow observable map,
      // just as Steam does when it replaces a plain overview itself.
      if(!stopped&&needsPlaytime&&previous?.app!==app&&app.BHasObservables?.()===false&&
          typeof apps.intercept_==='function'){
        const overview=Object.create(Object.getPrototypeOf(app),Object.getOwnPropertyDescriptors(app));
        if(applyPlaytime(overview)){
          apps.set(mapKey,overview);
          continue;
        }
      }
      if(applyPlaytime(app))apps.data_?.get(mapKey)?.reportChanged?.();
    }
  }
  let externalPlaytimeFocus;
  function watchExternalPlaytimeFocus(id){
    const apps=window.appStore?.m_mapApps;
    const key=playAccount&&id>=0x80000000&&(apps?.has(id)||apps?.has(id|0))?playAccount+':'+id:undefined;
    if(key===externalPlaytimeFocus)return;
    externalPlaytimeFocus=key;
    if(key)syncFocusedExternalPlaytime(id);
  }
  const externalPlaytimeInFlight=new Set();
  async function syncFocusedExternalPlaytime(appid){
    const id=Number(appid)>>>0;
    const user=String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
    if(id<0x80000000||!user)return;
    const key=user+':'+id;if(externalPlaytimeInFlight.has(key))return;
    externalPlaytimeInFlight.add(key);
    try{
      const focused=()=>!stopped&&viewedApp()===id&&playAccount===user&&
        String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'')===user;
      const result=await rpc('GetExternalPlaytime',{payload:JSON.stringify({account:user,appid:id})});
      if(result?.error)throw Error(result.error);
      const minutes=Number(result?.minutes),lastPlayed=Number(result?.last_played)||0,signed=id|0;
      if(!focused()||!Number.isInteger(minutes)||minutes<0)return;
      if(result.first_played)recordFirstPlay(id,result.first_played);
      const apps=window.appStore?.m_mapApps,app=apps?.get(id)||apps?.get(signed);
      const store=window.appDetailsStore;
      const details=(store?.GetAppData?.(id)||store?.GetAppData?.(signed))?.details;
      const localMinutes=Math.max(Number(app?.minutes_playtime_forever)||0,Number(details?.nPlaytimeForever)||0,
        playTimes[signed]?.[0]||0);
      const localLastPlayed=Math.max(Number(app?.rt_last_time_played)||0,Number(app?.rt_last_time_played_or_installed)||0,
        Number(details?.rtLastTimePlayed)||0,Number(externalPlaytimeDetails.get(signed)?.lastPlayed)||0);
      const importMinutes=minutes>localMinutes?minutes:localMinutes;
      const importLastPlayed=lastPlayed>localLastPlayed?lastPlayed:undefined;
      if(minutes<=localMinutes&&!importLastPlayed)return;
      const request={account:user,appid:id,minutes:importMinutes,last_played:importLastPlayed,increaseOnly:true};
      const saved=await rpc('SavePlaytimeOverride',{payload:JSON.stringify(request)});
      if(!saved?.ok)throw Error(saved?.error||'Could not save external playtime.');
      if(!focused())return;
      const total=Math.max(importMinutes,Number(saved.minutes)||0);
      const latest=Math.max(lastPlayed,Number(saved.last_played)||0,localLastPlayed);
      const updated={...playTimes,[signed]:[total,playTimes[signed]?.[1]||0]};
      externalPlaytimeDetails.set(signed,{minutes:total,lastPlayed:latest});
      syncPlaytimes(apps,updated);
      log('External playtime',result.source,id,total,'minutes',latest?'last played '+latest:undefined);
    }catch(error){console.warn('[PhalkLocalAchievements] external playtime import',error);}
    finally{externalPlaytimeInFlight.delete(key);}
  }
  function stopHomePlaytime(){
    clearTimeout(playTimer);
    playMapUndo?.();
    for(const undo of playPatches.values())undo();
    playPatches.clear();
    externalPlaytimeDetails.clear();
    syncPlaytimes(window.appStore?.m_mapApps,{});
  }
  function watchPlaytimeMap(apps){
    if(apps===playMap)return;
    playMapUndo?.();playMapUndo=undefined;playMap=apps;
    if(!apps)return;
    if(typeof apps.intercept_==='function')playMapUndo=apps.intercept_(change=>{
      if(change.newValue){installShortcutClassification(change.newValue);installPlaytime(change.newValue);applyPlaytime(change.newValue);}
      return change;
    });
    if(apps.size)installPlaytime(apps.values().next().value);
    syncPlaytimes(apps,playTimes);
  }
  async function refreshPlaytime(){
    if(stopped)return;
    let delay=100;
    try{
      const store=window.appStore,apps=store?.m_mapApps,user=String(store?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.()||'');
      if(!user)return;
      if(playAccount!==user){
        externalPlaytimeDetails.clear();syncPlaytimes(apps,{});playAccount=user;playDiskAt=0;playDiskReady=false;
      }
      watchPlaytimeMap(apps);
      classifyLibraryShortcuts(apps);
      if(!playDiskAt||Date.now()-playDiskAt>=30000){
        const data=await rpc('ReadPlaytimes',{account:String(user)});
        if(stopped||playAccount!==user)return;
        if(!data||typeof data!=='object'||Array.isArray(data)){delay=1000;return;}
        const currentApps=window.appStore?.m_mapApps;watchPlaytimeMap(currentApps);
        syncPlaytimes(currentApps,data);playDiskAt=Date.now();

        if(!playDiskReady)log('Native Steam playtime loaded:',Object.keys(data).length,'shortcuts');
        playDiskReady=true;
      }else syncPlaytimes(apps,playTimes);
      // During startup, disk data can arrive before Steam publishes the app map.
      if(window.appStore?.m_mapApps?.size&&window.appStore.m_bIsInitialized!==false)delay=30000;
    }catch(e){delay=1000;console.warn('[PhalkLocalAchievements] playtime',e);}
    finally{if(!stopped)playTimer=setTimeout(refreshPlaytime,delay);}
  }
]==========]
-- END FRONTEND

return true
