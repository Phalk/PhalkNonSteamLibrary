from pathlib import Path
import subprocess, tempfile, sys, time, ctypes

kernel = ctypes.WinDLL('kernel32', use_last_error=True)
kernel.OpenProcess.argtypes = [ctypes.c_ulong, ctypes.c_int, ctypes.c_ulong]
kernel.OpenProcess.restype = ctypes.c_void_p
kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
kernel.WaitForSingleObject.restype = ctypes.c_ulong
kernel.CloseHandle.argtypes = [ctypes.c_void_p]

def wait_until(predicate, timeout=10):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for processes')

backend = Path('backend/PhalkLibrary.lua').resolve()

with tempfile.TemporaryDirectory(prefix='phalk-crash-test-') as directory:
    root = Path(directory)
    owner = root / 'owner.py'
    worker = root / 'worker.py'
    pidfile = root / 'workers.pid'

    worker.write_text("""
import subprocess, sys, time, os
from pathlib import Path

child = subprocess.Popen([
    sys.executable, '-c', 'import time; time.sleep(120)'
])
Path(sys.argv[1]).write_text(
    str(os.getpid()) + ' ' + str(child.pid)
)
time.sleep(120)
""")

    owner.write_text("""
from pathlib import Path
from lupa import luajit21
import sys, time

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)
source = Path(sys.argv[1]).read_text(encoding='utf-8')
start = source.index("package.preload['phalk_process']")
end = source.index("package.preload[", start + 1)
lua.execute(source[start:end])

lua.execute('''
process = require('phalk_process')
function startWorker(exe, args, log)
    handle, err = process.spawn(exe, args, log, true)
    assert(handle, err)
end
''')

lua.globals().startWorker(
    sys.executable,
    lua.table_from([sys.argv[2], sys.argv[3]]),
    sys.argv[4]
)

time.sleep(120)
""")

    host = subprocess.Popen([
        sys.executable, str(owner), str(backend),
        str(worker), str(pidfile), str(root / 'worker.log')
    ])

    handles = []
    try:
        wait_until(lambda: pidfile.exists()
                   and len(pidfile.read_text().split()) == 2)

        for pid in map(int, pidfile.read_text().split()):
            handle = kernel.OpenProcess(0x100000, 0, pid)
            assert handle, f'Cannot open worker {pid}'
            handles.append(handle)

        assert host.poll() is None
        assert all(kernel.WaitForSingleObject(h, 0) == 258
                   for h in handles)

        print('PASS: Owner, downloader and child are running')

        host.kill()
        host.wait(timeout=5)

        print('PASS: Owner terminated without Lua cleanup')

        for handle in handles:
            assert kernel.WaitForSingleObject(handle, 5000) == 0, \
                'Orphan downloader survived owner termination'

        print('PASS: Windows automatically terminated all workers')
        print('PASS: No orphan downloader processes')

    finally:
        if host.poll() is None:
            host.kill()
            host.wait(timeout=5)
        for handle in handles:
            kernel.CloseHandle(handle)
