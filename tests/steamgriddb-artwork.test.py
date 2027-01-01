import pathlib
from lupa import luajit21

source = pathlib.Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')
start = source.index('local function steamGridNormalize')
end = source.index('-- SteamGridDB can supply a candidate, but only Steam can confirm its type and title.')
resolver_source = source[start:end]
request_start = resolver_source.index('local function steamGridRequest')
request_end = resolver_source.index('local function steamGridAssets', request_start)
resolver_source = (
    resolver_source[:request_start]
    + 'local function steamGridRequest() return sgdbResponse end\n\n'
    + resolver_source[request_end:]
)

lua = luajit21.LuaRuntime(encoding=None, unpack_returned_tuples=True)
lua.execute(b"""
  steamGridGameCache={}
  sgdbResponse=nil
  package.preload['phalk_config']=function()
    return {encode=function(value) return value end}
  end
""")
resolver = lua.execute(resolver_source.encode() + b'\nreturn steamGridResolveArtworkGame')

def response(games):
    return lua.table_from({
        b'success': True,
        b'data': lua.table_from([
            lua.table_from({b'id': game_id, b'name': name.encode()})
            for game_id, name in games
        ]),
    })

lua.globals().sgdbResponse = response([
    (792543, 'Akabeth Tactics'),
    (33721, 'Akalabeth: World of Doom'),
])
assert resolver(b'Akalabeth: World of Doom') == 33721, 'An exact title wins even if it is not the first autocomplete result'

lua.globals().steamGridGameCache = lua.table()
lua.globals().sgdbResponse = response([
    (456, 'Very Similar Unrelated Result'),
    (789, 'Another Result'),
])
assert resolver(b'Obscure Game Name') == 456, 'Artwork alone may use the first result when no exact title exists'

print('SteamGridDB artwork prefers exact titles and falls back to the first result')
