import json
import os
import pathlib
import tempfile
from lupa import luajit21

root = pathlib.Path(tempfile.mkdtemp(prefix='phalk-backend-test-'))
cartridges = root / 'millennium' / 'config' / 'steam-cartridges'
cartridges.mkdir(parents=True)
(cartridges / 'steam_store.json').write_text(json.dumps({'mappings': {'3000000000': {'steam_appid': 2499860, 'name': 'Game'}}}))
(cartridges / 'library_metadata.json').write_text(json.dumps({'3000000002': {'title': 'Custom', 'description': 'Description', 'developers': ['Dev']}}))
config = root / 'userdata' / '42' / 'config'
config.mkdir(parents=True)
(config / 'localconfig.vdf').write_text('"-1294967296" { "Playtime" "100" "Playtime2wks" "25" }')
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
canonical = root / 'millennium' / 'config' / 'PhalkLibrary'
assert (canonical / '.env').read_text() == 'twitch_client_id=downloaded-id\ntwitch_client_secret=downloaded-secret\n'
(canonical / '.env').write_text('twitch_client_id=canonical-id\ntwitch_client_secret=canonical-secret\n')
lua.execute(b"require('phalk_config').initialize()")
assert 'canonical-id' in (canonical / '.env').read_text()
(canonical / '.env').unlink()
lua.execute(b"require('phalk_config').initialize()")
assert (canonical / '.env').read_text() == 'twitch_client_id=downloaded-id\ntwitch_client_secret=downloaded-secret\n'
print('Missing credentials are downloaded without replacing existing credentials')
assert g.SaveSettings(b'{}') == b''
assert parse(g.GetSettings())['playInBigPicture'] is True
assert g.SaveSettings(b'{"playInBigPicture":false,"playOnDesktop":true}') == b''
assert parse(g.GetSettings())['playInBigPicture'] is False
assert parse(g.GetSettings())['playOnDesktop'] is True
assert g.SaveSettings(b'{"playInBigPicture":"false"}') == b'invalid option'
print('Big Picture music settings default, persistence and validation passed')
links = parse(g.GetSteamLinks())['links']
assert not links, 'External mappings and metadata must be ignored'
updated = parse(g.SetSteamLink(json.dumps({'appid': 3000000002, 'overrides': {'name': 'Edited'}}).encode()))
assert updated['links']['3000000002']['overrides']['name'] == 'Edited'
assert parse(g.GetEpicSettings(b'42'))['connected'] is False
assert parse(g.ReadPlaytimes(b'42'))['-1294967296'] == [100, 25]
assert parse(g.SearchSteamGames(b'Game'))['items'][0]['appid'] == 2499860
assert parse(g.SteamGameDetails(b'2499860'))['developers'] == ['Dev']
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000003, 'steam_appid': 123, 'name': 'Auto'}).encode()))
assert auto['links']['3000000003']['steam_appid'] == 123
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000002, 'steam_appid': 123, 'name': 'Auto'}).encode()))
assert auto['links']['3000000002']['overrides']['name'] == 'Edited'
assert auto['links']['3000000002']['steam_appid'] == 123
auto = parse(g.SetAutomaticSteamLink(json.dumps({'appid': 3000000002, 'steam_appid': 999, 'name': 'Other'}).encode()))
assert auto['links']['3000000002']['steam_appid'] == 123
links_file = root / 'millennium' / 'config' / 'PhalkLibrary' / 'links.json'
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
(root / 'millennium' / 'config' / 'PhalkLibrary' / '.env').write_text('twitch_client_id=test-id\ntwitch_client_secret=test-secret\n')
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

# Aggregate ratings and award entries are kept distinct from individual reviews.
lua.execute(b"""package.loaded.http.request=function(url,opts)
  if url:find('/v4/games',1,true) then return {status=200,body='[{\"id\":99,\"rating\":85.4,\"rating_count\":12,\"url\":\"https://www.igdb.com/games/example\"}]'} end
  assert(url:find('/v4/award_entries',1,true));assert(opts.data:find('game = 99',1,true))
  return {status=200,body='[{\"id\":7,\"winner\":true,\"created_at\":1600000000,\"award_category\":{\"name\":\"Best Game\",\"award_ceremony\":{\"event\":{\"name\":\"Awards\",\"start_time\":1609459200}}}},{\"id\":8,\"winner\":false,\"created_at\":1600000001,\"award_category\":{\"name\":\"Music\"}}]'}
end""")
highlights = parse(g.GetIgdbHighlights(99))['items']
assert len(highlights) == 1 and highlights[0]['id'] == 'highlights'
assert highlights[0]['name'] == 'IGDB ratings and awards'
assert '85.4/100' in highlights[0]['description'] and '12 ratings' in highlights[0]['description']
assert 'Winner: Best Game' in highlights[0]['description'] and 'Nominee: Music' in highlights[0]['description']
assert parse(g.GetIgdbHighlights(-1)).get('error')
print('IGDB aggregate rating and awards mapping passed')

# Either type can be absent without suppressing the available information.
lua.execute(b"""package.loaded.http.request=function(url,opts)
 if url:find('/v4/games',1,true) then
   if opts.data:find('101',1,true) then return {status=200,body='[{\"id\":101}]'} end
   return {status=200,body='[{\"id\":102,\"rating\":70,\"rating_count\":2}]'}
 end
 if opts.data:find('101',1,true) then return {status=200,body='[{\"id\":9,\"winner\":false,\"created_at\":1600000000,\"award_category\":{\"name\":\"Music\"}}]'} end
 return {status=200,body='[]'}
end""")
only_awards = parse(g.GetIgdbHighlights(101))['items'][0]
assert only_awards['time'] == 1600000000 and 'Nominee: Music' in only_awards['description']
only_rating = parse(g.GetIgdbHighlights(102))['items'][0]
assert '70.0/100' in only_rating['description'] and 'Awards and nominations' not in only_rating['description']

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

# Missing plugin credentials must not fall back to Steam Cartridges.
plugin_env = root / 'millennium' / 'config' / 'PhalkLibrary' / '.env'
plugin_env.unlink()
(cartridges / '.env').write_text('twitch_client_id=other-id\ntwitch_client_secret=other-secret\n')
lua.execute(b"package.loaded.igdb=nil; package.loaded.http.request=function() error('Unexpected network request') end")
missing = parse(g.SearchIgdbGames(b'Another game'))
assert 'PhalkLibrary/.env' in missing.get('error','')
print('Missing own credentials do not use Steam Cartridges passed')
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
package.loaded.GOGAchievements={find=function(game)
  if game.appid==3000000005 then return {appid='3000000005',source='gog',achievements={{id='WIN',name='Win'}},unlocks={}} end
end}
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
