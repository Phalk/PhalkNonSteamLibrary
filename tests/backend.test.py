import json
import os
import pathlib
import tempfile
from lupa import luajit21

root = pathlib.Path(tempfile.mkdtemp(prefix='phalk-backend-test-'))
legendary_home = root / 'legendary-home'
metadata_dir = legendary_home / '.config' / 'legendary' / 'metadata'
metadata_dir.mkdir(parents=True)
(metadata_dir / 'Game.Name.json').write_text(json.dumps({'namespace': 'sandbox'}))
os.environ['USERPROFILE'] = str(legendary_home)
other_plugin = root / 'millennium' / 'config' / 'other-plugin'
other_plugin.mkdir(parents=True)
(other_plugin / 'steam_store.json').write_text(json.dumps({'mappings': {'3000000000': {'steam_appid': 2499860, 'name': 'Game'}}}))
(other_plugin / 'library_metadata.json').write_text(json.dumps({'3000000002': {'title': 'Custom', 'description': 'Description', 'developers': ['Dev']}}))
config = root / 'userdata' / '42' / 'config'
config.mkdir(parents=True)
(config / 'localconfig.vdf').write_text('''"UserLocalConfigStore"
{
    "Software"
    {
        "Valve"
        {
            "Steam"
            {
                "apps"
                {
                    "-1294967296"
                    {
                        "Playtime"        "100"
                        "Playtime2wks"    "25"
                    }
                }
            }
        }
    }
}
''')
lua = luajit21.LuaRuntime(encoding=None, unpack_returned_tuples=True)

def to_lua(value):
    if isinstance(value, dict): return lua.table_from({str(k).encode(): to_lua(v) for k, v in value.items()})
    if isinstance(value, list): return lua.table_from([to_lua(v) for v in value])
    return value.encode() if isinstance(value, str) else value

def from_lua(value):
    if isinstance(value, bytes): return value.decode('utf-8', 'replace')
    if luajit21.lua_type(value) == 'table':
        data = {from_lua(k): from_lua(v) for k, v in value.items()}
        return [data[i] for i in range(1, len(data)+1)] if data and set(data) == set(range(1, len(data)+1)) else data
    return value

def read(path):
    try: return pathlib.Path(os.fsdecode(path)).read_bytes()
    except OSError: return None

def write(path, text):
    try: pathlib.Path(os.fsdecode(path)).write_bytes(text); return True
    except OSError as exc: return False, str(exc).encode()

g = lua.globals()
g.root = os.fsencode(root)
g.rd, g.wr = read, write
g.isfile = lambda path: pathlib.Path(os.fsdecode(path)).is_file()
g.isdir = lambda path: pathlib.Path(os.fsdecode(path)).is_dir()
g.mkdir = lambda path: pathlib.Path(os.fsdecode(path)).mkdir(parents=True, exist_ok=True)
g.listdir = lambda path: to_lua([{'name': p.name} for p in pathlib.Path(os.fsdecode(path)).iterdir()]) if pathlib.Path(os.fsdecode(path)).is_dir() else to_lua([])
g.mtime = lambda path: pathlib.Path(os.fsdecode(path)).stat().st_mtime if pathlib.Path(os.fsdecode(path)).exists() else 0
g.dec = lambda text: to_lua(json.loads(text.decode('utf-8-sig')))
g.enc = lambda value: json.dumps(from_lua(value), ensure_ascii=False).encode()
lua.execute(b'''package.path=package.path..';./backend/?.lua'
package.preload.fs=function() return {list=function(p)return listdir(p)end,is_file=function(p)return isfile(p)end,is_directory=function(p)return isdir(p)end,create_directories=function(p)return mkdir(p)end,last_write_time=function(p)return mtime(p)end,join=function(...)return table.concat({...},'/')end} end
package.preload.utils=function()return {read_file=function(p)return rd(p)end,write_file=function(p,s)return wr(p,s)end}end
package.preload.json=function()return {decode=function(s)return dec(s)end,encode=function(v)return enc(v)end}end
package.preload.logger=function()local f=function()end;return {info=f,warn=f,error=f}end
package.preload.millennium=function()return {steam_path=function()return root end,ready=function()end}end
package.preload.http=function()return {get=function(url)if url:find('credentials.txt',1,true) then assert(url=='https://phalk.net/profiles/projects/phalklibrary-millennium/credentials.txt');return {status=200,body='twitch_client_id=downloaded-id\\ntwitch_client_secret=downloaded-secret\\n'} elseif url:find('storesearch') then return {status=200,body='{"items":[{"id":2499860,"name":"Game"}]}' } else return {status=200,body='{"2499860":{"success":true,"data":{"name":"Game","short_description":"Desc","developers":["Dev"]}}}'} end end}end''')
lua.execute(pathlib.Path('backend/main.lua').read_bytes())
parse = lambda value: json.loads(value.decode())

upgrade_state = parse(lua.eval(b'GetUpgradeState()'))
assert upgrade_state == {
    'ok': True,
    'backendComplete': True,
    'frontendComplete': False
}

assert parse(lua.eval(b'CompleteUpgradeFrontend()'))['ok'] is True

upgrade_state = parse(lua.eval(b'GetUpgradeState()'))
assert upgrade_state == {
    'ok': True,
    'backendComplete': True,
    'frontendComplete': True
}

assert parse(lua.eval(b'CompleteUpgradeFrontend()'))['ok'] is True

print('Upgrade initialization, RPC state and completion idempotency passed')
storage_root = root / 'millennium' / 'config' / 'PhalkLibrary'
store_assets = root / 'millennium' / 'plugins' / 'PhalkNonSteamLibrary' / 'backend' / 'assets'
store_assets.mkdir(parents=True)
(store_assets / 'epic-games.png').write_bytes(b'epic')
(store_assets / 'gog.png').write_bytes(b'gog')
canonical = storage_root / 'config'
assert (canonical / 'igdb-credentials.txt').read_text() == 'twitch_client_id=downloaded-id\ntwitch_client_secret=downloaded-secret\n'
(canonical / 'igdb-credentials.txt').write_text('twitch_client_id=canonical-id\ntwitch_client_secret=canonical-secret\n')
lua.execute(b"require('phalk_config').initialize()")
assert 'canonical-id' in (canonical / 'igdb-credentials.txt').read_text()
(canonical / 'igdb-credentials.txt').unlink()
lua.execute(b"require('phalk_config').initialize()")
assert (canonical / 'igdb-credentials.txt').read_text() == 'twitch_client_id=downloaded-id\ntwitch_client_secret=downloaded-secret\n'
print('Missing credentials are downloaded without replacing existing credentials')

