const assert = require('node:assert/strict');
const fs = require('node:fs');

const properties = fs.readFileSync('backend/PhalkLibrary.lua', 'utf8');
const achievements = fs.readFileSync('backend/LocalAchievements.lua', 'utf8');
const sourceStart = properties.indexOf("const sourceSection=shortcut||manualCandidate?accordion('Achievement source'");
const sourceEnd = properties.indexOf("return h('div',{style:page}", sourceStart);
const sourceSection = properties.slice(sourceStart, sourceEnd);
const manualStart = achievements.indexOf('function ManualAchievementPropertiesPanel');
const manualEnd = achievements.indexOf('\n  }\n', manualStart);
const manualPanel = achievements.slice(manualStart, manualEnd);

assert(sourceSection.includes("ui.toggle('Enable manual achievements'"),
  'Manual achievement opt-in is inside the game Achievement source settings');
assert(!manualPanel.includes("ui.toggle('Enable manual achievements'"),
  'The Manual Achievements panel no longer contains its own opt-in checkbox');
assert(properties.includes('const showManualTab=isManualRow(manualRow)&&manualRow.manualOptIn===true;'),
  'The Manual Achievements tab is only created for an enabled manual source');
assert(properties.includes('if(manualTab&&!(isManualRow(currentManualRow)&&currentManualRow.manualOptIn===true))'),
  'Disabling manual achievements removes the tab from open game properties');
assert(achievements.includes('manualOptIn:matches&&progress.manualOptIn===true,achievements,'),
  'A newly found RetroAchievements template waits for explicit opt-in');
assert(achievements.includes('if(row&&!isManualRow(row))return {state:\'other\'};'),
  'Games already using another achievement source remain ineligible');
assert(achievements.includes("if(allowed!==true)return {state:allowed===false?'official':'unavailable'};"),
  'Steam games with official achievements remain ineligible');
assert(achievements.includes("if(found.source==='local-template')return {state:'matched',row:localTemplates.get(id)};"),
  'A local manual template remains eligible under the existing scan rules');
assert(achievements.includes('if(id<0x80000000&&steamManualChecks.get(id)?.value!==true)return false;'),
  'Saving still enforces the existing Steam eligibility check');
assert(sourceSection.includes('manualCandidate?ui.toggle('),
  'The relocated checkbox is shown only after an eligible manual template is found');
assert(achievements.includes('manualEligible:true,manualOptIn:false,achievements:items.map'),
  'Steam achievement templates are disabled until the user opts in');
assert(properties.includes('if(!playtimeAccount)return()=>{active=false;};')&&
  properties.includes('const sourceSection=shortcut||manualCandidate?accordion('),
  'Eligible native Steam games can show the same manual opt-in control');
assert(properties.includes("const selected=data.selected||currentSource||'';"),
  'The displayed achievement source reflects an actual saved or detected selection');
assert(properties.includes("if(!data.known||selectedMissing){")&&properties.includes("rpc('DiscoverAchievementSources'"),
  'Unknown active sources are discovered automatically without requiring the rescan button');
assert(!properties.includes("data.selected||currentSource||sources[0]?.id"),
  'The UI does not mark the first available source as active when none is selected');
assert(properties.includes('sources.push(sourceRows[current.source]);'),
  'An already active achievement source is added to the settings list from the current cached row');
assert(properties.includes('rows.get(appid)||cacheRead(rowKey(String(playtimeAccount),Number(appid)>>>0))?.row'),
  'The active source is restored from the per-account achievement cache before a rescan');
assert(properties.includes('lastEnabledSource.current=source;')&&properties.includes('if(restore)selectAchievementSource(restore);else rescanAchievementSources();'),
  'The disable checkbox can restore the last active source when unchecked');
assert(properties.includes("try{extendGameProperties();}catch(error){log('Manual achievements property tab',error);}"),
  'Enabling manual achievements refreshes the hidden property tab immediately');
assert(properties.includes('if(tabsChanged)refreshPropertyTabNavigation(tabs,nativePage,navigate);'),
  'A changed property tab list forces Steam to rerender its sidebar immediately');
assert(achievements.includes("client.invalidateQueries?.({queryKey:entry.key,exact:true});"),
  'Turning manual achievements off refreshes the matching Steam detail queries');

console.log('Manual achievement setting placement and conditional tab passed');
