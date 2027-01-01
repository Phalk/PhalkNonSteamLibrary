const assert=require('node:assert/strict');
const vm=require('node:vm');
const code=require('node:fs').readFileSync('.millennium/Dist/index.js','utf8').replace(
  '  window.PhalkNonSteamLibrary={refresh:',
  '  window.testArtwork={fillArtwork,markAmbiguous:(id,title)=>ambiguousLinks.set(id,title)};\n  window.PhalkNonSteamLibrary={refresh:');
async function verify(saved,customDescription=false,artworkCase=false,hangSteam=false,sgdbAmbiguous=false,igdbLinked=false){
  const id=3377499371, name='The Legend of Zelda: Ocarina of Time';
  const game={id:1234,name,description:'Story',release_date:'1998-11-21',media:[{image:'sample'}]};
  const links=saved?{[id]:{name,igdb_id:game.id,overrides:game,media:game.media}}:
    customDescription?{[id]:{name,overrides:{description:'User-authored description'}}}:
    artworkCase?{[id]:{name,...(igdbLinked?{igdb_id:game.id}:{})}}:{};
  let panel, searches=0, linkWrites=0, sgdbLinks=0, artworkMask=0, shortenSteamTimeout=hangSteam;const nativeData={},sgdbCalls=[];
  const originalLink=JSON.stringify(links[id]);
  const document={
    querySelectorAll:()=>[],
    getElementsByClassName:()=>[{ownerDocument:document,prepend(node){panel=node}}],
    createElement:tag=>({tag,ownerDocument:document,dataset:{},style:{},isConnected:true,
      children:[],append(node){this.children.push(node)},replaceChildren(){this.children=[]},remove(){panel=null}})
  };
  class Section{
    GetSections(){return new Set(['notes','nonsteam'])}
    SeekToSection(){}
    RegisterSection(){}
  }
  function webpack(key){return key==='section'?{Section}:webpack.m[key]({}, {},webpack)}
  webpack.m={section:Section};
  const chunks=[];
  chunks.push=entry=>{Object.assign(webpack.m,entry[1]);entry[2](webpack)};
  const window={appStore:{m_mapApps:new Map([[id,{appid:id,display_name:name,custom_images_found:0}]])},
    friendStore:{currentUserSteamID:{GetAccountID:()=>42,ConvertTo64BitString:()=>'76561198000000000'}},
    appDetailsStore:{GetAppData:()=>nativeData},location:{pathname:'/library/app/'+id},
    SteamClient:{Apps:{async SetCustomArtworkForApp(_id,_data,_format,slot){artworkMask|=1<<slot;return true;}}}};
  const timers=new Map();
  const Millennium={async callServerMethod(plugin,method,args){
    if(method==='GetSteamLinks')return {links};
    if(method==='GetUserDocument'||method==='GetFrontendCache')return {ok:true,entries:{}};
    if(method==='UpdateFrontendCache')return {ok:true};
    if(method==='ScanLocal')return [];
    if(method==='GetExternalPlaytime')return {};
    if(method==='GetSteamGridDBSteamAppId')return artworkCase?(sgdbAmbiguous?{ambiguous:true}:{appid:123456}):{};
    if(method==='GetIgdbSteamAppId')return {};
    if(method==='ShortcutArtworkMask')return {mask:artworkMask};
    if(method==='GetSteamGridDBArtwork'){sgdbCalls.push(JSON.parse(args.payload));return sgdbAmbiguous?{ambiguous:true}:{token:'sgdb-job'}};
    if(method==='PollSteamArtwork')return {format:'png',data:'a'.repeat(2000)};
    if(method==='ReportArtwork')return {};
    if(method==='FindRetroAchievementsByName')return {state:'unavailable',items:[]};
    if(method==='GetIgdbMedia')return {media:game.media};
    if(method==='GetIgdbEvents'||method==='GetIgdbHighlights')return {items:[]};
    if(method==='SearchSteamGames'){searches++;return hangSteam?new Promise(()=>{}):{items:{}}}
    if(method==='SearchIgdbGames')return {items:artworkCase?[game,{...game,id:1235}]:[game]};
    if(method==='SetSteamLink'){linkWrites++;links[id]=JSON.parse(args.payload);return {ok:true,links}}
    if(method==='SetAutomaticSteamLink'){sgdbLinks++;links[id]={...(links[id]||{}),steam_appid:123456,automatic:true};return {ok:true,links}}
    throw Error(method);
  }};
  await require('./frontend-test-helper.cjs').runFrontend(code,{window,document,console,Millennium,SteamClient:window.SteamClient,webpackChunksteamui:chunks,
    setTimeout(fn,ms){
      timers.set(fn.name,fn);
      if(artworkCase&&ms===250)return global.setTimeout(fn,ms);
      if(shortenSteamTimeout&&ms===5000){shortenSteamTimeout=false;return global.setTimeout(fn,20);}
      return artworkCase&&ms>=5000?global.setTimeout(fn,ms):undefined;
    },
    clearTimeout(handle){if(handle)global.clearTimeout(handle)},queueMicrotask:fn=>Promise.resolve().then(fn),localStorage:{getItem(){},setItem(){}}});
  await new Promise(resolve=>setImmediate(resolve));
  if(artworkCase){
    window.testArtwork.markAmbiguous(id,name);
    await window.testArtwork.fillArtwork(id,window.appStore.m_mapApps.get(id),undefined,true);
    assert.equal(searches,0,'Unlinked artwork must not search Steam for a native app match');
    assert(sgdbCalls.length>0,'IGDB title ambiguity does not prevent SteamGridDB artwork search');
    if(sgdbAmbiguous){
      assert.equal(sgdbCalls.length,4,'SteamGridDB ambiguity on one asset does not stop attempts for the other artwork slots');
      assert.equal(artworkMask,0,'Ambiguous SteamGridDB artwork is not applied');
      assert.equal(sgdbLinks,0,'An ambiguous SteamGridDB title never creates a Steam link');
    }else{
      assert.equal(artworkMask,15,'SteamGridDB artwork is applied to every missing slot despite ambiguous IGDB results');
      assert.equal(sgdbLinks,1,'A Steam AppID returned by SteamGridDB is saved as an automatic link');
      assert.equal(links[id].steam_appid,123456,'SteamGridDB link preserves the existing shortcut record');
      if(igdbLinked)assert.equal(links[id].igdb_id,game.id,'SteamGridDB linking preserves the existing IGDB link');
    }
  }
  timers.get('watchSelectedShortcut')();
  await new Promise(resolve=>setImmediate(resolve));
  assert.equal(linkWrites,saved||artworkCase?0:1,'A missing IGDB link is created even when manual metadata already exists');
  if(saved)assert.equal(JSON.stringify(links[id]),originalLink,'Existing link must remain unchanged');
  else if(!artworkCase)assert(searches>0,'Steam title discovery must precede automatic IGDB linking');
  if(!artworkCase)assert.equal(links[id].igdb_id,game.id,'The exact IGDB match must be linked');
  if(customDescription)assert.equal(links[id].overrides.description,'User-authored description','Manual description survives IGDB fallback linking');
  const sections=new Section().GetSections({appid:id});
  assert(sections.has('nonsteam') && sections.has('notes'),'Native section method is untouched');
  if(!artworkCase)assert.equal(nativeData.descriptionsData.strSnippet,customDescription?'User-authored description':'Story');
  assert.equal(panel,undefined,'No custom DOM panel');
  window.location.pathname='/library/app/123';
  timers.get('watchSelectedShortcut')();
  assert.equal(panel,undefined);
  window.PhalkNonSteamLibrary.onDismount();
  console.log('IGDB metadata and artwork fallback passed:',saved?'existing link':customDescription?'manual metadata fallback':artworkCase?(sgdbAmbiguous?'ambiguous SteamGridDB artwork':igdbLinked?'IGDB-linked SteamGridDB artwork':'ambiguous IGDB and SteamGridDB link'):'automatic link');
}
verify(true).then(()=>verify(false)).then(()=>verify(false,true)).then(()=>verify(false,false,true)).then(()=>verify(false,false,true,false,true)).then(()=>verify(false,false,true,false,false,true)).catch(error=>{console.error(error);process.exitCode=1});