# Storage must isolate accounts and preserve the previous file on failure.
lua.execute(b"""
local storage=require('Storage')
assert(storage.accountPath('42','test.json')~=storage.accountPath('43','test.json'))
assert(storage.accountPath('42','test.json')~=storage.accountCachePath('42','test.json'))
assert(not pcall(storage.accountPath,'../42','test.json'))
assert(not pcall(storage.path,'data','..'))
assert(not pcall(storage.path,'data','CON.txt'))
assert(not pcall(storage.path,'unknown','test.json'))

local path=storage.accountPath('42','storage-test.json')
assert(storage.writeJson(path,{value='original'}))
assert(storage.readJson(path).value=='original')

local process=require('phalk_process')
local move=process.move
process.move=function() return false,'Simulated replacement failure' end
local ok,saved=pcall(storage.writeJson,path,{value='replacement'})
process.move=move
assert(ok and not saved)
assert(storage.readJson(path).value=='original')

assert(storage.writeJson(path,{value='replacement'}))
assert(storage.readJson(path).value=='replacement')
""")
assert not list(storage_root.rglob('*.write-*.tmp'))
lua.execute(br"""
local shortcuts=require('shortcuts')
local parse=shortcuts.parse
shortcuts.parse=function()
  return {
    {appid=3000000000,exe='C:/Windows/conhost.exe',icon='',launch_options='--headless -File "D:/epic-launch.ps1" launch "GameName"'},
    {appid=3000000001,exe='C:/Windows/conhost.exe',icon='D:/custom.png',launch_options='--headless -File "D:/gog-launch.ps1" launch "123"'},
    {appid=3000000002,exe='other.exe',launch_options='--headless -File "D:/gog-launch.ps1" launch "other"'}
  }
end
local result=require('json').decode(GetFrontendCache('{"account":"42","namespace":"library"}'))
assert(result.shortcuts.epic.GameName==3000000000)
assert(result.shortcuts.gog['123']==3000000001 and not result.shortcuts.gog.other)
local icons=require('json').decode(GetStoreShortcutIcons('42'))
assert(icons['3000000000']=='epic' and not icons['3000000001'], 'Only shortcuts without a custom icon are eligible: '..tostring(icons['3000000000'])..' / '..tostring(icons['3000000001']))
local providers=require('json').decode(GetStoreShortcutProviders('42'))
assert(providers['3000000000']=='epic' and providers['3000000001']=='gog','Store routing is detected independently from custom icon state')
local paths=require('json').decode(GetStoreShortcutIconPaths())
assert(paths.epic:match('epic%-games%.png$') and paths.gog:match('gog%.png$'))
shortcuts.parse=function() return {{appid=3000000000,exe='C:/Windows/conhost.exe',icon=paths.epic,
  launch_options='--headless -File "D:/epic-launch.ps1" launch "GameName"'}} end
local persisted=require('json').decode(GetStoreShortcutIcons('42'))
assert(not persisted['3000000000'], 'A persisted store icon is excluded on the next startup')
shortcuts.parse=parse
""")
lua.execute(br"""
local storage=require('Storage')
local shortcuts=require('shortcuts')
local parse=shortcuts.parse
local http=package.loaded.http
local games={
  {appid=3000000010,exe='C:/Windows/conhost.exe',name='Renamed Epic',start_dir='',
    launch_options='--headless "C:/Windows/powershell.exe" -File "D:/Games/Epic-launch.ps1" launch "Game.Name"'},
  {appid=3000000011,exe='C:/Windows/conhost.exe',name='Renamed GOG',start_dir='',
    launch_options='--headless "C:/Windows/powershell.exe" -File "D:/Games/GOG-launch.ps1" launch "12345"'}
}
shortcuts.parse=function()return games end
assert(storage.writeJson(storage.accountPath('97','epic.json'),{accessToken='token',refreshToken='refresh',refreshExpires=os.time()+3600,accountId='epic-user',accessExpires=os.time()+600}))
assert(storage.writeJson(storage.accountPath('97','gog.json'),{accessToken='token',refreshToken='refresh',refreshExpires=os.time()+3600,userId='gog-user',accessExpires=os.time()+600}))
package.loaded.http={request=function(url,opts)
  local body
  if url:find('library/api/public/items',1,true) then
    assert(opts.headers['Epic-Account-ID']=='epic-user')
    body='{"records":[{"namespace":"sandbox","acquisitionDate":"2023-03-04T00:00:00Z","metadata":{"app_name":"Game.Name"}}]}'
  elseif url:find('account/settings/orders/data',1,true) then
    assert(opts.headers.Authorization=='Bearer token')
    if url:find('page=12',1,true) then
      body='{"totalPages":14,"orders":[{"date":1710000000,"status":"purchase","products":[{"id":987}]}]}'
    elseif url:find('page=13',1,true) then
      body='{"totalPages":14,"orders":[{"date":1690000000,"status":"purchase","products":[{"id":12345}]}]}'
    elseif url:find('page=1',1,true) then
      body='{"totalPages":3,"orders":[{"date":1710000000,"status":"purchase","products":[{"id":12345,"isRefunded":true},{"id":987}]}]}'
    elseif url:find('page=2',1,true) then
      body='{"totalPages":3,"orders":[{"date":1700000000,"status":"purchase","products":[{"id":12345}]}]}'
    else error('Unexpected order page') end
  elseif url:find('account/gameDetails/12345.json',1,true) then
    body='{"purchaseDate":"2024-07-01T00:00:00Z"}'
  elseif url:find('gameplay.gog.com/games/12345',1,true) then
    body='{"time_sum":40,"sessions":[{"started_at":1710000000},{"started_at":1700000000}]}'
  elseif url:find('getFilteredProducts',1,true) then
    body='{"products":[{"id":12345,"title":"Cave Story","slug":"cave_story"}],"totalPages":1}'
  elseif url:find('api.gog.com/products/12345',1,true) then
    body='{"slug":"cave_story"}'
  elseif url:find('graphql',1,true) then
    local req=require('json').decode(opts.data)
    if req.query and req.query:find('catalogNs(namespace: "sandbox")',1,true) then
      body='{"data":{"Catalog":{"game":{"mappings":[{"pageSlug":"cave-story-plus","pageType":"productHome"}]}}}}'
    elseif req.variables and req.variables.SandboxId=='sandbox' then
      body='{"data":{"Achievement":{"productAchievementsRecordBySandbox":{"productId":"prod","achievements":[{"achievement":{"name":"WIN","unlockedDisplayName":"Won"}}]}}}}'
    elseif req.variables and req.variables.ProductId=='prod' then
      body='{"data":{"PlayerProfile":{"playerProfile":{"productAchievements":{"data":{"playerAchievements":[{"playerAchievement":{"achievementName":"WIN","unlocked":true,"unlockDate":"2026-01-01T00:00:00Z"}}]}}}}}}'
    end
  elseif url:find('products/12345/',1,true) then body='{"client_id":"321"}'
  elseif url:find('clients/321/users/gog-user/',1,true) then
    body='{"items":[{"achievement_key":"GOG_WIN","name":"Won","date_unlocked":"2026-01-01T00:00:00Z"}]}'
  end
  return {status=body and 200 or 404,body=body or '{}'}
end}
local rows=require('json').decode(ScanLocal('{"account":"97","ids":["3000000010","3000000011"],"language":"english","force":true}'))
assert(#rows==2 and rows[1].source=='epic' and rows[2].source=='gog')
assert(rows[1].unlocks.WIN and rows[2].unlocks.GOG_WIN)
local missing=require('json').decode(DiscoverAchievementSources('{"account":"98","appid":"3000000011","language":"english"}'))
assert(missing.selected=='' and not storage.readJson(storage.accountPath('98','achievement-sources.json')))
local found=require('json').decode(DiscoverAchievementSources('{"account":"97","appid":"3000000010","language":"english"}'))
assert(found.selected=='epic' and found.sources[1].row.unlocks.WIN)
local gogLibrary=require('json').decode(GOGRPC('{"account":"97","action":"library"}'))
assert(gogLibrary.games[1] and gogLibrary.games[1].store_url=='https://www.gog.com/en/game/cave_story', require('json').encode(gogLibrary))
local gogStore=require('json').decode(GOGRPC('{"account":"97","action":"store-url","app_name":"12345"}'))
assert(gogStore.store_url=='https://www.gog.com/en/game/cave_story')
local epicStore=require('json').decode(EpicGamesRPC('{"account":"97","action":"store-url","app_name":"Game.Name"}'))
assert(epicStore.store_url=='https://store.epicgames.com/p/cave-story-plus',require('json').encode(epicStore))
local json=require('json')
local direct=json.decode(EpicGamesRPC('{"account":"97","action":"acquisition","app_name":"Game.Name"}'))
assert(direct.added=='2023-03-04T00:00:00Z',json.encode(direct))
local epicTime=json.decode(GetGameTime('{"account":"97","appid":3000000010}'))
assert(epicTime.storeAdded=='2023-03-04T00:00:00Z',json.encode(epicTime))
local gogTime=json.decode(GetGameTime('{"account":"97","appid":3000000011}'))
assert(gogTime.nextPage==2 and not gogTime.storeAdded,json.encode(gogTime))
gogTime=json.decode(GetGameTime('{"account":"97","appid":3000000011,"page":2}'))
assert(gogTime.storeAdded==1700000000 and not gogTime.nextPage,json.encode(gogTime))
local later=json.decode(GetGameTime('{"account":"97","appid":3000000011,"page":12}'))
assert(later.nextPage==13)
later=json.decode(GetGameTime('{"account":"97","appid":3000000011,"page":13}'))
assert(later.storeAdded==1690000000 and not later.nextPage)
local session=json.decode(GetExternalPlaytime('{"account":"97","appid":3000000011}'))
assert(session.first_played==1700000000 and session.last_played==1710000000,json.encode(session))
local timeRequest={account='97',appid=3000000011,value={added=1700000000,first=1710000000,hideAdded=true,hideFirst=false,firstEdited=true}}
assert(json.decode(SaveGameTime(json.encode(timeRequest))).saved.hideAdded)
timeRequest.initial=true
timeRequest.value.added=1710000001
assert(json.decode(SaveGameTime(json.encode(timeRequest))).saved.added==1700000000)
assert(json.decode(GetGameTime('{"account":"97","appid":3000000011}')).saved.first==1710000000)
assert(json.decode(GetGameTime('{"account":"98","appid":3000000011}')).new)
assert(json.decode(GetGameTime('{"account":"97","appid":123}')).error)
timeRequest.value.first=-1
assert(json.decode(SaveGameTime(json.encode(timeRequest))).error)
shortcuts.parse=parse
package.loaded.http=http
""")
print('Epic and GOG launcher shortcuts, achievement definitions and unlocks passed')

