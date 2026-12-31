from pathlib import Path
from lupa import luajit21
import tempfile, time, os, ctypes

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)

for path in Path('backend').glob('*.lua'):
    lua.execute('assert(loadstring(...))', path.read_bytes())

source = Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')
start = source.index("package.preload['phalk_process']")
end = source.index("package.preload[", start + 1)
lua.execute(source[start:end])

lua.globals().isDirectory = lambda p: Path(p).is_dir()
lua.globals().listDirectory = lambda p: lua.table_from([
    lua.table_from({'name': item.name})
    for item in Path(p).iterdir()
])

lua.execute("""
    package.preload['fs'] = function()
        return {
            join=function(...) return table.concat({...},'/') end,
            is_directory=function(p) return isDirectory(p) end,
            list=function(p) return listDirectory(p) end
        }
    end
    process=require('phalk_process')
""")

clean = lua.eval('process.cleanStoreLogs')

kernel = ctypes.WinDLL('kernel32', use_last_error=True)
kernel.CreateFileW.argtypes = [
    ctypes.c_wchar_p, ctypes.c_ulong, ctypes.c_ulong,
    ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong,
    ctypes.c_void_p
]
kernel.CreateFileW.restype = ctypes.c_void_p
kernel.CloseHandle.argtypes = [ctypes.c_void_p]

with tempfile.TemporaryDirectory(prefix='phalk-log-cleanup-') as directory:
    root = Path(directory)
    old = time.time() - 8 * 86400
    recent = time.time() - 6 * 86400

    def make_file(name, timestamp=old):
        path = root / name
        path.write_text('test content')
        os.utime(path, (timestamp, timestamp))
        return path

    removable = [
        make_file(name) for name in [
            'job-123.log',
            'size-456.log',
            'info-789.log',
            'manifest-123.log',
            'remove-123.log',
            'stop-123.log',
            'cloud-open-123.log',
            'cloud-sync-123.log',
            'auth.log',
            'sha256.log'
        ]
    ]

    preserved = [
        make_file('job-recent.log', recent),
        make_file('size-recent.log', recent),
        make_file('unknown.log'),
        make_file('settings.json'),
        make_file('auth.json'),
        make_file('installed.json'),
        make_file('job-invalid..name.log'),
        make_file('game.exe'),
        make_file('diagnostic.log')
    ]

    nested = root / 'job-folder.log'
    nested.mkdir()
    nested_file = nested / 'job-999.log'
    nested_file.write_text('keep')
    os.utime(nested_file, (old, old))

    locked = make_file('job-locked.log')

    handle = kernel.CreateFileW(
        str(locked), 0x80000000, 3,
        None, 3, 0x80, None
    )

    assert handle not in (None, ctypes.c_void_p(-1).value)

    try:
        removed = clean(str(root))

        assert removed == len(removable), removed
        assert all(not p.exists() for p in removable)
        print('PASS: All recognized old logs removed')

        assert all(p.exists() for p in preserved)
        print('PASS: Recent and unrelated files preserved')

        assert nested.is_dir() and nested_file.exists()
        print('PASS: No recursive directory deletion')

        assert locked.exists()
        print('PASS: Open log protected')

    finally:
        kernel.CloseHandle(handle)

    assert clean(str(root)) == 1
    assert not locked.exists()
    print('PASS: Previously locked log removed after release')

    assert clean(str(root)) == 0
    print('PASS: Repeated cleanup is safe')

    assert clean(str(root / 'nonexistent')) == 0
    print('PASS: Missing directory handled safely')

print('PASS: Lua compilation')
print('PASS: All store log cleanup tests')
