const assert=require('assert'),fs=require('fs'),vm=require('vm');
const source=fs.readFileSync('.millennium/Dist/index.js','utf8');
// Expose the closed-over state only in the test VM; no production debug API.
const code=source.replace('  window.PhalkNonSteamLibrary={refresh:', '  window.testIcons={rows,acceptLinks,updateNative,refreshOfficialIcons,persistRow,clearRetroRows,writeNativeQuery,restoreNativeQuery,writeNativeProgress,restoreNativeProgress,prepareSelected,getAccount:()=>account};\n  window.PhalkNonSteamLibrary={refresh:');
const id=3000000001,other=3000000002,native=123,user='76561198000000000';
const link={ [id]:{steam_appid:native},[other]:{steam_appid:456} };
const url=name=>'https://example.com/'+name+'.jpg';
const achievements=[{id:'WIN',name:'Local win',icon:url('original'),icon_locked:url('original-gray'),global_pct:7},{id:'local-2',name:'Second',icon:url('second-local'),icon_locked:url('second-gray')},{id:'local-3',name:'Ambiguous',icon:url('third')},{id:'local-4',name:'No matching name'},{id:'local-5',name:'Duplicate',icon:url('fifth')},{id:'local-6',name:'Duplicate',icon:url('sixth')}];
const official={appid:native,groups:[{achievements:[{api_name:'win',name:'Official win',icon_achieved:url('official'),icon_unachieved:url('official-gray')},{api_name:'another',name:'  SECOND ',icon_achieved:url('second-official')},{api_name:'a',name:'Ambiguous',icon_achieved:url('bad')},{api_name:'b',name:'Ambiguous',icon_achieved:url('bad2')},{api_name:'c',name:'Duplicate',icon_achieved:url('bad3')}]}]};
const flush=()=>new Promise(resolve=>setImmediate(resolve));
async function setup(storage=new Map(),cachedSchema,links=link){
  let now=1000000000,requests=[],pending=[],writes=0;
  const disk=storage.disk??=new Map();
  function backend(p,m,args){
    if(m==='GetSteamLinks')return {links};
    if(m==='GetUserDocument')return {ok:true};
    if(m==='ScanLocal')return [];
    if(!['GetFrontendCache','UpdateFrontendCache'].includes(m))return {};
    const req=JSON.parse(args.payload),key=req.account+':'+req.namespace;
    const entries=disk.get(key)||{};
    if(m==='GetFrontendCache')return {ok:true,entries:JSON.parse(JSON.stringify(entries))};
    for(const [name,change] of Object.entries(req.changes)){
      entries[name]={value:change.value,at:Math.floor(now/1000)};
    }
    disk.set(key,entries);
    return {ok:true};
  }
  const data=new Map(),timers=[];
  if(cachedSchema)data.set(JSON.stringify(['achievements',native,'schema']),cachedSchema);
  const client={getQueryState:key=>({data:data.get(JSON.stringify(key)),dataUpdatedAt:now}),getQueryCache:()=>({getAll:()=>[],subscribe:()=>()=>{}}),setQueryData:(key,value)=>{writes++;data.set(JSON.stringify(key),value)},removeQueries:({queryKey})=>data.delete(JSON.stringify(queryKey))};
  const transport={};const modules={51848:function(){/* GetGameAchievements icon_achieved schema_version */}};
  const chunks=[];chunks.push=chunk=>{Object.assign(modules,chunk[1]);chunk[2](webpack)};
  function webpack(key){if(key==='51848')return{zt:(t,n,language)=>{assert.strictEqual(t,transport);assert.equal(language,'english');requests.push(n);return new Promise((resolve,reject)=>pending.push({resolve,reject}));}};return modules[key]({}, {}, webpack)}webpack.m=modules;
  const apps=new Map([id,other].map(appid=>[appid,{appid,display_name:'Local',icon_data:'aGVsbG8='}]));
  const win={PLUGIN_LIST:{},appStore:{m_mapApps:apps,m_cm:{GetServiceTransport:()=>transport},GetAppOverviewByAppID:id=>apps.get(id)},friendStore:{currentUserSteamID:{GetAccountID:()=>42,ConvertTo64BitString:()=>user}},MainWindowBrowserManager:{m_lastLocation:{pathname:'/library'}},appAchievementProgressCache:{m_achievementProgress:{mapCache:new Map()}}};
  const ctx={window:win,document:{querySelectorAll:()=>[{__reactFiberX:{memoizedProps:{client}}}]},console,Date:class extends Date{static now(){return now}},setTimeout:(f,ms)=>(timers.push({f,ms}),timers.length),clearTimeout(){},queueMicrotask,localStorage:{get length(){return storage.size},key:i=>[...storage.keys()][i]??null,getItem:k=>storage.get(k)||null,setItem:(k,v)=>storage.set(k,v),removeItem:k=>storage.delete(k)},Millennium:{callServerMethod:async(...args)=>backend(...args)},webpackChunksteamui:chunks};ctx.globalThis=ctx;
  await require('./frontend-test-helper.cjs').runFrontend(code,ctx);await flush();
  const state=win.testIcons;
  state.prepareSelected(0);
  await flush();
  assert.strictEqual(state.getAccount(),42,'Account must be initialized before inserting test rows');
  const row={achievements,unlocks:{WIN:123456789},source:'phalk-local'};state.rows.set(id,row);state.rows.set(other,row);
  win.MainWindowBrowserManager.m_lastLocation.pathname='/library/app/'+id;
  state.prepareSelected(id,true);
  await flush();
  return {state,requests,pending,storage,win,advance:ms=>now+=ms,select:n=>win.MainWindowBrowserManager.m_lastLocation.pathname='/library/app/'+n,getWrites:()=>writes,schema:n=>data.get(JSON.stringify(['achievements',n,'schema'])),progress:n=>data.get(JSON.stringify(['achievements',n,'user_achievements',user])),icon:(key,n=id)=>data.get(JSON.stringify(['achievements',n,'schema'])).groups[0].achievements.find(a=>a.api_name===key)};
}
(async()=>{
  const x=await setup();x.state.updateNative();
  assert.equal(x.schema(other),undefined,'Unfocused achievements are not published');
  assert.equal(x.icon('WIN').icon_achieved,url('original'),'Local icons publish before the Steam response');
  assert(x.icon('local-4').icon_achieved.startsWith('data:image/svg+xml'));
  const progress=JSON.stringify(x.progress(id));
  x.state.refreshOfficialIcons();x.state.updateNative();await flush();assert.deepEqual(x.requests,[native],'Only the selected native AppID is fetched once');
  x.pending[0].resolve(official);await flush();
  assert.equal(x.icon('WIN').icon_achieved,url('official'));assert.equal(x.icon('WIN').icon_unachieved,url('official-gray'));
  assert.equal(x.icon('local-2').icon_achieved,url('second-official'));assert.equal(x.icon('local-2').icon_unachieved,url('second-gray'));
  assert.equal(x.icon('local-3').icon_achieved,url('third'));assert.equal(x.icon('local-5').icon_achieved,url('fifth'));assert.equal(x.icon('local-6').icon_achieved,url('sixth'));
  assert.equal(x.icon('WIN').name,'Local win');assert.equal(JSON.stringify(x.progress(id)),progress);assert.equal(x.schema(id).groups[0].achievements.length,6);
  assert.equal(x.icon('WIN',id|0).icon_achieved,url('official'));assert.equal(x.win.appAchievementProgressCache.m_achievementProgress.mapCache.get(id).unlocked,1);
  const before=x.getWrites();x.state.updateNative();await flush();assert.equal(x.getWrites(),before);assert.equal(x.requests.length,1);
  const y=await setup(x.storage);y.state.updateNative();
  assert.equal(y.icon('WIN').icon_achieved,url('official'),'Restore icons before the first render');
  await flush();
  assert.deepEqual(y.requests,[]);
  assert.equal(y.icon('WIN').icon_unachieved,url('official-gray'));
  assert.equal(y.storage.size,0,'Official icons must not write to Local Storage');
  x.select(other);x.state.refreshOfficialIcons();await flush();assert.deepEqual(x.requests,[native,456]);x.pending[1].resolve({appid:456,groups:[]});await flush();x.state.updateNative();await flush();assert.equal(x.requests.length,2,'Empty schema is negatively cached');
  const z=await setup(x.storage);z.select(other);z.state.updateNative();await flush();
  assert(z.requests.includes(456),'A new session may retry an empty Steam schema');
  assert.equal(z.storage.size,0,'Negative Steam schemas must not persist in Local Storage');
  y.state.acceptLinks({});assert.equal(y.icon('WIN').icon_achieved,url('original'),'Unlink immediately restores local icons');
  const cached=await setup(new Map(),official);cached.state.updateNative();await flush();assert.equal(cached.icon('WIN').icon_achieved,url('official'));assert.equal(cached.requests.length,0,'Steam query cache is reused');
  const failed=await setup();failed.state.updateNative();await flush();failed.pending[0].reject(Error('Offline'));await flush();assert.equal(failed.icon('WIN').icon_achieved,url('original'));failed.state.refreshOfficialIcons();await flush();assert.equal(failed.requests.length,1);failed.advance(30001);failed.state.refreshOfficialIcons();await flush();assert.equal(failed.requests.length,2,'Transient errors retry after a cooldown');
  const ra=await setup(new Map(),official);
  const raRow={source:'retroachievements',key:'99',appid:String(id),achievements:[{id:'WIN',name:'Local win',icon:url('ra-badge'),icon_locked:url('ra-lock'),global_pct:12}],unlocks:{WIN:1704067200}};
  ra.state.rows.set(id,raRow);
  ra.state.persistRow(42,id,raRow);
  ra.state.updateNative();await flush();
  assert.equal(ra.icon('WIN').icon_achieved,url('ra-badge'));
  assert.equal(ra.icon('WIN').icon_unachieved,url('ra-lock'));
  assert.equal(ra.progress(id).achievements[1].unlock_time,1704067200);
  assert.equal(ra.requests.length,0);
  assert.equal(ra.storage.size,0,'RetroAchievements must not write to Local Storage');
  assert.equal(ra.state.rows.get(id)?.source,'retroachievements','RetroAchievements must remain the active source before cleanup');
  await ra.state.clearRetroRows();
  assert.equal(ra.storage.size,0,'RetroAchievements cleanup must not modify Local Storage');
  assert(!ra.state.rows.has(id),'RetroAchievements row must be removed; remaining source: '+ra.state.rows.get(id)?.source);
  assert(ra.state.rows.has(other),'Unrelated local achievement row must survive');
  assert.equal(ra.schema(id),undefined);
  assert.equal(ra.win.appAchievementProgressCache.m_achievementProgress.mapCache.has(id),false);
  const ownership=await setup();
  const state=ownership.state;
  const queries=new Map();
  const client={
    getQueryState:key=>({data:queries.get(JSON.stringify(key))}),
    setQueryData:(key,value)=>queries.set(JSON.stringify(key),value),
    removeQueries:({queryKey})=>queries.delete(JSON.stringify(queryKey))
  };
  const key=['achievements',id,'schema'];
  const serialized=JSON.stringify(key);
  const original={native:true};
  const synthetic={plugin:true};
  const updated={native:true,updated:true};

  queries.set(serialized,original);
  state.writeNativeQuery(client,key,synthetic);
  assert.strictEqual(queries.get(serialized),synthetic);
  state.restoreNativeQuery(client,key);
  assert.strictEqual(queries.get(serialized),original);

  queries.delete(serialized);
  state.writeNativeQuery(client,key,synthetic);
  state.restoreNativeQuery(client,key);
  assert(!queries.has(serialized),'Plugin-created queries are removed');

  queries.set(serialized,original);
  state.writeNativeQuery(client,key,synthetic);
  queries.set(serialized,updated);
  state.restoreNativeQuery(client,key);
  assert.strictEqual(queries.get(serialized),updated,'Native updates survive cleanup');

  state.writeNativeQuery(client,key,synthetic);
  queries.set(serialized,original);
  state.writeNativeQuery(client,key,synthetic);
  state.restoreNativeQuery(client,key);
  assert.strictEqual(queries.get(serialized),original,'Latest native value is restored after republishing');

  const nativeProgress={unlocked:2,total:10};
  const pluginProgress={unlocked:5,total:10};
  const progressMap=new Map([[id,nativeProgress]]);
  state.writeNativeProgress(progressMap,id,pluginProgress);
  state.restoreNativeProgress(id);
  assert.strictEqual(progressMap.get(id),nativeProgress);

  state.writeNativeProgress(progressMap,other,pluginProgress);
  state.restoreNativeProgress(other);
  assert(!progressMap.has(other),'Plugin-created progress is removed');

  state.writeNativeProgress(progressMap,id,pluginProgress);
  const newProgress={unlocked:3,total:10};
  progressMap.set(id,newProgress);
  state.restoreNativeProgress(id);
  assert.strictEqual(progressMap.get(id),newProgress,'Native progress updates survive cleanup');

  const mutableProgress={unlocked:5,total:10};
  state.writeNativeProgress(progressMap,id,mutableProgress);
  mutableProgress.unlocked=6;
  state.restoreNativeProgress(id);
  assert.strictEqual(progressMap.get(id),mutableProgress,'In-place native updates survive cleanup');
  assert.equal(progressMap.get(id).unlocked,6);
  progressMap.set(id,newProgress);

  state.writeNativeQuery(client,key,synthetic);
  state.writeNativeProgress(progressMap,id,pluginProgress);
  ownership.win.PhalkNonSteamLibrary.onDismount();
  assert.strictEqual(queries.get(serialized),original);
  assert.strictEqual(progressMap.get(id),newProgress);

  console.log('Native query and progress ownership, restoration and dismount passed');
  console.log('RetroAchievements native schema, badges, progress and settings cleanup passed');
  console.log('Official Steam icons, local fallback, matching, selection, persistence and progress passed');
})().catch(error=>{console.error(error);process.exit(1)});
