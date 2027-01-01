const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8').replace('  window.PhalkNonSteamLibrary={refresh:', '  window.testCache={loadSteamDetails,prepareSteamMetadata,rows,prepareSelected,scan,searchIgdb,getMedia,fetchMedia,fetchIgdbEvents,fetchIgdbHighlights,igdbEvents,igdbHighlights,acceptLinks,frontendCache,loadFrontendCache,readFrontendCache,writeFrontendCache,removeFrontendCache,flushFrontendCache};\n  window.PhalkNonSteamLibrary={refresh:');
const id=3000000001,other=3000000002,native=123;
const row={appid:String(id),source:'phalk-local',achievements:[{id:'WIN',name:'Win'}],unlocks:{WIN:123}};
const flush=()=>new Promise(r=>setImmediate(r));

function cacheRpc(storage,method,args,now){
  const req=JSON.parse(args.payload);
  const key='cache:'+req.account+':'+req.namespace;
  const entries=JSON.parse(storage.get(key)||'{}');
  if(method==='GetFrontendCache'){
    const days=req.namespace==='library'?7:30;
    for(const [name,entry] of Object.entries(entries)){
      const age=Math.floor(now/1000)-entry.at;
      if(age<0||age>=days*86400)delete entries[name];
    }
    return {ok:true,entries};
  }
  if(method==='UpdateFrontendCache'){
    for(const [name,change] of Object.entries(req.changes)){
      if(change.remove===true)delete entries[name];
      else entries[name]={at:Math.floor(now/1000),value:change.value};
    }
    storage.set(key,JSON.stringify(entries));
    return {ok:true};
  }
  if(method==='ClearFrontendCache'){
    storage.set(key,'{}');
    return {ok:true};
  }
  throw Error(method);
}

function persisted(storage,account,namespace,key){
  return JSON.parse(storage.get('cache:'+account+':'+namespace)||'{}')[key]?.value;
}

async function saveCache(test,namespace){
  const state=await test.state.loadFrontendCache(namespace);
  assert(state?.loaded,'Cache must be loaded before flushing');
  await test.state.flushFrontendCache(state);
  assert.equal(state.dirty.size,0,'All pending test writes must be committed');
}
async function setup(storage=new Map(),initial=1000000000,account=42){
  let now=initial,user=account,scanResponse=[row],igdbResponse={items:[{id:12,name:'Local',media:[{image:'abc'}]}]};
  const calls=[],queries=new Map(),apps=new Map([[id,{appid:id,display_name:'Local'}],[native,{appid:native,display_name:'Native'}]]);
  const links={[id]:{name:'Local',igdb_id:12,overrides:{description:'Story'}}};
  const win={PLUGIN_LIST:{},appStore:{m_mapApps:apps},friendStore:{currentUserSteamID:{GetAccountID:()=>user,ConvertTo64BitString:()=>String(user)}},MainWindowBrowserManager:{m_lastLocation:{pathname:'/library/app/'+native}}};
  let onQuery;
  const client={getQueryState:key=>({data:queries.get(JSON.stringify(key))}),getQueryCache:()=>({getAll:()=>[],subscribe:fn=>{onQuery=fn;return ()=>{};}}),setQueryData:(key,value)=>queries.set(JSON.stringify(key),value)};
  const ctx={
    window:win,
    document:{querySelectorAll:()=>[{__reactFiberX:{memoizedProps:{client}}}]},
    console,
    Date:class extends Date{static now(){return now}},
    setTimeout(){},clearTimeout(){},queueMicrotask,
    localStorage:{
      get length(){return storage.size},
      key:i=>[...storage.keys()][i]||null,
      getItem:k=>storage.get(k)||null,
      setItem:(k,v)=>storage.set(k,v),
      removeItem:k=>storage.delete(k)
    },
    Millennium:{callServerMethod:async(p,m,args)=>{
      calls.push([m,args]);
      if(['GetFrontendCache','UpdateFrontendCache','ClearFrontendCache'].includes(m))return cacheRpc(storage,m,args,now);
      if(m==='GetUserDocument')return {ok:true,entries:{}};
      if(m==='GetSteamLinks')return {links};
      if(m==='SteamGameDetails')return {appid:Number(args.appid),name:'Steam game',description:'Cached story',categories:[{id:28}]};
      if(m==='ScanLocal')return await scanResponse;
      if(m==='SearchIgdbGames')return await igdbResponse;
      if(m==='GetIgdbMedia'){
        const result=await igdbResponse;
        if(result?.error)return {error:result.error};
        assert(Array.isArray(result.items),'Invalid simulated IGDB response');
        return {media:result.items.find(game=>String(game.id)===String(args.game_id))?.media||[]};
      }
      if(m==='GetIgdbEvents'||m==='GetIgdbHighlights')return {items:[{id:m==='GetIgdbEvents'?'event':'awards',name:m,time:123}]};
      throw Error(m);
    }}
  };
  ctx.globalThis=ctx;
  await require('./frontend-test-helper.cjs').runFrontend(code,ctx);await flush();
  return {win,replaceQuery(key){
    queries.set(JSON.stringify(key),{groups:[]});
    onQuery({type:'observerAdded',query:{queryKey:key,observers:[]}});
  },state:win.testCache,storage,calls,queries,apps,links,select:n=>win.MainWindowBrowserManager.m_lastLocation.pathname='/library/app/'+n,advance:ms=>now+=ms,setUser:n=>user=n,setScan:r=>scanResponse=r,setIgdb:r=>igdbResponse=r};
}
(async()=>{
  const cleanupStore=new Map([['PhalkLocalAchievements.igdb.v2.events.12','old'],['PhalkLocalAchievements.igdb.v2.search.game','old'],['other.plugin','keep']]);
  await setup(cleanupStore);
  assert.equal(cleanupStore.get('PhalkLocalAchievements.igdb.v2.events.12'),'old','Startup does not run legacy cache resets');
  assert.equal(cleanupStore.get('PhalkLocalAchievements.igdb.v2.search.game'),'old');
  assert.equal(cleanupStore.get('other.plugin'),'keep');
  const first=await setup();
  assert.deepEqual(first.calls.filter(([m])=>m==='GetFrontendCache').map(([,args])=>JSON.parse(args.payload).namespace),['library'],'Startup only reads library cache');
  await Promise.all([first.state.loadSteamDetails(native),first.state.loadSteamDetails(native)]);
  await flush();
  assert.equal(first.calls.filter(([m])=>m==='SteamGameDetails').length,1);
  const restart=await setup(first.storage);
  restart.win.appDetailsStore={GetAppData:()=>details};
  const details={};
  restart.state.acceptLinks({[id]:{steam_appid:native,name:'Local'}});
  await restart.state.prepareSteamMetadata(id,native);
  assert.equal(details.descriptionsData.strSnippet,'Cached story');
  assert.equal(restart.calls.filter(([m])=>m==='SteamGameDetails').length,0);
  restart.advance(86400001);
  await restart.state.loadSteamDetails(native);
  assert.equal(restart.calls.filter(([m])=>m==='SteamGameDetails').length,1);
  const empty=await setup();
  empty.select(id);
  empty.setScan([]);
  await empty.state.scan();
  await saveCache(empty,'achievements');
  const emptyRestart=await setup(empty.storage);
  emptyRestart.select(id);
  await emptyRestart.state.scan();
  assert.equal(emptyRestart.calls.filter(([m])=>m==='ScanLocal').length,0);
  await emptyRestart.state.scan(true);
  assert.equal(emptyRestart.calls.filter(([m])=>m==='ScanLocal').length,1);
  const oldEmpty=await setup();
  oldEmpty.state.writeFrontendCache('achievements','PhalkLocalAchievements.rows.v3.42.'+id,{at:1000000000,empty:true});
  oldEmpty.select(id);
  await oldEmpty.state.scan();
  assert.equal(oldEmpty.state.rows.get(id).unlocks.WIN,123,'Retry old empty scans after updating launcher recognition');
  const x=await setup();x.select(id);await x.state.scan();
  const key='PhalkLocalAchievements.rows.v3.42.'+id;
  await saveCache(x,'achievements');
  assert.equal(persisted(x.storage,42,'achievements',key).row.unlocks.WIN,123);
  assert(!x.storage.has(key),'Achievement rows must not be written to Local Storage');
  assert.equal(x.calls.filter(([m])=>m==='ScanLocal').length,1);
  const y=await setup(x.storage,1000001000);y.select(id);
  await Promise.all(['achievements','definitions'].map(n=>y.state.loadFrontendCache(n)));
  y.state.prepareSelected();await flush();
  assert.equal(y.state.rows.get(id).unlocks.WIN,123,'Restore selected before any scan');
  assert(y.queries.has(JSON.stringify(['achievements',id,'schema'])));
  await y.state.scan();assert.equal(y.calls.filter(([m])=>m==='ScanLocal').length,0,'Fresh progress avoids a forced scan on opening');
  y.advance(61000);await y.state.scan();
  assert.equal(y.calls.filter(([m])=>m==='ScanLocal').length,0,'The same page respects the five-minute interval');
  y.advance(240000);let finish;y.setScan(new Promise(r=>finish=r));const task=y.state.scan();
  assert.equal(y.state.rows.get(id).unlocks.WIN,123,'Stale data remains visible during refresh');
  finish([]);await task;assert.equal(y.state.rows.get(id).unlocks.WIN,123,'Empty result preserves positive cache');
  y.setScan([row]);await y.state.scan(true);
  await saveCache(y,'achievements');
  assert(persisted(x.storage,42,'achievements',key).at>1000000000,'Unchanged positive refresh updates timestamp');
  y.setUser(43);y.state.prepareSelected();assert(!y.state.rows.has(id),'Account isolation');
  y.select(native);y.state.prepareSelected();assert(!y.state.rows.has(native));
  assert(!persisted(x.storage,42,'achievements','PhalkLocalAchievements.rows.v3.42.123'));
  await y.state.loadFrontendCache('achievements');
  assert.equal(y.state.readFrontendCache('achievements',key),null,'Another account cannot restore the previous account cache');
  const old=new Map([['PhalkLocalAchievements.rows.v1.42',JSON.stringify({at:1000000000,rows:[row]})]]);
  const legacy=await setup(old);legacy.select(id);legacy.state.prepareSelected();
  assert(!legacy.state.rows.has(id),'Legacy achievement rows are not restored');
  assert(!old.has(key),'Legacy achievement rows are not migrated');
  const a=await setup();a.select(id);
  await Promise.all([a.state.searchIgdb('Local'),a.state.searchIgdb('local')]);
  assert.equal(a.calls.filter(([m])=>m==='SearchIgdbGames').length,1,'Deduplicated IGDB query');
  await a.state.fetchMedia(id,a.links[id]);assert.equal(a.state.getMedia(id)[0].image,'abc');
  await saveCache(a,'igdb');
  const b=await setup(a.storage,1000001000);b.select(id);
  await b.state.loadFrontendCache('igdb');
  assert.equal(b.state.getMedia(id)[0].image,'abc','IGDB gallery restores after cache hydration');
  await b.state.fetchMedia(id,b.links[id]);assert.equal(b.calls.filter(([m])=>m==='SearchIgdbGames').length,0);
  b.advance(8*86400000);b.setIgdb({error:'Offline'});await b.state.fetchMedia(id,b.links[id]);assert.equal(b.state.getMedia(id)[0].image,'abc','Offline keeps gallery');
  b.state.acceptLinks({[id]:{name:'Different',igdb_id:99,overrides:{description:'Different'}}});assert.equal(b.state.getMedia(id).length,0,'No media leakage on relink');
  b.setIgdb({items:[]});await b.state.searchIgdb('Missing');await b.state.searchIgdb('missing');assert.equal(b.calls.filter(([m,args])=>m==='SearchIgdbGames'&&args.term.toLowerCase()==='missing').length,1);
  const feed=await setup();feed.select(id);await feed.state.fetchIgdbEvents(id,feed.links[id]);await feed.state.fetchIgdbHighlights(id,feed.links[id]);
  await feed.state.fetchIgdbEvents(id,feed.links[id]);await feed.state.fetchIgdbHighlights(id,feed.links[id]);
  assert.equal(feed.calls.filter(([m])=>m==='GetIgdbEvents').length,1);assert.equal(feed.calls.filter(([m])=>m==='GetIgdbHighlights').length,1);
  await saveCache(feed,'igdb');
  const feedReload=await setup(feed.storage,1000001000);feedReload.select(id);await feedReload.state.fetchIgdbEvents(id,feedReload.links[id]);await feedReload.state.fetchIgdbHighlights(id,feedReload.links[id]);
  assert.equal(feedReload.calls.filter(([m])=>m==='GetIgdbEvents'||m==='GetIgdbHighlights').length,0,'Feed restored without a network call');
  assert.equal(feedReload.state.igdbHighlights.get(id).items[0].id,'awards');
  const newLink={name:'New',igdb_id:99,overrides:{description:'Other'}};feedReload.state.acceptLinks({[id]:newLink});
  feedReload.state.writeFrontendCache('igdb','PhalkLocalAchievements.igdb.v2.highlights.v3.99',{at:1000001000,game:'99',items:[{id:'new',name:'New',time:123}]});
  await saveCache(feedReload,'igdb');
  await feedReload.state.fetchIgdbHighlights(id,newLink);assert.equal(feedReload.state.igdbHighlights.get(id).items[0].id,'new','Relinking restores the new game cache');
  const epicRow={appid:String(id),source:'epic',achievements:[{id:'WIN',name:'Win'}],unlocks:{WIN:123}};
  const e=await setup();e.setScan([epicRow]);e.select(id);await e.state.scan();
  assert(e.queries.has(JSON.stringify(['achievements',id,'schema'])),'Epic row is published through the shared scanner');
  await saveCache(e,'achievements');
  assert.equal(persisted(e.storage,42,'achievements',key).row.source,'epic');
  const er=await setup(e.storage,1000001000);er.select(id);
  await Promise.all(['achievements','definitions'].map(n=>er.state.loadFrontendCache(n)));
  er.state.prepareSelected(id,true);await flush();
  assert.equal(er.state.rows.get(id).source,'epic','Cached Epic row restores before a scan');
  assert(er.queries.has(JSON.stringify(['achievements',id,'schema'])));
  const steamKey=['achievements',id,'schema_v2'];
  er.replaceQuery(steamKey);
  await flush();
  assert.equal(er.queries.get(JSON.stringify(steamKey)).groups[0].achievements[0].api_name,'WIN');
  er.setScan([{...epicRow,unlocks:{WIN:456}}]);
  await er.state.scan();
  assert.equal(er.state.rows.get(id).unlocks.WIN,456,'Revalidate cached Epic progress once per session');
  await er.state.scan();
  assert.equal(er.calls.filter(([m])=>m==='ScanLocal').length,1);
  const storeRetry=await setup(empty.storage);
  storeRetry.win.PhalkGOG={isStoreShortcut:n=>n===id};
  storeRetry.select(id);
  storeRetry.setScan([{...epicRow,source:'gog'}]);
  await storeRetry.state.scan();
  assert.equal(storeRetry.state.rows.get(id).source,'gog','Empty cache must not block GOG');
  assert(storeRetry.queries.has(JSON.stringify(['achievements',id,'schema_v2'])));
  console.log('Per-account cache, Epic row restore, stale data, legacy isolation, IGDB deduplication and native isolation passed');
})().catch(e=>{console.error(e);process.exitCode=1});
