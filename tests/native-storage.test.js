const assert=require('assert'),fs=require('fs'),vm=require('vm');

const source=fs.readFileSync('.millennium/Dist/index.js','utf8');
const marker='  window.PhalkNonSteamLibrary={refresh:';
assert(source.includes(marker));
const code=source.replace(marker,
  '  window.testStorage={rows,nativeActivityData,applyMetadata,restoreMetadata,installNativeActivity,resetActivity:()=>resetNativeActivity?.()};\n'+marker);

const id=3000000001,other=3000000002;
const descriptions={strSnippet:'Original'};
const associations={rgDevelopers:[]};
const appData={descriptionsData:descriptions,associationData:associations};
const overview={appid:id,display_name:'Original name',rt_original_release_date:100,rt_steam_release_date:200};
const nativeActivity={m_mapActivityByDay:new Map(),m_AchievementMap:new Map()};
const activityMap=new Map([[id,nativeActivity]]);
const activityStore={
  m_mapAppActivity:activityMap,
  GetAppActivity(appid){return activityMap.get(appid)}
};
const originalGetActivity=activityStore.GetAppActivity;
const storage=new Map();
const win={
  PLUGIN_LIST:{},
  appActivityStore:activityStore,
  appDetailsStore:{GetAppData:n=>n===id?appData:undefined},
  appStore:{
    m_mapApps:new Map([[id,overview]]),
    GetAppOverviewByAppID:n=>n===id?overview:undefined
  },
  friendStore:{currentUserSteamID:{
    GetAccountID:()=>42,
    ConvertTo64BitString:()=>'76561198000000000'
  }},
  MainWindowBrowserManager:{m_lastLocation:{pathname:'/library'}}
};
const ctx={
  window:win,console,Date,queueMicrotask,
  document:{querySelectorAll:()=>[]},
  setTimeout:()=>1,clearTimeout(){},
  localStorage:{
    get length(){return storage.size},
    key:i=>[...storage.keys()][i]??null,
    getItem:k=>storage.get(k)||null,
    setItem:(k,v)=>storage.set(k,v),
    removeItem:k=>storage.delete(k)
  },
  Millennium:{callServerMethod:async(p,m)=>
    m==='GetSteamLinks'?{links:{}}:
    m==='GetUserDocument'?{ok:true,entries:{}}:
    m==='ScanLocal'?[]:{}}
};
ctx.globalThis=ctx;

