const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');

const source=fs.readFileSync('.millennium/Dist/index.js','utf8');
const start=source.indexOf('  const storeIconUrls=');
const end=source.indexOf('  function cacheWrite(',start);
assert(start>=0&&end>start,'Store shortcut icon code is missing');

const eligibleEpic=3000000000;
const eligibleGog=3000000001;
const custom=3000000002;
const calls=[];
let beforePatch;
const apps={SetShortcutIcon(id,path){calls.push([Number(id)>>>0,path]);}};
const overviews=new Map([eligibleEpic,eligibleGog,custom].map(appid=>[appid,{appid}]));
const window={
  appStore:{GetIconURLForApp(){},GetAppOverviewByAppID:id=>overviews.get(Number(id)>>>0)},
  collectionStore:{OnAppOverviewChange(){}},
  SteamClient:{Apps:apps},
  MILLENNIUM_API:{beforePatch(target,key,handler){
    beforePatch=handler;
    const original=target[key];
    target[key]=function(id,path){handler([id,path]);return original.call(this,id,path);};
    return ()=>{target[key]=original;};
  }}
};
const context={
  window,stopped:false,
  currentSteamAccount:()=> '42',
  isShortcutApp:()=>true,
  publishOverview:app=>app,
  log(){},
  rpc:async method=>{
    const providers={[eligibleEpic]:'epic',[eligibleGog]:'gog',[custom]:'gog'};
    if(method==='GetStoreShortcutState')return {providers,icons:providers};
    return {epic:'C:/plugin/epic-games.png',gog:'C:/plugin/gog.png'};
  }
};

vm.runInNewContext(source.slice(start,end)+'\nwindow.iconTest={loadStoreShortcutIcons,observeShortcutIcons,storeShortcutIcon};',context);
window.iconTest.observeShortcutIcons();
apps.SetShortcutIcon(custom,'C:/user/custom.png');
window.iconTest.loadStoreShortcutIcons();

setImmediate(()=>{
  try{
    assert.deepEqual(calls,[[custom,'C:/user/custom.png'],[eligibleEpic,'C:/plugin/epic-games.png'],[eligibleGog,'C:/plugin/gog.png']]);
    assert.equal(window.iconTest.storeShortcutIcon(overviews.get(eligibleEpic)),undefined,'Persisted Steam icon paths replace the temporary fallback');
    assert.equal(window.iconTest.storeShortcutIcon(overviews.get(custom)),undefined,'Existing custom icons remain protected');
    console.log('Store icons persist to shortcut VDF and custom icons are preserved');
  }catch(error){console.error(error);process.exitCode=1;}
});
