const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync('backend/Upgrade.lua', 'utf8');
const prefixBlock = source.match(/local legacyStoragePrefixes = \{([\s\S]*?)\}/);
assert.ok(prefixBlock, 'Missing legacy storage prefixes');

const prefixes = [...prefixBlock[1].matchAll(/'([^']+)'/g)].map(m => m[1]);
const scriptBlock = source.match(/function M\.frontendCleanupScript\(\)[\s\S]*?return \[\[([\s\S]*?)\]\]\s*\.\.\s*prefixes\s*\.\.\s*\[\[([\s\S]*?)\]\]/);
assert.ok(scriptBlock, 'Missing frontend cleanup script');

const script = scriptBlock[1] + JSON.stringify(prefixes) + scriptBlock[2];

const obsolete = {
    'PhalkLocalAchievements.rows.v3.42': 'achievements',
    'PhalkLocalAchievements.rows.v1.42': 'old achievements',
    'PhalkLocalAchievements.manual.42': 'manual',
    'PhalkLocalAchievements.igdb.v2.42': 'metadata',
    'PhalkNonSteamLibrary.library.v1.42': 'library',
    'PhalkNonSteamLibrary.playtime.42': 'playtime',
    'PhalkNonSteamLibrary.installSize.v3.42': 'sizes',
    'HomePlaytime.42': 'legacy playtime'
};

const preserved = {
    'HomePlaytime.settings': 'other settings',
    'HomePlaytime.42.backup': 'unknown data',
    'PhalkNonSteamLibraryOther.cache': 'other plugin',
    'gpe-icon-cache-v1': 'icons',
    'gdl_cache_events19_standard_brazilian-en_292030': 'events',
    'steam-cartridges': 'settings',
    'steam-cartridges:activity-timestamps': 'activity',
    'AppGridDisplaySettings': 'native settings',
    'PopupSavedDimensions_42': 'native popup',
    'epic-games:preferences:v1': 'other preferences'
};

const data = new Map(Object.entries({...obsolete, ...preserved}));
let blockedKey = null;

const localStorage = {
    get length() { return data.size; },
    key(i) { return [...data.keys()][i] ?? null; },
    getItem(key) { return data.get(key) ?? null; },
    removeItem(key) {
        if (key === blockedKey) throw new Error('Simulated interruption');
        data.delete(key);
    },
    clear() { throw new Error('Unsafe blanket deletion'); }
};

function run(origin = 'https://steamloopback.host') {
    return vm.runInNewContext(script, {
        localStorage,
        location: {origin}
    });
}

const initialSize = data.size;
assert.throws(() => run('https://store.steampowered.com'), /origin/);
assert.equal(data.size, initialSize);

blockedKey = 'PhalkNonSteamLibrary.playtime.42';
assert.throws(() => run(), /interruption/);
assert.ok(data.has(blockedKey));

for (const [key, value] of Object.entries(preserved)) {
    assert.equal(data.get(key), value);
}

blockedKey = null;
const result = run();
assert.equal(result.ok, true);
assert.ok(result.removed > 0);
assert.equal(result.remaining, Object.keys(preserved).length);

for (const key of Object.keys(obsolete)) {
    assert.equal(data.has(key), false);
}

assert.deepEqual(Object.fromEntries(data), preserved);

const repeated = run();
assert.equal(repeated.ok, true);
assert.equal(repeated.removed, 0);
assert.equal(repeated.characters, 0);
assert.deepEqual(Object.fromEntries(data), preserved);

console.log('PASS: selective Steam storage cleanup, origin protection, recovery and idempotency');