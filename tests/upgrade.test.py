import json
import os
import pathlib
import shutil
import tempfile
import time
from lupa import luajit21

bootstrap = pathlib.Path('tests/backend.test.py').read_text(encoding='utf-8')
bootstrap = bootstrap.split("lua.execute(pathlib.Path('backend/main.lua').read_bytes())", 1)[0]
exec(bootstrap)

def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    content = json.dumps(value) if isinstance(value, dict) else value
    path.write_bytes(content.encode('utf-8'))

def remove_owned(path):
    target = pathlib.Path(os.fsdecode(path)).resolve()
    if root.resolve() not in target.parents:
        return False, b'Outside test directory'
    try:
        if target.is_dir():
            shutil.rmtree(target)
        elif target.exists():
            target.unlink()
        return True
    except OSError:
        return False, b'Removal failed'

def replace_owned(source, destination):
    try:
        os.replace(os.fsdecode(source), os.fsdecode(destination))
        return True
    except OSError as exc:
        return False, str(exc).encode()

g.remove_owned = remove_owned
g.replace_owned = replace_owned
lua.execute(b"""
package.preload.phalk_process=function()
  return {
    safePath=function(p)return true end,
    removeOwnedTree=function(p)return remove_owned(p)end,
    removeOwnedFile=function(p)
      if isdir(p) then return false,'Expected a file' end
      return remove_owned(p)
    end,
    move=function(a,b)return replace_owned(a,b)end
  }
end
require('Storage').initialize()
upgrade=require('Upgrade')
""")

base = root / 'millennium' / 'config' / 'PhalkLibrary'
state = base / 'config' / 'upgrade-0.5.0.json'

