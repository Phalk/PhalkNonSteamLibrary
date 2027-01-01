const assert=require('node:assert/strict');
const fs=require('node:fs');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8').replace(
  '  window.PhalkNonSteamLibrary={refresh:',
  '  window.testStoreArt={run:linkAndDownloadStoreArt,cancel:cancelStoreArtworkBatch};\n  window.PhalkNonSteamLibrary={refresh:');

async function run(){
  const id=3377499371,name='Batch Artwork Game';
  const game={id:77,name,description:'Story',media:[]};
  const app={appid:id,display_name:name,custom_images_found:15};
  const links={};
  let linkWrites=0;
  const timers=[];
  const window={appStore:{m_mapApps:new Map([[id,app]])},friendStore:{currentUserSteamID:{GetAccountID:()=>42}},
    appDetailsStore:{GetAppData:()=>({})},location:{pathname:'/library/app/'+id},
    SteamClient:{Apps:{async SetCustomArtworkForApp(){return true;}}}};
  const Millennium={async callServerMethod(_plugin,method,args){
    if(method==='GetSteamLinks')return {links};
    if(method==='GetUserDocument'||method==='GetFrontendCache')return {ok:true,entries:{}};
    if(method==='UpdateFrontendCache')return {ok:true};
    if(method==='ScanLocal')return [];
    if(method==='GetExternalPlaytime')return {};
    if(method==='SearchSteamGames')return {items:{}};
    if(method==='GetSteamGridDBSteamAppId')return {};
    if(method==='SearchIgdbGames')return {items:[game]};
    if(method==='SetSteamLink'){linkWrites++;links[id]=JSON.parse(args.payload);return {ok:true,links};}
    if(method==='ShortcutArtworkMask')return {mask:15};
    if(method==='GetIgdbMedia')return {media:[]};
    if(method==='GetIgdbEvents'||method==='GetIgdbHighlights')return {items:[]};
    if(method==='GetSteamAchievementSchema'||method==='SteamGameDetails')return {};
    throw Error('Unexpected RPC '+method);
  }};
  await require('./frontend-test-helper.cjs').runFrontend(code,{window,document:{querySelectorAll:()=>[]},console,Millennium,
    SteamClient:window.SteamClient,setTimeout(fn){timers.push(fn);return timers.length;},clearTimeout(){},
    queueMicrotask:fn=>Promise.resolve().then(fn),localStorage:{getItem(){},setItem(){}}});
  await new Promise(resolve=>setImmediate(resolve));
  const progress=[];
  const result=await window.testStoreArt.run([{appid:id},{appid:id}],value=>progress.push(value));
  assert.equal(result.total,1,'Batch processing deduplicates shortcut IDs');
  assert.equal(result.completed,1,'Batch processing completes each shortcut once');
  assert.equal(result.linked,1,'Batch processing links an unlinked game using the shared matching flow');
  assert.equal(linkWrites,1);
  assert.equal(links[id].igdb_id,game.id);
  assert.deepEqual(progress.map(item=>item.state),['working','complete']);
  assert.equal(progress[0].index,1);
  assert.equal(progress[0].total,1);
  assert.equal(progress[0].etaSeconds,null,'ETA is unknown before a game completes');
  assert.equal(progress[1].etaSeconds,0,'ETA reaches zero when the batch completes');
  assert(code.includes('ETA ${eta}'),'Store batch status displays the estimated remaining time');
  assert(code.includes('storeArtStatusListeners.add(update)'), 'Reopened settings subscribe to shared artwork operation status');
  assert(code.includes('publishStoreArtStatus(')&&code.includes('Estimated progress:'), 'Progress and ETA are stored outside the settings component');
  const cancelled=await window.testStoreArt.run([{appid:id}],value=>{
    if(value.state==='working')window.testStoreArt.cancel();
  });
  assert.equal(cancelled.cancelled,true,'The manual cancel action stops a batch before processing another game');
  assert.equal(cancelled.completed,0);
  window.PhalkNonSteamLibrary.onDismount();

  const settings=code.slice(code.indexOf("accordion('External accounts'"),code.indexOf("accordion('Maintenance'"));
  assert(settings.indexOf("accordion('External accounts'")<settings.indexOf('window.PhalkEpicGames?.settingsSection?.()'));
  assert(settings.indexOf('window.PhalkEpicGames?.settingsSection?.()')<settings.indexOf('window.PhalkGOG?.settingsSection?.()'));
  assert(settings.indexOf('window.PhalkGOG?.settingsSection?.()')<settings.indexOf("accordion('Game music'"));
  assert(code.indexOf("ui.button?.('Add all'")<code.indexOf("ui.button?.(artRunning?'Cancel operation':busy?'Processing...':'Download art'"),
    'Link & Download Art appears below Add all');
  const artButtonAt=code.indexOf("'Download art',{");
  const artButton=code.slice(artButtonAt,code.indexOf('}),',artButtonAt));
  assert(artButton.includes('disabled:artRunning?false:busy||!connected')&&!artButton.includes('primary:true'),
    'Download art uses the secondary gray button style');
  assert(code.includes("'Cancel operation'"),'The running artwork button becomes a cancel action');
  console.log('Manual store link/art batch, deduplication, progress and settings order passed');
}
run().catch(error=>{console.error(error);process.exitCode=1;});
