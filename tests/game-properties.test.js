const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

(async () => {
  const id = 3000000001;
  const route = '/app/' + id + '/properties/shortcut';
  const tabs = [{title:'Shortcut',route:'/app/:appid/properties/shortcut',link:route}];
  const navigation = [], music = [], calls = [], timers = new Map();
  const props = {page:route,onPageRequested:path=>navigation.push(path)};
  const rootState = {};
  const previousRoot = {stateNode:rootState};
  const previousFiber = {return:previousRoot};
  const committedRoot = {stateNode:rootState};
  rootState.current = committedRoot;
  // The DOM still points at the old alternate; Big Picture's committed
  // properties pager sits behind a wrapper in a separate popup document.
  committedRoot.child = {memoizedProps:{pages:tabs},child:{child:{memoizedProps:props}}};
  const visibleElements=[{'__reactFiber$properties':previousFiber}];
  const propertyDocument = {querySelectorAll:()=>visibleElements};
  let trackSnapshot=null;
  const react = {
    Fragment:Symbol('Fragment'),
    createElement:(type,props,...children)=>({type,key:props?.key,props,children}),
    cloneElement:(node,props,...children)=>({...node,props:{...node.props,...props,children:children[0]}}),
    useState:value=>[typeof value==='function'?value():value===null?trackSnapshot:value,()=>{}],
    useRef:current=>({current}),useEffect:()=>{}
  };
  const app = {appid:id,display_name:'Shortcut'};
  const window = {
    SP_REACT:react, SteamUIStore:{MainInstanceUIMode:7}, appStore:{m_mapApps:new Map([[id,app]])},
    g_PopupManager:{GetExistingPopup(){},GetPopups:()=>[{window:{document:propertyDocument}}]},
  };
  const context = {
    window,document:{querySelectorAll:()=>[]},console,
    localStorage:{getItem:()=>null,setItem(){}},
    setTimeout:fn=>timers.set(fn.name,fn),clearTimeout(){},
    Millennium:{callServerMethod:async(_plugin,method,args)=>{
      calls.push({method,args});
      if(method==='GetSteamLinks')return {links:{[id]:{steam_appid:123}}};
      if(method==='SetSteamLink')return {ok:true,links:{[id]:{steam_appid:123}}};
      return {};
    }}
  };
  await require('./frontend-test-helper.cjs').runFrontend(fs.readFileSync('.millennium/Dist/index.js','utf8'),context);
  await new Promise(resolve=>setImmediate(resolve));
  window.PhalkGameMusic={replaceMusic:async (id,query)=>music.push([id,query])};
  timers.get('watchGameProperties')();
  timers.get('watchGameProperties')();
  assert.equal(tabs.filter(tab=>tab.title==='Phalk Non-Steam Library').length,1,'Phalk Non-Steam Library adds one properties page');
  const libraryTab=tabs.find(tab=>tab.title==='Phalk Non-Steam Library');
  assert.equal(libraryTab.link,'/app/'+id+'/properties/phalklibrary');
  assert.deepEqual(navigation,[route]);
  const tree=libraryTab.content.type(libraryTab.content.props);
  function button(node,label) {
    if (!node || typeof node!=='object') return;
    if (node.type==='button' && node.children[0]===label) return node;
    for (const child of node.children||[]) {
      const found=button(child,label);
      if (found) return found;
    }
  }
  function findNode(node, predicate) {
    if(!node||typeof node!=='object')return;
    return predicate(node)?node:(node.children||[]).map(child=>findNode(child,predicate)).find(Boolean);
  }
  for (const [stage,percent,label] of [
    ['downloading',42,'Downloading'],
    ['processing',64,'Trimming silence and normalizing audio']
  ]) {
    trackSnapshot={downloading:true,stage,progress:percent};
    const progressTree=libraryTab.content.type(libraryTab.content.props);
    const progress=findNode(progressTree,node=>node.type==='progress');
    assert.equal(progress.props.value,percent);
    assert.equal(progress.props['aria-label'],label);
  }
  const downloadButton=button(tree,'Download / Replace Music');
  assert.ok(downloadButton,'Unified music download button is available');
  await downloadButton.props.onClick();
  assert.deepEqual(music,[[String(id),'']]);
  await button(tree,'Save link').props.onClick();
  const saved=calls.find(call=>call.method==='SetSteamLink');
  assert.equal(JSON.parse(saved.args.payload).appid,id);
  assert.equal(JSON.parse(saved.args.payload).steam_appid,123);
  props.page=libraryTab.link;
  timers.get('watchGameProperties')();
  const nativeItem=()=>{};
  let modal;
  window.MILLENNIUM_API={ModalRoot:()=>{},showModal:node=>{modal=node;}};
  const menu={props:{bInGamepadUI:true},forceUpdate(){},
    GetTargetApps:()=>[app],GetPrimaryActionMenuItem(){},BuildManageSubmenu:()=>({type:'manage'})};
  const originalManage=menu.BuildManageSubmenu;
  const originalRender=()=>({props:{children:menu.props.additionalActions||[]}});
  Object.defineProperty(menu,'render',{value:originalRender,writable:false});
  const menuFiber={stateNode:menu,memoizedProps:menu.props,pendingProps:menu.props,
    child:{type:nativeItem,memoizedProps:{onSelected(){},children:'Play'}}};
  committedRoot.child.sibling=menuFiber;
  visibleElements.push({'__reactFiber$menu':{return:menuFiber}});
  window.SteamUIStore.MainInstanceUIMode=4;
  timers.get('watchGameProperties')();
  timers.get('watchGameProperties')();
  assert.equal(tabs.length,1,'Big Picture does not get the custom properties tab');
  assert.deepEqual(navigation,[route,route]);
  const [manage,action]=menu.BuildManageSubmenu().children;
  assert.equal(manage.type,'manage');
  assert.equal(action.type,nativeItem);
  assert.equal(action.children[0],'Phalk Non-Steam Library Properties');
  await action.props.onSelected();
  assert.equal(modal.props.appid,id);
  const modalTree=modal.type({...modal.props,closeModal(){}});
  assert.equal(button(modalTree,'Close'),undefined);
  assert.ok(findNode(modalTree,node=>node.type===libraryTab.content.type));
  window.SteamUIStore.MainInstanceUIMode=7;
  timers.get('watchGameProperties')();
  assert.equal(menu.render().props.children.length,0,'Desktop menu has no music action');
  assert.equal(menu.BuildManageSubmenu,originalManage);
  window.PhalkNonSteamLibrary.onDismount();
  assert.equal(menu.render,originalRender);
})().catch(error=>{console.error(error);process.exitCode=1;});