print('Storage account isolation, path validation, atomic replacement and failure cleanup passed')

lua.execute(b"""
local storage=require('Storage')
local cacheAccount='987654321'
local otherAccount='987654322'
local cachePath=storage.accountCachePath(cacheAccount,'frontend','achievements.json')

assert(storage.updateFrontendCache(cacheAccount,'achievements',{
  epic={value={row={source='epic'}}},
  retro={value={row={source='retroachievements'}}}
}))

local entries=assert(storage.readFrontendCache(cacheAccount,'achievements'))
assert(entries.epic.value.row.source=='epic')
assert(entries.retro.value.row.source=='retroachievements')
assert(next(storage.readFrontendCache(otherAccount,'achievements'))==nil)

assert(storage.updateFrontendCache(otherAccount,'achievements',{
  retro={value={row={source='retroachievements'}}}
}))

assert(storage.invalidateRetroFrontendCache(cacheAccount))
entries=assert(storage.readFrontendCache(cacheAccount,'achievements'))
assert(entries.epic~=nil and entries.retro==nil)
assert(storage.readFrontendCache(otherAccount,'achievements').retro~=nil)

assert(storage.updateFrontendCache(cacheAccount,'achievements',{
  epic={remove=true}
}))
assert(next(storage.readFrontendCache(cacheAccount,'achievements'))==nil)

assert(storage.writeJson(cachePath,{
  version=1,
  entries={
    expired={at=os.time()-30*86400,value='expired'},
    future={at=os.time()+86400,value='future'},
    valid={at=os.time()-60,value='valid'}
  }
}))
entries=assert(storage.readFrontendCache(cacheAccount,'achievements'))
assert(entries.expired==nil and entries.future==nil)
assert(entries.valid.value=='valid')

assert(storage.writeFile(cachePath,'invalid JSON'))
assert(next(storage.readFrontendCache(cacheAccount,'achievements'))==nil)
assert(storage.updateFrontendCache(cacheAccount,'achievements',{
  recovered={value=true}
}))
assert(storage.readFrontendCache(cacheAccount,'achievements').recovered.value==true)

assert(not storage.updateFrontendCache(cacheAccount,'igdb',{}))
assert(not storage.updateFrontendCache('global','achievements',{}))
assert(not storage.updateFrontendCache('../invalid','metadata',{}))
assert(not storage.updateFrontendCache(cacheAccount,'preferences',{}))
assert(not storage.updateFrontendCache(cacheAccount,'achievements',{
  ['']={value=true}
}))
assert(not storage.updateFrontendCache(cacheAccount,'achievements',{
  invalid={}
}))

local batch={}
for i=1,257 do batch['entry'..i]={value=i} end
assert(not storage.updateFrontendCache(cacheAccount,'achievements',batch))
assert(storage.readFrontendCache(cacheAccount,'achievements').recovered.value==true)

batch={}
for i=1,40 do batch['game'..i]={value=i} end
assert(storage.updateFrontendCache(cacheAccount,'library',batch))
local count=0
for _ in pairs(storage.readFrontendCache(cacheAccount,'library')) do
  count=count+1
end
assert(count==32)

assert(storage.updateFrontendCache(cacheAccount,'metadata',{
  oversized={value=string.rep('x',2*1024*1024)}
}))
assert(storage.readFrontendCache(cacheAccount,'metadata').oversized==nil)

assert(storage.writeUserEntry(cacheAccount,'preferences','autoLink',true))
assert(storage.updateFrontendCache('global','igdb',{
  shared={value='shared'}
}))
assert(storage.clearFrontendCache(cacheAccount,'achievements'))
assert(next(storage.readFrontendCache(cacheAccount,'achievements'))==nil)
assert(storage.readFrontendCache(otherAccount,'achievements').retro~=nil)
assert(storage.readUserDocument(cacheAccount,'preferences').autoLink==true)
assert(storage.readFrontendCache('global','igdb').shared.value=='shared')
assert(storage.clearFrontendCache('global','igdb'))
assert(next(storage.readFrontendCache('global','igdb'))==nil)

""")
print('Frontend cache persistence, expiry, limits, recovery, invalidation and isolation passed')

