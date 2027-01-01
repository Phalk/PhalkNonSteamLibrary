const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');

const source=fs.readFileSync('backend/PhalkLibrary.lua','utf8');
const start=source.indexOf('  let preferenceState;');
const end=source.indexOf('  const invisibleDelay=',start);
assert(start>=0&&end>start);

let user='42',failRead=false,failWrite=false,pendingRead;
let reads=0,writes=0;
const documents=new Map([
  ['42',{autoLink:false,'invisible.3000000001':true}],
  ['43',{autoLink:true,'invisible.3000000001':false}]
]);

const ctx={
  stopped:false,
  currentSteamAccount:()=>user,
  rpc:async(method,args)=>{
    const req=JSON.parse(args.payload);
    if(method==='GetUserDocument'){
      reads++;
      if(failRead)return {error:'Read failed'};
      if(pendingRead)await pendingRead;
      return {ok:true,entries:{...documents.get(req.account)}};
    }
    if(method==='SetUserDocumentEntry'){
      writes++;
      if(failWrite)return {error:'Write failed'};
      documents.get(req.account)[req.key]=req.value;
      return {ok:true,value:req.value};
    }
    throw Error(method);
  }
};

vm.runInNewContext(source.slice(start,end)+`
this.api={
  loadPreferences,preferenceValue,savePreference,invisibleKey,shortcutPrivacyType,
  reset:()=>{preferenceState=undefined}
};`,ctx);

