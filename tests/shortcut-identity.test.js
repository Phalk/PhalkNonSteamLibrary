const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8');
class Overview {
  constructor(appid,gameid,shortcut){this.appid=appid;this.m_gameid=gameid;this.shortcut=shortcut;}
  BIsModOrShortcut(){return this.shortcut;}
  GetGameID(){return this.BIsModOrShortcut()?this.m_gameid:this.appid.toString();}
  GetPreservedState(){if(this.BIsModOrShortcut()&&this.icon_data?.length>0)return {icon_data:this.icon_data,icon_data_format:this.icon_data_format};}
}
class AppStore {
  constructor(apps){this.m_mapApps=new Map(apps.map(app=>[app.appid,app]));this.requests=[];}
  GetIconURLForApp(app){
    if(app.icon_hash)return '/native/'+app.icon_hash;
    if(app.icon_data)return 'data:image/png;base64,'+app.icon_data;
    if(app.BIsModOrShortcut()&&app.icon_data===undefined){
      this.requests.push(app.appid);
      if(this.other)assert.equal(this.other.BIsModOrShortcut(),false,'Exception is scoped to one app');
      if(this.fail)throw Error('Native icon request failed');
    }
    return '/fallback';
  }
}
(async()=>{
  const first=new Overview(3377499371,'14506249000000000000',true),second=new Overview(3139404990,'13483641000000000000',true),native=new Overview(123,'unused',false);
  first.icon_data='aGVsbG8=';first.icon_data_format=1;native.icon_hash='hash';
  const store=new AppStore([first,second,native]);store.other=first;
  const originals=Object.fromEntries(['BIsModOrShortcut','GetGameID','GetPreservedState'].map(key=>[key,Object.getOwnPropertyDescriptor(Overview.prototype,key)]));
  const originalIcon=Object.getOwnPropertyDescriptor(AppStore.prototype,'GetIconURLForApp');
  const timers=[],window={PLUGIN_LIST:{},appStore:store};
  await require('./frontend-test-helper.cjs').runFrontend(code,{window,document:{},console,localStorage:{getItem:()=>null,setItem(){}},setTimeout:fn=>timers.push(fn),clearTimeout(){},Millennium:{callServerMethod:async()=>({links:{}})}});
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(first.BIsModOrShortcut(),false);assert.equal(second.BIsModOrShortcut(),false);
  assert.equal(first.GetGameID(),first.m_gameid);assert.equal(second.GetGameID(),second.m_gameid);
  assert.deepEqual(first.GetPreservedState(),{icon_data:first.icon_data,icon_data_format:1});
  assert.equal(store.GetIconURLForApp(first),'data:image/png;base64,aGVsbG8=');
  assert.equal(store.GetIconURLForApp(second),'/fallback');assert.deepEqual(store.requests,[second.appid]);
  store.fail=true;assert.throws(()=>store.GetIconURLForApp(second),/Native icon request failed/);
  assert.equal(second.BIsModOrShortcut(),false,'Exception restores classification after an error');
  assert.equal(native.BIsModOrShortcut(),false);assert.equal(native.GetGameID(),'123');assert.equal(store.GetIconURLForApp(native),'/native/hash');
  const wrapped=Overview.prototype.GetGameID;
  await timers.find(fn=>fn.name==='refreshPlaytime')();assert.equal(Overview.prototype.GetGameID,wrapped,'Repeated scan does not stack wrappers');
  window.PhalkNonSteamLibrary.onDismount();
  for(const [key,descriptor] of Object.entries(originals))assert.deepEqual(Object.getOwnPropertyDescriptor(Overview.prototype,key),descriptor);
  assert.deepEqual(Object.getOwnPropertyDescriptor(AppStore.prototype,'GetIconURLForApp'),originalIcon);
  assert.equal(first.BIsModOrShortcut(),true);assert.equal(second.BIsModOrShortcut(),true);
  console.log('Native shortcut launch ID, icon requests, preserved icon data, scoped classification and cleanup passed');
})().catch(error=>{console.error(error);process.exit(1)});