# Native Steam playtime must remain in localconfig.vdf.
playtime_path = config / 'localconfig.vdf'
original_playtime = playtime_path.read_bytes()

def playtime_request(**fields):
    return json.dumps({
        'account': '42',
        'appid': 3000000000,
        **fields
    }).encode()

def native_playtime():
    return parse(g.GetPlaytimeOverride(b'42', 3000000000))

try:
    assert native_playtime()['minutes'] == 100
    assert native_playtime()['recent'] == 25

    # Manual edits must update Steam's native file.
    result = parse(g.SavePlaytimeOverride(playtime_request(
        minutes=200, recent=50, last_played=1700000000)))
    assert result['ok']
    assert native_playtime() == {
        'minutes': 200, 'recent': 50, 'last_played': 1700000000
    }
    persisted = playtime_path.read_text()
    apps_at = persisted.lower().find('"apps"')
    entry_at = persisted.find('"-1294967296"')
    assert apps_at >= 0 and entry_at > apps_at, 'Playtime was written under Steam Software/Valve/Steam/apps'

    # A missing shortcut entry is inserted inside Steam's apps block and is
    # visible after rereading localconfig.vdf from disk.
    assert parse(g.SavePlaytimeOverride(playtime_request(
        appid=3000000001, minutes=40, recent=4, last_played=1700000200)))['ok']
    assert parse(g.GetPlaytimeOverride(b'42', 3000000001)) == {
        'minutes': 40, 'recent': 4, 'last_played': 1700000200
    }
    persisted = playtime_path.read_text()
    assert persisted.lower().find('"apps"') < persisted.find('"-1294967295"')
    assert parse(g.ReadPlaytimes(b'42'))['-1294967295'] == [40, 4, 1700000200]

    # External imports must never reduce existing playtime.
    assert parse(g.SavePlaytimeOverride(playtime_request(
        minutes=150, last_played=1600000000, increaseOnly=True)))['ok']
    assert native_playtime()['minutes'] == 200
    assert native_playtime()['last_played'] == 1700000000

    assert parse(g.SavePlaytimeOverride(playtime_request(
        minutes=300, last_played=1700000100, increaseOnly=True)))['ok']
    assert native_playtime()['minutes'] == 300
    assert native_playtime()['recent'] == 50

    # Explicit manual reductions must remain supported.
    assert parse(g.SavePlaytimeOverride(playtime_request(
        minutes=120, recent=10, last_played=1700000000)))['ok']
    assert native_playtime()['minutes'] == 120

    before_failure = playtime_path.read_bytes()

    # Invalid input must not change Steam's file.
    for fields in [
        {'minutes': -1},
        {'minutes': 1.5},
        {'minutes': 2147483648},
        {'account': '../42', 'minutes': 500},
        {'appid': 123, 'minutes': 500}
    ]:
        assert parse(g.SavePlaytimeOverride(playtime_request(**fields))).get('error')
        assert playtime_path.read_bytes() == before_failure

    # Failed replacement must preserve the original native file.
    lua.execute(b"""
    local process=require('phalk_process')
    local move=process.move
    process.move=function() return false,'Simulated VDF replacement failure' end
    local ok,result=pcall(SavePlaytimeOverride,'{"account":"42","appid":3000000000,"minutes":999}')
    process.move=move
    assert(ok and require('json').decode(result).error)
    """)
    assert playtime_path.read_bytes() == before_failure

    # Reject writes based on outdated file contents.
    lua.execute(b"""
    local storage=require('Storage')
    local fs=require('fs')
    local path=fs.join(root,'userdata','42','config','localconfig.vdf')
    assert(not storage.writeFile(path,'replacement','outdated contents'))
    """)
    assert playtime_path.read_bytes() == before_failure

    # No persistent duplicate or abandoned temporary files.
    assert not list(storage_root.rglob('playtime-overrides.json'))
    assert not list(config.glob('*.write-*.tmp'))
    assert not list(config.glob('*.phalk.bak'))
finally:
    playtime_path.write_bytes(original_playtime)

print('Native playtime editing, import, validation and atomic failure protection passed')

# Persistent local activity must isolate accounts and preserve other posts.
def activity_request(account='42', appid='3000000000', **fields):
    return json.dumps({
        'account': account,
        'category': 'activity-posts',
        'key': appid,
        **fields
    }).encode()

def activity_entries(account='42'):
    result = parse(g.GetUserDocument(activity_request(account)))
    assert result['ok']
    return result['entries']

post_a = {'id': 'post_a', 'time': 1700000000, 'text': 'First post'}
post_b = {'id': 'post_b', 'time': 1700000001, 'text': 'Second post'}

assert not activity_entries()
assert parse(g.SetUserDocumentEntry(activity_request(action='add', post=post_a)))['ok']
assert parse(g.SetUserDocumentEntry(activity_request(action='add', post=post_b)))['ok']
assert activity_entries()['3000000000'] == [post_b, post_a]

# Retrying the same operation must not duplicate a post.
assert parse(g.SetUserDocumentEntry(activity_request(action='add', post=post_b)))['ok']
assert activity_entries()['3000000000'] == [post_b, post_a]

# Other games and accounts remain independent.
assert parse(g.SetUserDocumentEntry(activity_request(appid='3000000001', action='add', post=post_a)))['ok']
assert not activity_entries('43')
assert parse(g.SetUserDocumentEntry(activity_request(account='43', action='add', post=post_b)))['ok']

assert parse(g.SetUserDocumentEntry(activity_request(action='remove', postId='post_a')))['ok']
assert activity_entries()['3000000000'] == [post_b]
assert activity_entries()['3000000001'] == [post_a]
assert activity_entries('43')['3000000000'] == [post_b]

# Invalid operations must leave existing records unchanged.
for request in [
    activity_request(account='../42', action='add', post=post_a),
    activity_request(appid='123', action='add', post=post_a),
    activity_request(appid='4294967296', action='add', post=post_a),
    activity_request(action='add', post={**post_a, 'text': ''}),
    activity_request(action='add', post={**post_a, 'id': '../bad'}),
    activity_request(action='replace', value=[]),
    activity_request(action='remove', postId='../bad'),
    activity_request(category='epic', action='add', post=post_a)
]:
    assert parse(g.SetUserDocumentEntry(request)).get('error')

activity_path = storage_root / 'data' / 'accounts' / '42' / 'activity-posts.json'
original_activity = activity_path.read_bytes()

# Simulate a failed atomic replacement.
lua.execute(b"""
local process=require('phalk_process')
local move=process.move
process.move=function() return false,'Simulated activity write failure' end
local ok,result=pcall(SetUserDocumentEntry,'{"account":"42","category":"activity-posts","key":"3000000000","action":"remove","postId":"post_b"}')
process.move=move
assert(ok and require('json').decode(result).error)
""")
assert activity_path.read_bytes() == original_activity
assert activity_entries()['3000000000'] == [post_b]