(async()=>{
  const api=ctx.api;
  const key=api.invisibleKey(3000000001);

  // Unloaded preferences must not be interpreted as false.
  assert.equal(api.preferenceValue('42',key,false),undefined);

  const first=api.loadPreferences('42');
  const second=api.loadPreferences('42');
  assert.strictEqual(first,second);
  await first;
  assert.equal(reads,1);
  assert.equal(api.preferenceValue('42',key,false),true);
  assert.equal(api.preferenceValue('42','autoLink',true),false);
  assert.equal(api.preferenceValue('42','achievementToasts',true),true);

  await api.savePreference('42',key,false);
  assert.equal(api.preferenceValue('42',key,true),false);
  assert.equal(documents.get('42')[key],false);

  failWrite=true;
  await assert.rejects(api.savePreference('42',key,true),/Write failed/);
  assert.equal(api.preferenceValue('42',key,true),false);
  failWrite=false;

  // Account switching must invalidate the previous account's values.
  user='43';
  assert.equal(api.preferenceValue('42',key,false),undefined);
  assert.equal(api.preferenceValue('43',key,false),undefined);
  await api.loadPreferences('43');
  assert.equal(api.preferenceValue('43','autoLink',false),true);
  await assert.rejects(api.savePreference('42',key,true));
  assert.equal(writes,2);

  // Failed reads must allow a subsequent retry.
  api.reset();
  failRead=true;
  await assert.rejects(api.loadPreferences('43'),/Read failed/);
  assert.equal(api.preferenceValue('43',key,false),undefined);
  failRead=false;
  await api.loadPreferences('43');

  // A delayed response from another account must never become active.
  api.reset();
  user='42';
  let release;
  pendingRead=new Promise(resolve=>{release=resolve});
  const stale=api.loadPreferences('42');
  const rejected=assert.rejects(stale,/Steam account changed/);
  user='43';
  pendingRead=undefined;
  await api.loadPreferences('43');
  release();
  await rejected;
  assert.equal(api.preferenceValue('43','autoLink',false),true);
  assert.equal(api.preferenceValue('42','autoLink',true),undefined);

  const effects=[];
  const React={
    useState:()=>[0,()=>{}],
    useEffect:fn=>effects.push(fn),
    createElement:(type,props,...children)=>({type,props,children}),
    cloneElement:(element,props,label)=>({...element,props:{...element.props,...props},label})
  };
  Object.assign(ctx,{window:{SP_REACT:React},stopInvisibleLaunch:()=>{},barText:(_,fallback)=>fallback});
  const shortcut={appid:3000000001};
  let steamCalls=0;
  function nativeMenu(){
    // MarkAsPrivate_NoShortcuts UnmarkAsPrivate
    return {type:'item',props:{onSelected:()=>steamCalls++}};
  }
  function nativeBadge(){
    // GameAction_ThisAppIsPrivate D94126
    return null;
  }
  const menuProps={rgApps:[shortcut]},badgeProps={overview:shortcut};
  const menu=api.shortcutPrivacyType(nativeMenu,menuProps);
  const badge=api.shortcutPrivacyType(nativeBadge,badgeProps);
  assert.equal(api.shortcutPrivacyType(nativeMenu,{rgApps:[{appid:123}]}),nativeMenu);
  assert.equal(menu(menuProps).label,'Mark as Private');
  assert.equal(badge(badgeProps),null);
  await menu(menuProps).props.onSelected();
  assert.equal(api.preferenceValue('43',key,false),true);
  assert.equal(menu(menuProps).label,'Unmark as Private');
  assert.equal(badge(badgeProps).props.className,'vVf8-FxYAQQ-');
  await menu(menuProps).props.onSelected();
  assert.equal(api.preferenceValue('43',key,true),false);
  assert.equal(badge(badgeProps),null);
  assert.equal(steamCalls,0);
  ctx.stopped=true;
  await assert.rejects(api.savePreference('43',key,true));

  console.log('Preferences loading, deduplication, saving, failures, account isolation and stale responses passed');

  // Exercise the actual Steam RunGame interceptor.
  const launchEnd=source.indexOf('  const stopInvisibleLaunch=',end);
  assert(launchEnd>end);

  ctx.stopped=false;
  user='42';
  api.reset();

  const launches=[],notifications=[],timers=new Map();
  let persona=1,clock=10000,timerId=0;
  const status={
    GetPersonaState:()=>persona,
    SetUserInvisible:()=>{persona=7},
    SetUserOnline:()=>{persona=1},
    SetUserAway:()=>{persona=3}
  };

  const originalRunGame=function(...args){
    launches.push(args);
    return 'launched';
  };

  Object.assign(ctx,{
    window:{
      SteamClient:{Apps:{RunGame:originalRunGame}},
      g_FriendsUIApp:{GetCurrentUserStatusInterface:()=>status}
    },
    Date:{now:()=>clock},
    runningShortcuts:()=>new Set(),
    showGlobalToast:(id,message)=>notifications.push(message),
    setTimeout:(fn,delay)=>{
      timers.set(++timerId,{fn,at:clock+delay});
      return timerId;
    },
    clearTimeout:id=>timers.delete(id),
    log:()=>{}
  });

  function advance(ms){
    const until=clock+ms;
    while(true){
      const next=[...timers.entries()]
        .filter(([,timer])=>timer.at<=until)
        .sort((a,b)=>a[1].at-b[1].at)[0];
      if(!next)break;
      timers.delete(next[0]);
      clock=next[1].at;
      next[1].fn();
    }
    clock=until;
  }

  vm.runInNewContext(source.slice(end,launchEnd)+
    '\nthis.disposeLaunch=installInvisibleLaunch();',ctx);

  const apps=ctx.window.SteamClient.Apps;
  const gameId=String((3000000001n<<32n)|0x02000000n);
  assert.notStrictEqual(apps.RunGame,originalRunGame);

  // Native games must not depend on plugin preferences.
  assert.equal(apps.RunGame('123'),'launched');
  assert.equal(launches.length,1);

  // Missing account must never bypass shortcut privacy.
  user='';
  apps.RunGame(gameId);
  assert.equal(launches.length,1);
  user='42';

  // Failed preference loading must cancel the launch.
  failRead=true;
  await apps.RunGame(gameId);
  assert.equal(launches.length,1);
  assert(notifications.some(message=>message.includes('Could not load privacy settings')));
  failRead=false;

  // Explicitly disabled privacy allows normal launching.
  documents.get('42')[key]=false;
  assert.equal(await apps.RunGame(gameId),'launched');
  assert.equal(launches.length,2);
  assert.equal(persona,1);

  // Enabled privacy waits for confirmed Invisible status.
  await api.savePreference('42',key,true);
  apps.RunGame(gameId);
  assert.equal(persona,7);
  assert.equal(launches.length,2);
  advance(1999);
  assert.equal(launches.length,2);
  advance(1);
  assert.equal(launches.length,3);

  // Dismount must restore the original native interceptor.
  ctx.disposeLaunch();
  assert.strictEqual(apps.RunGame,originalRunGame);
  assert.equal(timers.size,0);

  console.log('Native launch passthrough, privacy failures, Invisible confirmation, launch delay and interceptor restoration passed');
})().catch(error=>{console.error(error);process.exitCode=1});