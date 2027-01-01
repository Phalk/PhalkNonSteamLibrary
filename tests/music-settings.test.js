const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync('.millennium/Dist/index.js', 'utf8');
const flush = () => new Promise(resolve => setImmediate(resolve));
const children = node => node && typeof node === 'object' ? [node, ...node.children.flatMap(children)] : [];

(async () => {
  let registeredMusic, saved = {}, hooks = [], cursor = 0, effects = [], stateful = false;
  const react = {
    createElement: (type, props, ...children) => ({type, props, children}),
    useState(initial) {
      if (!stateful) return [initial, () => {}];
      const i = cursor++;
      if (!(i in hooks)) hooks[i] = initial;
      return [hooks[i], value => { hooks[i] = value; }];
    },
    useRef(initial) {
      const i = cursor++;
      if (!stateful) return {current: initial};
      return hooks[i] ||= {current: initial};
    },
    useEffect(effect) {
      const i = cursor++;
      if (!(i in hooks)) { hooks[i] = true; effects.push(effect); }
    }
  };
  const window = {
    SP_REACT: react,
    MILLENNIUM_SIDEBAR_NAVIGATION_PANELS: new Proxy({}, {
      set(target, key, panel) {
        const tree = panel.content.type();
        const music = tree.children.find(node => node?.children?.[0]?.children?.[0] === 'Game music');
        registeredMusic = music?.children[1]?.type;
        target[key] = panel;
        return true;
      }
    }),
    Millennium: {callServerMethod: async (plugin, method, args) => {
      if (method === 'GetSettings') return JSON.stringify(saved);
      if (method === 'SaveSettings') { saved = JSON.parse(args.settings); return ''; }
      if (method === 'ToolRPC') return '{"state":"idle"}';
      return '{}';
    }}
  };
  const ctx = {window, document:{}, console, localStorage:{getItem:()=>null,setItem(){}},
    setTimeout:()=>1,clearTimeout(){},setInterval:()=>1,clearInterval(){},performance:{now:()=>0}};
  await require('./frontend-test-helper.cjs').runFrontend(source, ctx);
  assert.equal(typeof registeredMusic, 'function', 'Music settings must exist when the sidebar panel is registered');
  stateful = true;
  const render = () => { cursor = 0; return registeredMusic(); };
  const checkbox = (tree, label=' Play music in Big Picture') => children(tree).find(node => node.type === 'label' && node.children.includes(label)).children[0];
  const allowUninstalled = 'Allow music downloads for uninstalled Steam games';
  assert.equal(checkbox(render()).props.checked, true);
  assert.equal(checkbox(render(),allowUninstalled).props.checked, false);
  effects.splice(0).forEach(effect => effect());
  await flush();
  const tree = render();
  assert.equal(checkbox(tree).props.checked, true);
  assert.equal(checkbox(tree).props.disabled, false);
  assert(children(tree).some(node => node.type === 'h4' && node.children.includes('Download tools')));
  checkbox(tree).props.onChange({target:{checked:false}});
  checkbox(tree,allowUninstalled).props.onChange({target:{checked:true}});
  const changed = render();
  assert.equal(checkbox(changed).props.checked, false);
  await children(changed).find(node => node.type === 'button' && node.children.includes('Save music settings')).props.onClick();
  assert.equal(saved.playInBigPicture, false);
  assert.equal(saved.allowUninstalledDownloads, true);
  hooks = [];
  render();
  effects.splice(0).forEach(effect => effect());
  await flush();
  assert.equal(checkbox(render()).props.checked, false, 'Saved preference survives reopening settings');
  assert.equal(checkbox(render(),allowUninstalled).props.checked, true, 'Download preference survives reopening settings');
  window.PhalkNonSteamLibrary.onDismount();
  console.log('Music settings registration, defaults, saving and reopening passed');
})().catch(error => { console.error(error); process.exitCode = 1; });
