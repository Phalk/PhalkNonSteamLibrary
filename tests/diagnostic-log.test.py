from pathlib import Path
from lupa import luajit21
import tempfile

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)

for path in Path('backend').glob('*.lua'):
    lua.execute('assert(loadstring(...))', path.read_bytes())

source = Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')
start = source.index("package.preload['phalk_config']")
end = source.index("package.preload[", start + 1)

with tempfile.TemporaryDirectory(prefix='phalk-log-test-') as directory:
    root = Path(directory)
    lua.globals().testRoot = str(root)
    lua.globals().fileExists = lambda p: Path(p).is_file()
    lua.globals().dirExists = lambda p: Path(p).is_dir()
    lua.globals().makeDir = lambda p: Path(p).mkdir(
        parents=True, exist_ok=True)

    lua.execute("""
        package.path=package.path..';./backend/?.lua'
        package.preload['fs'] = function()
            return {
                join=function(...) return table.concat({...},'/') end,
                is_file=function(p) return fileExists(p) end,
                is_directory=function(p) return dirExists(p) end,
                create_directories=function(p) makeDir(p) end
            }
        end
        package.preload['utils'] = function() return {} end
        package.preload['json'] = function() return {} end
        package.preload['millennium'] = function()
            return {steam_path=function() return testRoot end}
        end
    """)

    lua.execute(source[start:end])
    lua.execute("""
        config=require('phalk_config')
        storage=require('Storage')
        storage.initialize()
    """)

    log = lua.eval('config.log')
    root = root / 'millennium' / 'config' / 'PhalkLibrary' / 'logs'
    current = root / 'diagnostic.log'
    lua.globals().readFile = lambda p: Path(p).read_bytes()
    lua.globals().writeFile = lambda p, data: Path(p).write_bytes(data.encode())
    lua.globals().moveFile = lambda p, target, durable: bool(Path(p).replace(target))
    lua.execute('''
        local utils=require('utils')
        utils.read_file=readFile
        utils.write_file=writeFile
        package.loaded.phalk_process={move=moveFile}
        for _, name in ipairs({'epic','gog','music'}) do
          assert(storage.appendLog(name,'entry'))
        end
        assert(not storage.appendLog('../bad','entry'))
    ''')
    log('first')
    assert b'first' in current.read_bytes()
    log('x' * (1024*1024))
    assert current.stat().st_size == 1024*1024
    log('latest')
    assert current.read_bytes().endswith(b'latest\n')
    assert sorted(p.name for p in root.iterdir()) == ['diagnostic.log','epic.log','gog.log','music.log']
    lua.execute("package.loaded.phalk_process.move=function() return false end")
    log('failed')
    assert current.read_bytes().endswith(b'latest\n')
    assert not list(root.glob('*.tmp'))
    print('PASS: bounded component logs and failed replacement')
