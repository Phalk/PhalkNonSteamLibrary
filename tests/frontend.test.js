const assert=require('assert');
const fs=require('fs');
const vm=require('vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8');

async function run(cartridges=false,signedKey=false){
  let now=100000,timers=[],data=new Map(),lastSet=0,scanned=[],localReads=0,automatic=[];
  const cache={getAll:()=>[...data].map(([k,v])=>({queryKey:JSON.parse(k),state:{data:v}})),subscribe:()=>()=>{}};
  const client={getQueryCache:()=>cache,setQueryData:(k,v)=>{lastSet++;data.set(JSON.stringify(k),v)}};
  class Section{GetSections(){return new Set()}SeekToSection(){}RegisterSection(){}forceUpdate(){}}
  class GameInfo{constructor(){this.props={overview:app}}onCollapseStarted(){}onCollapseComplete(){}setBoxHeight(){}render(){return this.props.overview.BIsModOrShortcut()}}
  class App{constructor(){this.appid=3000000001;this.minutes_playtime_forever=0;this.minutes_playtime_last_two_weeks=0;this.display_name='Local';this.icon_data='aGVsbG8='}SetLastTimePlayed(){}BIsModOrShortcut(){return true}}
  const app=new App();let appData={};const modules={'section':()=>{/* GetSections SeekToSection RegisterSection */},'info':()=>{/* onCollapseStarted onCollapseComplete setBoxHeight */}};
  function webpack(id){if(id==='section')return{Section};if(id==='info')return{GameInfo};return modules[id]({}, {}, webpack)}webpack.m=modules;
  const chunks=[];chunks.push=x=>{Object.assign(modules,x[1]);x[2](webpack)};
  const friend={GetAccountID:()=>42,ConvertTo64BitString:()=>"76561198000000000"};
  const win={PLUGIN_LIST:cartridges?{'steam-cartridges':{}}:{},MainWindowBrowserManager:{m_lastLocation:{pathname:'/library/app/3000000001'}},appStore:{m_mapApps:new Map([[signedKey?(app.appid|0):app.appid,app],[3000000002,{appid:3000000002}]]),GetAppOverviewByAppID:()=>app},friendStore:{currentUserSteamID:friend},appDetailsStore:{GetAppData:()=>appData,AppDetailsChanged(){}},appAchievementProgressCache:{m_achievementProgress:{mapCache:new Map()}}};
  const rpc=async(p,m,args)=>{
    if(m==='GetSteamLinks')return JSON.stringify({links:{'3000000001':{steam_appid:2499860,name:'Game',overrides:{description:'Edited'}}}});
    if(m==='SteamGameDetails')return JSON.stringify({name:'Steam Game',description:'Original',developers:['Dev'],publishers:['Pub']});
    if(m==='ReadPlaytimes')return JSON.stringify({'-1294967295':[120,20]});
    if(m==='SetAutomaticSteamLink'){const value=JSON.parse(args.payload);automatic.push(value);return JSON.stringify({ok:true,links:{[value.appid]:{steam_appid:value.steam_appid,name:value.name}}})}
    if(m==='ScanLocal'){localReads++;const ids=JSON.parse(args.payload).ids;scanned.push(...ids);return JSON.stringify(ids.flatMap(id=>id==='3000000001'?[{appid:id,source:'epic',achievements:[{id:'WIN',name:'Win',icon:'https://example.com/win.png'}],unlocks:{WIN:1735689600}}]:id==='3000000002'?[{appid:id,source:'phalk-local',achievements:[{id:'TEST',name:'Test'}],unlocks:{}}]:[]))}
    throw Error(m);
  };
  const clock=class extends Date{static now(){return now}};
  const ctx={window:win,document:{querySelectorAll:()=>[{__reactFiberX:{memoizedProps:{client}}}]},console,Date:clock,setTimeout:(f,ms)=>(timers.push({f,ms}),timers.length),clearTimeout(){},queueMicrotask,localStorage:{getItem:()=>null,setItem(){}},Millennium:{callServerMethod:rpc},webpackChunksteamui:chunks};
  ctx.globalThis=ctx;vm.runInNewContext(code,ctx);await new Promise(r=>setImmediate(r));now+=1000;
  await timers.find(x=>x.f.name==='refreshPlaytime').f();assert.equal(app.minutes_playtime_forever,120);assert.equal(app.minutes_playtime_last_two_weeks,20);assert.equal(timers.filter(x=>x.f.name==='refreshPlaytime').at(-1).ms,30000);
  await timers.find(x=>x.f.name==='scan').f();assert(scanned.includes(String(app.appid)),'Epic is queried through PhalkLibrary scanner after local and GOG');
  const epicKey=JSON.stringify(['achievements',app.appid,'schema']);assert.equal(data.get(epicKey).groups[0].achievements[0].name,'Win');
  const localKey=JSON.stringify(['achievements',3000000002,'schema']);assert(data.has(localKey));
  const unchanged=data.get(localKey);const updates=lastSet;
  const readsAfterScan=localReads;await timers.filter(x=>x.f.name==='scan').at(-1).f();assert.equal(localReads,readsAfterScan,'No redundant discovery before refresh interval');
  await timers.filter(x=>x.f.name==='updateNative').at(-1).f();assert.strictEqual(data.get(localKey),unchanged);assert.equal(lastSet,updates,'Unchanged rows must not be rewritten');
  await timers.find(x=>x.f.name==='refreshViewedMetadata').f();assert.equal(appData.descriptionsData,undefined,'Linked game metadata stays native');assert.equal(new GameInfo().render(),false);
  assert.equal(app.BIsModOrShortcut(),false);
  win.appStore.m_mapApps.get(3000000002).display_name='Example Game';
  win.appStore.m_mapApps.set(123,{appid:123,display_name:'Example Game'});
  win.MainWindowBrowserManager.m_lastLocation.pathname='/library/app/3000000002';
  await timers.find(x=>x.f.name==='autoLinkViewed').f();
  assert.equal(automatic[0].steam_appid,123,'Unique exact library match should be linked');
  win.PhalkNonSteamLibrary.onDismount();assert.equal(app.minutes_playtime_forever,0,'Original playtime restored on unload');
}
(async()=>{await run(false);await run(true);await run(false,true);console.log('Epic scanner rows, playtime, Steam info and plugin independence passed')})().catch(e=>{console.error(e);process.exit(1)});