# A corrupt document must never be silently replaced.
activity_path.write_bytes(b'{broken')
assert parse(g.GetUserDocument(activity_request())).get('error')
assert parse(g.SetUserDocumentEntry(activity_request(action='add', post=post_a))).get('error')
assert activity_path.read_bytes() == b'{broken'
activity_path.write_bytes(original_activity)

# Reload storage without relying on in-memory state.
lua.execute(b"package.loaded.Storage=nil")
assert activity_entries()['3000000000'] == [post_b]

# Removing the last post removes only its game entry.
assert parse(g.SetUserDocumentEntry(activity_request(action='remove', postId='post_b')))['ok']
assert '3000000000' not in activity_entries()
assert activity_entries()['3000000001'] == [post_a]
assert activity_entries('43')['3000000000'] == [post_b]
assert not list(storage_root.rglob('*.write-*.tmp'))
print('Persistent activity creation, deletion, isolation, validation and failure protection passed')

# Manual achievement progress is independent of cached definitions.
def manual_request(account='42', appid='3000000000', **fields):
    return json.dumps({
        'account': account,
        'category': 'manual-achievements',
        'key': appid,
        **fields
    }).encode()

def manual_entries(account='42'):
    result = parse(g.GetUserDocument(manual_request(account)))
    assert result['ok']
    return result['entries']

manual_row = {
    'source': 'steam-template',
    'key': '123',
    'steamApp': 123,
    'manualOptIn': True,
    'unlocks': {},
    'achievements': [{'id': 'ACH_A', 'name': 'Cached definition'}]
}

def manual_save(row=manual_row, **fields):
    return parse(g.SetUserDocumentEntry(manual_request(
        action='set', value=row, **fields)))

def manual_unlock(achievement, unlocked=True, **fields):
    return parse(g.SetUserDocumentEntry(manual_request(
        action='unlock', source='steam-template', sourceKey='123',
        achievementId=achievement, unlocked=unlocked,
        time=1700000000, **fields)))

assert not manual_entries()
assert manual_save()['ok']
assert 'achievements' not in manual_entries()['3000000000']
assert manual_unlock('ACH_A')['ok']
assert manual_unlock('ACH_B')['ok']
assert manual_entries()['3000000000']['unlocks'] == {
    'ACH_A': 1700000000, 'ACH_B': 1700000000
}

# Stale snapshots must not overwrite individual unlocks.
assert manual_save()['ok']
assert len(manual_entries()['3000000000']['unlocks']) == 2

# Disable and re-enable without losing progress.
assert manual_save({**manual_row, 'manualOptIn': False})['ok']
assert not manual_entries()['3000000000']['manualOptIn']
assert manual_unlock('ACH_C').get('error')
assert manual_save()['ok']
assert len(manual_entries()['3000000000']['unlocks']) == 2

assert manual_unlock('ACH_A', False)['ok']
assert manual_entries()['3000000000']['unlocks'] == {
    'ACH_B': 1700000000
}

# Official Steam games and separate accounts have independent entries.
assert manual_save(appid='123')['ok']
assert not manual_entries('43')
assert manual_save(account='43')['ok']
assert not manual_entries('43')['3000000000']['unlocks']

# Reject invalid progress and mismatched sources.
assert manual_save({**manual_row, 'source': 'invalid'}).get('error')
assert manual_save(appid='0').get('error')
assert manual_save(account='../42').get('error')
assert parse(g.SetUserDocumentEntry(manual_request(
    action='unlock', source='ra-template', sourceKey='123',
    achievementId='ACH_C', unlocked=True, time=1700000000
))).get('error')

manual_path = storage_root / 'data' / 'accounts' / '42' / 'manual-achievements.json'
original_manual = manual_path.read_bytes()

lua.execute(b"""
local process=require('phalk_process')
local move=process.move
process.move=function() return false,'Simulated achievement write failure' end
local ok,result=pcall(SetUserDocumentEntry,'{"account":"42","category":"manual-achievements","key":"3000000000","action":"unlock","source":"steam-template","sourceKey":"123","achievementId":"ACH_C","unlocked":true,"time":1700000000}')
process.move=move
assert(ok and require('json').decode(result).error)
""")
assert manual_path.read_bytes() == original_manual

manual_path.write_bytes(b'{broken')
assert manual_save().get('error')
assert manual_unlock('ACH_C').get('error')
assert manual_path.read_bytes() == b'{broken'
manual_path.write_bytes(original_manual)

lua.execute(b"package.loaded.Storage=nil")
assert manual_entries()['3000000000']['unlocks'] == {
    'ACH_B': 1700000000
}
assert not list(storage_root.rglob('*.write-*.tmp'))
print('Manual achievement persistence, independent unlocks, account isolation and failure protection passed')

# Permanent preferences must remain independent of disposable caches.
def preference_request(account='42', **fields):
    return json.dumps({
        'account': account,
        'category': 'preferences',
        **fields
    }).encode()

def preference_entries(account='42'):
    result = parse(g.GetUserDocument(preference_request(account)))
    assert result['ok']
    return result['entries']

def preference_save(key, value, account='42', action='set'):
    return parse(g.SetUserDocumentEntry(preference_request(
        account, key=key, value=value, action=action)))

assert not preference_entries()
assert preference_save('autoLink', False)['ok']
assert preference_save('achievementToasts', True)['ok']
assert preference_save('invisible.3000000000', True)['ok']
assert preference_entries() == {
    'autoLink': False,
    'achievementToasts': True,
    'invisible.3000000000': True
}

# Independent updates must preserve unrelated preferences.
assert preference_save('achievementToasts', False)['ok']
assert preference_save('invisible.3000000001', True)['ok']
assert preference_save('invisible.3000000000', False)['ok']
assert preference_entries() == {
    'autoLink': False,
    'achievementToasts': False,
    'invisible.3000000000': False,
    'invisible.3000000001': True
}

# Account isolation.
assert not preference_entries('43')
assert preference_save('autoLink', True, account='43')['ok']
assert preference_entries('43') == {'autoLink': True}
assert preference_entries()['autoLink'] is False

# Reject invalid keys, values, accounts and operations.
for key in (
    'unknown', '../autoLink', 'invisible.123',
    'invisible.4294967296', 'invisible.03000000000',
    'invisible.-1', 'invisible.'
):
    assert preference_save(key, True).get('error')

for value in ('false', 0, 1, {}, [], None):
    assert preference_save('autoLink', value).get('error')

assert preference_save('autoLink', True, account='../42').get('error')
assert preference_save('autoLink', True, action='remove').get('error')

preference_path = storage_root / 'data' / 'accounts' / '42' / 'preferences.json'
original_preferences = preference_path.read_bytes()
expected_preferences = preference_entries()

# Failed writes must preserve the previous document.
lua.execute(b"""
local process=require('phalk_process')
local move=process.move
process.move=function() return false,'Simulated preference write failure' end
local ok,result=pcall(SetUserDocumentEntry,'{"account":"42","category":"preferences","key":"autoLink","action":"set","value":true}')
process.move=move
assert(ok and require('json').decode(result).error)
""")
assert preference_path.read_bytes() == original_preferences
assert preference_entries() == expected_preferences

