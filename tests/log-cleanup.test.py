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

# Retention must apply across all store directories.
with tempfile.TemporaryDirectory(prefix='phalk-global-log-retention-') as directory:
    root = Path(directory)
    directories = [root / name for name in ('epic', 'gog', 'music')]
    for path in directories:
        path.mkdir()

    old = time.time() - 8 * 86400
    recent = time.time() - 6 * 86400
    old_files = []
    recent_files = []

    for i, directory in enumerate(directories):
        old_file = directory / f'job-old-{i}.log'
        old_file.write_bytes(b'old')
        os.utime(old_file, (old, old))
        old_files.append(old_file)

        recent_file = directory / f'job-recent-{i}.log'
        recent_file.write_bytes(b'recent')
        os.utime(recent_file, (recent, recent))
        recent_files.append(recent_file)

    removed = clean(lua.table_from([str(p) for p in directories]))
    assert removed == 3, removed
    assert all(not path.exists() for path in old_files)
    assert all(path.exists() for path in recent_files)
    print('PASS: Seven-day retention across stores')

# Global cleanup limits must apply across all store directories.
with tempfile.TemporaryDirectory(prefix='phalk-global-log-count-') as directory:
    root = Path(directory)
    directories = [root / name for name in ('epic', 'gog', 'music')]
    for path in directories:
        path.mkdir()

    recent = time.time() - 6 * 86400
    files = []
    for i in range(51):
        directory = directories[i % 3]
        path = directory / f'job-{i:03d}.log'
        path.write_bytes(b'x')
        timestamp = recent + i
        os.utime(path, (timestamp, timestamp))
        files.append(path)

    removed = clean(lua.table_from([str(p) for p in directories]))
    assert removed == 1, removed
    assert not files[0].exists()
    assert all(path.exists() for path in files[1:])
    print('PASS: Global 50-file limit across stores')

with tempfile.TemporaryDirectory(prefix='phalk-global-log-size-') as directory:
    root = Path(directory)
    directories = [root / name for name in ('epic', 'gog', 'music')]
    for path in directories:
        path.mkdir()

    recent = time.time() - 6 * 86400
    files = []
    for i in range(13):
        directory = directories[i % 3]
        path = directory / f'job-{i:03d}.log'
        path.write_bytes(b'x' * (4 * 1024 * 1024))
        timestamp = recent + i
        os.utime(path, (timestamp, timestamp))
        files.append(path)

    removed = clean(lua.table_from([str(p) for p in directories]))
    assert removed == 1, removed
    assert not files[0].exists()
    assert all(path.exists() for path in files[1:])
    print('PASS: Global 50 MB limit across stores')

with tempfile.TemporaryDirectory(prefix='phalk-oversized-log-') as directory:
    root = Path(directory)
    path = root / 'job-oversized.log'
    path.write_bytes(b'x' * (5 * 1024 * 1024 + 1))

    removed = clean(str(root))
    assert removed == 1, removed
    assert not path.exists()
    print('PASS: Individual 5 MB log limit')

remove_file = lua.eval('process.removeOwnedFile')
remove_tree = lua.eval('process.removeOwnedTree')
safe_path = lua.eval('process.safePath')

def succeeded(result):
    return result[0] if isinstance(result, tuple) else result

with tempfile.TemporaryDirectory(prefix='phalk-upgrade-cleanup-') as directory:
    root = Path(directory)
    target = root / 'legacy.json'
    target.write_text('legacy')

    assert succeeded(remove_file(str(target)))
    assert not target.exists()
    assert succeeded(remove_file(str(target)))

    nested = root / 'legacy-directory'
    nested.mkdir()
    child = nested / 'preserved.json'
    child.write_text('preserve')

    assert not succeeded(remove_file(str(nested)))
    assert child.read_text() == 'preserve'
    print('PASS: File deletion cannot remove directories')

    locked = root / 'locked.json'
    locked.write_text('locked')

    handle = kernel.CreateFileW(
        str(locked), 0x80000000, 7,
        None, 3, 0x80, None
    )
    assert handle not in (None, ctypes.c_void_p(-1).value)

    try:
        assert not succeeded(remove_file(str(locked)))
        assert locked.exists()
    finally:
        kernel.CloseHandle(handle)

    assert succeeded(remove_file(str(locked)))
    assert not locked.exists()
    print('PASS: Exclusive deletion protects open files')

    assert not succeeded(safe_path(str(root) + '/..'))
    assert not succeeded(safe_path(str(root) + '/file:stream'))
    assert not succeeded(safe_path(str(root) + '/file.'))
    assert not succeeded(safe_path('relative/path'))
    print('PASS: Unsafe cleanup paths rejected')

    assert succeeded(remove_tree(str(nested)))
    assert not nested.exists()
    print('PASS: Explicit recursive cleanup works')

import subprocess

with tempfile.TemporaryDirectory(prefix='phalk-junction-test-') as directory:
    root = Path(directory)
    external = root / 'external'
    external.mkdir()
    protected = external / 'protected.json'
    protected.write_text('must survive')

    legacy = root / 'legacy'
    legacy.mkdir()
    junction = legacy / 'junction'

    subprocess.run(
        ['cmd.exe', '/c', 'mklink', '/J', str(junction), str(external)],
        check=True, capture_output=True
    )

    try:
        assert not succeeded(safe_path(str(junction)))
        assert not succeeded(safe_path(str(junction / 'protected.json')))
        assert not succeeded(remove_file(str(junction / 'protected.json')))
        assert not succeeded(remove_tree(str(junction)))
        assert not succeeded(remove_tree(str(legacy)))
        assert protected.read_text() == 'must survive'
        assert junction.exists()
        print('PASS: Junction traversal and external deletion blocked')
    finally:
        os.rmdir(junction)

    assert succeeded(remove_tree(str(legacy)))
    assert protected.read_text() == 'must survive'
    print('PASS: External data preserved after legacy cleanup')

print('PASS: Lua compilation')
print('PASS: All store log cleanup tests')
