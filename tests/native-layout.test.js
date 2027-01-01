const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs');
const code=fs.readFileSync('.millennium/Dist/index.js','utf8').replace('  window.PhalkNonSteamLibrary={refresh:', '  window.testRows=rows;window.testIgdbEvents=igdbEvents;window.testIgdbHighlights=igdbHighlights;window.testActivityTime=activityTime;window.testActivityAttempted=activityAttempted;\n  window.PhalkNonSteamLibrary={refresh:');
(async()=>{
  const local=3377499371,linked=3000000001,real=123;
  const app={appid:local,display_name:'Local',icon_data:'aGVsbG8=',custom_images_found:4,BIsModOrShortcut:()=>true,rt_last_time_played:1765000000};
  const links={[local]:{name:'Local',overrides:{description:'Story',release_date:'2025-10-16'},media:[{image:'abc'},{video:'xyz',title:'Trailer'}]},[linked]:{steam_appid:real}};
  class Section{constructor(props){this.props=props;this.state={bShowGameInfo:props?.overview?.BIsModOrShortcut()||false}}GetSections(){return new Set(['nonsteam','notes'])}SeekToSection(){}RegisterSection(){}render(){}}
  const h=(type,props,...children)=>({type,props:{...props,...(children.length?{children:children.length===1?children[0]:children}: {})}});
  const effects=[];
  const React={createElement:h,isValidElement:n=>!!n?.type,cloneElement:(n,p,...children)=>h(n.type,{...n.props,...p},...(children.length?children:[n.props.children])),useState:()=>[0,()=>{}],useEffect:fn=>effects.push(fn),createContext:value=>({Provider:{},value}),useContext:ctx=>ctx.value};
  class Info{constructor(props){this.props=props}onCollapseStarted(){}onCollapseComplete(){}setBoxHeight(){}render(){return this.props.overview.BIsModOrShortcut()}}
  const Activity=()=>{},Community=props=>rt.jsx(CommunitySection,{labelId:'community',...props}),Play=class {constructor(props){this.props=props}render(){return rt.jsx('div',{children:[rt.jsx(Action,{overview:this.props.overview}),!this.props.overview.BIsModOrShortcut()&&rt.jsx('native-details',{onClick:this.props.onGameInfoToggle})]})}},Menu=()=>{},Rollup=({appid})=>{const d=mods[32558].T(appid);return mods[94658].PG('AppActivityDLCRollup',{filters:{parent_appids:[appid]}},{},{reactQuery:{enabled:d&&d.bAvailableContentOnStore}})},DLC=()=>{},Review=()=>{},Summary=()=>{},Achievement=()=>{},Remainder=()=>{},Avatar=()=>{},Context={Provider:{},_currentValue:()=>null};
  const Action=()=>{};class CommunitySection{constructor(props){this.m_loader=new Loader(props.appid)}BindInnerContainer(){}LoadAdditionalContent(){}}
  class Loader{constructor(id){this.m_unAppID=id}LoadCommunityContentAndVotes(id,page){return Promise.resolve({vecContent:[{id,page}],mapVotes:new Map()})}}
  const rt={jsx:h,jsxs:h},details={};
  const externalLinks=[],navigations=[],NavigatorProvider=()=>{},navigator={App:(...args)=>navigations.push(["app",...args]),SteamWeb:url=>navigations.push(["web",url]),MyAchievements:id=>navigations.push(["achievements",id])};
  const mods={94658:{PG:(...args)=>args},94601:{Fwr:12345},32951:{O0:NavigatorProvider,br:()=>navigator},5405:{AC:Context,N_:Section},63696:React,85358:{b:Info},53128:{W:Activity,M:Rollup},88317:{wb:Community},45026:{nZ:'section',l_:'content'},7727:{we:k=>k},32558:{H:{GetAppData:()=>details}},62540:rt,89980:{XC:Play},45377:{Qd:Menu},38071:{Pp:DLC,Cz:Review},51265:{T:Summary},71293:{hs:Achievement,pr:Remainder},17076:{AppActivityDay:'day',AppActivityDate:'date',AppDayContents:'contents',PrimaryAchievement:'primary',EventHeadline:'headline',AchievementRows:'grid'},80281:{fH:Avatar},30884:{NoActivity:'empty',Loading:'loading'}};
  let nativeRollupDetails=null;
  const rollupDetailRequests=[];
  mods[32558].T=id=>{rollupDetailRequests.push(id);return nativeRollupDetails;};
  const originalQuery=(...args)=>{const enabled=args[3].reactQuery.enabled;if(enabled!==undefined&&typeof enabled!=='boolean')throw Error('Expected enabled to be a boolean or a callback that returns a boolean');return enabled;};
  Object.defineProperty(mods[94658],'PG',{get:()=>originalQuery,configurable:false});
  const scope='test-store-scope',queryData=new Map(),writes=[];
  const queryClient={getQueryState:key=>({data:queryData.get(JSON.stringify(key))}),setQueryData(key,value){queryData.set(JSON.stringify(key),value);writes.push(key)},getQueryCache:()=>({getAll:()=>[],subscribe:()=>()=>{}})};
  mods[83554]={eG:()=>({cacheScope:scope})};mods[3715]={jE:()=>queryClient};
  const factory={5405:Section,info:function(){/* onCollapseStarted onCollapseComplete setBoxHeight */}};function webpack(id){return id==='info'?{Info}:mods[id]||factory[id]({}, {},webpack)}webpack.m=factory;
  const chunks=[];chunks.push=x=>{Object.assign(factory,x[1]);x[2](webpack)};
  const api={findModuleExport:predicate=>[Loader].find(predicate),beforePatch(t,k,cb){const old=t[k];t[k]=(...args)=>{cb(args);return old(...args)};return {unpatch(){t[k]=old}}}};
  const linkedApp={appid:linked,display_name:'Linked',custom_images_found:4,BIsModOrShortcut:()=>true},nativeApp={appid:real,BIsModOrShortcut:()=>false},nativeDetails={unAppID:real,libraryAssets:{logoPosition:{pinnedPosition:'UpperCenter',nWidthPct:40,nHeightPct:30}}};mods[32558].H.GetAppData=id=>id===real?{details:nativeDetails}:details;const timers=[];const date=1760600000,day=new Date(date*1000);day.setHours(0,0,0,0);const dayBegin=day.getTime()/1000,nativeEvent={eEventType:8,rtEventTime:date,unUniqueID:"news"},base={m_mapActivityByDay:new Map([[dayBegin,{allEvents:[nativeEvent]}]]),m_bNoMoreHistoryAvailable:false};const activityMap=new Map([[real,base]]);let nativeLogoAvailable=true,shortcutLogoPosition={pinnedPosition:'UpperLeft',nWidthPct:100,nHeightPct:100};const logoStore={GetLogoImages:()=>({logoPosition:shortcutLogoPosition,rgLogoImages:['logo.png']}),GetAppDetails:id=>id===real&&nativeLogoAvailable?nativeDetails:undefined};const window={appDetailsStore:logoStore,urlStore:{
    BuildCachedAchievementIconURL:(id,file)=>"/cache/"+id+"/"+file,
    BuildStoreAppURL:(id,source)=>'https://store.steampowered.com/app/'+id+'/?snr='+source,
    ResolveURL:(kind,id)=>'https://steamcommunity.com/'+kind+'/'+id,
    BuildSteamURL:(kind,id)=>'steam://url/'+kind+'/'+id
  },SteamClient:{System:{OpenInSystemBrowser:url=>externalLinks.push(url)}},appActivityStore:{m_mapAppActivity:activityMap,GetAppActivity(id){return activityMap.get(id)}},MILLENNIUM_API:api,appStore:{m_mapApps:new Map([[local,app],[linked,linkedApp],[real,nativeApp]]),GetAppOverviewByAppID:id=>id===local?app:id===real?nativeApp:id===linked?linkedApp:undefined},friendStore:{currentUserSteamID:{ConvertTo64BitString:()=> '76561198000000000',GetAccountID:()=>42},GetFriendState:()=>({persona:{m_strPlayerName:'Player'}})},location:{pathname:'/library/app/'+local}};
  await require('./frontend-test-helper.cjs').runFrontend(code,{window,document:{},console,URL,webpackChunksteamui:chunks,
    setTimeout:(f,ms)=>timers.push(f),clearTimeout(){},
    Millennium:{callServerMethod:async(p,m)=>{
      if(m==='GetSteamLinks')return {links};
      if(m==='GetUserDocument'||m==='GetFrontendCache')return {ok:true,entries:{}};
      if(m==='UpdateFrontendCache')return {ok:true};
      if(m==='ScanLocal')return [];
      if(m==='GetExternalPlaytime')return {};
      if(m==='GetIgdbMedia')return {media:links[local].media,url:'https://www.igdb.com/games/local-game'};
      if(m==='GetIgdbEvents')return {items:[{id:77,name:'Nintendo event',time:date}]};
      if(m==='GetIgdbHighlights')return {items:[{id:'highlights',name:'Rating',time:date}]};
      return {};
    }}
  });
  await new Promise(r=>setImmediate(r));
  timers.find(fn=>fn.name==='updateNative')();
  shortcutLogoPosition=null;
  assert.equal(logoStore.GetLogoImages(app).logoPosition,undefined,'A shortcut logo without Steam position metadata uses the visible default position');
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.nWidthPct,40,'Linked logo uses the native Steam width');
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.nHeightPct,30,'Linked logo uses the native Steam height');
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.pinnedPosition,'UpperCenter','Native Steam position overrides the shortcut default position');
  nativeDetails.libraryAssets.logoPosition.nWidthPct=62;
  nativeDetails.libraryAssets.logoPosition.nHeightPct=48;
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.nWidthPct,62,'Linked logo reads Steam width changes instead of caching stale size');
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.nHeightPct,48,'Linked logo reads Steam height changes instead of caching stale size');
  nativeLogoAvailable=false;
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.nWidthPct,62,'Last known native logo size prevents a fallback to the shortcut default');
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition.pinnedPosition,'UpperCenter','Last known native position prevents a fallback to the shortcut default');
  nativeLogoAvailable=true;
  nativeDetails.libraryAssets.logoPosition=null;
  shortcutLogoPosition=null;
  assert.equal(logoStore.GetLogoImages(linkedApp).logoPosition,undefined,'A hidden/null shortcut logo position falls back to Steam default when the linked Steam game has no custom position');
  const icon='data:image/png;base64,YQ==';
  assert.equal(window.urlStore.BuildCachedAchievementIconURL(local,icon),icon);
  assert.equal(window.urlStore.BuildCachedAchievementIconURL(real,'hash.jpg'),'/cache/123/hash.jpg');
  const urls=window.urlStore;
  assert.equal(urls.BuildStoreAppURL(linked,'primarylinks'),'https://store.steampowered.com/app/123/?snr=primarylinks');
  assert.equal(urls.ResolveURL('GameHubDiscussions',linked),'https://steamcommunity.com/GameHubDiscussions/123');
  assert.equal(urls.BuildSteamURL('GameHubGuides',linked),'steam://url/GameHubGuides/123');
  assert.equal(urls.ResolveURL('GameHub',local),'https://www.phalk.net/profiles/game?name=Local');
  assert.equal(urls.BuildStoreAppURL(linked,'unrelated'),'https://store.steampowered.com/app/'+linked+'/?snr=unrelated');
  assert.equal(urls.ResolveURL('UserAchievementsPage',local),'https://steamcommunity.com/UserAchievementsPage/'+local);
  links[local].igdb_id=99;
  await timers.find(fn=>fn.name==='refreshViewedMetadata')();
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(urls.BuildStoreAppURL(local,'primarylinks'),'https://www.phalk.net/profiles/game?name=Local');
  assert.equal(urls.BuildSteamURL('HelpAppPage',local),'https://www.phalk.net/profiles/game?name=Local');
  const localFeed=await new Loader(local).LoadCommunityContentAndVotes(local,1);
  assert.equal(localFeed.vecContent.length,2);
  assert.equal(localFeed.vecContent[0].preview_image_url,'https://images.igdb.com/igdb/image/upload/t_screenshot_big/abc.jpg');
  assert.equal(localFeed.vecContent[1].youtube_video_id,'xyz');
  assert(localFeed.vecContent.every(card=>card.creator.avatar==='data:image/png;base64,aGVsbG8='));
  assert.equal((await new Loader(local).LoadCommunityContentAndVotes(local,2)).vecContent.length,0);
  assert.equal((await new Loader(linked).LoadCommunityContentAndVotes(linked,1)).vecContent[0].id,real);
  assert.equal(app.BIsModOrShortcut(),false);
  assert.equal(linkedApp.BIsModOrShortcut(),false);
  assert.equal(rt.jsx(Info,{overview:app}).props.overview,app);
  links[local].igdb_id=99;
  window.testIgdbEvents.set(local,{game:'99',items:{}});
  window.testIgdbHighlights.set(local,{game:'99',items:{}});
  assert.doesNotThrow(()=>window.appActivityStore.GetAppActivity(local));
  window.testIgdbEvents.set(local,{game:'99',items:[{id:7,name:'IGDB Event',description:'Showcase',time:1760600000,url:'https://example.com/event'}]});
  window.testIgdbHighlights.set(local,{game:'99',items:[{id:'award_7',name:'Vencedor: Game',description:'Awards',time:1760600000,url:'https://example.com/award'},{id:'rating',name:'Avaliacoes',description:'85/100',time:1760600000}]});
  const eventFeed=window.appActivityStore.GetAppActivity(local);assert.equal(eventFeed.appActivityByDay.flatMap(day=>day.events).filter(e=>e.phalkIgdb).length,3);const igdbEvent=eventFeed.appActivityByDay.flatMap(day=>day.events).find(e=>e.phalkIgdb);
  assert.equal(igdbEvent.preview.strTitle,'IGDB Event');assert.equal(igdbEvent.preview.strSubTitle,'Showcase');assert.equal(igdbEvent.preview.eType,12);assert.equal(igdbEvent.preview.strCategory,'IGDB');assert.equal(igdbEvent.IsEventLoaded(),false);
  const SteamNews=()=>{};assert.equal(rt.jsx(SteamNews,{event:igdbEvent}).type,SteamNews,'Steam renders the original event component');
  assert.equal(rt.jsx(Activity,{appid:local}).type,Activity);
  assert.equal(rt.jsx(Community,{appid:local}).type,Community);
  const nativeAchievement={strID:'NATIVE_WIN',strName:'Native achievement',bAchieved:true};
  base.m_AchievementMap=new Map([['NATIVE_WIN',nativeAchievement]]);
  base.GetActivityCache=()=>[nativeEvent];
  base.GetAchievementMapCache=()=>JSON.stringify([...base.m_AchievementMap]);
  base.GetUserNewsCache=()=>[nativeEvent];
  base.GetGameActivityCache=()=>[nativeEvent];
  const linkedActivity=window.appActivityStore.GetAppActivity(linked);
  assert.notEqual(linkedActivity,base,'Linked shortcut must have an independent activity view');
  assert.equal(linkedActivity.m_unAppID,linked);
  assert.notEqual(linkedActivity.m_mapActivityByDay,base.m_mapActivityByDay);
  assert.notEqual(linkedActivity.m_AchievementMap,base.m_AchievementMap);
  assert.equal(linkedActivity.m_AchievementMap.get('NATIVE_WIN'),nativeAchievement);
  linkedActivity.m_AchievementMap.set('PHALK_TEST',{strID:'PHALK_TEST'});
  assert.equal(base.m_AchievementMap.has('PHALK_TEST'),false);
  linkedActivity.m_AchievementMap.delete('NATIVE_WIN');
  assert.equal(base.m_AchievementMap.get('NATIVE_WIN'),nativeAchievement);
  assert(linkedActivity.appActivityByDay.some(day=>day.events.includes(nativeEvent)),'Native events remain visible');
  assert.equal(linkedActivity.GetActivityCache().length,0);
  assert.equal(linkedActivity.GetAchievementMapCache(),'[]');
  assert.equal(linkedActivity.GetUserNewsCache().length,0);
  assert.equal(linkedActivity.GetGameActivityCache().length,0);
  assert.equal(activityMap.get(real),base,'Original Steam activity remains untouched');
  assert.equal(window.appActivityStore.GetAppActivity(real),base);
  assert.equal(base.m_AchievementMap.size,1);
  assert.equal(base.GetActivityCache()[0],nativeEvent);
  assert.equal(base.GetUserNewsCache()[0],nativeEvent);
  assert.equal(base.GetGameActivityCache()[0],nativeEvent);
  assert.equal(JSON.parse(base.GetAchievementMapCache())[0][0],'NATIVE_WIN');
  assert.equal(base.m_mapActivityByDay.get(dayBegin).allEvents.length,1);
  assert.equal(base.m_mapActivityByDay.get(dayBegin).allEvents[0],nativeEvent);
  const restored={m_mapActivityByDay:new Map([[dayBegin,{allEvents:[nativeEvent]}]]),m_bNoMoreHistoryAvailable:true};
  activityMap.set(local,restored);
  assert(window.appActivityStore.GetAppActivity(local).appActivityByDay[0].events.includes(nativeEvent));
  await new Promise(resolve=>setImmediate(resolve));
  window.PhalkNonSteamLibrary.onDismount();assert.equal(window.urlStore.BuildCachedAchievementIconURL(local,icon),'/cache/'+local+'/'+icon);assert.equal((await new Loader(linked).LoadCommunityContentAndVotes(linked,1)).vecContent[0].id,linked);assert.equal(urls.ResolveURL('GameHub',linked),'https://steamcommunity.com/GameHub/'+linked);assert.equal(activityMap.get(local),restored);assert.equal(rt.jsx(Info,{overview:app}).props.overview,app);console.log('Native classification, activity data and cleanup passed');
})().catch(e=>{console.error(e);process.exit(1)});
