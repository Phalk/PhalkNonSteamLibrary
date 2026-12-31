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
        config.dir=testRoot
    """)

    log = lua.eval('config.log')
    current = root / 'diagnostic.log'
    previous = root / 'diagnostic.log.1'
    oldest = root / 'diagnostic.log.2'
    limit = 5 * 1024 * 1024

    sentinel = root / 'job-active.log'
    sentinel.write_bytes(b'active download')

    log('first message')
    log('second message')
    assert 'first message' in current.read_text()
    assert 'second message' in current.read_text()
    assert not previous.exists()

    print('PASS: Normal diagnostic logging')

    for marker in [b'A', b'B', b'C']:
        current.write_bytes(marker * limit)
        log('rotation ' + marker.decode())
        assert previous.read_bytes() == marker * limit
        assert current.stat().st_size < limit
        assert 'rotation ' + marker.decode() in current.read_text()

    assert previous.read_bytes() == b'C' * limit
    assert oldest.read_bytes() == b'B' * limit
    assert not (root / 'diagnostic.log.3').exists()

    print('PASS: Three consecutive rotations')
    print('PASS: Only two historical copies retained')

    assert sum(p.stat().st_size for p in
               [current, previous, oldest]) <= 3 * limit

    print('PASS: Diagnostic storage limit')

    assert sentinel.read_bytes() == b'active download'

    print('PASS: Active download log preserved')

    lua.execute("""
        realRename=os.rename
        os.rename=function() return nil,'Simulated failure' end
    """)

    current.write_bytes(b'D' * limit)

    try:
        log('blocked rotation')
        assert current.stat().st_size == limit
    finally:
        lua.execute("os.rename=realRename")

    log('recovered rotation')
    assert 'recovered rotation' in current.read_text()

    print('PASS: Rotation failure does not interrupt plugin')
    print('PASS: Logging recovers after failure')

print('PASS: Lua compilation')
print('PASS: All diagnostic log tests')