# Corrupted documents must never be silently overwritten.
preference_path.write_bytes(b'{broken')
assert parse(g.GetUserDocument(preference_request())).get('error')
assert preference_save('autoLink', True).get('error')
assert preference_path.read_bytes() == b'{broken'
preference_path.write_bytes(original_preferences)

# Reload storage and verify permanent preferences.
lua.execute(b"package.loaded.Storage=nil")
assert preference_entries() == expected_preferences
assert preference_entries('43') == {'autoLink': True}
assert not list(storage_root.rglob('*.write-*.tmp'))
print('Permanent preferences, independent updates, account isolation, validation and failure protection passed')
assert g.SaveSettings(b'{}') == b''
assert parse(g.GetSettings())['playInBigPicture'] is True
assert g.SaveSettings(b'{"playInBigPicture":false,"playOnDesktop":true}') == b''
assert parse(g.GetSettings())['playInBigPicture'] is False
assert parse(g.GetSettings())['playOnDesktop'] is True
assert g.SaveSettings(b'{"playInBigPicture":"false"}') == b'invalid option'
print('Big Picture music settings default, persistence and validation passed')

# Shared audio must survive until its last game reference is removed.
music_dir = storage_root / 'media' / 'music'
music_dir.mkdir(parents=True, exist_ok=True)
track_a = music_dir / 'abcdefghijk.mp3'
track_b = music_dir / 'lmnopqrstuv.mp3'
track_a.write_bytes(b'test audio A')
track_b.write_bytes(b'test audio B')

lua.execute(b"""
local storage=require('Storage')
local audio=require('audio_reader')
local music=storage.path('media','music')

assert(audio.saveTrack(music,'100','abcdefghijk.mp3','Track A'))
assert(audio.saveTrack(music,'200','abcdefghijk.mp3','Track A'))
assert(audio.track(music,'100')==audio.track(music,'200'))

assert(audio.removeTrack(music,'100').ok)
assert(not audio.track(music,'100'))
assert(audio.track(music,'200'))
assert(audio.removeTrack(music,'200').ok)
assert(not require('fs').is_file(require('fs').join(music,'abcdefghijk.mp3')))
""")
assert not track_a.exists()
assert track_b.exists()

track_a.write_bytes(b'test audio A')
lua.execute(b"""
local storage=require('Storage')
local audio=require('audio_reader')
local music=storage.path('media','music')

assert(audio.saveTrack(music,'100','abcdefghijk.mp3','Track A'))
assert(audio.saveTrack(music,'200','abcdefghijk.mp3','Track A'))
assert(audio.saveTrack(music,'100','lmnopqrstuv.mp3','Track B'))
assert(audio.track(music,'100')~=audio.track(music,'200'))
assert(audio.removeTrack(music,'200').ok)
assert(audio.track(music,'100'))
""")
assert not track_a.exists()
assert track_b.exists()

# A failed index replacement must preserve the previous association.
track_a.write_bytes(b'test audio A')
lua.execute(b"""
local storage=require('Storage')
local audio=require('audio_reader')
local process=require('phalk_process')
local music=storage.path('media','music')
local previous=audio.track(music,'100')
local move=process.move
process.move=function() return false,'Simulated failure' end
local ok,saved=pcall(audio.saveTrack,music,'100','abcdefghijk.mp3','Track A')
process.move=move
assert(ok and not saved)
assert(audio.track(music,'100')==previous)
assert(audio.cleanOrphans(music))
""")
assert not track_a.exists()
assert track_b.exists()

# Corrupt indexes must never trigger audio deletion or replacement.
index_path = storage_root / 'data' / 'music-tracks.json'
index_path.write_text('{broken')
lua.execute(b"""
local storage=require('Storage')
local audio=require('audio_reader')
local music=storage.path('media','music')
assert(not audio.cleanOrphans(music))
assert(not audio.removeTrack(music,'100').ok)
assert(not audio.saveTrack(music,'200','lmnopqrstuv.mp3','Track B'))
""")
assert track_b.exists()
assert index_path.read_text() == '{broken'
index_path.unlink()
print('Shared music storage, reference removal, replacement, orphan cleanup and corruption protection passed')
links = parse(g.GetSteamLinks())['links']
assert not links, 'External mappings and metadata must be ignored'
updated = parse(g.SetSteamLink(json.dumps({'appid': 3000000002, 'overrides': {'name': 'Edited'}}).encode()))
assert updated['links']['3000000002']['overrides']['name'] == 'Edited'
assert parse(g.GetEpicSettings(b'42'))['connected'] is False
assert parse(g.ReadPlaytimes(b'42'))['-1294967296'] == [100, 25, 0]
assert parse(g.SearchSteamGames(b'Game'))['items'][0]['appid'] == 2499860
assert parse(g.SteamGameDetails(b'2499860'))['developers'] == ['Dev']
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000003, 'steam_appid': 123, 'name': 'Auto'}).encode()))
assert auto['links']['3000000003']['steam_appid'] == 123
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000002, 'steam_appid': 123, 'name': 'Auto'}).encode()))
assert auto['links']['3000000002']['overrides']['name'] == 'Edited'
assert auto['links']['3000000002']['steam_appid'] == 123
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000002, 'steam_appid': 999, 'name': 'Other'}).encode()))
assert auto['links']['3000000002']['steam_appid'] == 123
store_url = parse(g.SetStoreShortcutURL(json.dumps({'appid': 3000000002, 'provider': 'gog', 'url': 'https://www.gog.com/en/game/cave_story'}).encode()))
assert store_url['ok'] and store_url['store_url'] == 'https://www.gog.com/en/game/cave_story'
updated = parse(g.SetSteamLink(json.dumps({'appid': 3000000002, 'steam_appid': 123, 'overrides': {'name': 'Edited again'}}).encode()))
assert updated['links']['3000000002']['store_url'] == 'https://www.gog.com/en/game/cave_story'
assert updated['links']['3000000002']['store_provider'] == 'gog'
assert parse(g.SetStoreShortcutURL(json.dumps({'appid': 3000000002, 'provider': 'gog', 'url': 'https://evil.example/game'}).encode())).get('error')
links_file = storage_root / 'data' / 'links.json'
links_file.write_text('{broken')
assert parse(g.SetSteamLink(json.dumps({'appid': 3000000002, 'overrides': {'name': 'Unsafe overwrite'}}).encode())).get('error')
assert links_file.read_text() == '{broken'
print('Independent links, Epic connection settings, playtime and Steam lookup passed')

