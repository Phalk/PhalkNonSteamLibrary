const assert=require('assert');
const fs=require('fs');
const vm=require('vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8');

class App {
  constructor(id=3377499371){this.appid=id;this.minutes_playtime_forever=0;this.minutes_playtime_last_two_weeks=0;}
  SetLastTimePlayed(){this.timeWhenSet=this.minutes_playtime_forever;}
}
class ObservableMap extends Map {
  intercept_(fn){this.intercept=fn;return()=>{this.intercept=null;};}
  set(key,newValue){if(this.intercept){const change=this.intercept({newValue});newValue=change.newValue;}return super.set(key,newValue);}
}
async function run(desktop=false){
  const timers=[],storage=new Map(),win={PLUGIN_LIST:{},appStore:{m_mapApps:new ObservableMap(),m_cm:{steamid:{GetAccountID:()=>42}}}};
  const maps=win.appStore.m_mapApps;
  let initial;
  if(desktop){
    win.SteamUIStore={MainInstanceUIMode:7};
    win.appStore.m_bIsInitialized=false;
    initial=new App();
    initial.BHasObservables=()=>false;
    maps.set(initial.appid,initial);
  }
  let now=100000,reads=0,fail=false,report=0;
  const clock=class extends Date{static now(){return now}};
  const ctx={window:win,console,Date:clock,document:{querySelectorAll:()=>[]},setTimeout:(f,ms)=>(timers.push({f,ms}),timers.length),clearTimeout(){},queueMicrotask,localStorage:{getItem:k=>storage.get(k)||null,setItem:(k,v)=>storage.set(k,v)},Millennium:{callServerMethod:async(p,m,args)=>{
    if(m==='GetSteamLinks')return {links:{}};
    if(m==='ReadPlaytimes'){assert.equal(args.account,'42');reads++;return fail?'null':JSON.stringify({'-917467925':[502,256]});}
    return {};
  }}};
  await require('./frontend-test-helper.cjs').runFrontend(code,ctx);
  const tick=()=>timers.filter(t=>t.f.name==='refreshPlaytime').at(-1);
  assert(timers.some(t=>t.f.name==='syncControllers'&&t.ms===0),'Controller compatibility starts immediately');
  assert.equal(tick().ms,0,'Disk read starts at plugin startup');
  await tick().f();assert.equal(reads,1,'Disk is read before any game is loaded');assert.equal(tick().ms,100);
  if(desktop){
    const published=maps.get(initial.appid);
    assert.notEqual(published,initial,'A cold desktop card gets a new native overview from the map');
    assert.equal(initial.minutes_playtime_forever,0,'The already-rendered plain object is left intact');
    assert.equal(published.minutes_playtime_forever,502);
    assert.equal(published.minutes_playtime_last_two_weeks,256);
    assert(published instanceof App,'The replacement preserves native overview methods');
    win.appStore.m_bIsInitialized=true;
    await tick().f();
    assert.equal(tick().ms,30000);
    win.PhalkNonSteamLibrary.onDismount();
    assert.equal(published.minutes_playtime_forever,0);
    return;
  }
  const beforeController=timers.filter(t=>t.f.name==='syncControllers').length;
  const app=new App();maps.set(app.appid,app);
  assert(timers.filter(t=>t.f.name==='syncControllers').length>beforeController,'New apps schedule controller synchronization immediately');
  assert.equal(app.minutes_playtime_forever,502,'Late arrival is hydrated before insertion');assert.equal(app.minutes_playtime_last_two_weeks,256);
  app.minutes_playtime_forever=0;app.minutes_playtime_last_two_weeks=0;app.SetLastTimePlayed();assert.equal(app.timeWhenSet,502,'Native refresh keeps saved time before updating last played');
  maps.data_=new Map([[app.appid,{reportChanged:()=>report++}]]);
  now+=100;await tick().f();assert.equal(reads,1,'Startup retry does not re-read the file unnecessarily');assert.equal(tick().ms,30000);
  app.minutes_playtime_forever=0;app.minutes_playtime_last_two_weeks=0;now+=30000;await tick().f();assert.equal(reads,2);assert.equal(app.minutes_playtime_forever,502,'Unchanged disk snapshot repairs reset fields');assert.equal(report,1,'Native map observers are notified');
  fail=true;now+=30000;await tick().f();assert.equal(app.minutes_playtime_forever,502,'Temporary read failure preserves existing data');assert.equal(tick().ms,1000);
  const native=new App(123);maps.set(123,native);assert.equal(native.minutes_playtime_forever,0);
  win.PhalkNonSteamLibrary.onDismount();assert.equal(app.minutes_playtime_forever,0);assert.equal(app.minutes_playtime_last_two_weeks,0);assert.equal(maps.intercept,null);
  console.log('Direct Big Picture startup, disk refresh, late overview hydration and cleanup passed');
}
run().then(()=>run(true)).catch(e=>{console.error(e);process.exit(1)});