try:
    now = int(time.time())
    source = base / 'epic-99.json'
    destination = base / 'data' / 'accounts' / '99' / 'epic.json'

    old_session = {
        'accountId': 'epic-test',
        'refreshToken': 'old-token',
        'refreshExpires': now + 86400
    }

    new_session = {
        'accountId': 'epic-test',
        'refreshToken': 'new-token',
        'refreshExpires': now + 172800
    }

    def migrate_session():
        result = lua.eval(b"upgrade.migrateAccount('99','epic')")
        return result[0] if isinstance(result, tuple) else result

    put(source, old_session)
    put(destination, {})
    assert migrate_session()
    assert json.loads(destination.read_text()) == old_session
    assert not source.exists()
    print('PASS: Empty destination session recovered')

    put(source, old_session)
    put(destination, new_session)
    assert migrate_session()
    assert json.loads(destination.read_text()) == new_session
    assert not source.exists()
    print('PASS: Existing usable session preserved')

    put(source, old_session)
    put(destination, {
        **new_session,
        'refreshExpires': now - 86400
    })
    assert migrate_session()
    assert json.loads(destination.read_text()) == old_session
    assert not source.exists()
    print('PASS: Expired destination session replaced')

    put(source, old_session)
    put(destination, {
        **new_session,
        'accountId': 'different-account'
    })
    source_before = source.read_bytes()
    destination_before = destination.read_bytes()

    assert not migrate_session()
    assert source.read_bytes() == source_before
    assert destination.read_bytes() == destination_before
    print('PASS: Conflicting account identities preserved')

    put(destination, 'invalid JSON')
    assert not migrate_session()
    assert source.read_bytes() == source_before
    assert destination.read_text() == 'invalid JSON'
    print('PASS: Corrupted destination cannot destroy legacy session')

    put(source, {})
    put(destination, new_session)
    assert migrate_session()
    assert json.loads(destination.read_text()) == new_session
    assert not source.exists()
    print('PASS: Empty legacy session cannot overwrite valid session')

    put(source, {'accountId': 'epic-test'})
    assert not migrate_session()
    assert source.exists()
    assert json.loads(destination.read_text()) == new_session
    print('PASS: Incomplete legacy session preserved')

    source.unlink()
    destination.unlink()

    igdb_source = base / '.env'
    igdb_destination = base / 'config' / 'igdb-credentials.txt'
    old_credentials = 'twitch_client_id=old-id\ntwitch_client_secret=old-secret\n'
    new_credentials = 'twitch_client_id=new-id\ntwitch_client_secret=new-secret\n'

    put(igdb_source, old_credentials)
    put(igdb_destination, 'invalid credentials')
    lua.execute(b"assert(upgrade.migrateIGDB())")
    assert igdb_destination.read_bytes() == old_credentials.encode()
    assert not igdb_source.exists()
    print('PASS: Invalid IGDB destination recovered')

    put(igdb_source, old_credentials)
    put(igdb_destination, new_credentials)
    lua.execute(b"assert(upgrade.migrateIGDB())")
    assert igdb_destination.read_bytes() == new_credentials.encode()
    assert not igdb_source.exists()
    print('PASS: Existing valid IGDB credentials preserved')

    igdb_destination.unlink()

    put(base / 'links.json', 'invalid JSON')
    put(base / 'links.json.bak', 'invalid backup')
    put(base / 'links.json.tmp', {
        'version': 2, 'links': {'3000000000': {'steam_appid': 123}}
    })
    put(base / 'data' / 'links.json', {
        'version': 2, 'links': {'3000000001': {'steam_appid': 456}}
    })

    lua.execute(b"""
    local storage=require('Storage')
    local original=storage.writeFile
    storage.writeFile=function()return false,'Simulated write failure'end
    assert(not upgrade.runBackend())
    storage.writeFile=original
    """)
    assert (base / 'links.json.tmp').exists()
    assert not state.exists()

    accounts = {
        'epic-42': {'accountId': 'epic-test', 'refreshToken': 'test-token'},
        'gog-43': {'userId': '123456789', 'refreshToken': 'test-token'},
        'retroachievements-42': {'username': 'test', 'key': 'test-key'}
    }
    for name, value in accounts.items():
        put(base / (name + '.json'), value)

    credentials = 'twitch_client_id=test-id\ntwitch_client_secret=test-secret\n'
    put(base / '.env', credentials)

    obsolete = [
        'diagnostic.log',
        'diagnostic.log.1',
        'achievement-sources-42.json',
        'ra-catalog-42.json',
        'EpicGames/job-test.log',
        'GOG/install-sizes.json',
        'GameMusic/music/test.mp3'
    ]
    for name in obsolete:
        put(base / name, 'obsolete')

    preserved = [
        'EpicGames/settings.json',
        'EpicGames/Epic-launch.ps1',
        'EpicGames/cloud-preferences.json',
        'GOG/installed.json',
        'GOG/auth.json',
        'GOG/bin/gogdl.exe',
        'unknown-file.json'
    ]
    for name in preserved:
        put(base / name, 'preserve')

    native = config / 'localconfig.vdf'
    native_before = native.read_bytes()
    other = other_plugin / 'steam_store.json'
    other_before = other.read_bytes()

    lua.execute(b"""
    local process=require('phalk_process')
    local original=process.removeOwnedFile
    process.removeOwnedFile=function(p)
      if p:match('diagnostic%.log$')then
        return false,'Simulated locked file'
      end
      return original(p)
    end
    assert(not upgrade.runBackend())
    process.removeOwnedFile=original
    """)
    assert not state.exists()
    assert (base / 'diagnostic.log').exists()

    lua.execute(b"assert(upgrade.runBackend())")

    links = json.loads((base / 'data' / 'links.json').read_text())
    assert links['links']['3000000000']['steam_appid'] == 123
    assert links['links']['3000000001']['steam_appid'] == 456

    for name, value in accounts.items():
        provider, account = name.split('-')
        target = base / 'data' / 'accounts' / account / (provider + '.json')
        assert json.loads(target.read_text()) == value
        assert not (base / (name + '.json')).exists()

    assert (base / 'config' / 'igdb-credentials.txt').read_bytes() == credentials.encode()
    for name in obsolete + ['links.json', 'links.json.bak', 'links.json.tmp', '.env']:
        assert not (base / name).exists(), name

    for name in preserved:
        assert (base / name).read_text() == 'preserve', name

    assert native.read_bytes() == native_before
    assert other.read_bytes() == other_before
    assert not (base / 'GameMusic').exists()

    assert json.loads(state.read_text()) == {
        'version': 1, 'backendComplete': True, 'frontendComplete': False
    }

    lua.execute(b"assert(upgrade.completeFrontend())")
    before = state.read_bytes()
    lua.execute(b"assert(upgrade.runBackend());assert(upgrade.completeFrontend())")
    assert state.read_bytes() == before
    assert json.loads(before)['frontendComplete'] is True

    print('PASS: upgrade migration, recovery, preservation and idempotency')
finally:
    shutil.rmtree(root)