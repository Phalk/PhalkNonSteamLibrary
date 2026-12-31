const assert=require('node:assert/strict');
const vm=require('node:vm');
const code=require('node:fs').readFileSync('.millennium/Dist/index.js','utf8');
async function verify(saved){
  const id=3377499371, name='The Legend of Zelda: Ocarina of Time';
  const game={name,description:'Story',release_date:'1998-11-21',media:[{image:'sample'}]};
  const links=saved?{[id]:{name,overrides:game}}:{};
  let panel, searches=0;const nativeData={};
  const document={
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
  const window={appStore:{m_mapApps:new Map([[id,{appid:id,display_name:name}]])},
    appDetailsStore:{GetAppData:()=>nativeData},location:{pathname:'/library/app/'+id}};
  const timers=new Map();
  const Millennium={async callServerMethod(plugin,method,args){
    if(method==='GetSteamLinks')return {links};
    if(method==='SearchSteamGames'){searches++;return {items:{}}}
    if(method==='SearchIgdbGames')return {items:[game]};
    if(method==='SetSteamLink'){links[id]=JSON.parse(args.payload);return {ok:true,links}}
    throw Error(method);
  }};
  vm.runInNewContext(code,{window,document,console,Millennium,webpackChunksteamui:chunks,
    setTimeout(fn){timers.set(fn.name,fn)},clearTimeout(){},localStorage:{getItem(){},setItem(){}}});
  await new Promise(resolve=>setImmediate(resolve));
  timers.get('watchSelectedShortcut')();
  assert.equal(searches,saved?0:1);
  const sections=new Section().GetSections({appid:id});
  assert(sections.has('nonsteam') && sections.has('notes'),'Native section method is untouched');
  assert.equal(nativeData.descriptionsData.strSnippet,'Story');
  assert.equal(panel,undefined,'No custom DOM panel');
  window.location.pathname='/library/app/123';
  timers.get('watchSelectedShortcut')();
  assert.equal(panel,undefined);
}
verify(true).then(()=>verify(false)).catch(error=>{console.error(error);process.exitCode=1});
