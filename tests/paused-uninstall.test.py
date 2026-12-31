from pathlib import Path
from lupa import luajit21
import tempfile, sys, time, ctypes, os

for name in ['GOGLibrary', 'EpicGamesLibrary']:
    lua = luajit21.LuaRuntime(unpack_returned_tuples=True)
    source = Path('backend/GameMusic.lua').read_text(encoding='utf-8')
    lua.execute(source[:source.index("package.preload['audio_reader']")])
    process = lua.eval("require('bgm_process')")
    root = Path(tempfile.mkdtemp(prefix='phalk-uninstall-test-'))
    target = root / 'OnlyThisGame'
    target.mkdir()
    sentinel = root / 'OtherGame.txt'
    sentinel.write_text('keep')
    worker = root / 'worker.py'
    worker.write_text("import subprocess,sys,time,os\nfrom pathlib import Path\np=subprocess.Popen([sys.executable,'-c','import time;time.sleep(120)'])\nPath(sys.argv[1]).write_text(str(p.pid))\nwhile True:\n print('working',flush=True)\n time.sleep(.05)\n")
    pidfile = root / 'child.pid'
    parent = process.spawn(sys.executable, lua.table_from([str(worker), str(pidfile)]), str(root / 'worker.log'))
    for _ in range(100):
        if pidfile.exists() and pidfile.read_text(): break
        time.sleep(.05)
    childpid = int(pidfile.read_text())
    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    kernel.OpenProcess.restype = ctypes.c_void_p
    kernel.WaitForSingleObject.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
    kernel.CloseHandle.argtypes = [ctypes.c_void_p]
    child = kernel.OpenProcess(0x100000, 0, childpid)
    assert child
    assert process.pause(parent) is True
    lua.globals().process = process
    lua.globals().target = str(target)
    lua.globals().parentHandle = parent
    lua.globals().cleanupLog = str(root / 'cleanup.log')
    lua.execute("""
        function isWindows() return true end
        function validAccount(s) return type(s)=='string' and s:match('^%d+$') end
        function safeAppName(s) return type(s)=='string' and s:match('^[%w._%-]+$') end
        function validFolder(s) return type(s)=='string' end
        function installedGames() return {} end
        function readJson() return nil end
        function ensureDirectories() end
        fs={join=function(...) return table.concat({...},'/') end}
        function spawnStage(job,stage,exe,args,tag)
            local handle,err=process.spawn(exe,args,cleanupLog)
            if not handle then return nil,err end
            job.handle=handle;job.stage=stage;return true
        end
        registry='registry'; legendaryConfig='legendary';systemRoot=os.getenv('SystemRoot')
        powershell=systemRoot..'/System32/WindowsPowerShell/v1.0/powershell.exe'
        activeJob={account='42',app_name='123',state='paused',action='install',stage='game',handle=parentHandle,partial_path=target}
    """)
    source = Path('backend/' + name + '.lua').read_text(encoding='utf-8')
    start = source.index('local function startJob(')
    end = source.index('local function pollJob()', start) if name=='GOGLibrary' else source.index('local function advanceJob(', start)
    startJob = lua.execute(source[start:end] + '\nreturn startJob')
    for account,game in [('43','123'),('42','999')]:
        result = startJob(account,'uninstall',game,None)
        assert result[0] is None
        assert lua.eval("activeJob.state == 'paused'")
        assert kernel.WaitForSingleObject(child,0) == 258
    assert startJob('42','uninstall','123',None) is True
    assert kernel.WaitForSingleObject(child, 0) == 0, 'child worker survived uninstall'
    kernel.CloseHandle(child)
    handle = lua.eval('activeJob.handle')
    for _ in range(100):
        result = process.poll(handle)
        if result is not None: break
        time.sleep(.05)
    else:
        process.terminate(handle)
        raise AssertionError('cleanup did not finish')
    assert result == (True,0), (result, (root/'cleanup.log').read_text())
    assert not target.exists()
    assert sentinel.read_text() == 'keep'
    print(name + ': paused parent and child stopped; exact partial folder removed; sibling preserved')
