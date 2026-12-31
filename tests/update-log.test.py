from pathlib import Path
from lupa import luajit21

source = Path('backend/PhalkLibrary.lua').read_text(encoding='utf-8')

lua = luajit21.LuaRuntime(unpack_returned_tuples=True)

start = source.index('local function publicJob(job)')
end = source.index('\nend\n', start) + len('\nend\n')
public_job = source[start:end]

start = source.index('function M.logUpdate(store, message)')
end = source.index('function M.shutdown(', start)
rpc_code = source[start:end]

lua.execute("""
    M = {}
    logs = {}
    config = {
        log=function(message) logs[#logs+1]=message end
    }
    json = {
        decode=function() return request end,
        encode=function(value) return value end
    }
    process = {
        terminate=function() return true end
    }
    M.validAccount=function(account)
        return account=='42' or account=='43'
    end
    function pollJob(store)
        return store.activeJob
    end
""" + public_job + rpc_code)

lua.execute("""
    function makeStore(name)
        local store={name=name}
        store.startJob=function(account,action,appName)
            store.activeJob={
                account=account,action=action,app_name=appName,
                state='running',stage='game',handle=true
            }
            return true
        end
        return store
    end

    function call(store,action,account,operation)
        request={
            action=action,account=account or '42',
            operation=operation,app_name='123'
        }
        local result=M.rpc(store,'request',function() return {} end)
        if result.job then
            assert(result.job.terminalLogged==nil,
                'Private flag leaked into RPC response')
        end
        return result
    end

    for _,name in ipairs({'GOG','Epic'}) do
        logs={}
        local store=makeStore(name)

        assert(call(store,'start','42','update').ok)
        assert(#logs==1)

        for i=1,100 do
            call(store,'poll')
        end
        assert(#logs==1,'Running polls must not generate logs')

        store.activeJob.state='done'
        for i=1,1000 do
            assert(call(store,'poll').job.state=='done')
        end
        assert(#logs==2,'Terminal result logged more than once')
        assert(logs[2]==name..' update: 123 done')
        print(name..': PASS 1000 terminal polls, one result log')

        assert(call(store,'start','42','update').ok)
        store.activeJob.state='error'
        store.activeJob.error='Simulated failure'
        for i=1,100 do call(store,'poll') end
        assert(#logs==4)
        assert(logs[4]==name..' update: 123 error: Simulated failure')
        print(name..': PASS new update and terminal error')

        assert(call(store,'start','42','update').ok)
        assert(call(store,'cancel').job.state=='cancelled')
        assert(#logs==6)
        assert(logs[6]==name..' update: 123 cancelled')
        for i=1,100 do call(store,'poll') end
        assert(#logs==6)
        print(name..': PASS immediate cancellation logging')

        assert(call(store,'start','42','update').ok)
        assert(call(store,'poll','43').error)
        assert(#logs==7)
        store.activeJob.state='done'
        call(store,'poll','42')
        assert(#logs==8)
        print(name..': PASS account isolation')

        assert(call(store,'start','42','update').ok)
        store.activeJob.state='done'
        call(store,'poll','43')
        assert(#logs==9)
        assert(store.activeJob==nil)

        assert(call(store,'start','42','install').ok)
        store.activeJob.state='done'
        call(store,'poll')
        assert(#logs==9)
        print(name..': PASS unrelated operations ignored')

        store.startJob=function(account,action,appName)
            store.activeJob={
                account=account,action=action,app_name=appName,
                state='done',progress=100,current=true
            }
            return true
        end
        assert(call(store,'start','42','update').ok)
        assert(#logs==11)
        call(store,'poll')
        assert(#logs==11)
        print(name..': PASS immediate completion')
    end

    logs={}
    local gog=makeStore('GOG')
    local epic=makeStore('Epic')
    call(gog,'start','42','update')
    call(epic,'start','42','update')
    gog.activeJob.state='done'
    epic.activeJob.state='done'
    for i=1,100 do
        call(gog,'poll')
        call(epic,'poll')
    end
    assert(#logs==4)
    assert(logs[3]=='GOG update: 123 done')
    assert(logs[4]=='Epic update: 123 done')
    print('PASS: Independent store logging')
    print('PASS: Private flag excluded from RPC responses')
""")

print('PASS: Update log deduplication')