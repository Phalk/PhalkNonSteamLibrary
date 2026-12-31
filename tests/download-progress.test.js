const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
for(const module of ['GOGLibrary','EpicGamesLibrary']){
 const source=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
 const start=source.indexOf('  function overviewFor(');
 const end=source.indexOf('  async function stopAfterSteam',start);
 const map=new Map([['0',[{appid:123,overall_percent_complete:25}]]]);
 const data={display_status:9,status_percentage:0,installed:false};
 const overview={appid:3000000000,local_per_client_data:data};
 const events=[];
 const context={window:{downloadsStore:{m_DownloadItems:map},collectionStore:{OnAppOverviewChange:(apps,removed)=>{assert.deepEqual(Array.from(removed),[]);events.push(apps);}},appStore:{GetAppOverviewByAppID:()=>overview}},stopped:false,api:null,patchUndo:[],appIds:new Map([['game',3000000000]]),lastJob:{app_name:'game',state:'running',stage:'game',progress:42},syncOverview:()=>{data.display_status=7;data.status_percentage=42;}};
 context.source=module==='GOGLibrary'?'gog':'epic';
 delete context.syncOverview;
 context.overviewStatus=new WeakMap();
 context.starting=false;
 context.byId=id=>Number(id)>>>0===3000000000?{app_name:'game',installed:false}:undefined;
 assert.ok(start>=0&&end>start,'Shared download functions not found');
 vm.createContext(context);vm.runInContext(source.slice(start,end),context);
 context.refreshSteam();assert.equal(events.length,1);
 assert.equal(data.display_status,7);
 assert.equal(data.status_percentage,42);
 for(const progress of [43,51,67,89,99]){
  context.lastJob={...context.lastJob,progress};
  context.refreshSteam();
  assert.equal(data.status_percentage,progress,'Overview must update without changing focus');
  assert.equal(map.get('0').find(x=>x.appid===3000000000).overall_percent_complete,progress);
 }
 context.lastJob={...context.lastJob,progress:42};
 context.refreshSteam();
 const item=map.get('0').find(x=>x.appid===3000000000);assert.equal(item.overall_percent_complete,42);assert.equal(item.paused,false);assert.equal(item.update_type_info.length,3);
 for(const [type,info] of item.update_type_info.entries()){
  assert.equal(info.completed,false);assert.equal(info.has_update,type===0);
  assert.equal(info.progress.length,7);
  for(const stage of info.progress){assert.equal(stage.bytes_in_progress,0);assert.equal(stage.bytes_total,0);}
 }
 // Exercise the installed Steam renderer and reducers responsible for the crash.
 const steamPath=(process.env['ProgramFiles(x86)']||'C:/Program Files (x86)')+'/Steam/steamui/chunk~5ad53110ba.js';
 const steam=fs.readFileSync(steamPath,'utf8');
 const rendererStart=steam.indexOf('var xUr=')+'var xUr='.length;
 const rendererEnd=steam.indexOf(',SUr=',rendererStart);
 assert.ok(rendererStart>6&&rendererEnd>rendererStart,'Steam download renderer not found');
 const renderContext={et:()=>false,Y:{jsx:(component,props)=>({component,props}),jsxs:(component,props)=>({component,props})},
  gi:'content',Mte:'workshop',Aie:'shader',GZ:'icon',mn:{k_EAppUpdateContentType_Content:0,k_EAppUpdateContentType_Workshop:1,k_EAppUpdateContentType_Shader:2}};
 const render=vm.runInNewContext('('+steam.slice(rendererStart,rendererEnd)+')',renderContext);
 const props={item,overview:{update_appid:item.appid},app:{BIsApplicationOrTool:()=>true}};
 const broken={...item,update_type_info:[]};
 assert.throws(()=>render({...props,item:broken}),/completed/,'old incomplete schema must reproduce the crash');
 assert.doesNotThrow(()=>render(props));
 renderContext.et=()=>true;assert.doesNotThrow(()=>render(props));
 const bytesContext={Re:{k_EAppUpdateProgress_Download:2}};
 for(const fn of ['AWt','jWt']){
  const start=steam.indexOf('function '+fn+'('),end=steam.indexOf('}function ',start)+1;
  assert.ok(start>=0&&end>start,'Steam byte reducer not found');
  const reduce=vm.runInNewContext('('+steam.slice(start,end)+')',bytesContext);
  assert.equal(reduce(item),0);
 }

 // Run Steam's real list-replacement callback while an external download runs.
 const updateStart=steam.indexOf('OnDownloadItems(e,t){');
 const updateEnd=steam.indexOf('get report()',updateStart);
 assert.ok(updateStart>=0&&updateEnd>updateStart);
 const nativeCallback=vm.runInNewContext('({'+steam.slice(updateStart,updateEnd)+'})').OnDownloadItems;
 const downloadStore=context.window.downloadsStore;
 downloadStore.m_mapRecentDownloadPreviousBuilds=new Map();
 downloadStore.UpdateRecentlyCompleted=()=>{};
 downloadStore.m_fnCallbackDownloadItemsChanged={Dispatch:()=>{
   assert.ok(map.get('0').some(x=>x.appid===3000000000),'external progress missing at native dispatch');
 }};
 for(let percent=26;percent<=30;percent++){
  const nativeItem={appid:123,overall_percent_complete:percent,active:true,queue_index:0,buildid:7};
  context.lastJob.progress=percent+20;
  nativeCallback.call(downloadStore,true,[{remote_client_id:'0',item_data:[nativeItem]}]);
  assert.equal(map.get('0')[0],nativeItem,'native download must retain identity');
  assert.equal(nativeItem.queue_index,0);
  const external=map.get('0').find(x=>x.appid===3000000000);
  assert.equal(external.overall_percent_complete,percent+20);
  assert.equal(external.queue_index,1);
 }
 context.lastJob.state='paused';context.refreshSteam();assert.equal(map.get('0')[1].paused,true);
 context.lastJob.state='done';context.refreshSteam();assert.equal(map.get('0').length,1);assert.equal(map.get('0')[0].appid,123);
 for(const undo of context.patchUndo.reverse())undo();
 assert.equal(map.__phalkDownloadItemsAdapter,undefined);
 console.log(module+': native download item, pause state, completion cleanup, notification passed');
}

