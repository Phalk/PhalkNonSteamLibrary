from pathlib import Path
from lupa import luajit21
import tempfile, sys, time

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)
for path in Path('backend').glob('*.lua'):
    lua.execute('assert(loadstring(...))', path.read_bytes())
source = Path('backend/GameMusic.lua').read_text(encoding='utf-8')
lua.execute(source[:source.index("package.preload['audio_reader']")])
process = lua.eval("require('bgm_process')")
folder = Path(tempfile.mkdtemp(prefix='phalk-process-test-'))
script, log = folder / 'worker.py', folder / 'worker.log'
script.write_text('import time\nfor i in range(100):\n print(i,flush=True)\n time.sleep(.05)\n')
handle = process.spawn(sys.executable, lua.table_from([str(script)]), str(log))
try:
    time.sleep(.3)
    assert process.pause(handle) is True
    time.sleep(.15)
    before = log.read_text()
    time.sleep(.3)
    assert log.read_text() == before
    assert process.resume(handle) is True
    time.sleep(.3)
    assert len(log.read_text()) > len(before)
finally:
    process.terminate(handle)
print('Lua compilation and native downloader pause/resume passed')
