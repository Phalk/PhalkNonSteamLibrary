const assert=require('assert'),fs=require('fs'),vm=require('vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8');
(async()=>{
  const timers=[],activityCalls=[];
  const activity={GetAppActivity(id){activityCalls.push(id);return {id}},RestoreActivity(){}};
  class Section{GetSections(){return new Set()}SeekToSection(){}RegisterSection(){}forceUpdate(){}}
  function Friends(){}
  const runtime={jsx:(type,props)=>props,jsxs:(type,props)=>props};
  const factories={section:function(){/* GetSections SeekToSection RegisterSection */},friends:function(){/* CommunityFriendsThatPlay #AppDetails_SectionTitle_Friends */}};
  function webpack(id){if(id==='section')return{Section};if(id==='friends')return{Friends};return factories[id]({}, {}, webpack)}webpack.m=factories;
  const chunks=[];chunks.push=x=>{Object.assign(factories,x[1]);x[2](webpack)};
  const patch=(target,key,wrapper)=>{const old=target[key];target[key]=wrapper(old);return {unpatch(){target[key]=old}}};
  const gameplay={GetNicknameList(){},GetFriendsGameplayInfo(_transport,request){return request.Body().toObject().appid}};
  const originalGameplay=gameplay.GetFriendsGameplayInfo;
  const api={findModuleByExport:()=>runtime,findModuleExport:predicate=>predicate(gameplay)?gameplay:undefined,beforePatch:(t,k,cb)=>patch(t,k,old=>function(...args){cb(args);return old.apply(this,args)}),afterPatch:(t,k,cb)=>patch(t,k,old=>function(...args){return cb(args,old.apply(this,args))})};
  const app={appid:3000000001,display_name:'Local'},store={m_mapApps:new Map([[app.appid,app]]),GetAppOverviewByAppID:id=>id===app.appid?app:undefined};
  const win={PLUGIN_LIST:{},MILLENNIUM_API:api,appStore:store,appActivityStore:activity,friendStore:{currentUserSteamID:{GetAccountID:()=>42}},MainWindowBrowserManager:{m_lastLocation:{pathname:'/library/app/3000000001'}}};
  const ctx={window:win,document:{querySelectorAll:()=>[]},console,Date:class extends Date{static now(){return 200000}},setTimeout:(f,ms)=>(timers.push({f,ms}),timers.length),clearTimeout(){},queueMicrotask,localStorage:{getItem:()=>null,setItem(){}},Millennium:{callServerMethod:async(p,m)=>m==='GetSteamLinks'?JSON.stringify({links:{'3000000001':{steam_appid:123}}}):'{}'},webpackChunksteamui:chunks};ctx.globalThis=ctx;
  vm.runInNewContext(code,ctx);await new Promise(r=>setImmediate(r));
  // Advance beyond the startup guard and run the native initialization.
  ctx.Date.now=()=>210000;await timers.find(t=>t.f.name==='updateNative').f();
  function request(appid){return {Body:()=>({toObject:()=>({appid}),set_appid(value){appid=value}})}}
  assert.equal(gameplay.GetFriendsGameplayInfo(null,request(app.appid)),123,'Linked shortcut uses the Steam AppID for friends');
  assert.equal(gameplay.GetFriendsGameplayInfo(null,request(456)),456,'Native games keep their AppID');
  const sections=new Section().GetSections(app);assert.equal(sections.size,0,'Plugin leaves the native section method untouched');
  const details={unAppID:app.appid};const props=runtime.jsx(Friends,{details});assert.equal(props.details.unAppID,app.appid);assert.equal(details.unAppID,app.appid);
  assert.equal(activity.GetAppActivity(app.appid).id,123);assert.equal(activity.GetAppActivity(456).id,456);
  win.PhalkNonSteamLibrary.onDismount();assert.equal(activity.GetAppActivity(app.appid).id,app.appid);
  assert.equal(gameplay.GetFriendsGameplayInfo,originalGameplay,'Friends adapter is restored on unload');
  console.log('Native activity data routing passed');
})().catch(e=>{console.error(e);process.exit(1)});
