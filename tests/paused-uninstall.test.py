from pathlib import Path
from lupa import luajit21
import tempfile, sys, time, ctypes, os

source = Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')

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
    raise AssertionError('Timed out waiting for worker')

for name in ['GOGLibrary', 'EpicGamesLibrary']:
    lua = luajit21.LuaRuntime(unpack_returned_tuples=True)

    for module in ['phalk_process', 'phalk_store']:
        start = source.index("package.preload['" + module + "']")
        end = source.index("package.preload[", start + 1)
        lua.execute(source[start:end])

    lua.execute("""
        package.preload['fs'] = function()
            return {join=function(...) return table.concat({...},'/') end}
        end
        package.preload['utils'] = function() return {} end
        package.preload['json'] = function() return {} end
        package.preload['phalk_config'] = function() return {} end
        package.preload['CloudSaves'] = function() return {} end

        process = require('phalk_process')
        shared = require('phalk_store')
        fs = require('fs')
        systemRoot = os.getenv('SystemRoot')
        powershell = fs.join(systemRoot,'System32',
            'WindowsPowerShell','v1.0','powershell.exe')

        function isWindows() return true end
        function installedGames() return {} end
        function readJson() return nil end
        function ensureDirectories() end

        registry = 'registry'
        legendaryConfig = 'legendary'

        package.preload.Storage=function()
            return {path=function(...) return fs.join(root,select(3,...) or "") end,
                    ensureDirectory=function() return true end}
        end
        function spawnStage(job,stage,exe,args,tag)
            return shared.spawnStage(root,job,stage,exe,args,tag,store.name:lower())
        end

        function createJob(exe,args,target)
            store.activeJob = {
                account='42',app_name='123',state='running',
                action='install',partial_path=target
            }
            assert(spawnStage(store.activeJob,'game',exe,args,'worker'))
            assert(process.pause(store.activeJob.handle))
            store.activeJob.state='paused'
        end

        function cleanup()
            if store.activeJob and store.activeJob.handle then
                process.abort(store.activeJob.handle)
                store.activeJob.handle=nil
            end
        end

        function pollCleanup()
            local done,code=process.poll(store.activeJob.handle)
            if done~=nil then store.activeJob.handle=nil end
            return done,code
        end
    """)

    store_source = Path('backend/' + name + '.lua').read_text(encoding='utf-8')
    start = store_source.index('local function startJob(')
    end = store_source.index('\nend\n', start) + len('\nend\n')
    startJob = lua.execute(store_source[start:end] + '\nreturn startJob')

    with tempfile.TemporaryDirectory(prefix='phalk-uninstall-test-') as directory:
        root = Path(directory)
        target = root / 'OnlyThisGame'
        target.mkdir()
        (target / 'partial.dat').write_text('partial download')
        sentinel = root / 'OtherGame.txt'
        sentinel.write_text('keep')

        worker = root / 'worker.py'
        pidfile = root / 'child.pid'

        worker.write_text(
            "import subprocess,sys,time\n"
            "from pathlib import Path\n"
            "p=subprocess.Popen([sys.executable,'-c','import time;time.sleep(120)'])\n"
            "Path(sys.argv[1]).write_text(str(p.pid))\n"
            "time.sleep(120)\n"
        )

        lua.globals().root = str(root)
        lua.globals().storeName = 'GOG' if name == 'GOGLibrary' else 'Epic'

        lua.execute("""
            store = {
                name=storeName, tools=storeName,
                validId=function(s) return s:match('^%d+$')~=nil end,
                installedGames=installedGames,
                root=root
            }
        """)

        child = None
        try:
            lua.globals().exe = sys.executable
            lua.globals().args = lua.table_from([str(worker), str(pidfile)])
            lua.globals().target = str(target)

            lua.execute("""
                store.activeJob={
                    account='42',app_name='123',state='running',
                    action='install',partial_path=target
                }
                assert(spawnStage(store.activeJob,'game',exe,args,'worker'))
            """)

            wait_until(lambda: pidfile.exists() and pidfile.read_text().strip())
            child = kernel.OpenProcess(0x100000, 0, int(pidfile.read_text()))
            assert child

            lua.execute("""
                assert(process.pause(store.activeJob.handle))
                store.activeJob.state='paused'
            """)

            for account, game in [('43','123'), ('42','999')]:
                result = startJob(account,'uninstall',game,None)
                assert result[0] is None
                assert lua.eval("store.activeJob.state == 'paused'")
                assert kernel.WaitForSingleObject(child,0) == 258
                assert target.exists()

            print(name + ': PASS unrelated operations rejected')

            lua.execute("""
                realTerminate=process.terminate
                process.terminate=function()
                    return nil,'Simulated termination failure'
                end
            """)

            try:
                result = startJob('42','uninstall','123',None)
                assert result[0] is None
                assert lua.eval("store.activeJob.state == 'paused'")
                assert target.exists()
                assert kernel.WaitForSingleObject(child,0) == 258
            finally:
                lua.execute("process.terminate=realTerminate")

            print(name + ': PASS termination failure prevents deletion')

            assert startJob('42','uninstall','123',None) is True
            assert kernel.WaitForSingleObject(child,1000) == 0

            deadline = time.monotonic() + 10
            while time.monotonic() < deadline:
                result = lua.globals().pollCleanup()
                if result[0] is not None:
                    break
                time.sleep(.05)
            else:
                raise AssertionError('Cleanup timed out')

            assert result == (True,0), result
            assert not target.exists()
            assert sentinel.read_text() == 'keep'

            print(name + ': PASS paused workers terminated')
            print(name + ': PASS partial folder removed')
            print(name + ': PASS unrelated files preserved')

        finally:
            lua.globals().cleanup()
            if child:
                kernel.CloseHandle(child)

print('PASS: Both store uninstall integrations')
