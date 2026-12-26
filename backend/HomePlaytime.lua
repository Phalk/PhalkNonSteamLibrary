local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')

function ReadPlaytimes(account)
  if type(account)~='string' or not account:match('^%d+$') then return '{}' end
  local text=utils.read_file(fs.join(millennium.steam_path(),'userdata',account,'config','localconfig.vdf'))
  if not text then return 'null' end
  local times={}
  for id,block in text:gmatch('"(%-%d+)"%s*(%b{})') do
    local total=tonumber(block:match('"Playtime"%s*"(%d+)"'))
    if total and total>0 then times[id]={total,tonumber(block:match('"Playtime2wks"%s*"(%d+)"')) or 0} end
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

local function findPlaytimeBlock(data,key)
  local escaped=key:gsub('([^%w])','%%%1')
  local start,finish,block=data:find('"'..escaped..'"%s*(%b{})')
  return start,finish,block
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
  local steam,steamEnd=data:find('"Software"%s*{%s*"Valve"%s*{%s*"Steam"%s*%b{}')
  if not steam then return nil end
  local start,finish,appsBlock=data:find('"[Aa]pps"%s*(%b{})',steam)
  if not finish or finish>steamEnd then return nil end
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
  return data:sub(1,start-1)..data:sub(start,finish-#appsBlock)..updatedApps..data:sub(finish+1)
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
  local temp=path..'.phalk.tmp'
  local written,err=utils.write_file(temp,updated)
  if not written or utils.read_file(temp)~=updated then os.remove(temp);return json.encode({error='Could not write localconfig.vdf: '..tostring(err)}) end
  local backup=path..'.phalk.bak'
  if fs.is_file(backup) then os.remove(temp);return '{"error":"A previous playtime backup exists. Keep it safe and remove it before retrying."}' end
  if utils.read_file(path)~=data then os.remove(temp);return '{"error":"Steam updated localconfig.vdf. Please save again."}' end
  local moved,why=os.rename(path,backup)
  if not moved then os.remove(temp);return json.encode({error='Could not prepare localconfig.vdf for update: '..tostring(why)}) end
  moved,why=os.rename(temp,path)
  if not moved then os.rename(backup,path);os.remove(temp);return json.encode({error='Could not replace localconfig.vdf: '..tostring(why)}) end
  os.remove(backup)
  return json.encode({ok=true,minutes=tonumber(values.Playtime) or currentMinutes,last_played=tonumber(values.LastPlayed) or currentLast})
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

  local remoteMinutes,remoteLastPlayed,remoteSource
  if type(GetGOGPlaytime)=='function' then
    local good,value,lastPlayed=pcall(GetGOGPlaytime,game,req.account)
    value=good and tonumber(value)or nil
    if value and value>=0 and value%1==0 then remoteMinutes=value;remoteLastPlayed=good and tonumber(lastPlayed)or nil;remoteSource='gog' end
  end
  if remoteMinutes==nil and type(GetEpicPlaytime)=='function' then
    local good,value,lastPlayed=pcall(GetEpicPlaytime,game,req.account)
    value=good and tonumber(value)or nil
    if value and value>=0 and value%1==0 then remoteMinutes=value;remoteLastPlayed=good and tonumber(lastPlayed)or nil;remoteSource='epic' end
  end
  return json.encode({source=remoteSource,minutes=remoteMinutes or 0,last_played=remoteLastPlayed})
end

-- BEGIN FRONTEND
local frontend = [==========[
  const playOriginal=new Map(),playPatches=new Map(),externalPlaytimeDetails=new Map(); let playTimes={},playOverrides={},playAccount,playTimer,playMap,playMapUndo,playDiskAt=0,playDiskReady=false;
  function loadPlaytimeOverrides(user){try{const value=JSON.parse(localStorage.getItem('PhalkNonSteamLibrary.playtime.'+user)||'{}');return value&&typeof value==='object'&&!Array.isArray(value)?value:{};}catch{return {};}}
  // The library header reads AppDetails, independently of the overview used by home cards.
  const playDetails=new Map();
  function playtimeDetailsValue(id,details){
    const override=playOverrides[id|0];if(override)return override;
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
    for(const key of new Set([...Object.keys(playOverrides),...externalPlaytimeDetails.keys()])){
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
    const old=playOriginal.get(id),saved=playTimes[id],override=playOverrides[id];
    if(!saved&&!old&&!override)return false;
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
    field('minutes_playtime_forever',override?.minutes??total,saved?.[0]);
    field('minutes_playtime_last_two_weeks',override?.recent,saved?.[1]);
    const lastPlayed=override?.lastPlayed??(imported?.lastPlayed>Number(app.rt_last_time_played||0)?imported.lastPlayed:undefined);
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
      const result=old.apply(this,args);
      if(playOverrides[this.appid|0])applyPlaytime(this);
      return result;
    }
    proto.SetLastTimePlayed=patched;playPatches.set(proto,()=>{if(proto.SetLastTimePlayed===patched)proto.SetLastTimePlayed=old;});
  }
  function syncPlaytimes(apps,data){
    const keys=new Set([...Object.keys(data),...Object.keys(playTimes),...Object.keys(playOverrides),...playOriginal.keys()].map(Number));
    playTimes=data;
    syncPlaytimeDetails();
    if(!apps)return;
    for(const key of keys){
      const id=key>>>0, mapKey=apps.has(id)?id:id|0, app=apps.get(mapKey);
      if(!app){playOriginal.delete(id|0);continue;}
      if(!stopped)installPlaytime(app);
      const saved=playTimes[id|0], previous=playOriginal.get(id|0);
      const needsPlaytime=playOverrides[id|0]||externalPlaytimeDetails.has(id|0)||saved&&(!app.minutes_playtime_forever&&saved[0]||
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
  function publishPlaytimeOverride(account,appid,minutes,recent,lastPlayed){
    const id=Number(appid)>>>0,signed=id|0;
    if(stopped||id<0x80000000||![minutes,recent,lastPlayed].every(Number.isInteger))return false;
    if(!playAccount){playAccount=String(account);playOverrides=loadPlaytimeOverrides(playAccount);}
    if(String(account)!==String(playAccount))return false;
    externalPlaytimeDetails.delete(signed);
    const updated={...playOverrides,[signed]:{minutes,recent,lastPlayed}};
    localStorage.setItem('PhalkNonSteamLibrary.playtime.'+playAccount,JSON.stringify(updated));
    playOverrides=updated;
    syncPlaytimes(window.appStore?.m_mapApps,playTimes);
    return true;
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
      const apps=window.appStore?.m_mapApps,app=apps?.get(id)||apps?.get(signed);
      const store=window.appDetailsStore;
      const details=(store?.GetAppData?.(id)||store?.GetAppData?.(signed))?.details;
      const localMinutes=Math.max(Number(app?.minutes_playtime_forever)||0,Number(details?.nPlaytimeForever)||0,
        playOverrides[signed]?.minutes||0,playTimes[signed]?.[0]||0);
      const localLastPlayed=Math.max(Number(app?.rt_last_time_played)||0,Number(app?.rt_last_time_played_or_installed)||0,
        Number(details?.rtLastTimePlayed)||0,Number(playOverrides[signed]?.lastPlayed)||0,Number(externalPlaytimeDetails.get(signed)?.lastPlayed)||0);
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
      const override=playOverrides[signed];
      if(override&&(override.minutes<total||latest>Number(override.lastPlayed||0))){
        publishPlaytimeOverride(user,id,Math.max(override.minutes,total),override.recent,Math.max(override.lastPlayed||0,latest));
      }else if(!override){
        externalPlaytimeDetails.set(signed,{minutes:total,lastPlayed:latest});
      }
      cacheWrite('HomePlaytime.'+user,updated);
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
    playOverrides={};externalPlaytimeDetails.clear();
    syncPlaytimes(window.appStore?.m_mapApps,{});
  }
  function watchPlaytimeMap(apps){
    if(apps===playMap)return;
    playMapUndo?.();playMapUndo=undefined;playMap=apps;
    if(!apps)return;
    if(typeof apps.intercept_==='function')playMapUndo=apps.intercept_(change=>{
      if(change.newValue){installShortcutClassification(change.newValue);installPlaytime(change.newValue);applyPlaytime(change.newValue);scheduleControllerSync();}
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
      const key='HomePlaytime.'+user;
      if(playAccount!==user){
        playOverrides={};externalPlaytimeDetails.clear();syncPlaytimes(apps,{});playAccount=user;playDiskAt=0;playDiskReady=false;
        playOverrides=loadPlaytimeOverrides(user);
        const saved=cacheRead(key);
        syncPlaytimes(apps,saved&&typeof saved==='object'&&!Array.isArray(saved)?saved:{});
      }
      watchPlaytimeMap(apps);
      classifyLibraryShortcuts(apps);
      if(!playDiskAt||Date.now()-playDiskAt>=30000){
        const data=await rpc('ReadPlaytimes',{account:String(user)});
        if(stopped||playAccount!==user)return;
        if(!data||typeof data!=='object'||Array.isArray(data)){delay=1000;return;}
        const currentApps=window.appStore?.m_mapApps;watchPlaytimeMap(currentApps);
        syncPlaytimes(currentApps,data);playDiskAt=Date.now();
        for(const [id,value] of Object.entries(playOverrides)){
          rpc('SavePlaytimeOverride',{payload:JSON.stringify({account:String(user),appid:Number(id)>>>0,
            minutes:value.minutes,recent:value.recent,last_played:value.lastPlayed})})
            .catch(error=>console.warn('[PhalkLocalAchievements] playtime override sync',error));
        }
        if(!playDiskReady)log('Playtime loaded from localconfig.vdf:',Object.keys(data).length,'shortcuts');
        playDiskReady=true;cacheWrite(key,data);
      }else syncPlaytimes(apps,playTimes);
      // During startup, disk data can arrive before Steam publishes the app map.
      if(window.appStore?.m_mapApps?.size&&window.appStore.m_bIsInitialized!==false&&
        (window.appDetailsStore||!Object.keys(playOverrides).length))delay=30000;
    }catch(e){delay=1000;console.warn('[PhalkLocalAchievements] playtime',e);}
    finally{if(!stopped)playTimer=setTimeout(refreshPlaytime,delay);}
  }
]==========]
-- END FRONTEND

return true
