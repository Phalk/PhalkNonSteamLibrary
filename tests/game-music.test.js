const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const source=fs.readFileSync('.millennium/Dist/index.js','utf8').replace('  initialSettings.then(value =>', '  window.testMusic={tick,callBackend,recoverAudio,streamFailures,audioRetryUntil,activate:(id,player)=>{selected=id;audio=player;return generation},setSelected:id=>{selected=id},getSelected:()=>selected};\n  initialSettings.then(value =>');
(async()=>{
  let introVisible=true,now=10000,focused={getAttribute:k=>k==='data-appid'?'3000000001':null,querySelectorAll:()=>[]},unblock;
  const doc={
    get activeElement(){return focused},
    querySelector:selector=>introVisible&&selector.includes("Steam Spinner")?{}:null,
    querySelectorAll:()=>[],
    hasFocus:()=>true,
    createElement:()=>({
      style:{},
      textContent:'',
      hidden:false,
      isConnected:false,
      remove(){this.isConnected=false;}
    }),
    body:{
      append(node){node.isConnected=true;}
    }
  };
  const calls=[],musicRequests=[],surface={document:doc,closed:false,location:{pathname:'/library/home'}};
  const window={SteamUIStore:{MainInstanceUIMode:4},g_PopupManager:{GetExistingPopup:()=>({window:surface})},appStore:{GetAppOverviewByAppID:()=>({display_name:'Game'})},Millennium:{callServerMethod:async(name,method,args)=>{assert.equal(name,'PhalkNonSteamLibrary');calls.push(method);if(method==='MusicRPC')musicRequests.push(JSON.parse(args.payload));if(method==='GetSettings')return '{}';if(method==='SaveSettings')return '';if(method==='block')return new Promise(r=>unblock=r);return '{}'}}};
  const ctx={window,document:{},localStorage:{getItem:()=>null,setItem(){}},console,Date:class extends Date{static now(){return now}},setTimeout:()=>1,clearTimeout(){},setInterval:()=>1,clearInterval(){},performance:{now:()=>now}};ctx.globalThis=ctx;
  await require('./frontend-test-helper.cjs').runFrontend(source,ctx);await new Promise(r=>setImmediate(r));
  await window.PhalkGameMusic.replaceMusic('3000000001','');
  const replacement=musicRequests.find(request=>request.action==='download');
  assert.equal(replacement.query,'Game OST');
  assert.equal(replacement.different,true);
  const api=window.testMusic;api.tick();assert.equal(api.getSelected(),'3000000001');
  let playCalls=0;
  const startupTrack={paused:true,volume:0,currentTime:0,pause(){},load(){},remove(){},removeAttribute(){},
    play(){playCalls++;return Promise.resolve();}};
  api.activate('3000000001',startupTrack);
  api.tick();assert.equal(playCalls,0,'Steam startup overlay blocks audio even with a selected game');
  introVisible=false;
  api.tick();assert.equal(playCalls,1,'Audio starts once the startup overlay is gone');
  await window.PhalkGameMusic.saveSettings({playInBigPicture:false});
  assert.equal(api.getSelected(),null,'Disabling Big Picture clears the automatic selection');
  api.tick();assert.equal(api.getSelected(),null);
  await window.PhalkGameMusic.replaceMusic('3000000001','');
  assert.equal(musicRequests.filter(r=>r.action==='download').length,2,'Manual downloads still work');
  window.SteamUIStore.MainInstanceUIMode=7;surface.location.pathname='/library/app/3000000001';
  await window.PhalkGameMusic.saveSettings({playInBigPicture:false,playOnDesktop:true});
  assert.equal(api.getSelected(),'3000000001','Desktop music is independent');
  window.SteamUIStore.MainInstanceUIMode=4;surface.location.pathname='/library/home';
  api.tick();assert.equal(api.getSelected(),null);
  await window.PhalkGameMusic.saveSettings({playInBigPicture:true});
  assert.equal(api.getSelected(),'3000000001','Re-enabling Big Picture restores automatic selection');
  focused=null;now+=500;api.tick();assert.equal(api.getSelected(),'3000000001','Transient focus loss retains the selection');
  now+=500;api.tick();assert.equal(api.getSelected(),'3000000001');now+=500;api.tick();assert.equal(api.getSelected(),null,'Persistent loss clears the selection');
  const first=api.callBackend('block');await new Promise(r=>setImmediate(r));let relevant=true;
  const stale=api.callBackend('stale',{},()=>relevant).catch(()=>{}),command=api.callBackend('download');relevant=false;unblock('{}');await Promise.all([first,stale,command]);assert(!calls.includes('stale'));assert(calls.includes('download'));
  const player={_gameId:'3000000001',_streaming:true,currentTime:0,paused:true,pause(){},removeAttribute(){},load(){},remove(){}};
  const token=api.activate('3000000001',player);api.recoverAudio('3000000001',player,token,new Error('stream failure'));
  assert(api.streamFailures.has('3000000001'),'Failed streaming uses the full-file fallback');
  assert(api.audioRetryUntil.get('3000000001')>now,'Playback retry is delayed');
  window.PhalkGameMusic.onDismount();console.log('Focus changes and obsolete queued requests passed');
})().catch(e=>{console.error(e);process.exitCode=1});