# A repeat scan must reuse both positive and negative results. Force bypasses cache.
lua.execute(b"""
scan_reads=0
package.loaded.shortcuts={parse=function() return {{appid=3000000001,name='Found'},{appid=3000000002,name='Missing'}} end}
package.loaded.GOGAchievements={find=function() return nil end}
package.loaded.local_achievements={find=function(game)
  scan_reads=scan_reads+1
  if game.appid==3000000001 then return {appid='3000000001',source='phalk-local',achievements={{id='WIN',name='Win'}},unlocks={},_progress='test.ini',_definition='definition.json'} end
end}
""")
request = {'account': '43', 'ids': ['3000000001', '3000000002']}
first = parse(g.ScanLocal(json.dumps(request).encode()))
second = parse(g.ScanLocal(json.dumps(request).encode()))
assert first == second and len(first) == 1 and '_progress' not in first[0]
assert g.scan_reads == 2
request['force'] = True
assert parse(g.ScanLocal(json.dumps(request).encode())) == first
assert g.scan_reads == 4
print('Positive and negative scan cache, forced refresh and private fields passed')
lua.execute(b"""
refresh_reads=0
package.loaded.local_achievements._result=function(game,definition,progress)
  assert(definition=='definition.json' and progress=='test.ini')
  refresh_reads=refresh_reads+1
  return {appid='3000000001',source='phalk-local',achievements={{id='WIN',name='Win'}},unlocks={WIN=123},_progress=progress,_definition=definition}
end
""")
request = {'account': '43', 'ids': ['3000000001', '3000000002'], 'running': True}
assert parse(g.ScanLocal(json.dumps(request).encode()))[0]['unlocks']['WIN'] == 123
assert parse(g.ScanLocal(json.dumps(request).encode()))[0]['unlocks']['WIN'] == 123
assert g.refresh_reads == 2 and g.scan_reads == 5
print('Running scans reread discovered files and throttle missing paths')


# TENOKE definitions count even when the progress file is absent or incomplete.
tenoke = root / 'tenoke.ini'
stats = root / 'SteamData' / 'user_stats.ini'
tenoke.write_text('[ACHIEVEMENTS.one.name]\nenglish="One"\n[ACHIEVEMENTS.two.name]\nenglish="Two"\nbrazilian="Dois"\n[ACHIEVEMENTS.two.desc]\nbrazilian="Descrição"\n', encoding='utf-8')
g.definition, g.progress = os.fsencode(tenoke), os.fsencode(stats)
lua.execute(b"package.loaded.local_achievements=nil; reader=require('local_achievements'); game={appid=3000000001,name='TENOKE'}")
row = from_lua(lua.eval(b'reader._result(game,definition,progress)'))
assert len(row['achievements']) == 2 and not row['unlocks']
assert row['achievements'][1]['name'] == 'Two'
lua.execute(b"game.language='brazilian'")
row = from_lua(lua.eval(b'reader._result(game,definition,progress)'))
assert row['achievements'][0]['name'] == 'One' and row['achievements'][1]['name'] == 'Dois'
stats.parent.mkdir()
stats.write_text('[ACHIEVEMENTS]\n"one" = { unlocked=true, time=123 }\n"extra" = { unlocked=true, time=456 }\n')
row = from_lua(lua.eval(b'reader._result(game,definition,progress)'))
assert len(row['achievements']) == 3 and row['unlocks']['one'] == 123 and row['unlocks']['extra'] == 456
print('TENOKE missing, partial and extra progress passed')

# Exercise IGDB authentication, query escaping and mapping without network access.
(canonical / 'igdb-credentials.txt').write_text('twitch_client_id=test-id\ntwitch_client_secret=test-secret\n')
lua.execute(b'''package.loaded.http={request=function(url,opts)
  if url:find('id.twitch.tv',1,true) then return {status=200,body='{"access_token":"test-token","expires_in":3600}'} end
  assert(opts.headers['Client-ID']=='test-id' and opts.headers.Authorization=='Bearer test-token')
  assert(opts.data:find('search',1,true) or opts.data:find('where id = 99;',1,true))
  return {status=200,body='[{"id":99,"name":"Game","summary":"Story","screenshots":[{"image_id":"demo-shot"}],"videos":[{"video_id":"demo_video","name":"Trailer"}],"first_release_date":1609459200,"involved_companies":[{"developer":true,"company":{"name":"Studio"}}]}]'}
end}''')
result = parse(g.SearchIgdbGames(b'Game'))
assert result['items'][0]['developers'] == 'Studio'
assert result['items'][0]['release_date'] == '2021-01-01'
assert result['items'][0]['description'] == 'Story'
assert result['items'][0]['media'] == [{'image': 'demo-shot', 'kind': 'screenshot'}, {'video': 'demo_video', 'title': 'Trailer'}]
assert parse(g.GetIgdbMedia(99))['media'] == result['items'][0]['media']
assert 'error' in parse(g.GetIgdbMedia(0))
print('IGDB authentication, game mapping and exact media lookup passed')

# Events are queried by exact game ID, and optional network links are retained.
lua.execute(b"""package.loaded.http.request=function(url,opts)
  assert(url:find('/v4/events',1,true));assert(opts.data:find('games = (99)',1,true))
  return {status=200,body='[{"id":7,"name":"Showcase","start_time":1609459200,"description":"Details","event_networks":[{"url":"https://example.com/event"}]},{"id":8,"name":"No link","start_time":1609459201}]'}
end""")
events = parse(g.GetIgdbEvents(99))['items']
assert events[0]['name'] == 'Showcase' and events[0]['url'] == 'https://example.com/event'
assert events[1]['url'] == ''
assert parse(g.GetIgdbEvents(-1)).get('error')
print('IGDB events, optional links and ID validation passed')

# Only confirmed award winners with dated ceremonies are displayed.
lua.execute(b"""package.loaded.http.request=function(url,opts)
  if url:find('/v4/games',1,true) then return {status=200,body='[{\"id\":99,\"rating\":85.4,\"rating_count\":12,\"url\":\"https://www.igdb.com/games/example\"}]'} end
  assert(url:find('/v4/award_entries',1,true));assert(opts.data:find('game = 99',1,true))
  return {status=200,body='[{\"id\":7,\"winner\":true,\"created_at\":1600000000,\"award_category\":{\"name\":\"Best Game\",\"award_ceremony\":{\"event\":{\"name\":\"Awards\",\"start_time\":1609459200}}}},{\"id\":8,\"winner\":false,\"created_at\":1600000001,\"award_category\":{\"name\":\"Music\"}}]'}
end""")
highlights = parse(g.GetIgdbHighlights(99))['items']
assert len(highlights) == 1 and highlights[0]['id'] == 'highlights'
assert highlights[0]['name'] == 'Awards'
assert highlights[0]['description'] == 'Best Game (Awards)'
assert highlights[0]['time'] == 1609459200
assert highlights[0]['url'] == 'https://www.igdb.com/games/example'
assert parse(g.GetIgdbHighlights(-1)).get('error')
print('IGDB award winners, ceremony dates, descriptions and links passed')

# Nominations and aggregate ratings alone must not create award entries.
lua.execute(b"""package.loaded.http.request=function(url,opts)
 if url:find('/v4/games',1,true) then
   if opts.data:find('101',1,true) then return {status=200,body='[{\"id\":101}]'} end
   return {status=200,body='[{\"id\":102,\"rating\":70,\"rating_count\":2}]'}
 end
 if opts.data:find('101',1,true) then return {status=200,body='[{\"id\":9,\"winner\":false,\"created_at\":1600000000,\"award_category\":{\"name\":\"Music\"}}]'} end
 return {status=200,body='[]'}
end""")
assert not parse(g.GetIgdbHighlights(101))['items']
assert not parse(g.GetIgdbHighlights(102))['items']
print('IGDB nominations and rating-only entries correctly excluded')

