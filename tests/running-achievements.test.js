const assert=require('assert'), fs=require('fs'), vm=require('vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8');
(async()=>{
  const id=3000000001,app={appid:id},native={appid:123};let now=100000,account=42,active=[{appid:id|0},native],unlocks={OLD:1},calls=[],toasts=[],timers=[];
  const store={m_nNextTestNotificationID:10000,GetNotificationTargets:()=>({17:{strTest:'Achievement',proto:{fromObject:x=>({serializeBinary:()=>x})}}}),OnNotification:(n,t,p)=>toasts.push({n,t,p})};
  const modules={7474:()=>{/* GetNotificationTargets TestAchievement */}};
  function webpack(id){if(Number(id)===7474)return{Tu:store};return modules[id]({}, {}, webpack)}webpack.m=modules;
  const chunks=[];chunks.push=x=>{Object.assign(modules,x[1]);x[2](webpack)};
  const friend={GetAccountID:()=>account,ConvertTo64BitString:()=>String(account)};
  const react={createElement:(type,props,...children)=>({type,props,children}),useState:initial=>[initial,()=>{}],useRef:current=>({current}),useEffect:()=>{}};
  const win={SP_REACT:react,PLUGIN_LIST:{},SteamUIStore:{get RunningApps(){return active}},appStore:{m_mapApps:new Map([[id,app],[123,native]]),GetAppOverviewByAppID:()=>app},friendStore:{currentUserSteamID:friend}};
  const ctx={window:win,document:{querySelectorAll:()=>[]},console,Date:class extends Date{static now(){return now}},setTimeout:(f,ms)=>(timers.push({f,ms}),timers.length),clearTimeout(){},queueMicrotask,localStorage:{getItem:()=>null,setItem(){}},Millennium:{callServerMethod:async(p,m,args)=>{
    if(m==='ScanLocal'){const req=JSON.parse(args.payload);calls.push(req);return JSON.stringify([{appid:String(id),source:'phalk-local',achievements:[{id:'OLD',name:'Old'},{id:'NEW',name:'New',description:'New achievement',icon:'https://example.com/icon.png'},{id:'NEXT',name:'Next'}],unlocks}]);}
    return '{}';}},webpackChunksteamui:chunks};ctx.globalThis=ctx;vm.runInNewContext(code,ctx);await new Promise(r=>setImmediate(r));
  const tick=async()=>{now+=1000;await timers.filter(x=>x.f.name==='scanRunning').at(-1).f();};
  await tick();assert.deepStrictEqual(calls[0].ids,[String(id)]);assert.equal(calls[0].running,true);assert.equal(toasts.length,0);assert.equal(timers.filter(x=>x.f.name==='scanRunning').at(-1).ms,1000);
  unlocks={OLD:1,NEW:2};await tick();assert.equal(toasts.length,1);assert.equal(toasts[0].t,17);assert.equal(toasts[0].p.achievement_id,'NEW');assert.equal(toasts[0].p.appid,id);assert.equal(toasts[0].p.name,'New');assert.equal(toasts[0].p.image_url,'https://example.com/icon.png');
  await tick();assert.equal(toasts.length,1);unlocks={};await tick();unlocks={OLD:1,NEW:2};await tick();assert.equal(toasts.length,1);
  active=[native];const prior=calls.length;await tick();assert.equal(calls.length,prior);
  active=[app];unlocks={OLD:1,NEW:2,NEXT:3};await tick();assert.equal(toasts.length,1,'restart baseline');
  account=43;await tick();assert.equal(toasts.length,1,'account baseline');
  win.NotificationStore=store;
  const panel=win.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS.PhalkNonSteamLibrary;
  assert.equal(panel.title,'Phalk Non-Steam Library');
  const tree=panel.content.type();
  const button=tree.children.flatMap(node=>node.children).find(node=>node?.type==='button');
  assert.equal(button.children[0],'Test local achievement notification');
  const scanCount=calls.length, before=JSON.stringify(unlocks);
  await button.props.onClick();
  assert.equal(calls.length,scanCount,'The test reuses the local achievements already in memory');
  assert.equal(toasts.length,2,'The settings button dispatches through the native notification store');
  assert.equal(toasts[1].p.appid,id);
  assert.equal(JSON.stringify(unlocks),before);
  win.PhalkNonSteamLibrary.onDismount();const end=calls.length;await tick();assert.equal(calls.length,end);console.log('Running shortcut polling, native toast payload, baseline, deduplication, exit and account switch passed');
})().catch(e=>{console.error(e);process.exit(1)});
