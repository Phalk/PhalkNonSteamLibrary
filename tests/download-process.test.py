from pathlib import Path
from lupa import luajit21
import tempfile, sys, time, ctypes

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)
for path in Path('backend').glob('*.lua'):
    lua.execute('assert(loadstring(...))', path.read_bytes())

source = Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')
start = source.index("package.preload['phalk_process']")
end = source.index("package.preload[", start + 1)
lua.execute(source[start:end])

lua.execute("""
local process = require('phalk_process')
local handle
function spawnWorker(executable, args, log)
    local err
    handle, err = process.spawn(executable, args, log, true)
    assert(handle, err)
end
function pauseWorker()
    assert(process.pause(handle))
end
function resumeWorker()
    assert(process.resume(handle))
end
function terminateWorker()
    assert(process.terminate(handle))
    handle = nil
end
function cleanupWorker()
    if handle then
        process.abort(handle)
        handle = nil
    end
end
""")

kernel = ctypes.WinDLL('kernel32', use_last_error=True)
kernel.OpenProcess.argtypes = [ctypes.c_ulong, ctypes.c_int, ctypes.c_ulong]
kernel.OpenProcess.restype = ctypes.c_void_p
kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
kernel.WaitForSingleObject.restype = ctypes.c_ulong
kernel.CloseHandle.argtypes = [ctypes.c_void_p]

def wait_until(predicate, timeout=5):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(.05)
    raise AssertionError('Timed out waiting for worker')

with tempfile.TemporaryDirectory(prefix='phalk-process-test-') as directory:
    folder = Path(directory)
    script = folder / 'worker.py'
    childscript = folder / 'child.py'
    log = folder / 'worker.log'
    pidfile = folder / 'child.pid'
    childlog = folder / 'child.log'

    childscript.write_text(
        "import time\n"
        "while True:\n print('child', flush=True)\n time.sleep(.05)\n"
    )
    script.write_text(
        "import subprocess, sys, time\n"
        "from pathlib import Path\n"
        "child = subprocess.Popen([sys.executable, sys.argv[3]], "
        "stdout=open(sys.argv[2], 'w'))\n"
        "Path(sys.argv[1]).write_text(str(child.pid))\n"
        "while True:\n print('parent', flush=True)\n time.sleep(.05)\n"
    )

    child = None
    try:
        lua.globals().spawnWorker(
            sys.executable,
            lua.table_from([str(script), str(pidfile),
                            str(childlog), str(childscript)]),
            str(log))
        wait_until(lambda: pidfile.exists() and pidfile.read_text().strip()
                   and childlog.exists() and childlog.stat().st_size > 0)
        child = kernel.OpenProcess(0x100000, 0, int(pidfile.read_text()))
        assert child

        for _ in range(3):
            lua.globals().pauseWorker()
            time.sleep(.15)
            before = (log.stat().st_size, childlog.stat().st_size)
            time.sleep(.35)
            assert before == (log.stat().st_size, childlog.stat().st_size)
            lua.globals().resumeWorker()
            wait_until(lambda: log.stat().st_size > before[0]
                       and childlog.stat().st_size > before[1])

        lua.globals().pauseWorker()
        lua.globals().terminateWorker()
        assert kernel.WaitForSingleObject(child, 1000) == 0
    finally:
        lua.globals().cleanupWorker()
        if child:
            kernel.CloseHandle(child)

print('PASS: Lua compilation')
print('PASS: Managed downloader and child process creation')
print('PASS: Three complete pause/resume cycles')
print('PASS: Parent and child suspended together')
print('PASS: Cancellation of paused process tree')
