const fs=require('fs'),vm=require('vm'),assert=require('assert');
const source=fs.readFileSync('.millennium/Dist/index.js','utf8');
const code=source.slice(source.indexOf('  // Adapt only shortcut controller metadata;'),source.indexOf('  window.PhalkNonSteamLibrary={refresh:'));
class Overview {
 constructor(id,support=0,categories=[22]){this.appid=id;this.xbox_controller_support=support;this.m_setStoreCategories=new Set(categories);this.display_name='Game '+id;this.minutes_playtime_forever=42;}
 BHasStoreCategory(id){return this.m_setStoreCategories.has(id);}
 get store_category(){return [...this.m_setStoreCategories];}
 BHasObservables(){return false;}
}
class ObservableOverview extends Overview {BHasObservables(){return true;}}
class AppMap extends Map {
 intercept_(fn){this.interceptor=fn;return ()=>{this.interceptor=undefined;};}
 set(key,newValue){const change=this.interceptor?.({newValue})||{newValue};return super.set(key,change.newValue);}
}
const native=new Overview(123,1,[18,57,58,59]);
function app(id){return new Overview(id);}
const linkedId=3000000001,localId=3000000002,remoteId=3000000003;
const persisted=new Map();
let links={'3000000001':{steam_appid:123},'3000000003':{steam_appid:456}},calls=[],patch,dialog;
const initial=app(linkedId),initialLocal=new ObservableOverview(localId),initialRemote=app(remoteId);
const apps=new AppMap([[123,native],[linkedId,initial],[localId,initialLocal],[remoteId,initialRemote]]);
const linkedDetails={bStorePagePublished:false},localDetails={bStorePagePublished:false},nativeDetails={bStorePagePublished:true};
const details=new Map([[linkedId,{details:linkedDetails}],[localId,{details:localDetails}],[123,{details:nativeDetails}]]);
const playOriginal=new Map([[localId|0,{app:initialLocal}]]),metadataOriginal=new Map([[linkedId,{overview:initial}]]);
const runtime={jsxs(){}},menu={tz(){},kt(){}},React={createElement:(type,props,...children)=>({type,props,children})};
const modules={62540:runtime,12711:menu,63696:React,7727:{we:()=> 'Power'},8589:{g2(){}},12302:{pg:e=>dialog=e}};
function webpack(id){if(id===94601)throw Error("Removed Steam webpack module");return modules[id]}webpack.m={1:1};
const ctx={console,Map,Set,WeakMap,Symbol,Number,Object,JSON,Date,Promise,playOriginal,metadataOriginal,window:{appStore:{m_mapApps:apps,GetAppOverviewByAppID:id=>apps.get(id)},appDetailsStore:{m_mapAppData:details},MILLENNIUM_API:{beforePatch:(obj,key,fn)=>(patch=fn,{unpatch(){}})}},cacheRead:key=>persisted.get(key),cacheWrite:(key,value)=>persisted.set(key,value),getWebpack:()=>webpack,linksReady:true,stopped:false,linked:id=>links[id],rpc:async(method,args)=>{calls.push([method,args]);return {categories:[{id:28}]}},setTimeout:()=>1,clearTimeout(){},log(){}};
ctx.loadSteamDetails=native=>ctx.rpc("SteamGameDetails",{appid:native});
ctx.installShortcutClassification=()=>{};
ctx.viewedApp=()=>remoteId;
ctx.cloudWatches=new Map();
vm.createContext(ctx);vm.runInContext(code+'\nthis.syncSelectedController=syncSelectedController;this.syncControllerPanel=syncControllerPanel;this.stopControllers=stopControllers;this.cachedControllerDetails=cachedControllerDetails;',ctx);
(async()=>{
 const release=ctx.observeStoreOverviews(overview=>{overview.receivedBeforePublication=true;});
 const pending=app(3000000004);
 apps.set(pending.appid,pending);
 assert.equal(apps.get(pending.appid).receivedBeforePublication,true);
 release();
 apps.delete(pending.appid);
 ctx.syncSelectedController(linkedId);assert.equal(apps.get(linkedId).xbox_controller_support,1,'Selected game gets controller metadata before the background timer');
 assert.equal(apps.get(localId).xbox_controller_support,0,'Immediate sync only updates the selected game');
 ctx.syncControllerPanel(linkedId);
 assert.equal(details.get(linkedId).details.bStorePagePublished,true,'Linked shortcut exposes the native controller panel');
 assert.notStrictEqual(details.get(linkedId).details,linkedDetails,'Panel updates replace the details reference');
 assert.equal(linkedDetails.bStorePagePublished,false,'Original details remain unchanged');
 ctx.syncControllerPanel(123);
 assert.equal(details.get(linkedId).details.bStorePagePublished,true,'Shortcut panel remains available until unload');
 assert.strictEqual(details.get(123).details,nativeDetails);
 assert.equal(nativeDetails.bStorePagePublished,true);
 ctx.syncControllerPanel(localId);
 assert.equal(details.get(localId).details.bStorePagePublished,true,'Unlinked shortcut exposes the native controller panel');
 assert.notStrictEqual(details.get(localId).details,localDetails);
 assert.equal(localDetails.bStorePagePublished,false);
 ctx.viewedApp=()=>linkedId;
 ctx.syncSelectedController(linkedId);
 assert.strictEqual(apps.get(localId),initialLocal,'Unfocused shortcuts are untouched');
 assert.strictEqual(apps.get(remoteId),initialRemote);
 assert.equal(calls.length,0);
 ctx.viewedApp=()=>localId;
 ctx.syncSelectedController(localId);
 ctx.viewedApp=()=>remoteId;
 ctx.syncSelectedController(remoteId);
 let linkedApp=apps.get(linkedId),localApp=apps.get(localId);
 assert.notStrictEqual(linkedApp,initial,'Native map publishes a new plain overview');assert.notStrictEqual(localApp,initialLocal,'Native map publishes a new observable overview');assert(localApp instanceof ObservableOverview);assert.equal(localApp.minutes_playtime_forever,42);assert.strictEqual(playOriginal.get(localId|0).app,localApp);assert.strictEqual(metadataOriginal.get(linkedId).overview,linkedApp);
 assert.strictEqual(linkedApp.BHasStoreCategory,Overview.prototype.BHasStoreCategory);assert.equal(linkedApp.xbox_controller_support,1);assert(linkedApp.BHasStoreCategory(18));assert(!linkedApp.BHasStoreCategory(28));assert(linkedApp.BHasStoreCategory(58));assert(linkedApp.BHasStoreCategory(59));assert(linkedApp.BHasStoreCategory(22));assert.equal(localApp.xbox_controller_support,2);assert(localApp.BHasStoreCategory(28));assert(localApp.store_category.includes(28));
 await new Promise(r=>setImmediate(r));ctx.syncSelectedController(remoteId);let remoteApp=apps.get(remoteId);assert.equal(remoteApp.xbox_controller_support,2);assert(remoteApp.BHasStoreCategory(28));assert.strictEqual(apps.get(linkedId),linkedApp,'Unchanged data does not replace overview');
 assert(ctx.cachedControllerDetails(456)?.categories.has(28),'Store compatibility is cached in memory');
 assert.equal(persisted.size,0,'Controller metadata must not be persisted');
 const restartedApp=app(remoteId),restartedApps=new AppMap([[remoteId,restartedApp]]);let restartedCalls=0;
 const originalPatch=patch;
 const restarted={...ctx,window:{...ctx.window,appStore:{m_mapApps:restartedApps,GetAppOverviewByAppID:()=>undefined}},rpc:async()=>{restartedCalls++;return {categories:[{id:18}]} }};
 restarted.loadSteamDetails=native=>restarted.rpc("SteamGameDetails",{appid:native});
 vm.createContext(restarted);vm.runInContext(code+'\nthis.syncSelectedController=syncSelectedController;this.cachedControllerDetails=cachedControllerDetails;',restarted);
 assert.equal(restarted.cachedControllerDetails(456),undefined,'A new instance starts without cached controller metadata');
 restarted.syncSelectedController(remoteId);
 await new Promise(r=>setImmediate(r));
 assert.equal(restartedCalls,1,'A new instance retrieves fresh compatibility metadata');
 assert(restarted.cachedControllerDetails(456)?.categories.has(18));
 assert.equal(restartedApps.get(remoteId).xbox_controller_support,1);
 assert(restartedApps.get(remoteId).BHasStoreCategory(18));
 assert(ctx.cachedControllerDetails(456)?.categories.has(28),'Instances keep independent caches');
 assert.equal(persisted.size,0);
 patch=originalPatch;
 const backgroundReplacement=app(localId);
 apps.set(localId,backgroundReplacement);
 assert.equal(backgroundReplacement.xbox_controller_support,0);
 ctx.viewedApp=()=>linkedId;
 const nativeReplacement=new Overview(linkedId,0,[23]);apps.set(linkedId,nativeReplacement);assert.strictEqual(apps.get(linkedId),nativeReplacement);assert(nativeReplacement.BHasStoreCategory(18),'Incoming data adapted before publication');assert(nativeReplacement.BHasStoreCategory(23));
 links[linkedId]={};ctx.syncSelectedController(linkedId);linkedApp=apps.get(linkedId);assert.equal(linkedApp.xbox_controller_support,2);assert(linkedApp.BHasStoreCategory(28));assert(!linkedApp.BHasStoreCategory(18));assert(!linkedApp.BHasStoreCategory(58));assert(linkedApp.BHasStoreCategory(23));
 ctx.stopped=true;ctx.stopControllers();
 assert.equal(details.get(localId).details.bStorePagePublished,false,'Unloading restores unlinked shortcut details');
 assert.equal(details.get(linkedId).details.bStorePagePublished,false,'Unloading restores linked shortcut details');
 assert.strictEqual(details.get(123).details,nativeDetails,'Native game details remain untouched');
 assert.equal(nativeDetails.bStorePagePublished,true);
 assert.equal(apps.get(localId).xbox_controller_support,0);
 assert(!apps.get(localId).BHasStoreCategory(28));
 assert(apps.get(localId).BHasStoreCategory(22));
 assert.deepStrictEqual(apps.get(linkedId).store_category,[23]);
 assert(!apps.interceptor);
 console.log('Controller compatibility, panel visibility and cleanup passed');
})().catch(e=>{console.error(e);process.exit(1)});