// Both stores share one merge boundary; unloading one must retain the other.
{
 const native={appid:123,overall_percent_complete:25,active:true,queue_index:0};
 const map=new Map([['0',[native]]]),originalSet=map.set;
 const contexts=[];
 for(const [index,module] of ['GOGLibrary','EpicGamesLibrary'].entries()){
  const source=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
  const start=source.indexOf('  function refreshSteam(){'),end=source.indexOf('  async function stopAfterSteam',start);
  const overviewStart=source.indexOf('  function overviewFor(');
  const overviewEnd=source.indexOf('  function syncOverview(',overviewStart);
  assert.ok(overviewStart>=0&&overviewEnd>overviewStart);
  const id=3000000000+index;
  const context={stopped:false,window:{downloadsStore:{m_DownloadItems:map},appStore:{GetAppOverviewByAppID:()=>({appid:id,local_per_client_data:{display_status:7}})}},
   api:null,patchUndo:[],appIds:new Map([['game'+index,id]]),lastJob:{app_name:'game'+index,state:'running',stage:'game',progress:42+index},syncOverview:()=>{}};
  context.source=module==='GOGLibrary'?'gog':'epic';
  vm.createContext(context);
  vm.runInContext(source.slice(overviewStart,overviewEnd)+source.slice(start,end),context);
  context.refreshSteam();contexts.push(context);
 }
 for(let i=0;i<5;i++){
  map.set('0',[native]);
  assert.deepEqual(Array.from(map.get('0'),x=>x.appid),[123,3000000000,3000000001]);
  assert.deepEqual(Array.from(map.get('0'),x=>x.queue_index),[0,1,2]);
 }
 const remote=[{appid:456}];map.set('remote',remote);assert.equal(map.get('remote'),remote);
 for(const undo of contexts[0].patchUndo.reverse())undo();
 assert.deepEqual(Array.from(map.get('0'),x=>x.appid),[123,3000000001]);
 for(const undo of contexts[1].patchUndo.reverse())undo();
 assert.equal(map.set,originalSet);
 assert.deepEqual(Array.from(map.get('0'),x=>x.appid),[123]);
 console.log('Native + GOG + Epic concurrent progress, remote isolation and independent cleanup passed');
}

