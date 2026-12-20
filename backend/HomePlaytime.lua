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

-- BEGIN FRONTEND
local frontend = [==========[
  const playOriginal=new Map(),playPatches=new Map(); let playTimes={},playAccount,playTimer,playMap,playMapUndo,playDiskAt=0,playDiskReady=false;
  function applyPlaytime(app) {
    const id=app.appid|0; if(id>=0)return false;
    const old=playOriginal.get(id),saved=playTimes[id]; if(!saved&&!old)return false;
    let total=app.minutes_playtime_forever,recent=app.minutes_playtime_last_two_weeks;
    if(old?.app===app){if(total===old.written)total=old.total;if(recent===old.week)recent=old.recent;}
    const written=total||saved?.[0]||total,week=recent||saved?.[1]||recent;
    if(total!==written||recent!==week)playOriginal.set(id,{app,total,recent,written,week});else playOriginal.delete(id);
    const changed=app.minutes_playtime_forever!==written||app.minutes_playtime_last_two_weeks!==week;
    if(app.minutes_playtime_forever!==written)app.minutes_playtime_forever=written;
    if(app.minutes_playtime_last_two_weeks!==week)app.minutes_playtime_last_two_weeks=week;
    return changed;
  }
  function installPlaytime(first){
    if(!first)return;
    let proto=Object.getPrototypeOf(first);while(proto&&!Object.hasOwn(proto,'SetLastTimePlayed'))proto=Object.getPrototypeOf(proto);
    if(!proto||playPatches.has(proto))return;
    const old=proto.SetLastTimePlayed;if(typeof old!=='function')return;
    function patched(...args){applyPlaytime(this);return old.apply(this,args);}
    proto.SetLastTimePlayed=patched;playPatches.set(proto,()=>{if(proto.SetLastTimePlayed===patched)proto.SetLastTimePlayed=old;});
  }
  function syncPlaytimes(apps,data){
    const keys=new Set([...Object.keys(data),...Object.keys(playTimes),...playOriginal.keys()]);
    playTimes=data;
    if(!apps)return;
    for(const key of keys){
      const id=key>>>0, mapKey=apps.has(id)?id:id|0, app=apps.get(mapKey);
      if(!app){playOriginal.delete(id|0);continue;}
      if(!stopped)installPlaytime(app);
      const saved=playTimes[id|0], previous=playOriginal.get(id|0);
      const needsPlaytime=saved&&(!app.minutes_playtime_forever&&saved[0]||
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
  function stopHomePlaytime(){
    clearTimeout(playTimer);
    playMapUndo?.();
    for(const undo of playPatches.values())undo();
    playPatches.clear();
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
      const store=window.appStore,apps=store?.m_mapApps,user=(store?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.());
      watchPlaytimeMap(apps);
      classifyLibraryShortcuts(apps);
      if(!user)return;
      const key='HomePlaytime.'+user;
      if(playAccount!==user){
        syncPlaytimes(apps,{});playAccount=user;playDiskAt=0;playDiskReady=false;
        const saved=cacheRead(key);if(saved&&typeof saved==='object'&&!Array.isArray(saved))syncPlaytimes(apps,saved);
      }
      if(!playDiskAt||Date.now()-playDiskAt>=30000){
        const data=await rpc('ReadPlaytimes',{account:String(user)});
        if(stopped||playAccount!==user)return;
        if(!data||typeof data!=='object'||Array.isArray(data)){delay=1000;return;}
        const currentApps=window.appStore?.m_mapApps;watchPlaytimeMap(currentApps);
        syncPlaytimes(currentApps,data);playDiskAt=Date.now();
        if(!playDiskReady)log('Playtime loaded from localconfig.vdf:',Object.keys(data).length,'shortcuts');
        playDiskReady=true;cacheWrite(key,data);
      }else syncPlaytimes(apps,playTimes);
      // During startup, disk data can arrive before Steam publishes the app map.
      if(window.appStore?.m_mapApps?.size&&window.appStore.m_bIsInitialized!==false)delay=30000;
    }catch(e){delay=1000;console.warn('[PhalkLocalAchievements] playtime',e);}
    finally{if(!stopped)playTimer=setTimeout(refreshPlaytime,delay);}
  }
]==========]
-- END FRONTEND

return true