(async()=>{
  await require('./frontend-test-helper.cjs').runFrontend(code,ctx);
  await new Promise(resolve=>setImmediate(resolve));
  const state=win.testStorage;
  const info={name:'External name',description:'External description',
    developers:['Developer'],publishers:['Publisher'],release_date:'2020-01-01'};

  assert(state.applyMetadata(id,info,false,appData));
  assert.equal(appData.descriptionsData.strSnippet,'External description');
  assert.equal(overview.display_name,'Original name');
  state.restoreMetadata(id);
  assert.strictEqual(appData.descriptionsData,descriptions);
  assert.strictEqual(appData.associationData,associations);
  assert.equal(overview.rt_original_release_date,100);
  assert.equal(overview.rt_steam_release_date,200);

  state.applyMetadata(id,info,false,appData);
  const updated={strSnippet:'Native update'};
  appData.descriptionsData=updated;
  state.restoreMetadata(id);
  assert.strictEqual(appData.descriptionsData,updated);

  state.applyMetadata(id,info,false,appData);
  appData.descriptionsData.strSnippet='Native in-place update';
  state.restoreMetadata(id);
  assert.equal(appData.descriptionsData.strSnippet,'Native in-place update');

  state.applyMetadata(id,info,false,appData);
  const latest={strSnippet:'Latest native description'};
  appData.descriptionsData=latest;
  state.applyMetadata(id,{...info,description:'Second publication'},false,appData);
  state.restoreMetadata(id);
  assert.strictEqual(appData.descriptionsData,latest);

  state.applyMetadata(id,info,false,appData);
  overview.display_name='External name';
  state.restoreMetadata(id);
  assert.equal(overview.display_name,'External name','Native name must never be restored by metadata adapter');

  state.installNativeActivity();
  assert.notStrictEqual(activityStore.GetAppActivity,originalGetActivity);

  const officialId=123;
  const originalAchievements=new Map([['native',{unlocked:true}]]);
  const originalActivity={
    m_mapActivityByDay:new Map(),
    m_AchievementMap:originalAchievements,
    GetActivityCache(){assert.strictEqual(this,originalActivity);return ['native activity']},
    GetAchievementMapCache(){return 'native achievements'},
    GetUserNewsCache(){return ['native news']},
    GetGameActivityCache(){return ['native game activity']}
  };
  activityMap.set(officialId,originalActivity);
  state.rows.set(officialId,{source:'phalk-local',achievements:[],unlocks:{}});

  const officialView=activityStore.GetAppActivity(officialId);
  assert.strictEqual(activityMap.get(officialId),originalActivity);
  assert.strictEqual(officialView,originalActivity);

  const manualRow={
    appid:String(officialId),
    source:'steam-template',
    key:String(officialId),
    manualEligible:true,
    manualOptIn:true,
    achievements:[{
      id:'PHALK_TEST_WIN',
      name:'Manual achievement',
      description:'Synthetic achievement for storage isolation testing',
      icon:'https://example.com/achievement.png'
    }],
    unlocks:{PHALK_TEST_WIN:1704067200}
  };
  state.rows.set(officialId,manualRow);

  const decorated=activityStore.GetAppActivity(officialId);
  assert.notStrictEqual(decorated,originalActivity);
  assert.strictEqual(activityMap.get(officialId),originalActivity);
  assert.equal(originalActivity.m_mapActivityByDay.size,0);

  const syntheticEvents=decorated.appActivityByDay.flatMap(day=>day.events);
  assert.equal(syntheticEvents.length,1);
  assert.equal(syntheticEvents[0].eEventType,2);
  assert.equal(syntheticEvents[0].achievements[0].strID,'PHALK_TEST_WIN');
  assert.equal(syntheticEvents[0].achievements[0].rtUnlocked,1704067200);

  assert.deepStrictEqual(decorated.GetActivityCache(),['native activity']);
  assert.equal(decorated.GetAchievementMapCache(),'native achievements');
  assert.deepStrictEqual(decorated.GetUserNewsCache(),['native news']);
  assert.deepStrictEqual(decorated.GetGameActivityCache(),['native game activity']);

  assert.notStrictEqual(decorated.m_AchievementMap,originalAchievements);
  decorated.m_AchievementMap.set('synthetic',{unlocked:true});
  assert(!originalAchievements.has('synthetic'));

  const shortcutView=state.nativeActivityData(id,originalActivity);
  assert.notStrictEqual(shortcutView.m_AchievementMap,originalAchievements);
  shortcutView.m_AchievementMap.set('external',{unlocked:true});
  assert(!originalAchievements.has('external'));
  assert.strictEqual(originalActivity.GetActivityCache()[0],'native activity');

  state.rows.delete(officialId);
  assert.strictEqual(activityStore.GetAppActivity(officialId),originalActivity);
  state.resetActivity();
  assert.strictEqual(activityMap.get(officialId),originalActivity);
  nativeActivity.GetActivityCache=()=>['original shortcut activity'];
  nativeActivity.GetAchievementMapCache=()=>'original shortcut achievements';
  nativeActivity.GetUserNewsCache=()=>['original shortcut news'];
  nativeActivity.GetGameActivityCache=()=>['original shortcut game activity'];

  state.rows.set(id,{
    ...manualRow,
    appid:String(id),
    source:'local-template'
  });

  const decoratedShortcut=activityStore.GetAppActivity(id);
  assert.notStrictEqual(activityMap.get(id),nativeActivity);
  assert.strictEqual(activityMap.get(id),decoratedShortcut);
  assert(decoratedShortcut.appActivityByDay.some(day=>
    day.events.some(event=>event.achievements?.some(a=>a.strID==='PHALK_TEST_WIN'))
  ));

  assert.deepStrictEqual(decoratedShortcut.GetActivityCache(),['original shortcut activity']);
  assert.equal(decoratedShortcut.GetAchievementMapCache(),'original shortcut achievements');
  assert.deepStrictEqual(decoratedShortcut.GetUserNewsCache(),['original shortcut news']);
  assert.deepStrictEqual(decoratedShortcut.GetGameActivityCache(),['original shortcut game activity']);
  assert.equal(nativeActivity.m_mapActivityByDay.size,0);

  const emptyShortcut=activityStore.GetAppActivity(other);
  assert(activityMap.has(other));
  assert.equal(emptyShortcut.GetActivityCache().length,0);
  assert.equal(emptyShortcut.GetAchievementMapCache(),'[]');
  assert.equal(emptyShortcut.GetUserNewsCache().length,0);
  assert.equal(emptyShortcut.GetGameActivityCache().length,0);

  state.rows.delete(id);

  state.resetActivity();
  assert.strictEqual(activityMap.get(id),nativeActivity);
  assert(!activityMap.has(other));

  activityStore.GetAppActivity(id);
  const latestActivity={m_mapActivityByDay:new Map()};
  activityMap.set(id,latestActivity);
  state.resetActivity();
  assert.strictEqual(activityMap.get(id),latestActivity);

  activityStore.GetAppActivity(id);
  activityStore.GetAppActivity(other);
  state.applyMetadata(id,info,false,appData);
  win.PhalkNonSteamLibrary.onDismount();

  assert.strictEqual(activityStore.GetAppActivity,originalGetActivity);
  assert.strictEqual(activityMap.get(officialId),originalActivity);
  assert.strictEqual(activityMap.get(id),latestActivity);
  assert(!activityMap.has(other));
  assert.strictEqual(appData.descriptionsData,latest);

  console.log('Native metadata and activity ownership, reset and dismount passed');
})().catch(error=>{console.error(error);process.exitCode=1});