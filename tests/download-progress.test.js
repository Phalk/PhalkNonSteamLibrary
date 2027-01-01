const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
for(const module of ['GOGLibrary','EpicGamesLibrary']){
 const source=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
 const start=source.indexOf('  const cachedNames=new Map();');
 const end=source.indexOf('  async function stopAfterSteam',start);
 const map=new Map([['0',[{appid:123,overall_percent_complete:25}]]]);
 const data={display_status:9,status_percentage:0,installed:false};
 const overview={appid:3000000000,local_per_client_data:data,per_client_data:[data]};
 const events=[];
 const context={window:{downloadsStore:{m_DownloadItems:map},collectionStore:{OnAppOverviewChange:(apps,removed)=>{assert.deepEqual(Array.from(removed),[]);if(context.lastJob.state==='running'){
   const item=map.get('0').find(entry=>entry.appid===overview.appid);
   assert.equal(item?.overall_percent_complete,data.status_percentage);
  }
  events.push(apps);}},appStore:{GetAppOverviewByAppID:()=>overview}},stopped:false,api:null,patchUndo:[],appIds:new Map([['game',3000000000]]),lastJob:{app_name:'game',state:'running',stage:'game',progress:42},syncOverview:()=>{data.display_status=7;data.status_percentage=42;}};
 context.libraryCache=undefined;
 context.source=module==='GOGLibrary'?'gog':'epic';
 delete context.syncOverview;
 context.overviewStatus=new WeakMap();
 context.starting=false;
 context.byId=id=>Number(id)>>>0===3000000000?{app_name:'game',installed:false}:undefined;
 assert.ok(start>=0&&end>start,'Shared download functions not found');
 vm.createContext(context);vm.runInContext(source.slice(start,end),context);
 const apps=new Map([[overview.appid|0,overview]]);
 context.window.appStore.m_mapApps=apps;
 context.window.appStore.GetAppOverviewByAppID=id=>apps.get(id|0);
 context.playOriginal=new Map();
 context.metadataOriginal=new Map();
 context.controllerSaved=new WeakMap();
 vm.runInContext(source.slice(source.indexOf('  function publishOverview('),source.indexOf('  function publishController(')),context);
 context.window.PhalkNonSteamLibrary={publishOverview:context.publishOverview};
 context.refreshSteam();assert.equal(events.length,1);
 assert.notEqual(apps.get(overview.appid|0),overview);
 assert.equal(events[0][0],apps.get(overview.appid|0));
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
  const start=source.indexOf('  function refreshSteam(activeId,subset){'),end=source.indexOf('  async function stopAfterSteam',start);
  const overviewStart=source.indexOf('  const cachedNames=new Map();');
  const overviewEnd=source.indexOf('  function syncOverview(',overviewStart);
  assert.ok(overviewStart>=0&&overviewEnd>overviewStart);
  const id=3000000000+index;
  const context={stopped:false,window:{downloadsStore:{m_DownloadItems:map},appStore:{GetAppOverviewByAppID:()=>({appid:id,local_per_client_data:{display_status:7}})}},
   api:null,patchUndo:[],appIds:new Map([['game'+index,id]]),lastJob:{app_name:'game'+index,state:'running',stage:'game',progress:42+index},syncOverview:()=>{}};
  context.libraryCache=undefined;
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
    BIsPerClientDataLocal:client=>client===data||client===localData,
    BIsSelectedClientLocal:()=>true
   };
   const notifications=[];
   const rendered=[],timers=new Map(),errors=[];
   let sequence=0,progress=0;
   const renderedDetails=[];
   class NativeStatus{
    constructor(){
     this.props={overview};
     this.state={unGameActionID:0};
    }
    GetProgressBarPct(){return data.status_percentage;}
    GetDetailsText(){return '';}
    forceUpdate(){
     rendered.push(this.GetProgressBarPct());
     renderedDetails.push(this.GetDetailsText());
    }
   }
   const originalDetails=NativeStatus.prototype.GetDetailsText;
   const component=new NativeStatus();
   const listUpdates=[];
   const row={props:{item:{appid:overview.appid}},forceUpdate(){listUpdates.push(data.status_percentage);}};
   const fiber={stateNode:component,return:{stateNode:row,return:null}};
   const doc={querySelectorAll:()=>[{'__reactFiber$test':fiber}]};
   const context={
    console,document:doc,source,stopped:false,
    api:null,patchUndo:[],starting:false,lastJob:undefined,libraryCache:undefined,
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
    extract('  function isPreparingDownload(','  function reportError(')+
    extract('  function publishJob(','  function registerSettings()'),
    context
   );
   context.window.PhalkNonSteamLibrary.refreshPlayBar=context.refreshPlayBar;
   context.window[source==='gog'?'PhalkGOG':'PhalkEpicGames']={
    isPreparingDownload:context.isPreparingDownload
   };
   await context.startOperation('install',game);
   assert.ok(renderedDetails.includes('Preparing to download...'),
    'Pending start must render preparation status');

   const activeJob={...context.lastJob};
   for(const action of ['install','update']){
    for(const stage of ['starting','tool','auth','manifest']){
     context.publishJob({...activeJob,action,stage});
     assert.equal(component.GetDetailsText(),'Preparing to download...');
     assert.equal(renderedDetails.at(-1),'Preparing to download...');
     assert.equal(context.window.downloadsStore.m_DownloadItems.get('0').length,0,
      'Preparation must not create a download queue item');
     assert.equal(context.isPreparingDownload(123),false);
     assert.equal(context.isPreparingDownload(id|0),true);

     overview.BIsSelectedClientLocal=()=>false;
     assert.equal(component.GetDetailsText(),'');
     overview.BIsSelectedClientLocal=()=>true;

     component.state.unGameActionID=1;
     assert.equal(component.GetDetailsText(),'');
     component.state.unGameActionID=0;

     component.props.strGameActionDetailsOverride='Native override';
     assert.equal(component.GetDetailsText(),'');
     delete component.props.strGameActionDetailsOverride;
    }
   }

   for(const action of ['import','uninstall','prepare']){
    context.lastJob={...activeJob,action,stage:'starting'};
    assert.equal(context.isPreparingDownload(id),false);
    assert.equal(component.GetDetailsText(),'');
   }

   for(const state of ['paused','cancelled','error','done']){
    context.lastJob={...activeJob,state,stage:'starting'};
    assert.equal(context.isPreparingDownload(id),false);
    assert.equal(component.GetDetailsText(),'');
   }

   context.stopped=true;
   context.lastJob={...activeJob,stage:'starting'};
   assert.equal(context.isPreparingDownload(id),false);
   context.stopped=false;

   context.publishJob(activeJob);
   assert.equal(component.GetDetailsText(),'0%');
   console.log(source+': preparation, transition and isolation passed; signed='+signed);
   assert.equal(data.display_status,7);
   assert.equal(rendered.at(-1),0,'Initial native bar must render');
   assert.equal(renderedDetails.at(-1),'0%');
   for(progress of [12,25,42,49,75,99,100]){
    const pending=[...timers].find(([,t])=>t.fn.name==='installStatusPoll');
    assert.ok(pending,'Polling stopped unexpectedly');
    timers.delete(pending[0]);
    await pending[1].fn();
    assert.equal(data.status_percentage,progress,'Overview progress');
    assert.equal(notifications.at(-1),progress,'Steam must receive a notification when selected local client progress changes');
    assert.equal(rendered.at(-1),progress,'Native bar must refresh without focus change');
    assert.equal(renderedDetails.at(-1),progress+'%','Native details must refresh without focus change');
    assert.equal(context.window.downloadsStore.m_DownloadItems.get('0')[0].overall_percent_complete,progress);
    assert.equal(errors.length,0);
   }
    let bits=false;
    const formatCalls=[];
    context.window.settingsStore={
     GetClientSetting:key=>{
      assert.equal(key,'download_rate_bits_per_s');
      return [bits];
     }
    };
    context.window.SP_REACT={
     cloneElement:(element,props)=>({
      ...element,props:{...element.props,...props}
     })
    };
    context.testFormatter=(value,options)=>{
     formatCalls.push({value,options});
     return (value/1000000).toFixed(1)+(options.bValueIsInBytes?' MB/s':' Mbps');
    };
    vm.runInContext('nativeDownloadFormatter=testFormatter',context);

    context.publishJob({...context.lastJob,progress:42,download_speed:100});
    assert.equal(listUpdates.at(-1),42);
    assert.equal(renderedDetails.at(-1),'42% (104.9 MB/s)');
    assert.equal(formatCalls.at(-1).value,104857600);
    assert.equal(formatCalls.at(-1).options.bUseBinary1K,false);
    assert.equal(formatCalls.at(-1).options.bValueIsRate,true);
    assert.equal(formatCalls.at(-1).options.nDigitsAfterDecimal,1);

    const beforeSpeedChange=renderedDetails.length;
    context.publishJob({...context.lastJob,download_speed:50});
    assert.ok(renderedDetails.length>beforeSpeedChange,
     'Speed-only changes must refresh the native bar');
    assert.equal(renderedDetails.at(-1),'42% (52.4 MB/s)');

    bits=true;
    assert.equal(component.GetDetailsText(),'42% (419.4 Mbps)');
    assert.equal(formatCalls.at(-1).value,419430400);
    assert.equal(formatCalls.at(-1).options.bValueIsInBytes,false);
    bits=false;

    function NativeListStatus(props){
     const nNetworkBytesPerSecond=0;
     const token='#DisplayStatus_Percent_Fmt';
     return {props:{status:'42%',appName:props.strName}};
    }
    const listProps={item:overview,strName:'Game'};
    const ListStatus=context.downloadListType(NativeListStatus,listProps);
    assert.notEqual(ListStatus,NativeListStatus);
    assert.equal(ListStatus(listProps).props.status,'42% (52.4 MB/s)');
    assert.equal(context.downloadListType(NativeListStatus,listProps),ListStatus);

    const nativeListProps={...listProps,item:{...overview,appid:123}};
    assert.equal(ListStatus(nativeListProps).props.status,'42%');

    overview.BIsSelectedClientLocal=()=>false;
    assert.equal(ListStatus(listProps).props.status,'42%');
    overview.BIsSelectedClientLocal=()=>true;

    context.publishJob({...context.lastJob,download_speed:undefined});
    assert.equal(component.GetDetailsText(),'42%');
    assert.equal(ListStatus(listProps).props.status,'42%');

    context.publishJob({...context.lastJob,download_speed:50});
    vm.runInContext('nativeDownloadFormatter=undefined;downloadFormatterPending=true',context);
    assert.equal(component.GetDetailsText(),'42%',
     'Missing native formatter must not break percentage');
    vm.runInContext('nativeDownloadFormatter=testFormatter',context);

    context.publishJob({...context.lastJob,state:'paused',progress:42});
    assert.equal(component.GetDetailsText(),'42%','Paused download must retain percentage');
    assert.equal(ListStatus(listProps).props.status,'42%',
     'Paused downloads must hide list speed');

   const native=new NativeStatus();
   native.props={overview:{...overview,appid:123}};
   assert.equal(native.GetDetailsText(),'','Native games must remain unchanged');

   overview.BIsSelectedClientLocal=()=>false;
   assert.equal(component.GetDetailsText(),'','Remote clients must remain unchanged');
   overview.BIsSelectedClientLocal=()=>true;

   component.state.unGameActionID=1;
   assert.equal(component.GetDetailsText(),'','Native actions must retain priority');
   component.state.unGameActionID=0;

   component.props.strGameActionDetailsOverride='Native override';
   assert.equal(component.GetDetailsText(),'','Native overrides must retain priority');
   delete component.props.strGameActionDetailsOverride;

   context.publishJob({...context.lastJob,state:'cancelled'});
   assert.equal(component.GetDetailsText(),'','Cancelled downloads must clear percentage');

   context.restoreDownloadDetails();
   assert.equal(NativeStatus.prototype.GetDetailsText,originalDetails);
   console.log(source+': continuous polling, native bar, percentage, pause and cleanup passed; signed='+signed);
  }
 }
})().catch(error=>{console.error(error);process.exitCode=1;});
