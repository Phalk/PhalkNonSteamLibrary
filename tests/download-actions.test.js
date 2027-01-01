const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
(async()=>{
 for(const module of ['GOGLibrary','EpicGamesLibrary']){
   const source=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
  const game={app_name:'game',installed:false};
  const calls=[];
  const downloads=Object.fromEntries(['EnableAllDownloads','PauseAppUpdate','ResumeAppUpdate','QueueAppUpdate','RemoveFromDownloadList'].map(name=>[name,(...args)=>calls.push([name,...args])]));
  const context={window:{SteamClient:{Downloads:downloads,Installs:{OpenInstallWizard:()=>{},OpenUninstallWizard:()=>{}},Apps:{}},appStore:{GetAppOverviewByAppID:()=>({local_per_client_data:{clientid:'42'}})}},
   lastJob:{app_name:'game',stage:'game',state:'running'},appIds:new Map([['game',3000000000]]),byId:id=>id===3000000000?game:undefined,patchUndo:[],
   pauseJob:async()=>{calls.push(['pause']);context.lastJob.state='paused';},resumeJob:async()=>{calls.push(['resume']);context.lastJob.state='running';},
   cancelJob:async()=>calls.push(['cancel']),startOperation:async(action,g)=>calls.push([action,g.app_name]),reportError:error=>{throw error;}};
  vm.createContext(context);
  const start=source.indexOf('  function patchInstallActions(){'),end=source.indexOf('  const menuPatches',start);
  vm.runInContext(source.slice(start,end)+';patchInstallActions();',context);
  downloads.EnableAllDownloads(false,'0');assert.equal(context.lastJob.state,'paused');assert.ok(calls.some(c=>c[0]==='EnableAllDownloads'));
  downloads.EnableAllDownloads(true,'0');assert.equal(context.lastJob.state,'running');
  downloads.EnableAllDownloads(false,'remote');assert.equal(context.lastJob.state,'running');
  downloads.PauseAppUpdate(3000000000);assert.equal(context.lastJob.state,'paused');
  downloads.ResumeAppUpdate(3000000000);assert.equal(context.lastJob.state,'running');
  game.installed=true;context.lastJob.state='done';
  downloads.ResumeAppUpdate(3000000000);assert.deepEqual(calls.at(-1),['update','game']);
  downloads.QueueAppUpdate(3000000000);assert.deepEqual(calls.at(-1),['update','game']);
  context.window.SteamClient.Installs.OpenInstallWizard([3000000000]);assert.deepEqual(calls.at(-1),['update','game']);
  const overview={appid:3000000000,local_per_client_data:{display_status:11,status_percentage:0,installed:true}};
   context.overviewStatus=new WeakMap();
  context.starting=false;
  const syncStart=source.indexOf('  function localDownloadData('),syncEnd=source.indexOf('  function refreshSteam(activeId,subset)',syncStart);
  vm.runInContext(source.slice(syncStart,syncEnd),context);
  game.update_available=true;context.syncOverview(overview);assert.equal(overview.local_per_client_data.display_status,20);
  game.update_available=false;context.syncOverview(overview);assert.equal(overview.local_per_client_data.display_status,11);
  game.installed=false;
   context.stopped=false;
   context.refreshSteam=()=>context.syncOverview(overview);
   context.storeName=module==='GOGLibrary'?'GOG':'Epic';
   context.tools=module==='GOGLibrary'?'gogdl':'Legendary';
   context.isGog=module==='GOGLibrary';
  context.savedInstallPath=()=>'';
  let rejectStart;
  context.rpc=()=>new Promise((resolve,reject)=>{rejectStart=reject;});
  vm.runInContext(source.slice(source.indexOf('  async function startOperation('),source.indexOf('  function registerSettings()')),context);
  const pending=context.startOperation('install',game);
  assert.equal(overview.local_per_client_data.display_status,7);
  await assert.rejects(context.startOperation('install',game),/already running/);
  rejectStart(Error('offline'));
  await assert.rejects(pending,/offline/);
  assert.equal(overview.local_per_client_data.display_status,9);
  console.log(module+': main Pause/Resume, remote guard, native Update dispatch and UpdateRequired state passed');
 }
})().catch(error=>{console.error(error);process.exitCode=1;});