(async()=>{
 const code=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
 function extract(start,end){
  const a=code.indexOf(start),b=code.indexOf(end,a);
  assert.ok(a>=0&&b>a,'Missing function: '+start);
  return code.slice(a,b);
 }
 for(const source of ['gog','epic']){
  for(const signed of [false,true]){
   const id=3000000000;
   const game={app_name:'game',installed:false};
   const data={display_status:9,status_percentage:0,installed:false};
   const separateClient=source==='epic';
   const localData=separateClient?{...data}:data;
   const overview={
    appid:signed?id|0:id,
    local_per_client_data:localData,
    GetPerClientData:()=>data,
    BIsPerClientDataLocal:client=>client===data||client===localData
   };
   const notifications=[];
   const rendered=[],timers=new Map(),errors=[];
   let sequence=0,progress=0;
   const component={
    props:{overview},
    GetProgressBarPct(){return data.status_percentage;},
    GetDetailsText(){return String(data.status_percentage);},
    forceUpdate(){rendered.push(this.GetProgressBarPct());}
   };
   const fiber={stateNode:component,return:null};
   const doc={querySelectorAll:()=>[{'__reactFiber$test':fiber}]};
   const context={
    console,document:doc,source,stopped:false,
    api:null,patchUndo:[],starting:false,lastJob:undefined,
    statusTimer:undefined,isGog:source==='gog',
    storeName:source,tools:source,collectionName:source,
    games:[game],jobListeners:new Set(),
    appIds:new Map([['game',id]]),
    byId:n=>(Number(n)>>>0)===id?game:undefined,
    savedInstallPath:()=>'',queueMicrotask,
    window:{
     appStore:{GetAppOverviewByAppID:()=>overview},
     collectionStore:{OnAppOverviewChange(apps){
      if(apps.includes(overview))notifications.push(data.status_percentage);
     }},
     downloadsStore:{m_DownloadItems:new Map([['0',[]]])},
     PhalkNonSteamLibrary:{}
    },
    setTimeout(fn,ms){const key=++sequence;timers.set(key,{fn,ms});return key;},
    clearTimeout(key){timers.delete(key);},
    reportError(error){errors.push(error);},
    rpc:async action=>{
     assert.ok(['start','poll'].includes(action));
     return {job:{app_name:'game',action:'install',state:'running',stage:'game',progress}};
    }
   };
   vm.createContext(context);
   vm.runInContext(
    extract('  function steamDataDocuments(','  const retriedCommunityLoaders=')+
    extract('  const overviewStatus=new WeakMap();','  async function stopAfterSteam')+
    extract('  function publishJob(','  function registerSettings()'),
    context
   );
   context.window.PhalkNonSteamLibrary.refreshPlayBar=context.refreshPlayBar;
   await context.startOperation('install',game);
   assert.equal(data.display_status,7);
   assert.equal(rendered.at(-1),0,'Initial native bar must render');
   for(progress of [12,25,49,75,99]){
    const pending=[...timers].find(([,t])=>t.fn.name==='installStatusPoll');
    assert.ok(pending,'Polling stopped unexpectedly');
    timers.delete(pending[0]);
    await pending[1].fn();
    assert.equal(data.status_percentage,progress,'Overview progress');
    assert.equal(notifications.at(-1),progress,'Steam must receive a notification when selected local client progress changes');
    assert.equal(rendered.at(-1),progress,'Native bar must refresh without focus change');
    assert.equal(context.window.downloadsStore.m_DownloadItems.get('0')[0].overall_percent_complete,progress);
    assert.equal(errors.length,0);
   }
   console.log(source+': continuous polling and native bar refresh passed; signed='+signed);
  }
 }
})().catch(error=>{console.error(error);process.exitCode=1;});