# Repeated calls from other windows must be served by the backend cache.
lua.execute(b"package.loaded.http.request=function() error('Cache miss caused an unexpected network request') end")
assert parse(g.SearchIgdbGames(b'Game'))['items'][0]['id'] == 99
assert parse(g.GetIgdbEvents(99))['items'][0]['id'] == 7
assert parse(g.GetIgdbHighlights(99))['items'][0]['id'] == 'highlights'
# A failed subrequest is retried after a cooldown; a successful sibling stays cached.
lua.execute(b"""cache_test_games=0;cache_test_awards=0
package.loaded.http.request=function(url,opts)
  if url:find('/v4/games',1,true) then cache_test_games=cache_test_games+1;return {status=200,body='[]'} end
  cache_test_awards=cache_test_awards+1;return {status=500,body='error'}
end""")
assert parse(g.GetIgdbHighlights(100)).get('error')
assert parse(g.GetIgdbHighlights(100)).get('error')
assert g.cache_test_games == 1 and g.cache_test_awards == 1
print('Shared IGDB request cache and failure cooldown passed')

# Missing credentials must not fall back to unrelated plugins.
plugin_env = canonical / 'igdb-credentials.txt'
plugin_env.unlink()
(other_plugin / '.env').write_text('twitch_client_id=other-id\ntwitch_client_secret=other-secret\n')
lua.execute(b"package.loaded.igdb=nil; package.loaded.http.request=function() error('Unexpected network request') end")
missing = parse(g.SearchIgdbGames(b'Another game'))
assert 'PhalkLibrary/config/igdb-credentials.txt' in missing.get('error','')
print('Independent plugin credentials and storage isolation passed')
plugin_env.write_text('twitch_client_id=test-id\ntwitch_client_secret=test-secret\n')

# RetroAchievements is the last source, with per-account opt-in and cached requests.
lua.execute(b"""
ra_calls=0;ra_failed=false
package.loaded.shortcuts={parse=function() return {
  {appid=3000000001,name='Local game',exe='local.sfc'},
  {appid=3000000002,name='The Legend of Zelda',launch_options='zelda.nes'},
  {appid=3000000003,name='Ambiguous',launch_options='game.nes'},
  {appid=3000000004,name='Known game',exe='game.exe'},
  {appid=3000000005,name='GOG game',exe='gog.exe'}
} end}
package.loaded.local_achievements={find=function(game)
  if game.appid==3000000001 then return {appid='3000000001',source='phalk-local',achievements={{id='WIN',name='Win'}},unlocks={}} end
end}
FindGOGAchievements=function(game,account)
  if game.appid==3000000005 then return {appid='3000000005',source='gog',achievements={{id='WIN',name='Win'}},unlocks={}} end
end
FindEpicAchievements=function() return nil end
package.loaded.http.get=function(url,opts)
  ra_calls=ra_calls+1
  assert(url:find('https://retroachievements.org/API/',1,true)==1)
  assert(url:find('y=12345678901234567890',1,true))
  if ra_failed then return {status=503,body=''} end
  local body
  if url:find('GetGameList',1,true) then
    assert(url:find('i=7&f=1',1,true))
    body='[{"ID":10,"Title":"Legend of Zelda, The","ConsoleID":7},{"ID":11,"Title":"Ambiguous","ConsoleID":7},{"ID":12,"Title":"Ambiguous","ConsoleID":7}]'
  elseif url:find('GetUserCompletionProgress',1,true) then
    assert(url:find('u=ExampleUser',1,true))
    body='{"Count":1,"Total":1,"Results":[{"GameID":20,"Title":"Known game","ConsoleID":2}]}'
  elseif url:find('GetGameInfoAndUserProgress',1,true) then
    local id=url:match('g=(%d+)')
    assert(id=='10' or id=='20')
    body='{"ID":'..id..',"Title":"Test","NumDistinctPlayers":200,"Achievements":{"9":{"ID":9,"Title":"Win","Description":"Finish","BadgeName":"00123","NumAwarded":50,"DateEarned":"2024-01-01 00:00:00","DateEarnedHardcore":"2024-01-02 00:00:00"},"10":{"ID":10,"Title":"Other","BadgeName":"00456","NumAwarded":2,"DateEarnedHardcore":"2024-02-29 12:00:00"},"11":{"ID":11,"Title":"Locked","BadgeName":"00789"}}}'
  else error('Unexpected endpoint') end
  return {status=200,body=body}
end
""")
request = {'account': '42', 'ids': [str(n) for n in range(3000000001, 3000000006)], 'force': True}
scan_ra = lambda req=request: parse(g.ScanLocal(json.dumps(req).encode()))
assert {r['source'] for r in scan_ra()} == {'phalk-local', 'gog'}
assert g.ra_calls == 0
settings = {'account': '42', 'username': 'ExampleUser', 'apiKey': '12345678901234567890'}
assert parse(g.SaveRetroAchievementsSettings(json.dumps(settings).encode())) == {'username': 'ExampleUser', 'configured': True}
assert parse(g.GetRetroAchievementsSettings(b'42')) == {'username': 'ExampleUser', 'configured': True}
assert not parse(g.GetRetroAchievementsSettings(b'43'))['configured']
assert not parse(g.SaveRetroAchievementsSettings(b'{"account":"44","clear":true}'))['configured']
assert not parse(g.GetRetroAchievementsSettings(b'44'))['configured']
rows = {r['appid']:r for r in scan_ra()}
assert len(rows) == 4 and rows['3000000001']['source'] == 'phalk-local' and rows['3000000005']['source'] == 'gog'
ra = rows['3000000002']
assert ra['source'] == 'retroachievements' and ra['key'] == '10'
assert rows['3000000004']['key'] == '20'
assert '3000000003' not in rows
assert ra['unlocks'] == {'9': 1704153600, '10': 1709208000}
badge = next(a for a in ra['achievements'] if a['id']=='9')
assert badge['global_pct'] == 25
assert badge['icon'].endswith('/00123.png') and badge['icon_locked'].endswith('/00123_lock.png')
assert g.ra_calls == 4
assert scan_ra() and g.ra_calls == 4
assert {r['source'] for r in scan_ra(dict(request,localOnly=True))} == {'phalk-local','gog'}
assert g.ra_calls == 4
assert {r['source'] for r in scan_ra(dict(request,account='43'))} == {'phalk-local','gog'}
assert g.ra_calls == 4
assert parse(g.SaveRetroAchievementsSettings(json.dumps(dict(settings,clear=True)).encode()))['configured'] is False
assert {r['source'] for r in scan_ra()} == {'phalk-local','gog'}
assert g.ra_calls == 4
print('RetroAchievements opt-in, fallback priority, unique matching, cached progress, badges, UTC and disable passed')
