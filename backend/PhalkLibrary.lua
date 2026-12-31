package.preload['phalk_process'] = function()
-- Run a fixed executable with separately quoted arguments; never invoke a shell.
local ffi = require('ffi')
local bit = require('bit')
ffi.cdef[[
typedef struct { unsigned long length; void *descriptor; int inherit; } PHALK_SECURITY;
typedef struct { unsigned long cb; void *reserved; void *desktop; void *title; unsigned long x,y,xsize,ysize,xcount,ycount,fill,flags; unsigned short show,reserved2; void *reserved3; void *stdin_handle; void *stdout_handle; void *stderr_handle; } PHALK_STARTUP;
typedef struct { void *process; void *thread; unsigned long pid,tid; } PHALK_PROCESS;
int MultiByteToWideChar(unsigned int, unsigned long, const char*, int, unsigned short*, int);
void* CreateFileW(const unsigned short*, unsigned long, unsigned long, PHALK_SECURITY*, unsigned long, unsigned long, void*);
int CreateProcessW(const unsigned short*, unsigned short*, void*, void*, int, unsigned long, void*, const unsigned short*, PHALK_STARTUP*, PHALK_PROCESS*);
int GetExitCodeProcess(void*, unsigned long*);
int TerminateProcess(void*, unsigned int);
unsigned long WaitForSingleObject(void*, unsigned long);
typedef struct {
  unsigned long attributes, creation[2], access[2], write[2], sizeHigh, sizeLow, reserved0, reserved1;
  unsigned short filename[260], alternate[14];
} PHALK_FIND_DATA;
void* FindFirstFileW(const unsigned short*, PHALK_FIND_DATA*);
int FindNextFileW(void*, PHALK_FIND_DATA*);
int FindClose(void*);
int DeleteFileW(const unsigned short*);
unsigned long GetLastError(void);
int CloseHandle(void*);
intptr_t ShellExecuteW(void*, const unsigned short*, const unsigned short*, const unsigned short*, const unsigned short*, int);
int MoveFileExW(const unsigned short*, const unsigned short*, unsigned long);
unsigned long SearchPathW(const unsigned short*, const unsigned short*, const unsigned short*, unsigned long, unsigned short*, unsigned short**);
]]
ffi.cdef[[
typedef struct {
  int64_t PerProcessUserTimeLimit;
  int64_t PerJobUserTimeLimit;
  unsigned long LimitFlags;
  size_t MinimumWorkingSetSize;
  size_t MaximumWorkingSetSize;
  unsigned long ActiveProcessLimit;
  uintptr_t Affinity;
  unsigned long PriorityClass;
  unsigned long SchedulingClass;
} PHALK_JOB_BASIC_LIMIT;

typedef struct {
  uint64_t ReadOperationCount;
  uint64_t WriteOperationCount;
  uint64_t OtherOperationCount;
  uint64_t ReadTransferCount;
  uint64_t WriteTransferCount;
  uint64_t OtherTransferCount;
} PHALK_JOB_IO;

typedef struct {
  PHALK_JOB_BASIC_LIMIT BasicLimitInformation;
  PHALK_JOB_IO IoInfo;
  size_t ProcessMemoryLimit;
  size_t JobMemoryLimit;
  size_t PeakProcessMemoryUsed;
  size_t PeakJobMemoryUsed;
} PHALK_JOB_EXTENDED_LIMIT;

void* CreateJobObjectW(void*, const unsigned short*);
int SetInformationJobObject(void*, int, void*, unsigned long);
int AssignProcessToJobObject(void*, void*);
int TerminateJobObject(void*, unsigned int);
int QueryInformationJobObject(void*, int, void*, unsigned long, unsigned long*);
unsigned long ResumeThread(void*);
void Sleep(unsigned long);
typedef struct {
  int64_t TotalUserTime;
  int64_t TotalKernelTime;
  int64_t ThisPeriodTotalUserTime;
  int64_t ThisPeriodTotalKernelTime;
  unsigned long TotalPageFaultCount;
  unsigned long TotalProcesses;
  unsigned long ActiveProcesses;
  unsigned long TotalTerminatedProcesses;
} PHALK_JOB_ACCOUNTING;
]]
local k = ffi.load('kernel32')
local M = {}
local managedJobs = {}
local paused = {}

local function activeProcesses(job)
  local info = ffi.new('PHALK_JOB_ACCOUNTING')
  if k.QueryInformationJobObject(job, 1, info, ffi.sizeof(info), nil) == 0 then
    return nil, 'Cannot query downloader job: ' .. tonumber(k.GetLastError())
  end
  return tonumber(info.ActiveProcesses)
end

local function closePausedHandles(handle)
  for _, h in ipairs(paused[handle] or {}) do k.CloseHandle(h) end
  paused[handle] = nil
end

local function createManagedJob()
  local job = k.CreateJobObjectW(nil, nil)
  if job == nil then
    return nil, 'Cannot create downloader job: ' .. tonumber(k.GetLastError())
  end
  local limits = ffi.new('PHALK_JOB_EXTENDED_LIMIT')
  limits.BasicLimitInformation.LimitFlags = 0x2000
  if k.SetInformationJobObject(job, 9, limits, ffi.sizeof(limits)) == 0 then
    local err = tonumber(k.GetLastError())
    k.CloseHandle(job)
    return nil, 'Cannot configure downloader job: ' .. err
  end
  return job
end

local function closeManagedJob(handle)
  local job = managedJobs[handle]
  if job then
    k.CloseHandle(job)
    managedJobs[handle] = nil
  end
end

local function wide(s)
  s = tostring(s or '')
  local n = k.MultiByteToWideChar(65001, 0, s, #s, nil, 0)
  local buf = ffi.new('unsigned short[?]', n + 1)
  if n > 0 then k.MultiByteToWideChar(65001, 0, s, #s, buf, n) end
  return buf
end

local function quote(s)
  s = tostring(s)
  s = s:gsub('(\\*)"', function(bs) return bs .. bs .. '\\"' end)
  s = s:gsub('(\\+)$', function(bs) return bs .. bs end)
  return '"' .. s .. '"'
end

function M.openAchievementFile(path)
  if type(path) ~= 'string' or path:find('[%z\r\n"]') or not path:match('^%a:[/\\]') then return false end
  local root = os.getenv('SystemRoot') or 'C:\\Windows'
  local file = path:gsub('/', '\\')
  local binary = file:lower():match('%.bin$')
  local exe = root .. (binary and '\\explorer.exe' or '\\System32\\notepad.exe')
  local args = (binary and '/select,' or '') .. quote(file)
  local shell = ffi.load('shell32')
  return tonumber(shell.ShellExecuteW(nil, nil, wide(exe), wide(args), nil, 1)) > 32
end

function M.spawn(executable, args, log, managed)
  local security = ffi.new('PHALK_SECURITY'); security.length = ffi.sizeof(security); security.inherit = 1
  local output = k.CreateFileW(wide(log), 0x40000000, 3, security, 2, 0x80, nil)
  if output == ffi.cast('void*', -1) then return nil, 'Cannot create process log' end
  local startup = ffi.new('PHALK_STARTUP'); startup.cb = ffi.sizeof(startup); startup.flags = 0x100
  startup.stdout_handle = output; startup.stderr_handle = output
  local info = ffi.new('PHALK_PROCESS')
  local parts = {quote(executable)}
  for _, value in ipairs(args) do parts[#parts + 1] = quote(value) end
  local command = wide(table.concat(parts, ' '))
  local job
  if managed then
    local err
    job, err = createManagedJob()
    if not job then
      k.CloseHandle(output)
      return nil, err
    end
  end
  local flags = managed and 0x08000004 or 0x08000000
  local ok = k.CreateProcessW(wide(executable), command, nil, nil, 1, flags, nil, nil, startup, info)
  local createError = ok == 0 and tonumber(k.GetLastError()) or nil
  k.CloseHandle(output)
  if ok == 0 then
    local err = createError
    if job then k.CloseHandle(job) end
    return nil, 'Could not start executable: ' .. err
  end
  if job then
    if k.AssignProcessToJobObject(job, info.process) == 0 then
      local err = tonumber(k.GetLastError())
      k.TerminateProcess(info.process, 1)
      k.CloseHandle(info.thread)
      k.CloseHandle(info.process)
      k.CloseHandle(job)
      return nil, 'Cannot isolate downloader process: ' .. err
    end
    if tonumber(k.ResumeThread(info.thread)) == 4294967295 then
      local err = tonumber(k.GetLastError())
      k.CloseHandle(job)
      k.CloseHandle(info.thread)
      k.CloseHandle(info.process)
      return nil, 'Cannot resume downloader process: ' .. err
    end
  end
  k.CloseHandle(info.thread)
  local handle = info.process
  if job then managedJobs[handle] = job end
  return handle
end

function M.poll(handle)
  if k.WaitForSingleObject(handle, 0) == 258 then return nil end
  local code = ffi.new('unsigned long[1]')
  if k.GetExitCodeProcess(handle, code) == 0 then
    closeManagedJob(handle)
    closePausedHandles(handle)
    k.CloseHandle(handle)
    return false, 'Cannot read process status'
  end
  local job = managedJobs[handle]
  if job then
    local count, err = activeProcesses(job)
    if count == nil then
      closeManagedJob(handle)
      closePausedHandles(handle)
      k.CloseHandle(handle)
      return false, err
    end
    if count > 0 then return nil end
  end
  closeManagedJob(handle)
  closePausedHandles(handle)
  k.CloseHandle(handle)
  return tonumber(code[0]) == 0, tonumber(code[0])
end

function M.abort(handle)
  if managedJobs[handle] then
    closeManagedJob(handle)
  else
    k.TerminateProcess(handle, 1)
  end
  k.WaitForSingleObject(handle, 250)
  closePausedHandles(handle)
  k.CloseHandle(handle)
end

function M.wait(handle, timeout)
  if k.WaitForSingleObject(handle, timeout) ~= 0 then
    M.abort(handle)
    return false
  end
  return M.poll(handle)
end

-- Keep all downloader workers suspended together; preserve handles until resume.
ffi.cdef[[
unsigned long GetProcessId(void*);
void* OpenProcess(unsigned long, int, unsigned long);
typedef struct { unsigned long size, usage, pid; uintptr_t heap; unsigned long module, threads, parent; long priority; unsigned long flags; char exe[260]; } PHALK_PROCESS_ENTRY;
void* CreateToolhelp32Snapshot(unsigned long, unsigned long);
int Process32First(void*, PHALK_PROCESS_ENTRY*);
int Process32Next(void*, PHALK_PROCESS_ENTRY*);
long NtSuspendProcess(void*);
long NtResumeProcess(void*);
]]
ffi.cdef[[
int IsProcessInJob(void*, void*, int*);
typedef struct {
  unsigned long NumberOfAssignedProcesses;
  unsigned long NumberOfProcessIdsInList;
  uintptr_t ProcessIdList[?];
} PHALK_JOB_PID_LIST;
]]
local nt = ffi.load('ntdll')

local function jobMembers(job)
  local capacity = 32
  while capacity <= 8192 do
    local list = ffi.new('PHALK_JOB_PID_LIST', capacity)
    if k.QueryInformationJobObject(job, 3, list, ffi.sizeof(list), nil) ~= 0 then
      local ids = {}
      for i = 0, tonumber(list.NumberOfProcessIdsInList) - 1 do
        ids[#ids + 1] = tonumber(list.ProcessIdList[i])
      end
      return ids
    end
    local err = tonumber(k.GetLastError())
    if err ~= 234 then return nil, 'Cannot enumerate downloader job: ' .. err end
    capacity = math.max(capacity * 2, tonumber(list.NumberOfAssignedProcesses))
  end
  return nil, 'Downloader job contains too many processes.'
end

local function pauseManaged(handle, job)
  local handles, suspended = {}, {}
  paused[handle] = handles

  local function rollback(err)
    local ok = M.resume(handle)
    if not ok then
      -- Retain the handles if recovery fails; cancellation remains available.
      k.TerminateJobObject(job, 1)
      return nil, err .. ' Recovery failed; downloader termination requested.'
    end
    return nil, err
  end

  local root = tonumber(k.GetProcessId(handle))
  for attempt = 1, 16 do
    local ids, err = jobMembers(job)
    if not ids then return rollback(err) end
    table.sort(ids, function(a, b)
      if a == root then return b ~= root end
      if b == root then return false end
      return a < b
    end)
    local added = false
    for _, pid in ipairs(ids) do
      if not suspended[pid] then
        local h = k.OpenProcess(0x101800, 0, pid)
        if h ~= nil then
          local member = ffi.new('int[1]')
          if k.IsProcessInJob(h, job, member) == 0 then
            k.CloseHandle(h)
            return rollback('Cannot verify downloader worker membership.')
          elseif member[0] == 0 or k.WaitForSingleObject(h, 0) == 0 then
            k.CloseHandle(h)
          elseif nt.NtSuspendProcess(h) == 0 then
            handles[#handles + 1] = h
            suspended[pid] = true
            added = true
          else
            local exited = k.WaitForSingleObject(h, 0) == 0
            k.CloseHandle(h)
            if not exited then return rollback('Cannot suspend downloader worker.') end
          end
        end
      end
    end
    local remaining, queryError = jobMembers(job)
    if not remaining then return rollback(queryError) end
    local complete = #remaining > 0
    for _, pid in ipairs(remaining) do
      if not suspended[pid] then complete = false; break end
    end
    if complete and not added then return true end
    if #remaining == 0 then return rollback('Downloader has already exited.') end
  end
  return rollback('Could not suspend all downloader workers.')
end

function M.pause(handle)
  if paused[handle] then return true end
  local job = managedJobs[handle]
  if job then return pauseManaged(handle, job) end
  local root = tonumber(k.GetProcessId(handle))
  local snapshot = k.CreateToolhelp32Snapshot(2, 0)
  if snapshot == ffi.cast('void*', -1) then return nil, 'Cannot enumerate download workers' end
  local entry = ffi.new('PHALK_PROCESS_ENTRY'); entry.size = ffi.sizeof(entry)
  local parents = {}
  local found = k.Process32First(snapshot, entry)
  while found ~= 0 do parents[tonumber(entry.pid)] = tonumber(entry.parent); found = k.Process32Next(snapshot, entry) end
  k.CloseHandle(snapshot)
  local ids = {[root]=true}
  for _ = 1, 32 do
    local changed = false
    for pid, parent in pairs(parents) do if ids[parent] and not ids[pid] then ids[pid]=true; changed=true end end
    if not changed then break end
  end
  local handles = {}
  for pid in pairs(ids) do
    local h = k.OpenProcess(0x101801, 0, pid)
    if h ~= nil then
      if nt.NtSuspendProcess(h) == 0 then handles[#handles+1]=h else k.CloseHandle(h) end
    end
  end
  if #handles == 0 then return nil, 'Could not pause downloader' end
  paused[handle]=handles
  return true
end
function M.resume(handle)
  local handles=paused[handle]
  if not handles then return true end
  if managedJobs[handle] then
    local failed = {}
    -- Resume children before the main downloader.
    for i = #handles, 1, -1 do
      local h = handles[i]
      if k.WaitForSingleObject(h, 0) == 0 or nt.NtResumeProcess(h) == 0 then
        k.CloseHandle(h)
      else
        failed[#failed + 1] = h
      end
    end
    if #failed > 0 then
      paused[handle] = failed
      return nil, 'Cannot resume all downloader workers. Retry or cancel the download.'
    end
  else
    for _, h in ipairs(handles) do nt.NtResumeProcess(h); k.CloseHandle(h) end
  end
  paused[handle]=nil
  return true
end
function M.terminate(handle)
  local job = managedJobs[handle]
  if job then
    if k.TerminateJobObject(job, 1) == 0 then
      local err = tonumber(k.GetLastError())
      if activeProcesses(job) ~= 0 then
        return nil, 'Cannot terminate downloader job: ' .. err
      end
    end
    -- One bounded wait for the entire tree, not one wait per worker.
    for attempt = 0, 40 do
      local count, err = activeProcesses(job)
      if count == nil then return nil, err end
      if count == 0 then
        closePausedHandles(handle)
        closeManagedJob(handle)
        k.CloseHandle(handle)
        return true
      end
      if attempt < 40 then k.Sleep(25) end
    end
    return nil, 'Downloader processes are still exiting.'
  end
  if not paused[handle] then
    local ok, err = M.pause(handle)
    if not ok then return nil, err end
  end
  local handles = paused[handle]
  for _, h in ipairs(handles) do
    if k.TerminateProcess(h, 1) == 0 and k.WaitForSingleObject(h, 0) ~= 0 then
      return nil, 'Could not terminate download worker'
    end
  end
  for _, h in ipairs(handles) do
    if k.WaitForSingleObject(h, 3000) ~= 0 then return nil, 'Download worker did not exit' end
  end
  for _, h in ipairs(handles) do k.CloseHandle(h) end
  paused[handle] = nil
  k.CloseHandle(handle)
  return true
end

-- Only remove files matching the exact per-job temporary prefix.
function M.cleanTemporary(directory, id)
  if not tostring(id):match('^%d+$') then return false end
  local base = directory .. '\\'
  local prefix = wide(base)
  local prefixLength = 0
  while prefix[prefixLength] ~= 0 do prefixLength = prefixLength + 1 end
  local success = true
  for _, kind in ipairs({'_pending_', '_converted_'}) do
    local data = ffi.new('PHALK_FIND_DATA')
    local search = k.FindFirstFileW(wide(base .. kind .. id .. '.*'), data)
    if search == ffi.cast('void*', -1) then
      local err = tonumber(k.GetLastError())
      if err ~= 2 and err ~= 3 then success = false end
    else
      repeat
        if bit.band(tonumber(data.attributes), 16) == 0 then
          local path = ffi.new('unsigned short[?]', prefixLength + 260)
          ffi.copy(path, prefix, prefixLength * 2)
          ffi.copy(path + prefixLength, data.filename, 260 * 2)
          if k.DeleteFileW(path) == 0 and tonumber(k.GetLastError()) ~= 2 then success = false end
        end
      until k.FindNextFileW(search, data) == 0
      if tonumber(k.GetLastError()) ~= 18 then success = false end
      k.FindClose(search)
    end
  end
  return success
end

-- Remove only recognized, inactive store logs older than seven days.
ffi.cdef[[
void GetSystemTimeAsFileTime(void*);
int GetFileTime(void*, void*, void*, void*);
int GetFileInformationByHandleEx(void*, int, void*, unsigned long);
int SetFileInformationByHandle(void*, int, void*, unsigned long);
typedef struct {
  unsigned long attributes;
  unsigned long reparseTag;
} PHALK_FILE_ATTRIBUTES;
]]

local function recognizedLog(name)
  if name == 'auth.log' or name == 'sha256.log' then return true end
  for _, prefix in ipairs({
    'job-', 'size-', 'info-', 'manifest-', 'remove-',
    'stop-', 'cloud-open-', 'cloud-sync-'
  }) do
    if name:sub(1, #prefix) == prefix then
      local id = name:sub(#prefix + 1):match('^([%w%._%-]+)%.log$')
      if id and not id:find('..', 1, true) then return true end
    end
  end
  return false
end

function M.cleanStoreLogs(directory)
  local fs = require('fs')
  if not fs.is_directory(directory) then return 0 end
  local entries = fs.list(directory)
  if type(entries) ~= 'table' then return 0 end

  local now = ffi.new('uint64_t[1]')
  k.GetSystemTimeAsFileTime(now)
  local retention = ffi.new('uint64_t', 7 * 86400 * 10000000)
  local cutoff = now[0] - retention
  local removed = 0

  for _, entry in ipairs(entries) do
    local name = type(entry) == 'table' and entry.name
    if type(name) == 'string' and recognizedLog(name) then
      local path = fs.join(directory, name)
      -- DELETE | FILE_READ_ATTRIBUTES, exclusive sharing,
      -- OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT.
      local handle = k.CreateFileW(wide(path), 0x10080, 0,
        nil, 3, 0x00200000, nil)
      if handle ~= ffi.cast('void*', -1) then
        local attributes = ffi.new('PHALK_FILE_ATTRIBUTES')
        local modified = ffi.new('uint64_t[1]')
        if k.GetFileInformationByHandleEx(handle, 9,
            attributes, ffi.sizeof(attributes)) ~= 0 and
            bit.band(tonumber(attributes.attributes), 0x410) == 0 and
            k.GetFileTime(handle, nil, nil, modified) ~= 0 and
            modified[0] > 0 and modified[0] < cutoff then
          local disposition = ffi.new('int[1]', 1)
          if k.SetFileInformationByHandle(handle, 4,
              disposition, ffi.sizeof(disposition)) ~= 0 then
            removed = removed + 1
          end
        end
        k.CloseHandle(handle)
      end
    end
  end
  return removed
end

function M.move(source, destination)
  return k.MoveFileExW(wide(source), wide(destination), 1) ~= 0
end

function M.onPath(name)
  local buf = ffi.new('unsigned short[32768]')
  local n = k.SearchPathW(nil, wide(name), nil, 32768, buf, nil)
  return n > 0 and n < 32768
end

return M

end
package.preload['platform'] = function()
local M = {}

function M.join(...)
  local path = ''
  for _, part in ipairs({...}) do
    local segment = tostring(part):gsub('\\', '/'):gsub('/+$', '')
    if segment ~= '' then
      if path == '' then
        path = segment
      else
        path = path .. '/' .. segment:gsub('^/+', '')
      end
    end
  end
  return path
end

function M.steam_installation(appid)
  if type(appid)~='string' or not appid:match('^%d+$') or #appid>10 then return end
  local id=tonumber(appid)
  if not id or id<=0 or id>=2147483648 then return end
  local utils=require('utils')
  local root=require('millennium').steam_path()
  local libraries={root}
  local folders=utils.read_file(M.join(root,'steamapps','libraryfolders.vdf')) or ''
  for path in folders:gmatch('"path"%s*"([^"]+)"') do libraries[#libraries+1]=path:gsub('\\\\','\\') end
  for _,path in ipairs(libraries) do
    local manifest=utils.read_file(M.join(path,'steamapps','appmanifest_'..appid..'.acf'))
    local flags=manifest and tonumber(manifest:match('"StateFlags"%s*"(%d+)"')) or 0
    if math.floor(flags/4)%2==1 then
      local folder=manifest:match('"installdir"%s*"([^"]+)"')
      local directory=folder and folder~='.' and folder~='..' and not folder:find('[/\\:]') and M.join(path,'steamapps','common',folder)
      return {directory=directory or nil,name=manifest:match('"name"%s*"([^"]+)"')}
    end
  end
end

-- ---------------------------------------------------------------------------------------------------------------------
return M
end
package.preload['shortcuts'] = function()
local fs, utils, bit = require('fs'), require('utils'), require('bit')
local fields = {
  appid = 'appid', appname = 'name', exe = 'exe', icon = 'icon',
  startdir = 'start_dir', launchoptions = 'launch_options', lastplaytime = 'last_play_time'
}

local function shortcutId(game)
  local text = game.exe .. game.name
  local checksum = -1
  for pos = 1, #text do
    checksum = bit.bxor(checksum, text:byte(pos))
    for step = 1, 8 do
      local low = bit.band(checksum, 1)
      checksum = bit.rshift(checksum, 1)
      if low == 1 then checksum = bit.bxor(checksum, 0xedb88320) end
    end
  end
  return 2147483648 + bit.band(bit.bnot(checksum), 0x7fffffff)
end

local function decodeShortcuts(bytes)
  local games, game = {}, nil
  local cursor = 1
  local function stringValue()
    local stop = bytes:find('\0', cursor, true)
    if not stop then return nil end
    local value = bytes:sub(cursor, stop - 1)
    cursor = stop + 1
    return value
  end

  local function finishGame()
    if not game then return end
    if not game.appid and (game.exe ~= '' or game.name ~= '') then
      game.appid = shortcutId(game)
      game.appid_derived = true
    end
    if game.appid and game.appid > 0 then table.insert(games, game) end
  end

  while cursor <= #bytes do
    local kind = bytes:byte(cursor)
    cursor = cursor + 1
    if kind <= 2 then
      local key = stringValue()
      if not key then break end
      local field = fields[key:lower()]
      if kind == 0 then
        if key:match('^%d+$') then
          finishGame()
          game = {name = '', exe = ''}
        end
      elseif kind == 1 then
        local value = stringValue()
        if not value then break end
        if game and field then
          game[field] = value
        elseif game and tonumber(key) then
          game.tags = game.tags or {}
          table.insert(game.tags, value)
        end
      else
        if cursor + 3 > #bytes then break end
        if field == 'appid' and not game then game = {name = '', exe = ''} end
        if game and field then
          local value = 0
          for offset = 3, 0, -1 do
            value = value * 256 + bytes:byte(cursor + offset)
          end
          game[field] = value
        end
        cursor = cursor + 4
      end
    end
  end
  finishGame()
  return games
end

local cachedPath, cachedTime, cachedGames
local function parse(path)
  if not fs.is_file(path) then return {} end
  local modified = fs.last_write_time(path)
  if modified and path == cachedPath and modified == cachedTime then return cachedGames end
  local bytes, err = utils.read_file(path)
  if not bytes then return nil, 'could not read shortcuts.vdf: ' .. tostring(err) end
  cachedGames = decodeShortcuts(bytes)
  cachedPath, cachedTime = path, modified
  return cachedGames
end

return {parse = parse}
end
-- Shared persistent storage for all PhalkLibrary features.
package.preload['phalk_config'] = function()
local fs,utils,json=require('fs'),require('utils'),require('json')
local base=fs.join(require('millennium').steam_path(),'millennium','config')
local M={dir=fs.join(base,'PhalkLibrary')}
function M.ensure()
  if not fs.is_directory(M.dir) then fs.create_directories(M.dir) end
end
function M.path(name) return fs.join(M.dir,name) end

local diagnosticLimit = 5 * 1024 * 1024

local function rotateDiagnostic(path)
  local previous, oldest = path .. '.1', path .. '.2'
  if fs.is_file(oldest) and not os.remove(oldest) then return false end
  if fs.is_file(previous) and not os.rename(previous, oldest) then return false end
  return os.rename(path, previous) ~= nil
end

function M.log(message)
  pcall(function()
    M.ensure()
    local path = M.path('diagnostic.log')
    local line = os.date('%Y-%m-%d %H:%M:%S ') .. tostring(message) .. '\n'
    local file = io.open(path, 'ab')
    if not file then return end
    local size = file:seek('end')
    if size and size > 0 and size + #line > diagnosticLimit then
      file:close()
      if not rotateDiagnostic(path) then return end
      file = io.open(path, 'ab')
      if not file then return end
    end
    file:write(line)
    file:close()
  end)
end

function M.validAccount(value)
  return type(value) == 'string' and value:match('^%d+$') ~= nil and #value <= 20
end

function M.readJson(path)
  if not fs.is_file(path) then return nil end
  local raw = utils.read_file(path)
  if type(raw) ~= 'string' then return nil end
  local ok, value = pcall(json.decode, raw)
  return ok and type(value) == 'table' and value or nil
end

function M.writeJson(path, value)
  local parent = path:match('^(.*)[/\\][^/\\]+$')
  if parent and not fs.is_directory(parent) then fs.create_directories(parent) end
  return utils.write_file(path, json.encode(value)) == true
end

function M.encode(value)
  return (tostring(value or ''):gsub('([^%w%-%_%.%~])', function(c) return string.format('%%%02X', c:byte()) end))
end

function M.accountFiles(prefix)
  local function path(account)
    return M.path(prefix .. '-' .. account .. '.json')
  end
  local function read(account)
    if not M.validAccount(account) then return {} end
    local file = path(account)
    if not fs.is_file(file) then return {} end
    local raw = utils.read_file(file)
    if type(raw) ~= 'string' or not raw:match('^%s*{.*}%s*$') then return {} end
    local ok, value = pcall(json.decode, raw)
    return ok and type(value) == 'table' and value or {}
  end
  local function save(account, data)
    if not M.validAccount(account) then return false end
    M.ensure()
    return utils.write_file(path(account), json.encode(data)) == true
  end
  return read, save
end

function M.decodeResponse(response)
  if not response or tonumber(response.status) ~= 200 or type(response.body) ~= 'string' or
      #response.body > 12 * 1024 * 1024 or not response.body:match('^%s*{.*}%s*$') then return nil end
  local ok, value = pcall(json.decode, response.body)
  if ok and type(value) == 'table' then return value end
end

local function download_env(path)
  local ok,http=pcall(require,'http')
  if not ok or type(http.get)~='function' then error('HTTP service unavailable while downloading Phalk Non-Steam Library credentials') end
  local good,res=pcall(http.get,'https://phalk.net/profiles/projects/phalklibrary-millennium/credentials.txt',{timeout=12,user_agent='PhalkLibrary',headers={Accept='text/plain'}})
  if not good or type(res)~='table' or tonumber(res.status)~=200 or type(res.body)~='string' or #res.body==0 or #res.body>65536 then
    error('Could not download Phalk Non-Steam Library credentials')
  end
  if fs.is_file(path) then return end
  local tmp=path..'.download.tmp'
  if not utils.write_file(tmp,res.body) or utils.read_file(tmp)~=res.body then
    os.remove(tmp)
    error('Could not save downloaded Phalk Non-Steam Library credentials')
  end
  if fs.is_file(path) then os.remove(tmp);return end
  local moved,why=os.rename(tmp,path)
  if not moved then os.remove(tmp);error('Could not save downloaded Phalk Non-Steam Library credentials: '..tostring(why)) end
end
function M.initialize()
  M.ensure()
  local env=M.path('.env')
  if not fs.is_file(env) then download_env(env) end
end
return M
end

package.preload['phalk_store'] = function()
-- Shared store operations. Each store owns its jobs, paths and credentials.
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local process = require('phalk_process')
local config = require('phalk_config')
local cloud = require('CloudSaves')
local M = {}
local systemRoot = os.getenv('SystemRoot') or 'C:\\Windows'

M.validAccount, M.readJson, M.writeJson = config.validAccount, config.readJson, config.writeJson

function M.request(method, url, body, headers)
  local ok, http = pcall(require, 'http')
  if not ok then return nil, 'HTTP service unavailable' end
  local options = { method = method, timeout = 20, headers = headers or {} }
  if body then options.data = body end
  local called, response
  if type(http.request) == 'function' then called, response = pcall(http.request, url, options)
  elseif method == 'GET' and type(http.get) == 'function' then called, response = pcall(http.get, url, options)
  elseif method == 'POST' and type(http.post) == 'function' then called, response = pcall(http.post, url, options) end
  if not called or type(response) ~= 'table' then return nil, 'Request failed' end
  local decoded
  if type(response.body) == 'string' and #response.body < 16 * 1024 * 1024 then
    local parsed, value = pcall(json.decode, response.body)
    if parsed and type(value) == 'table' then decoded = value end
  end
  return response, decoded
end

function M.isWindows()
  return (os.getenv('OS') or '') == 'Windows_NT'
end

function M.readTail(path, limit)
  limit = limit or 8192
  local file = io.open(path, 'rb')
  if not file then return '', 0 end
  local size = file:seek('end') or 0
  local offset = math.max(0, size - limit)
  file:seek('set', offset)
  local text = file:read(limit) or ''
  file:close()
  return text, offset
end

function M.safeAppName(name)
  return type(name) == 'string' and name:match('^[%w%._%-]+$') ~= nil and not name:find('..', 1, true)
end

function M.validFolder(path)
  return type(path) == 'string' and #path <= 1024 and not path:find('[%z\r\n"]')
end

local function publicJob(job)
  if not job then return nil end
  return { action = job.action, app_name = job.app_name, state = job.state,
    progress = job.progress or 0, error = job.error, exit_code = job.exit_code,
    download_speed = job.state == 'running' and job.stage == 'game' and job.download_speed or nil,
    stage = job.stage, install_path = job.install_path, current = job.current }
end

-- Steam can lose the game after the intermediate console exits. Only use
-- processes recorded for the latest launch of this exact shortcut.
local function trackedProcesses(gameId, name)
  local log = fs.join(require('millennium').steam_path(), 'logs', 'gameprocess_log.txt')
  local tracked, launched = {}, false
  for line in M.readTail(log, 512 * 1024):gmatch('[^\r\n]+') do
    local stamp, id, pid, command = line:match('^%[([^%]]+)%] AppID (%d+) adding PID (%d+) as a tracked process(.*)$')
    if id == gameId then
      if command:lower():find('conhost.exe --headless ', 1, true) then
        tracked = {}
        launched = command:match(' launch "?([%w%._%-]+)"?"?') == name
      elseif launched then
        tracked[pid] = stamp
      end
    else
      local ended, exited = line:match('AppID (%d+) no longer tracking PID (%d+)')
      if ended == gameId then tracked[exited] = nil end
    end
  end
  return tracked
end


function M.ensureDirectories(root)
  if not fs.is_directory(root) then fs.create_directories(root) end
  local bin = fs.join(root, 'bin')
  if not fs.is_directory(bin) then fs.create_directories(bin) end
end

-- Store metadata queries run independently of install/download jobs.
function M.sizeLookup(spawnStage, readTail, sizeOf)
  local jobs = {}
  local function stop()
    for name, job in pairs(jobs) do
      process.abort(job.handle)
      jobs[name] = nil
    end
  end
  local function query(account, name, executable, args)
    local job = jobs[name]
    if job and job.account ~= account then return {bytes=0} end
    if not job then
      local request = {account=account, name=name}
      local ok, err = spawnStage(request, 'size', executable, args, 'size-' .. name)
      if not ok then return {error=err} end
      jobs[name] = request
      job = request
    end
    local done = process.poll(job.handle)
    if done == nil then
      if os.time() - job.started < 45 then return {pending=true} end
      local stopped, err = process.terminate(job.handle)
      if not stopped then return {error=err} end
      jobs[name] = nil
      return {error='Install size lookup timed out.'}
    end
    local log = job.log
    jobs[name] = nil
    if not done then return {bytes=0} end
    local raw = readTail(log, 2*1024*1024)
    local ok, info = pcall(require('json').decode, raw:match('(%b{})') or '')
    if not ok or type(info) ~= 'table' then return {bytes=0} end
    return {bytes=sizeOf(info, name) or 0}
  end
  return query, stop
end

function M.spawnStage(root, job, stage, executable, args, tag)
  local log = fs.join(root, tag .. '.log')
  local handle, err = process.spawn(executable, args, log, true)
  if not handle then return nil, err end
  job.stage, job.handle, job.log = stage, handle, log
  job.download_speed, job.speed_sample, job.speed_sample_at = nil, nil, nil
  job.started = os.time()
  return true
end

function M.updateLauncher(path, launcher)
  if fs.is_file(path) and utils.read_file(path) ~= launcher then
    utils.write_file(path, launcher)
  end
end

function M.library(account, listGames, installedGames, localTitle)
  local games, err = listGames(account)
  if not games then return nil, err end
  local installed, installedError = installedGames()
  if not installed then return nil, installedError end
  for _, game in ipairs(games) do
    if localTitle and game.title == game.app_name then
      game.title = localTitle(game.app_name) or game.title
    end
    local localGame = installed[game.app_name]
    game.installed = localGame ~= nil and fs.is_directory(localGame.install_path or '')
    game.install_path = localGame and localGame.install_path or ''
  end
  return games, installed
end

function M.newStore(name, root, validId, scriptPath, launcher, installedGames)
  local store = {
    name = name, root = root, validId = validId, installedGames = installedGames,
    scriptPath = scriptPath, launcher = launcher, stopHandles = {}
  }
  cloud.initialize(store)
  return store
end

local function stopGame(store, account, name, gameId)
  if not M.isWindows() or not M.safeAppName(name) or not M.validAccount(gameId) then
    return { error = 'Invalid ' .. store.name .. ' shortcut.' }
  end
  if store.stopHandles[name] then return { pending = true } end
  local id = math.floor(tonumber(gameId) / 4294967296)
  local path = fs.join(require('millennium').steam_path(), 'userdata', account, 'config', 'shortcuts.vdf')
  local function matchesLauncher(options)
    local lower = options:lower()
    if store.name == 'GOG' then return lower:find('gog-launch.ps1', 1, true) end
    return lower:find('legendary.exe', 1, true) or lower:find('epic-launch.ps1', 1, true)
  end
  local verified = false
  for _, entry in ipairs(require('shortcuts').parse(path) or {}) do
    if tonumber(entry.appid) == id and (entry.launch_options or ''):match(' launch "?([%w%._%-]+)"?') == name
        and matchesLauncher(entry.launch_options) then
      verified = true
      break
    end
  end
  if not verified then return { error = store.name .. ' shortcut could not be verified.' } end
  local installed = store.installedGames()
  local game = installed and installed[name]
  if not game or not game.install_path or not game.executable then return { ok = true } end
  local target = fs.join(game.install_path, game.executable):gsub('/', '\\')
  local candidates = {}
  for pid, stamp in pairs(trackedProcesses(gameId, name)) do
    if stamp:match('^%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d$') then
      candidates[#candidates+1] = "@{id=" .. pid .. ";at='" .. stamp .. "'}"
    end
  end
  if #candidates == 0 then return { ok = true } end
  -- Keep the process handle open through the identity check and termination.
  local script = "$ErrorActionPreference='Stop'; $target='" .. target:gsub("'", "''") .. "'; $items=@(" .. table.concat(candidates, ',') .. ');' ..
    [[Start-Sleep -Milliseconds 800
    foreach($item in $items) {
      $p=Get-Process -Id $item.id -ErrorAction SilentlyContinue
      if(!$p){continue}
      try {
        $null=$p.Handle
        if($p.Path -ine $target){continue}
        $time=[datetime]::ParseExact($item.at,'yyyy-MM-dd HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture)
        if([math]::Abs(($p.StartTime-$time).TotalSeconds) -gt 5){continue}
        if(!$p.HasExited){$p.Kill()}
      } finally {$p.Dispose()}
    }]]
  local exe = fs.join(systemRoot, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
  local handle, err = process.spawn(exe, {'-NoProfile', '-NonInteractive', '-Command', script}, fs.join(store.root, 'stop-' .. name .. '.log'))
  if not handle then return { error = err } end
  store.stopHandles[name] = handle
  return { ok = true, pending = true }
end

local function pollStop(store, name)
  local handle = store.stopHandles[name]
  if not handle then return { ok = true } end
  local success = process.poll(handle)
  if success == nil then return { pending = true } end
  store.stopHandles[name] = nil
  if not success then return { error = 'Could not stop the ' .. store.name .. ' game.' } end
  return { ok = true }
end

function M.prepareJob(store, account, action, appName, installPath)
  local activeJob = store.activeJob
  local interrupted = action == 'uninstall' and activeJob and activeJob.state == 'cancelled' and
    activeJob.account == account and activeJob.app_name == appName and activeJob.partial_path and activeJob or nil
  if activeJob and (activeJob.state == 'running' or activeJob.state == 'paused') then
    if action ~= 'uninstall' or activeJob.account ~= account or activeJob.app_name ~= appName or
        (activeJob.action ~= 'install' and activeJob.action ~= 'update') then
      return nil, 'Another download operation is active.'
    end
    if not activeJob.partial_path and not activeJob.install_path and activeJob.stage == 'game' then
      return nil, 'Download folder is not known yet.'
    end
    if activeJob.handle then
      local stopped, err = process.terminate(activeJob.handle)
      if not stopped then return nil, err end
      activeJob.handle = nil
    end
    interrupted = activeJob
    interrupted.state = 'cancelled'
  end
  if not (store.name == 'GOG' and action == 'prepare') and not store.validId(appName) then
    return nil, 'Invalid ' .. store.name .. ' game identifier.'
  end
  if action ~= 'install' and action ~= 'uninstall' and action ~= 'import' and action ~= 'prepare' and action ~= 'update' then
    return nil, 'Unsupported ' .. store.name .. ' operation.'
  end
  if action == 'import' then
    if store.name == 'GOG' and type(installPath) == 'string' then
      installPath = installPath:match('^%s*(.-)%s*$'):gsub('^"(.*)"$', '%1')
      if fs.is_file(installPath) then installPath = installPath:match('^(.*)[/\\][^/\\]+$') end
    end
    if not M.validFolder(installPath) or installPath == '' then
      return nil, 'Enter the existing game folder to import.'
    end
    if not fs.is_directory(installPath) then return nil, 'That game folder does not exist.' end
  elseif action == 'install' then
    if type(installPath) ~= 'string' or installPath == '' then
      local settings = store.loadSettings()
      installPath = type(settings.installPath) == 'string' and settings.installPath ~= '' and settings.installPath or store.defaultInstallPath
    end
    if not M.validFolder(installPath) then
      return nil, 'Invalid install folder.'
    end
  end
  if action == 'install' or action == 'uninstall' or action == 'update' then
    local installed, err = store.installedGames()
    if not installed then return nil, err end
    local game = installed[appName]
    if action == 'update' then
      if not game then return nil, 'Game is not installed.' end
      installPath = game.install_path
    end
    if action == 'uninstall' and not game and not interrupted then
      return nil, 'This game is not installed through ' .. store.tools .. '.'
    end
    if action == 'install' and game and game.install_path and fs.is_directory(game.install_path) then
      store.activeJob = { account = account, action = action, app_name = appName,
        state = 'done', progress = 100, install_path = game.install_path }
      return true, nil, nil, true
    end
  end
  return true, installPath, interrupted
end

local function pollJob(store)
  local job = store.activeJob
  if not job or job.state ~= 'running' then return job end
  local done, code = process.poll(job.handle)
  if done == nil then
    if job.stage == 'game' then
      local tail, offset = M.readTail(job.log)
      for percent in tail:gmatch(store.progressPattern) do
        job.progress = math.min(100, tonumber(percent) or job.progress)
      end
      -- Track the absolute position of the latest raw network speed sample.
      local speed, sample
      local cursor = 1
      while true do
        local first, last, value = tail:find('Download%s*%-%s*([%d.]+)%s+MiB/s%s*%(raw%)', cursor)
        if not first then break end
        speed, sample = tonumber(value), offset + last
        cursor = last + 1
      end
      local now = os.time()
      if speed and sample ~= job.speed_sample then
        job.speed_sample = sample
        job.speed_sample_at = now
        job.download_speed = speed
      elseif not speed or not job.speed_sample_at or now - job.speed_sample_at >= 10 then
        job.download_speed = nil
      end
    elseif os.time() - job.started > 90 then
      local stopped, err = process.terminate(job.handle)
      if stopped then
        job.handle, job.state, job.error = nil, 'error', store.tools .. ' preparation timed out.'
      else
        job.error = err
      end
    end
    return job
  end
  -- poll closes the handle on exit. Never poll it again, even if the next stage fails.
  job.handle = nil
  local ok, advanced, err = true, false, store.tools .. ' exited with code ' .. tostring(code) .. '.'
  if done then ok, advanced, err = pcall(store.advanceJob, job) end
  if job.action == 'import' and job.stage == 'manifest' and (not ok or not advanced) then
    job.state, job.progress = 'done', 100
    job.error = 'Imported. The installed build could not be verified for updates.'
  elseif not ok or not advanced then
    job.state, job.exit_code = 'error', code
    job.error = ok and (err or 'Could not start ' .. store.tools .. '.') or tostring(advanced)
  end
  return job
end

function M.logUpdate(store, message)
  config.log(store.name .. ' update: ' .. (message:gsub('[%c]', ' ')))
end

function M.rpc(store, payload, specific)
  if type(payload) ~= 'string' or #payload > 16384 then return json.encode({error='Invalid request.'}) end
  local ok, requestValue = pcall(json.decode, payload)
  if not ok or type(requestValue) ~= 'table' then return json.encode({error='Invalid request.'}) end
  local success, result = pcall(function()
    local account = tostring(requestValue.account or '')
    if not M.validAccount(account) then return {error='Invalid Steam account.'} end
    local action = requestValue.action
    local activeJob = store.activeJob
    if activeJob and activeJob.account ~= account then
      if activeJob.state == 'running' or activeJob.state == 'paused' then
        return {error='Another account has an active ' .. store.name .. ' operation.'}
      end
      store.activeJob = nil
      activeJob = nil
    end
    if action == 'stop' then
      return stopGame(store, account, requestValue.app_name, requestValue.game_id)
    elseif action == 'poll-stop' then
      return pollStop(store, requestValue.app_name)
    elseif action == 'installed' then
      local installed, err = store.installedGames()
      if not installed then return { error = err } end
      local paths = {}
      for name, game in pairs(installed) do
        if type(game) == 'table' then paths[name] = game.install_path end
      end
      return { paths = paths, cloudPreferences = cloud.preferences(store) }
    elseif action == 'start' then
      local started, err = store.startJob(account, tostring(requestValue.operation or ''), requestValue.app_name, requestValue.install_path)
      if not started then return {error=err} end
      if store.afterStart then store.afterStart(requestValue) end
      return {ok=true, job=publicJob(store.activeJob)}
    elseif action == 'poll' then
      return { job = publicJob(pollJob(store)) }
    elseif action == 'pause' then
      local job=activeJob
      if not job or job.state ~= 'running' or job.stage ~= 'game' then return {error='Download is not ready to pause.'} end
      local ok, err=process.pause(job.handle)
      if not ok then return {error=err} end
      job.state='paused'
      return {job=publicJob(job)}
    elseif action == 'resume' then
      local job=activeJob
      if not job or job.state ~= 'paused' then return {error='No paused download.'} end
      local ok, err = process.resume(job.handle)
      if not ok then return {error=err} end
      job.download_speed, job.speed_sample_at = nil, nil
      job.state='running'
      return {job=publicJob(job)}
    elseif action == 'cancel' then
      local job = activeJob
      if job and (job.state == 'running' or job.state == 'paused') and job.handle then
        local stopped, err = process.terminate(job.handle)
        if not stopped then return {error=err} end
        job.handle = nil; job.state = 'cancelled'
      end
      return { job = publicJob(job) }
    elseif action == 'cloud-preference' or action == 'cloud-status' or action == 'cloud-sync' or action == 'cloud-open-folder' then
      return cloud.action(store, requestValue)
    elseif action == 'set-auto-add' then
      if type(requestValue.enabled) ~= 'boolean' then return {error='Invalid Auto-add new games setting.'} end
      local settings = store.loadSettings()
      settings.autoAddNewGames = requestValue.enabled
      if not M.writeJson(store.settingsPath, settings) then return {error='Could not save ' .. store.settingsName .. ' settings.'} end
      return {ok=true, autoAddNewGames=settings.autoAddNewGames}
    end
    return specific(account, action, requestValue)
  end)
  if not success then result = {error=tostring(result)} end
  local action = requestValue.action
  local job = result.job
  if action == 'start' and requestValue.operation == 'update' then
    local name = tostring(requestValue.app_name)
    M.logUpdate(store, name .. ' requested; ' .. (result.error or (job and job.state) or 'unavailable'))
  end
  local active = store.activeJob
  if (action == 'start' or action == 'poll' or action == 'cancel')
      and job and active and job.action == 'update'
      and active.action == 'update'
      and active.account == tostring(requestValue.account or '')
      and active.app_name == job.app_name
      and active.state == job.state
      and (job.state == 'done' or job.state == 'error' or job.state == 'cancelled')
      and not active.terminalLogged then
    active.terminalLogged = true
    M.logUpdate(store, job.app_name .. ' ' .. job.state .. (job.error and ': ' .. job.error or ''))
  end
  return json.encode(result)
end

function M.shutdown(store, stopSize)
  stopSize()
  for _, handle in pairs(store.stopHandles) do
    if process.poll(handle) == nil then pcall(process.terminate, handle) end
  end
  store.stopHandles = {}
  local activeJob = store.activeJob
  if activeJob and activeJob.handle then
    process.abort(activeJob.handle)
    activeJob.handle, activeJob.state = nil, 'cancelled'
  end
end

return M
end

package.preload['phalk_language'] = function()
  local locales={
    english='en-US', brazilian='pt-BR', portuguese='pt-PT', french='fr-FR', german='de-DE',
    spanish='es-ES', latam='es-MX', italian='it-IT', russian='ru-RU', japanese='ja-JP',
    koreana='ko-KR', schinese='zh-CN', tchinese='zh-TW', polish='pl-PL', dutch='nl-NL',
    danish='da-DK', finnish='fi-FI', norwegian='nb-NO', swedish='sv-SE', turkish='tr-TR',
    czech='cs-CZ', hungarian='hu-HU', romanian='ro-RO', bulgarian='bg-BG', greek='el-GR',
    ukrainian='uk-UA', thai='th-TH', vietnamese='vi-VN', indonesian='id-ID', arabic='ar-SA'
  }
  return function(value)
    local name=type(value)=='string' and value:lower() or 'english'
    if not locales[name] then name='english' end
    return name,locales[name]
  end
end

package.preload['links'] = function()
local fs,utils,json=require('fs'),require('utils'),require('json')
local M={}
local function read(path)
  local raw=utils.read_file(path)
  if type(raw)~='string' or not raw:match('^%s*{') then return nil end
  local ok,data=pcall(json.decode,raw);if ok and type(data)=='table' then return data end
end
local function paths()
  local config=require('phalk_config')
  return config.dir,config.path('links.json')
end
local function valid_id(v,shortcut)
  local n=tonumber(v); if not n or n~=math.floor(n) then return nil end
  if shortcut and (n<2147483648 or n>=4294967296) then return nil end
  if not shortcut and (n<=0 or n>=2147483648) then return nil end
  return n
end
local function key(n) return string.format('%.0f',n) end
local function save(data)
  local dir,path=paths(); if not fs.is_directory(dir) then fs.create_directories(dir) end
  local tmp,bak=path..'.tmp',path..'.bak';local ok,err=utils.write_file(tmp,json.encode(data));if not ok then return nil,err end
  if fs.is_file(path) then
    if fs.is_file(bak) then os.remove(bak) end
    local moved,why=os.rename(path,bak);if not moved then os.remove(tmp);return nil,why end
  end
  local moved,why=os.rename(tmp,path)
  if not moved then if fs.is_file(bak) then os.rename(bak,path) end;os.remove(tmp);return nil,why end
  return true
end
function M.get()
  local _,path=paths();local stored=read(path)
  if fs.is_file(path) and (not stored or type(stored.links)~='table') then return {version=2,links={},error='The links file is invalid. Existing data was left intact.'} end
  if stored and type(stored.links)=='table' and tonumber(stored.version or 0)>=2 then return stored end
  local links=stored and type(stored.links)=='table' and stored.links or {}
  local data={version=2,links=links}
  if next(links) or stored then save(data) end
  return data
end
function M.library() return M.get() end
local function clean_media(items)
  if type(items)~='table' then return nil end
  local out={};for _,item in ipairs(items) do
    if type(item)=='table' then
      if type(item.image)=='string' and item.image:match('^[%w_%-]+$') then out[#out+1]={image=item.image,kind=item.kind}
      elseif type(item.video)=='string' and item.video:match('^[%w_%-]+$') then out[#out+1]={video=item.video,title=tostring(item.title or ''):sub(1,200)} end
    end
    if #out>=64 then break end
  end
  return out
end
function M.set(req)
  local shortcut=valid_id(req.appid,true);if not shortcut then return {error='Invalid shortcut'} end
  local data=M.library();if data.error then return {error=data.error} end;local id=key(shortcut)
  if req.remove==true then
    local prior=data.links[id]
    data.links[id]=nil
    if prior and (prior.dont_link or prior.dont_play_music) then
      data.links[id]={name='',overrides={},dont_link=prior.dont_link==true,dont_play_music=prior.dont_play_music==true}
    end
  else
    local native=valid_id(req.steam_appid,false)
    if req.steam_appid~=nil and tostring(req.steam_appid)~='' and not native then return {error='Enter a valid Steam AppID'} end
    local overrides={}; for _,field in ipairs({'name','description','developers','publishers','release_date'}) do
      local value=type(req.overrides)=='table' and req.overrides[field] or nil
      if type(value)=='string' then value=value:match('^%s*(.-)%s*$');if #value>3000 then return {error='Field is too long'} end;if value~='' then overrides[field]=value end end
    end
    if not native and not next(overrides) then return {error='Enter a Steam game or provide at least one override'} end
    local prior=data.links[id] or {};data.links[id]={steam_appid=native,name=tostring(req.name or ''):sub(1,300),overrides=overrides,igdb_id=tonumber(req.igdb_id) or prior.igdb_id,media=clean_media(req.media) or prior.media,dont_play_music=prior.dont_play_music==true,dont_link=prior.dont_link==true}
  end
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
-- Automatic matches must never replace a manually edited link.
function M.set_auto(req)
  local shortcut=valid_id(req.appid,true); local native=valid_id(req.steam_appid,false)
  if not shortcut or not native then return {error='Invalid AppID'} end
  local data=M.get(); if data.error then return {error=data.error} end
  local id=key(shortcut)
  local record=data.links[id]
  if type(record)=='table' and record.dont_link==true then return {ok=true,links=data.links} end
  if type(record)=='table' and record.steam_appid then return {ok=true,links=data.links} end
  record=type(record)=='table' and record or {overrides={}}
  record.steam_appid=native;record.automatic=true
  if not record.name or record.name=='' then record.name=tostring(req.name or ''):sub(1,300) end
  data.links[id]=record
  local ok,err=save(data);if not ok then return {error=tostring(err)} end
  return {ok=true,links=data.links}
end
function M.mark_steam_recheck(req)
  local shortcut=valid_id(req.appid,true);local game=tonumber(req.igdb_id)
  if not shortcut or not game or game<1 or game~=math.floor(game) or req.revision~='igdb-steam-once-2' then
    return {error='Invalid automatic Steam check'}
  end
  local data=M.get();if data.error then return {error=data.error} end
  local record=data.links[key(shortcut)]
  if type(record)~='table' or tonumber(record.igdb_id)~=game or record.steam_appid or record.dont_link then
    return {ok=true,links=data.links,skipped=true}
  end
  if record.steam_check_revision==req.revision then return {ok=true,links=data.links} end
  record.steam_check_revision=req.revision
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
function M.set_preferences(req)
  local shortcut=valid_id(req.appid,true);if not shortcut then return {error='Invalid shortcut'} end
  if type(req.dont_play_music)~='boolean' or type(req.dont_link)~='boolean' then return {error='Invalid game preferences'} end
  local data=M.get();if data.error then return {error=data.error} end
  local id=key(shortcut);local record=data.links[id] or {name='',overrides={}}
  record.dont_play_music=req.dont_play_music;record.dont_link=req.dont_link
  data.links[id]=record
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
local url_encode = require('phalk_config').encode
local function get(url)
  local ok,http=pcall(require,'http');if not ok or type(http.get)~='function' then return nil,'HTTP service unavailable' end
  local good,res=pcall(http.get,url,{timeout=8,user_agent='PhalkLocalAchievements',headers={['Accept']='application/json'}})
  if not good or type(res)~='table' or tonumber(res.status)~=200 or type(res.body)~='string' then return nil,'Could not query Steam' end
  if #res.body>4*1024*1024 or not res.body:match('^%s*{') then return nil,'Invalid Steam response' end
  local parsed,body=pcall(json.decode,res.body);if not parsed or type(body)~='table' then return nil,'Invalid Steam response' end
  return body
end
function M.search(term)
  term=tostring(term or ''):match('^%s*(.-)%s*$');if #term<2 or #term>200 then return {items={}} end
  local data,err=get('https://store.steampowered.com/api/storesearch/?term='..url_encode(term)..'&cc=br&l=brazilian')
  if not data then return {error=err} end
  local out={};for _,v in ipairs(type(data.items)=='table' and data.items or {}) do
    local id=valid_id(v.id,false);if id and type(v.name)=='string' and (not v.type or v.type=='app') then out[#out+1]={appid=id,name=v.name};if #out>=10 then break end end
  end
  return {items=out}
end
local detailsCache={}
function M.details(id,language)
  language=require("phalk_language")(language)
  id=valid_id(id,false);if not id then return {error='Invalid AppID'} end
  local cacheKey=language..':'..id
  if detailsCache[cacheKey] and os.time()-detailsCache[cacheKey].at<86400 then return detailsCache[cacheKey].data end
  local data,err=get('https://store.steampowered.com/api/appdetails?appids='..key(id)..'&cc=br&l='..language)
  if not data and language~='english' then return M.details(id,'english') end
  if not data then return {error=err} end
  local entry=data[key(id)];local d=type(entry)=='table' and entry.success and entry.data
  if language~='english' and (type(d)~='table' or not d.short_description or d.short_description=='') then
    local fallback=M.details(id,'english')
    if type(d)~='table' then return fallback end
    d.short_description=fallback.description
  end
  if type(d)~='table' then return {error='Game not found on Steam'} end
  local out={appid=id,type=d.type,name=d.name or '',description=d.short_description or '',developers=d.developers or {},publishers=d.publishers or {},release_date=type(d.release_date)=='table' and d.release_date.date or '',categories=d.categories or {}}
  if type(d.categories)=='table' or d.type=='game' then
    out.has_achievements=type(d.achievements)=='table' and (tonumber(d.achievements.total) or 0)>0 or false
    for _,category in ipairs(out.categories) do if tonumber(category.id)==22 then out.has_achievements=true;break end end
  end
  detailsCache[cacheKey]={at=os.time(),data=out};return out
end
return M

end
package.preload['igdb'] = function()
-- IGDB access using PhalkLibrary's own Twitch application credentials.
local json,utils=require('json'),require('utils')
local M={}
local token,expires,token_id,token_secret,auth_retry,failed_id,failed_secret
local cache={}
local encode = require('phalk_config').encode
local function credentials()
  local p=require('phalk_config').path('.env')
  local raw=utils.read_file(p);if type(raw)~='string' then return end
  local values={}
  for line in (raw..'\n'):gmatch('(.-)\r?\n') do
    local k,v=line:match('^%s*([%w_]+)%s*=%s*(.-)%s*$')
    if k then values[k:lower()]=(v:gsub('^"(.*)"$','%1'):gsub("^'(.*)'$",'%1')) end
  end
  if values.twitch_client_id and values.twitch_client_id~='' and values.twitch_client_secret and values.twitch_client_secret~='' then return values.twitch_client_id,values.twitch_client_secret end
end
local function post(url,body,headers)
  local ok,http=pcall(require,'http');if not ok then return nil end
  for _,name in ipairs({'request','post'}) do
    if type(http[name])=='function' then
      local good,res=pcall(http[name],url,{method='POST',data=body,headers=headers,timeout=12})
      if good and type(res)=='table' and tonumber(res.status) then return res end
    end
  end
end
local function decode(res)
  if not res or tonumber(res.status)~=200 or type(res.body)~='string' or #res.body>2*1024*1024 then return nil end
  local ok,data=pcall(json.decode,res.body);if ok and type(data)=='table' then return data end
end
local function auth()
  local id,secret=credentials();if not id then return nil,nil,'Set Twitch and IGDB credentials in millennium/config/PhalkLibrary/.env.' end
  if not token or token_id~=id or token_secret~=secret or os.time()>=(expires or 0) then
    if failed_id==id and failed_secret==secret and os.time()<(auth_retry or 0) then return nil,nil,'Falha ao autenticar no Twitch para acessar o IGDB.' end
    local body='client_id='..encode(id)..'&client_secret='..encode(secret)..'&grant_type=client_credentials'
    local data=decode(post('https://id.twitch.tv/oauth2/token',body,{['Content-Type']='application/x-www-form-urlencoded',['Accept']='application/json'}))
    if not data or type(data.access_token)~='string' then failed_id,failed_secret,auth_retry=id,secret,os.time()+300;return nil,nil,'Falha ao autenticar no Twitch para acessar o IGDB.' end
    failed_id,failed_secret,auth_retry=nil,nil,nil
    token=data.access_token;token_id,token_secret=id,secret;expires=os.time()+math.max(1,(tonumber(data.expires_in) or 3600)-300)
  end
  return id,token
end
-- Shared backend cache also covers callers outside the frontend and multiple windows.
local requestCache={}
local function igdb_request(endpoint,query,ttl,emptyTtl)
  local key=endpoint..'\0'..query;local now=os.time();local entry=requestCache[key]
  if entry and entry.data and now<entry.expires then return entry.data end
  if entry and now<(entry.retry or 0) then return nil end
  local id,access,err=auth();if not id then return nil,err end
  local data=decode(post('https://api.igdb.com/v4/'..endpoint,query,{['Client-ID']=id,['Authorization']='Bearer '..access,['Content-Type']='text/plain',['Accept']='application/json'}))
  if not data then
    requestCache[key]={data=entry and entry.data,expires=entry and entry.expires or 0,retry=now+300}
    return nil
  end
  requestCache[key]={data=data,expires=now+((#data==0 and emptyTtl) or ttl)}
  local count=0;for _ in pairs(requestCache) do count=count+1 end
  if count>256 then
    local oldestKey,oldest
    for k,v in pairs(requestCache) do if k~=key and (not oldest or v.expires<oldest) then oldestKey,oldest=k,v.expires end end
    if oldestKey then requestCache[oldestKey]=nil end
  end
  return data
end
local media_fields='cover.image_id,screenshots.image_id,screenshots.width,screenshots.height,artworks.image_id,artworks.width,artworks.height,videos.video_id,videos.name'
local function game_media(game)
  local media={}
  for _,kind in ipairs({'screenshots','artworks'}) do
    for _,image in ipairs(game[kind] or {}) do
      if type(image.image_id)=='string' and image.image_id:match('^[%w_%-]+$') then
        media[#media+1]={image=image.image_id,kind=kind=='artworks' and 'artwork' or 'screenshot',width=image.width,height=image.height}
      end
    end
  end
  for _,video in ipairs(game.videos or {}) do
    if type(video.video_id)=='string' and video.video_id:match('^[%w_%-]+$') then
      media[#media+1]={video=video.video_id,title=video.name}
    end
  end
  return media
end
function M.logos(game_id)
  local game = tonumber(game_id)
  if not game or game < 1 or game > 2147483647 or game % 1 ~= 0 then return {} end
  local query = 'fields image_id; where game = '..game..' & alpha_channel = true & animated = false; sort width desc; limit 4;'
  local data, err = igdb_request('logos', query, 7*86400, 86400)
  if not data then return {error=err or 'Could not retrieve IGDB logos.'} end
  local logos = {}
  for _, logo in ipairs(data) do
    if type(logo.image_id)=='string' and logo.image_id:match('^[%w_%-]+$') then
      logos[#logos+1] = logo.image_id
    end
  end
  return {logos=logos}
end

function M.media(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields url,'..media_fields..'; where id = '..string.format('%.0f',game)..'; limit 1;'
  local data,err=igdb_request('games',query,7*86400,86400)
  if not data then return {error=err or 'Could not retrieve IGDB media.'} end
  local match=data[1]
  if not match or tonumber(match.id)~=game then return {media={}} end
  return {media=game_media(match),url=match.url,cover=match.cover and match.cover.image_id}
end
function M.steam_appid(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields category,uid,url; where game = '..string.format('%.0f',game)..'; limit 100;'
  local data,err=igdb_request('external_games',query,30*86400,86400)
  if not data then return {error=err or 'Could not retrieve IGDB external game links.'} end
  local ids={}
  for _,entry in ipairs(data) do
    local id=type(entry.url)=='string' and entry.url:match('store%.steampowered%.com/app/(%d+)')
    if not id and tonumber(entry.category)==1 then id=entry.uid end
    id=tonumber(id)
    if id and id>0 and id<2147483648 then ids[id]=true end
  end
  local found
  for id in pairs(ids) do if found then return {error='IGDB has multiple Steam equivalents.'} end;found=id end
  return {appid=found}
end
function M.search(term)
  term=tostring(term or ''):match('^%s*(.-)%s*$');if #term<2 or #term>200 then return {error='Enter a game name.'} end
  local key=term:lower();if cache[key] and os.time()<cache[key].expires then return cache[key].result end
  local escaped=term:gsub('\\','\\\\'):gsub('"','\\"'):gsub('[%c]',' ')
  local query='search "'..escaped..'"; fields name,summary,first_release_date,follows,total_rating_count,hypes,'..media_fields..',involved_companies.company.name,involved_companies.developer,involved_companies.publisher; limit 50;'
  local data,err=igdb_request('games',query,7*86400,86400)
  if not data then return {error=err or 'Could not search IGDB.'} end
  local items={}
  for _,game in ipairs(data) do if tonumber(game.id) and type(game.name)=='string' then
    local dev,pub={},{}
    for _,entry in ipairs(type(game.involved_companies)=='table' and game.involved_companies or {}) do
      local name=type(entry.company)=='table' and entry.company.name
      if type(name)=='string' then if entry.developer then dev[#dev+1]=name end;if entry.publisher then pub[#pub+1]=name end end
    end
    local media=game_media(game)
    local date=tonumber(game.first_release_date)
    items[#items+1]={id=game.id,media=media,cover=game.cover and game.cover.image_id,name=game.name,follows=tonumber(game.follows) or 0,total_rating_count=tonumber(game.total_rating_count) or 0,hypes=tonumber(game.hypes) or 0,description=type(game.summary)=='string' and game.summary:sub(1,3000) or '',developers=table.concat(dev,', '),publishers=table.concat(pub,', '),release_date=date and date>0 and os.date('!%Y-%m-%d',date) or ''}
  end end
  local result={items=items};cache[key]={result=result,expires=os.time()+3600};return result
end
function M.events(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local query='fields name,description,start_time,end_time,live_stream_url,event_networks.url; where games = ('..string.format('%.0f',game)..'); sort start_time desc; limit 50;'
  local data,err=igdb_request('events',query,86400)
  if not data then return {error=err or 'Could not retrieve IGDB events.'} end
  local items={}
  for _,event in ipairs(data) do
    local time=tonumber(event.start_time)
    if tonumber(event.id) and type(event.name)=='string' and time and time>0 then
      local urls={}
      if type(event.live_stream_url)=='string' and event.live_stream_url:match('^https?://') then
        urls[#urls+1]=event.live_stream_url:sub(1,2000)
      end
      for _,network in ipairs(type(event.event_networks)=='table' and event.event_networks or {}) do
        if type(network)=='table' and type(network.url)=='string' and network.url:match('^https?://') then
          urls[#urls+1]=network.url:sub(1,2000)
        end
      end
      items[#items+1]={id=event.id,name=event.name:sub(1,300),description=type(event.description)=='string' and event.description:sub(1,3000) or '',time=time,url=urls[1] or '',urls=urls}
    end
  end
  return {items=items}
end
-- Summary ratings are aggregate snapshots, not individual user reviews.
function M.highlights(game_id)
  local game=tonumber(game_id)
  if not game or game<1 or game~=math.floor(game) or game>2147483647 then return {error='Invalid IGDB game ID.'} end
  local gamekey=string.format('%.0f',game)
  local details=igdb_request('games','fields url; where id = '..gamekey..';',86400)
  local awards,awardsErr=igdb_request('award_entries','fields winner,award_category.name,award_category.award_ceremony.event.name,award_category.award_ceremony.event.start_time,award_category.award_ceremony.event.live_stream_url; where game = '..gamekey..'; limit 100;',86400)
  if not awards then return {error=awardsErr or 'Could not retrieve IGDB awards.'} end
  local items={}
  local winners,latest={},0
  for _,entry in ipairs(awards) do
    local category=type(entry.award_category)=='table' and entry.award_category or {}
    local ceremony=type(category.award_ceremony)=='table' and category.award_ceremony or {}
    local event=type(ceremony.event)=='table' and ceremony.event or {}
    local time=tonumber(event.start_time)
    if entry.winner==true and tonumber(entry.id) and type(category.name)=='string' and category.name~='' and time and time>0 then
      local name=type(event.name)=='string' and event.name~='' and event.name or 'Award ceremony'
      winners[#winners+1]={time=time,text=category.name:sub(1,200)..' ('..name:sub(1,200)..')'}
      latest=math.max(latest,time)
    end
  end
  table.sort(winners,function(a,b) if a.time==b.time then return a.text<b.text end return a.time>b.time end)
  if #winners>0 then
    local lines={}
    for _,line in ipairs(winners) do lines[#lines+1]=line.text end
    local url=type(details)=='table' and type(details[1])=='table' and type(details[1].url)=='string' and details[1].url:match('^https?://') and details[1].url or ''
    items[#items+1]={id='highlights',name='Awards',description=table.concat(lines,' - '),time=latest,url=url}
  end
  return {items=items}
end
return M

end
local millennium = require('millennium')
local utils = require('utils')
local fs = require('fs')
local json = require('json')
local logger = require('logger')
local ok,err=pcall(require('phalk_config').initialize)
if not ok then logger.warn('Phalk Non-Steam Library configuration initialization failed: '..tostring(err)) end
local function log(message)
  require('phalk_config').log(message)
end

function GetSteamLinks() return json.encode(require('links').library()) end

local artworkFiles = {
  [0] = 'library_600x900.jpg',
  [1] = 'library_hero.jpg',
  [2] = 'logo.png',
  [3] = 'header.jpg'
}

local artworkJobs = {}
local artworkSequence = 0

local function startArtworkJob(executable, args, file)
  local config = require('phalk_config')
  config.ensure()
  artworkSequence = artworkSequence + 1
  local token = tostring(os.time()) .. '-' .. artworkSequence
  local path = config.path('artwork-' .. token .. '.tmp')
  local output = path..'.log'
  args[#args+1] = '--output'
  args[#args+1] = path
  local handle, err = require('phalk_process').spawn(executable, args, output)
  if not handle then
    os.remove(output)
    log('Artwork process: '..tostring(err))
    return '{}'
  end
  artworkJobs[token] = {handle=handle,path=path,file=file}
  return json.encode({token=token})
end

local function downloadArtwork(url, file)
  local curl = fs.join(os.getenv('SystemRoot') or 'C:\\Windows','System32','curl.exe')
  return startArtworkJob(curl, {
    '-q','--fail','--silent','--max-time','15','--max-filesize','10485760',url
  }, file)
end

function GetIgdbArtwork(image)
  if type(image) ~= 'string' or not image:match('^[%w_%-]+$') then return '{}' end
  return downloadArtwork('https://images.igdb.com/igdb/image/upload/t_original/'..image..'.jpg', 'igdb')
end

function GetSteamArtwork(payload)
  local request = json.decode(payload)
  local id, file = tonumber(request.appid), artworkFiles[tonumber(request.slot)]
  if not file or not id or id < 1 or id >= 2147483648 or id % 1 ~= 0 then return '{}' end
  local url = 'https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/' .. id .. '/' .. file
  return downloadArtwork(url, file)
end

local steamGridArtworkCache, steamGridGameCache = {}, {}
local steamGridJobs = {}
local steamGridProcesses = {}
local steamGridDeadlines = {}

local function cancelSteamGridJob(token)
  local job = steamGridJobs[token]
  if not job then return end
  local active = steamGridProcesses[job]
  if active then
    require('phalk_process').abort(active.handle)
    os.remove(active.path)
    steamGridProcesses[job] = nil
  end
  steamGridJobs[token] = nil
  steamGridDeadlines[token] = nil
end

local function expireSteamGridJobs()
  local now = os.time()
  for token, deadline in pairs(steamGridDeadlines) do
    if now >= deadline then
      cancelSteamGridJob(token)
    end
  end
end

function CancelSteamGridDB(token)
  cancelSteamGridJob(token)
  return '{}'
end

function ShutdownSteamGridDB()
  for token in pairs(steamGridJobs) do
    cancelSteamGridJob(token)
  end
end

local function resumeSteamGridJob(token, job)
  local ok, result = coroutine.resume(job)
  if not ok then
    cancelSteamGridJob(token)
    log('SteamGridDB job failed: ' .. tostring(result))
    return json.encode({error='SteamGridDB request failed'})
  end
  if coroutine.status(job) == 'dead' then
    steamGridJobs[token] = nil
    steamGridDeadlines[token] = nil
    return result or '{}'
  end
  return json.encode({pending=true, requestToken=token})
end

local function startSteamGridJob(callback, argument)
  expireSteamGridJobs()
  artworkSequence = artworkSequence + 1
  local token = 'sgdb-' .. os.time() .. '-' .. artworkSequence
  local job = coroutine.create(function() return callback(argument) end)
  steamGridJobs[token] = job
  steamGridDeadlines[token] = os.time() + 60
  return resumeSteamGridJob(token, job)
end

function PollSteamGridDB(token)
  expireSteamGridJobs()
  local job = steamGridJobs[token]
  if not job then return '{}' end
  return resumeSteamGridJob(token, job)
end
local function steamGridNormalize(value)
  value = tostring(value or ''):lower():gsub('%(tm%)', ' '):gsub('%(r%)', ' ')
  value = value:gsub('[^%w]+', ' '):gsub('%s+', ' ')
  return value:match('^%s*(.-)%s*$')
end

local function steamGridSimilarity(left, right)
  left, right = steamGridNormalize(left), steamGridNormalize(right)
  if left == '' or right == '' then return 0 end
  if left == right then return 1 end
  local previous = {}
  for j = 0, #right do previous[j] = j end
  for i = 1, #left do
    local current = {[0] = i}
    for j = 1, #right do
      current[j] = math.min(current[j - 1] + 1, previous[j] + 1,
        previous[j - 1] + (left:byte(i) == right:byte(j) and 0 or 1))
    end
    previous = current
  end
  local edit = 1 - previous[#right] / math.max(#left, #right)
  local leftWords, rightWords, common = {}, {}, 0
  for word in left:gmatch('%S+') do leftWords[word] = true end
  for word in right:gmatch('%S+') do rightWords[word] = true end
  for word in pairs(leftWords) do if rightWords[word] then common = common + 1 end end
  local count = 0
  for _ in pairs(leftWords) do count = count + 1 end
  for _ in pairs(rightWords) do count = count + 1 end
  local overlap = count > 0 and (2 * common / count) or 0
  return math.max(edit, overlap * 0.88)
end

local function steamGridRequest(method, url, body, referer)
  local config, process = require('phalk_config'), require('phalk_process')
  config.ensure()
  artworkSequence = artworkSequence + 1
  local path = config.path('sgdb-' .. os.time() .. '-' .. artworkSequence .. '.tmp')
  local curl = fs.join(os.getenv('SystemRoot') or 'C:\\Windows','System32','curl.exe')
  local args = {'-q','--fail','--silent','--max-time','8','--max-filesize','2097152',
    '--user-agent','PhalkLibrary','--referer',referer or 'https://www.steamgriddb.com/',
    '--header','Accept: application/json',url}
  if method == 'POST' then
    args[#args+1] = '--header'
    args[#args+1] = 'Content-Type: application/json'
    args[#args+1] = '--data-binary'
    args[#args+1] = body
  end
  local handle = process.spawn(curl, args, path)
  local success
  if handle then
    local job = coroutine.running()
    steamGridProcesses[job] = {handle=handle,path=path}
    repeat
      success = process.poll(handle)
      if success == nil then coroutine.yield() end
    until success ~= nil
    steamGridProcesses[job] = nil
  end
  local raw = success and require('phalk_store').readTail(path, 2097153)
  os.remove(path)
  if not raw or #raw > 2097152 or not raw:match('^%s*{.*}%s*$') then
    log('SteamGridDB ' .. method .. ' failed or returned invalid data')
    return nil
  end
  local parsed, data = pcall(json.decode, raw)
  return parsed and type(data) == 'table' and data or nil
end

local function steamGridAssets(gameId, assetType, dimension)
  local data = {
    styles = {'all'}, dimensions = {dimension}, type = {'static'}, order = 'score_desc',
    game_id = {gameId}, asset_type = assetType, page = 0, limit = 12,
  }
  local result = steamGridRequest('POST', 'https://www.steamgriddb.com/api/public/search/assets',
    json.encode(data), 'https://www.steamgriddb.com/search/' .. assetType .. 's')
  if result and result.success and type(result.data) == 'table' and type(result.data.assets) == 'table' then
    return result.data
  end
end

local function steamGridResolveGame(name, preferNewest, exactYear)
  local normalized = steamGridNormalize(name)
  if normalized == '' then return nil end
  local cacheKey = normalized .. (exactYear and ':year:' .. exactYear or preferNewest and ':newest' or ':unique')
  local cached = steamGridGameCache[cacheKey]
  if cached and os.time() - cached.at < 7 * 86400 then return cached.id end
  local encoded = require('phalk_config').encode(name)
  local result = steamGridRequest('GET', 'https://www.steamgriddb.com/api/public/search/autocomplete?term=' .. encoded)
  if not result or result.success ~= true or type(result.data) ~= 'table' then return nil, nil, true end
  local candidates, seen = {}, {}
  for _, game in ipairs(result.data) do
    if type(game) == 'table' and tonumber(game.id) and not seen[tonumber(game.id)] then
      seen[tonumber(game.id)] = true
      local score = steamGridSimilarity(name, game.name)
      local matches = score >= 0.95
      if exactYear then
        local released = tonumber(game.release_date)
        matches = score == 1 and released and released > 0 and released < 4294967296
          and os.date('!%Y', math.floor(released)) == exactYear
      end
      if matches then candidates[#candidates + 1] = {
        id = tonumber(game.id), name = game.name, score = score,
        released = tonumber(game.release_date) or 0, game = game,
      } end
    end
  end
  table.sort(candidates, function(a, b)
    if a.score ~= b.score then return a.score > b.score end
    if preferNewest and a.released ~= b.released then return a.released > b.released end
    local function flags(game)
      local steam, verified = 0, game.verified and 1 or 0
      for _, kind in ipairs(type(game.types) == 'table' and game.types or {}) do if kind == 'steam' then steam = 1 end end
      return steam, verified
    end
    local as, av = flags(a.game); local bs, bv = flags(b.game)
    if as ~= bs then return as > bs end
    return av > bv
  end)
  local selected
  if candidates[1] then
    local first, second = candidates[1], candidates[2]
    -- A unique exact title wins. Artwork may choose the newest exact duplicate.
    if not second or first.score > second.score or
        (preferNewest and first.score == 1 and second.score == 1) then
      selected = first
    elseif first.score == 1 then
      return nil, true
    end
  end
  if selected then
    steamGridGameCache[cacheKey] = {id = selected.id, at = os.time()}
    log('SteamGridDB match: ' .. selected.id)
  end
  return selected and selected.id
end

-- SteamGridDB can supply a candidate, but only Steam can confirm its type and title.
local function resolveSteamGridDBSteamAppId(term)
  if type(term) ~= 'string' or #term < 2 or #term > 200 then return '{}' end
  local gameId, ambiguous, failed = steamGridResolveGame(term)
  if failed then return json.encode({error='SteamGridDB search failed'}) end
  if ambiguous then return json.encode({ambiguous=true}) end
  if not gameId then return '{}' end
  local result = steamGridRequest('GET', 'https://www.steamgriddb.com/api/public/game/' .. gameId)
  if not result or result.success ~= true or type(result.data) ~= 'table' then
    return json.encode({error='SteamGridDB game details are unavailable'})
  end
  local data = result.data
  local platforms = type(data) == 'table' and data.platforms
  local steam = type(platforms) == 'table' and platforms.steam
  local id = type(steam) == 'table' and tonumber(steam.id)
  if not id or id < 1 or id >= 2147483648 or id % 1 ~= 0 then return '{}' end
  return json.encode({appid=id})
end

function GetSteamGridDBSteamAppId(term)
  return startSteamGridJob(resolveSteamGridDBSteamAppId, term)
end

local function resolveSteamGridDBArtwork(payload)
  local ok, request = pcall(json.decode, tostring(payload or ''))
  request = ok and type(request) == 'table' and request or nil
  local name = request and request.name
  local assetType = request and request.asset_type
  local dimension = request and request.dimension or 'all'
  if type(name) ~= 'string' or #name < 2 or #name > 200 then return '{}' end
  if not ({grid = true, hero = true, logo = true, icon = true})[assetType] then return '{}' end
  if dimension ~= 'all' and dimension ~= '600x900' and dimension ~= '920x430' then return '{}' end
  local cacheKey = steamGridNormalize(name) .. ':' .. assetType .. ':' .. dimension
  if request.unlinked == true then cacheKey = cacheKey .. ':unlinked' end
  local cached = steamGridArtworkCache[cacheKey]
  if cached and os.time() - cached.at < 7 * 86400 then return downloadArtwork(cached.url, 'steamgriddb-' .. assetType) end
  local gameId, ambiguous = steamGridResolveGame(name, request.unlinked ~= true)
  if not gameId and not ambiguous and request.unlinked == true then
    local title, year = name:match('^(.-)%s*%((%d%d%d%d)%)%s*$')
    if title and #title >= 2 then
      gameId, ambiguous = steamGridResolveGame(title, false, year)
      if not gameId and not ambiguous then return '{}' end
    end
  end
  if not gameId and not ambiguous and name ~= steamGridNormalize(name) then
    gameId, ambiguous = steamGridResolveGame(steamGridNormalize(name), request.unlinked ~= true)
  end
  if ambiguous then return json.encode({ambiguous=true}) end
  if not gameId then
    log('SteamGridDB: no unique match for ' .. name:gsub('[%c]', ' '))
    return '{}'
  end
  local page = steamGridAssets(gameId, assetType, dimension)
  local assets = page and page.assets
  if type(assets) ~= 'table' or #assets == 0 then
    log('SteamGridDB: no ' .. assetType .. ' assets for ' .. gameId .. ' (' .. dimension .. ')')
    return '{}'
  end
  table.sort(assets, function(a, b)
    local function rank(asset)
      if type(asset) ~= 'table' then return -1 end
      local mime = asset.mime == 'image/png' and 10000 or asset.mime == 'image/jpeg' and 9000 or 0
      return mime + (asset.style == 'official' and 1000 or 0) + math.min(1000, tonumber(asset.width) or 0)
    end
    return rank(a) > rank(b)
  end)
  for _, asset in ipairs(assets) do
    local url = type(asset) == 'table' and asset.url
    local validImage = type(url) == 'string' and url:match('^https://cdn2%.steamgriddb%.com/' .. assetType .. '/[%w%-_]+%.png$')
    if not validImage and type(url) == 'string' then
      validImage = url:match('^https://cdn2%.steamgriddb%.com/' .. assetType .. '/[%w%-_]+%.jpg$') or
        url:match('^https://cdn2%.steamgriddb%.com/' .. assetType .. '/[%w%-_]+%.jpeg$')
    end
    if validImage then
      steamGridArtworkCache[cacheKey] = {url = url, at = os.time()}
      return downloadArtwork(url, 'steamgriddb-' .. assetType)
    end
  end
  return '{}'
end

function GetSteamGridDBArtwork(payload)
  return startSteamGridJob(resolveSteamGridDBArtwork, payload)
end

function PollSteamArtwork(token)
  local job = artworkJobs[token]
  if not job then return '{}' end
  local success, code = require('phalk_process').poll(job.handle)
  if success == nil then return '{"pending":true}' end
  artworkJobs[token] = nil
  local input = success and io.open(job.path,'rb')
  local image = input and input:read(10485761)
  if input then input:close() end
  os.remove(job.path)
  os.remove(job.path..'.log')
  if not image or #image < 1024 or #image > 10485760 then
    log('Artwork failed: '..job.file..' curl='..tostring(code))
    return '{}'
  end
  local format = image:sub(1,8)=='\137PNG\r\n\26\n' and 'png' or 'jpg'
  local signature = format == 'png' and '\137PNG\r\n\26\n' or '\255\216\255'
  if image:sub(1,#signature) ~= signature then return '{}' end
  log('Artwork downloaded: '..job.file..' ('..#image..' bytes)')
  return json.encode({format=format, data=utils.base64_encode(image)})
end

function GetStoreShortcutIcons(account)
  if not require('phalk_config').validAccount(account) then return '{}' end
  local path = fs.join(millennium.steam_path(), 'userdata', account, 'config', 'shortcuts.vdf')
  local icons = {}
  for _, game in ipairs(require('shortcuts').parse(path) or {}) do
    local exe = (game.exe or ''):lower():gsub('"', ''):gsub('/', '\\')
    local icon = (game.icon or ''):lower():gsub('"', ''):gsub('/', '\\'):gsub(',%s*0$', '')
    local args = (game.launch_options or ''):lower()
    if game.appid >= 2147483648 and exe:match('\\conhost%.exe$') and (icon == '' or icon == exe)
        and args:match('^%s*%-%-headless%s') and args:match('%slaunch%s') then
      local provider = args:match('[/\\](%a+)%-launch%.ps1"')
      if provider == 'gog' or provider == 'epic' then
        icons[string.format('%.0f', game.appid)] = provider
      end
    end
  end
  return json.encode(icons)
end

function ShortcutArtworkMask(payload)
  local request = json.decode(payload)
  local account, id = tostring(request.account), tostring(request.appid)
  if not account:match('^%d+$') or not id:match('^%d+$') then return '{}' end
  local grid = fs.join(millennium.steam_path(), 'userdata', account, 'config', 'grid')
  local mask = 0
  if fs.is_directory(grid) then
    local entries = fs.list(grid)
    if type(entries) ~= 'table' then return '{}' end
    local names = {}
    for _, entry in ipairs(entries) do
      if type(entry.name)=='string' then names[entry.name:lower()] = true end
    end
    for index, suffix in ipairs({'p','_hero','_logo',''}) do
      local base = id..suffix
      if names[base..'.jpg'] or names[base..'.png'] or names[base..'.jpeg'] or
         names[base..'.webp'] or names[base..'.gif'] or names[base..'.avif'] then
        mask = mask + 2^(index-1)
      end
    end
  end
  return json.encode({mask=mask})
end

function ReportArtwork(message)
  log('Artwork: '..tostring(message):sub(1,500))
  return '{}'
end

function SetSteamLink(payload)
  if type(payload)~='string' or not payload:match('^%s*{') then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set(data))
end
function SetAutomaticSteamLink(payload)
  if type(payload)~='string' or #payload>4096 then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set_auto(data))
end
function MarkAutomaticSteamLinkCheck(payload)
  if type(payload)~='string' or #payload>4096 then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').mark_steam_recheck(data))
end
function SetShortcutPreferences(payload)
  if type(payload)~='string' or #payload>4096 then return '{}' end
  local ok,data=pcall(json.decode,payload);if not ok or type(data)~='table' then return '{}' end
  return json.encode(require('links').set_preferences(data))
end
local steamAchievementSchemas={}
local function steamSchema(appid,language)
  local cacheKey=language..':'..tostring(appid)
  local native=tonumber(appid)
  if not native or native~=math.floor(native) or native<=0 or native>=2147483648 then return '{"error":"Invalid Steam AppID."}' end
  local cached=steamAchievementSchemas[cacheKey]
  if cached and os.time()-cached.at<86400 then return cached.value end
  local ok,http=pcall(require,'http')
  if not ok or type(http.get)~='function' then return '{"error":"Steam community HTTP service is unavailable."}' end
  local good,response=pcall(http.get,'https://steamcommunity.com/stats/'..string.format('%.0f',native)..'/achievements/?l='..language,{timeout=12,user_agent='PhalkLibrary',headers={Accept='text/html'}})
  if not good or type(response)~='table' or tonumber(response.status)~=200 or type(response.body)~='string' or #response.body>8*1024*1024 then
    return '{"error":"Could not download the public Steam achievement schema."}'
  end
  local marker=response.body:find('id="valve-ssr-data"',1,true)
  local start=marker and response.body:find('>',marker,true)
  local finish=start and response.body:find('</script>',start+1,true)
  if not finish then return '{"error":"Steam community did not return its achievement data."}' end
  local parsed,initial=pcall(json.decode,response.body:sub(start+1,finish-1))
  local queryData=parsed and type(initial)=='table' and initial.renderContext and initial.renderContext.queryData
  local decoded,queries=false,nil
  if type(queryData)=='string' then decoded,queries=pcall(json.decode,queryData) end
  if not decoded or type(queries)~='table' or type(queries.queries)~='table' then return '{"error":"Steam achievement data could not be decoded."}' end
  for _,query in ipairs(queries.queries) do
    local key=query.queryKey;local data=query.state and query.state.data
    if type(key)=='table' and key[1]=='achievements' and tonumber(key[2])==native and (key[3]=='schema_v2' or key[3]=='schema') and type(data)=='table' and type(data.groups)=='table' then
      data.appid=native
      local value=json.encode(data);steamAchievementSchemas[cacheKey]={at=os.time(),value=value};return value
    end
  end
  return '{"error":"Steam did not publish an achievement schema for this game."}'
end
function GetSteamAchievementSchema(appid,language)
  language=require('phalk_language')(language)
  local value=steamSchema(appid,language)
  if language~='english' and value:match('^{"error":') then return steamSchema(appid,'english') end
  return value
end
function SearchSteamGames(term) return json.encode(require('links').search(term)) end
function SteamGameDetails(appid,language) return json.encode(require('links').details(appid,language)) end
function SearchIgdbGames(term) local result=require('igdb').search(term);if result.error then log('IGDB: '..result.error) end;return json.encode(result) end
function GetIgdbSteamAppId(game_id) return json.encode(require('igdb').steam_appid(game_id)) end
function GetIgdbLogos(game_id) return json.encode(require('igdb').logos(game_id)) end
function GetIgdbMedia(game_id) return json.encode(require('igdb').media(game_id)) end
function GetIgdbEvents(game_id) local result=require('igdb').events(game_id);if result.error then log('IGDB events: '..result.error) end;return json.encode(result) end
function GetIgdbHighlights(game_id) local result=require('igdb').highlights(game_id);if result.error then log('IGDB highlights: '..result.error) end;return json.encode(result) end


function LogOffWindows()
  if package.config:sub(1, 1) ~= '\\' then return json.encode({error='Available only on Windows'}) end
  local ok = os.execute('shutdown.exe /l')
  return json.encode({ok=ok==true or ok==0})
end

-- BEGIN FRONTEND
local frontend = [==========[
const pluginName = 'PhalkNonSteamLibrary';
(window.PLUGIN_LIST ||= {})[pluginName] ||= {};
const PluginEntryPointMain = () => ({default: function start() {
  window.PhalkNonSteamLibrary?.onDismount?.();
  let stopped = false, scanTimer, nativeTimer, busy = false, account, webpack;
  const globalToastState=window.__PhalkGlobalToasts ||= {items:new Map(),node:null,doc:null};
  function renderGlobalToasts(){
    const mode=window.SteamUIStore?.MainInstanceUIMode;
    const popupName=mode===4?'SP BPM_uid0':mode===7?'SP Desktop_uid0':null;
    const surface=popupName&&window.g_PopupManager?.GetExistingPopup?.(popupName)?.window;
    if(!surface||surface.closed){globalToastState.node?.remove();globalToastState.node=null;globalToastState.doc=null;return;}
    const doc=surface.document;
    if(!globalToastState.node||globalToastState.doc!==doc||!globalToastState.node.isConnected){
      globalToastState.node?.remove();const node=doc.createElement('div');
      node.style.cssText='position:fixed;right:16px;bottom:16px;z-index:2147483647;background:#1b2838;color:white;padding:10px 14px;border-radius:8px;font:14px sans-serif;box-shadow:0 3px 10px #0008;pointer-events:none;white-space:pre-line;max-width:420px;max-height:40vh;overflow:hidden';
      doc.body.append(node);globalToastState.node=node;globalToastState.doc=doc;
    }
    globalToastState.node.textContent=[...new Set([...globalToastState.items.values()].map(item=>item.message).filter(Boolean))].join('\n');
    globalToastState.node.hidden=!globalToastState.node.textContent;
  }
  function showGlobalToast(id,message,options={}){
    id=String(id||'default');const old=globalToastState.items.get(id);if(old?.timer)clearTimeout(old.timer);
    if(!message){globalToastState.items.delete(id);renderGlobalToasts();return;}
    const item={message:String(message),timer:null};const duration=Number(options.duration)||0;
    if(duration>0)item.timer=setTimeout(()=>{if(globalToastState.items.get(id)===item){globalToastState.items.delete(id);renderGlobalToasts();}},duration);
    globalToastState.items.set(id,item);renderGlobalToasts();
  }
  window.PhalkGlobalToast={show:showGlobalToast,clear:id=>showGlobalToast(id,'')};
  let clientScanAt=0, linkTimer, currentLink, linkBusy=false;
  let panelTimer, lastSelection, linksReady=false, priorityPending=false;
  const autoInflight=new Map(), metadataInflight=new Map(), mediaInflight=new Map(), mediaRetry=new Map();
  const cachedLinksKey='PhalkLocalAchievements.links.v3';
  const itemsOf=result=>Array.isArray(result?.items)?result.items:Object.values(result?.items || {});
  function matchIgdb(result,name){
    const wanted=titleKey(name);
    return wanted?itemsOf(result).filter(game=>titleKey(game.name)===wanted):[];
  }
  function rankIgdbPopularity(a,b){
    const popularity=game=>Number(game?.popularity)||0;
    const follows=game=>Number(game?.follows)||0;
    const hypes=game=>Number(game?.hypes)||0;
    const ratings=game=>Number(game?.total_rating_count)||Number(game?.rating_count)||0;
    const dateA=String(a.release_date||''),dateB=String(b.release_date||'');
    return popularity(b)-popularity(a)||follows(b)-follows(a)||hypes(b)-hypes(a)||
      ratings(b)-ratings(a)||dateB.localeCompare(dateA)||Number(a.id)-Number(b.id);
  }
  function isIgdbMainGame(game){
    const category=game?.category??game?.category_id;
    if(category!==undefined&&category!==null){
      const categoryValue=typeof category==='object'?category.id??category.name:category;
      if(typeof categoryValue==='string'&&!/^\d+$/.test(categoryValue))return ['game','main_game','main game'].includes(categoryValue.toLowerCase());
      return Number(categoryValue)===0;
    }
    const name=String(game?.name||'');
    return !/(?:\bDLC\b|\bexpansion\b|\bsoundtrack\b|\bOST\b|\bseason pass\b|\bbundle\b|\bpack\b|\badd[- ]?on\b|\bcostume\b|\bskin\b|\bartbook\b|\bupgrade\b|\bbonus content\b|\bcharacter\s+stand\b|\bbanner\b|\blaunch celebration\b|\bswimsuit\b|\bheadgear\b|\bglasses\b|\baccessor(?:y|ies)\b|\bcosmetic\b|\buniform\b|\boutfit\b|\bsteelbook\b|\bcollector'?s edition\b|\bdigital deluxe\b|\bcontent pack\b|\bitem set\b|\bset\b)/i.test(name);
  }
  const gallery = new Map(), restoredRows=new Set(), igdbSearchInflight=new Map();
  const cacheDay=86400000, rowPrefix='PhalkLocalAchievements.rows.v3.', igdbPrefix='PhalkLocalAchievements.igdb.v2.';
  // One-time reset requested by the user; leave saved links and other caches intact.
  try{
    const marker='PhalkLocalAchievements.igdb.reset.20261215';
    if(!localStorage.getItem(marker)){
      const keys=[];for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(key?.startsWith('PhalkLocalAchievements.igdb.'))keys.push(key);}
      for(const key of keys)localStorage.removeItem(key);
      localStorage.setItem(marker,'1');
    }
  }catch(e){console.warn('[PhalkLocalAchievements] IGDB cache reset failed',e);}

  function cacheRead(key){try{return JSON.parse(localStorage.getItem(key)||'null');}catch{return null;}}
  function createLibraryCache(provider,accountId){
    const paths=new Map(),titles=new Map();
    let owner='',ready=false,revision=0;
    const key=()=> 'PhalkNonSteamLibrary.library.v1.'+provider+'.'+owner;
    function restore(){
      const user=accountId();
      if(user===owner)return false;
      owner=user;
      revision++;
      paths.clear();
      titles.clear();
      ready=false;
      if(!owner)return true;
      const saved=cacheRead(key());
      if(!saved?.paths||typeof saved.paths!=='object'||Array.isArray(saved.paths))return true;
      const entries=Object.entries(saved.paths);
      if(entries.some(([,path])=>typeof path!=='string'||!path))return true;
      for(const [name,path] of entries)paths.set(name,path);
      for(const [name,title] of Object.entries(saved.titles||{})){
        if(typeof title==='string'&&title)titles.set(name,title);
      }
      ready=true;
      return true;
    }
    function persist(){
      if(!owner||owner!==accountId()||!ready)return;
      const value={paths:Object.fromEntries(paths),titles:Object.fromEntries(titles)};
      try{
        const raw=JSON.stringify(value);
        if(localStorage.getItem(key())!==raw)localStorage.setItem(key(),raw);
      }catch{}
    }
    function replace(snapshot,games){
      if(!snapshot||typeof snapshot!=='object'||(Array.isArray(snapshot)&&snapshot.length))return false;
      const entries=Object.entries(snapshot);
      if(entries.some(([,path])=>typeof path!=='string'||!path))return false;
      paths.clear();
      for(const [name,path] of entries)paths.set(name,path);
      for(const game of games){
        if(game.title&&game.title!==game.app_name)titles.set(game.app_name,game.title);
        const path=paths.get(game.app_name)||'';
        if(path!==game.install_path)game.update_available=false;
        game.install_path=path;
        game.installed=!!path;
      }
      ready=true;
      revision++;
      persist();
      return true;
    }
    function update(name,path){
      if(path)paths.set(name,path);
      else paths.delete(name);
      revision++;
      persist();
    }
    restore();
    function autoAddDelay(interval){
      const last=cacheRead('PhalkNonSteamLibrary.autoAddCheck.v1.'+provider+'.'+owner);
      const elapsed=Date.now()-last;
      return elapsed>=0&&elapsed<interval?interval-elapsed:0;
    }
    function markAutoAdd(){
      if(owner&&owner===accountId())cacheWrite('PhalkNonSteamLibrary.autoAddCheck.v1.'+provider+'.'+owner,Date.now());
    }
    function hydrateSteam(appIds,refresh){
      let timer,attempts=0;
      function apply(){
        refresh();
        const store=window.appStore;
        if(++attempts>=60||!appIds.size)return;
        if(store?.m_bIsInitialized===true&&window.collectionStore)return;
        const incomplete=[...appIds.values()].some(id=>!store?.GetAppOverviewByAppID?.(id)?.local_per_client_data);
        if(incomplete||!window.collectionStore)timer=setTimeout(apply,250);
      }
      apply();
      return ()=>clearTimeout(timer);
    }
    function sizeSource(game){
      if(owner&&game?.installed===false)return provider+'.'+owner+'.'+game.app_name;
    }
    return {restore,replace,update,paths,titles,autoAddDelay,markAutoAdd,hydrateSteam,sizeSource,
      get ready(){return ready;},get revision(){return revision;}};
  }
  const storeIconUrls=/* @STORE_ICONS@ */ {};
  const storeIconProviders=new Map(), customShortcutIcons=new Set();
  let iconOwner, restoreIconObserver;
  function setStoreShortcutIcon(id,provider){
    id=Number(id)>>>0;
    if(provider)storeIconProviders.set(id,provider);
    else{
      storeIconProviders.delete(id);
      customShortcutIcons.delete(id);
    }
  }
  function storeShortcutIcon(app){
    const id=Number(app?.appid)>>>0;
    if(!isShortcutApp(app)||app.icon_hash||customShortcutIcons.has(id)||iconOwner!==currentSteamAccount())return;
    return storeIconUrls[storeIconProviders.get(id)];
  }
  function loadStoreShortcutIcons(){
    const user=currentSteamAccount();
    if(!user||user===iconOwner||typeof window.appStore?.GetIconURLForApp!=='function')return;
    iconOwner=user;
    storeIconProviders.clear();
    customShortcutIcons.clear();
    rpc('GetStoreShortcutIcons',{account:user}).then(icons=>{
      if(stopped||user!==iconOwner||user!==currentSteamAccount())return;
      const changed=[];
      const store=window.appStore;
      for(const [key,provider] of Object.entries(icons||{})){
        const id=Number(key)>>>0;
        if(!storeIconUrls[provider]||customShortcutIcons.has(id))continue;
        setStoreShortcutIcon(id,provider);
        const app=store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
        if(app)changed.push(app);
      }
      if(changed.length)window.collectionStore?.OnAppOverviewChange?.(changed,[]);
    }).catch(error=>{if(iconOwner===user)iconOwner=undefined;log('Store icons',error);});
  }
  function observeShortcutIcons(){
    const apps=window.SteamClient?.Apps;
    const api=window.MILLENNIUM_API;
    if(restoreIconObserver||typeof apps?.SetShortcutIcon!=='function'||!api?.beforePatch)return;
    const undo=api.beforePatch(apps,'SetShortcutIcon',([id,path])=>{
      id=Number(id)>>>0;
      if(path)customShortcutIcons.add(id);
      else customShortcutIcons.delete(id);
    });
    restoreIconObserver=()=>{undo?.();restoreIconObserver=undefined;};
  }
  function cacheWrite(key,value){
    let raw;try{raw=JSON.stringify(value);localStorage.setItem(key,raw);return true;}catch(e){if(e?.name!=='QuotaExceededError'&&e?.code!==22)return false;}
    if(!raw||!(key.startsWith(rowPrefix)||key.startsWith(igdbPrefix)))return false;
    try{
      const candidates=[];
      for(let i=0;i<localStorage.length;i++){const k=localStorage.key(i);if(k&&k!==key&&(k.startsWith(rowPrefix)||k.startsWith(igdbPrefix)))candidates.push([k,Number(cacheRead(k)?.at)||0]);}
      candidates.sort((a,b)=>a[1]-b[1]);
      for(const [k] of candidates){localStorage.removeItem(k);try{localStorage.setItem(key,raw);return true;}catch{}}
    }catch{}
    return false;
  }
  function searchIgdb(term){
    const key=igdbPrefix+'search.popularity.v1.'+encodeURIComponent(matchName(term)),old=cacheRead(key);
    if(old&&Date.now()-old.at<(itemsOf(old.value).length?7*cacheDay:cacheDay))return Promise.resolve(old.value);
    if(igdbSearchInflight.has(key))return igdbSearchInflight.get(key);
    const task=Promise.resolve().then(()=>rpc('SearchIgdbGames',{term})).then(value=>{
      if(value&&!value.error&&value.items&&typeof value.items==='object'){cacheWrite(key,{at:Date.now(),value});return value;}
      return old?.value||value;
    }).finally(()=>{if(igdbSearchInflight.get(key)===task)igdbSearchInflight.delete(key);});
    igdbSearchInflight.set(key,task);return task;
  }
  const scanDue=new Map(), schemaCache=new Map(), iconCache=new Map(), activityAttempted=new Set();
  const officialIcons=new Map(), officialInflight=new Map(), officialRetry=new Map();
  let officialSchemaModule;
  const officialCachePrefix='PhalkLocalAchievements.officialIcons.v1.';
  const templateCachePrefix='PhalkLocalAchievements.steamTemplates.v2.';
  let selectedScan;
  const releaseTime=value=>Date.parse(/^\d{4}-\d{2}-\d{2}$/.test(value||'')?value+'T12:00:00':value||'');
  let runningTimer, toastStore;
  const runningSessions=new Map();
  // @CLOUD_SAVES@
  const rows = new Map(), clients = new Set(), subscriptions = new Map(), pinned = new Map();
  let steamLinks={};try{steamLinks=JSON.parse(localStorage.getItem(cachedLinksKey)||'{}')||{};}catch{} const metadata=new Map(), metadataOriginal=new Map(), metadataRetry=new Map();
  let activityDispose,publishNativeActivity;
  const log = (...args) => console.info('[PhalkLocalAchievements]', ...args);
  // Keep the same queue across desktop/Big Picture transitions and plugin reloads.
  const backendQueue=window.__BigPictureGameMusicBackendQueue ||= {tail:Promise.resolve()};
  const disconnectedMessage='Phalk backend disconnected. Restart Steam to reconnect.';
  function callBackend(client,method,args,stillRelevant){
    const task=backendQueue.tail.then(async()=>{
      if(stopped||stillRelevant&&!stillRelevant())throw Error('Superseded request');
      if(backendQueue.retryAfter>Date.now())throw Error(disconnectedMessage);
      client=client||window.Millennium||window.MILLENNIUM_API?.Millennium;
      if(!client?.callServerMethod)throw Error('Millennium backend is starting.');
      try{
        const result=await client.callServerMethod(pluginName,method,args);
        backendQueue.retryAfter=0;
        return result;
      }catch(error){
        if(!/child disconnected|failed to send RPC to child/i.test(String(error)))throw error;
        backendQueue.retryAfter=Date.now()+5000;
        log('Backend disconnected',method,error);
        throw Error(disconnectedMessage);
      }
    });
    backendQueue.tail=task.catch(()=>{});
    return task;
  }
  const rpc = (method, args = {}) => {
    if(['ScanLocal','DiscoverAchievementSources','SteamGameDetails','GetSteamAchievementSchema'].includes(method)){
      if(!installLanguage)return languageReady.then(()=>rpc(method,args));
      args=args.payload?{payload:JSON.stringify({...JSON.parse(args.payload),language:installLanguage})}:{...args,language:installLanguage};
    }
    const api = typeof Millennium !== 'undefined' ? Millennium : (window.Millennium || window.MILLENNIUM_API?.Millennium);
    return callBackend(api,method,args).then(value => {
      if (value && typeof value === 'object' && 'returnValue' in value) value = value.returnValue;
      if (typeof value === 'string') { try { value = JSON.parse(value); if (typeof value === 'string') value = JSON.parse(value); } catch {} }
      if(method==='GetSteamGridDBSteamAppId'||method==='GetSteamGridDBArtwork'){
        if(value?.pending&&value?.requestToken)return pollSteamGridDB(value.requestToken);
      }
      return value;
    });
  };

  async function pollSteamGridDB(token){
    const deadline=Date.now()+45000;
    let completed=false;
    try{
      while(!stopped&&Date.now()<deadline){
        await new Promise(resolve=>setTimeout(resolve,250));
        if(stopped)break;
        const result=await rpc('PollSteamGridDB',{token});
        if(!result?.pending){
          completed=true;
          return result;
        }
      }
      return {error:'SteamGridDB request timed out.'};
    }finally{
      if(!completed){
        const client=typeof Millennium!=='undefined'?Millennium:(window.Millennium||window.MILLENNIUM_API?.Millennium);
        try{
          await client?.callServerMethod(pluginName,'CancelSteamGridDB',{token});
        }catch(error){log('SteamGridDB cancellation',error);}
      }
    }
  }
  const shortcutClassificationPatches=new Map();
  const shortcutNativeMethods=new Map(), shortcutIdentityDepth=new WeakMap();
  const isShortcutApp=app=>(Number(app?.appid)>>>0)>=0x80000000;
  // These synchronous Steam methods require the real shortcut identity for
  // launching and icon loading. Keep the exception scoped to the exact app.
  function preserveShortcutMethod(target,key,selectApp,resolve) {
    let owner=target;
    while (owner && !Object.hasOwn(owner,key)) owner=Object.getPrototypeOf(owner);
    if (!owner || shortcutNativeMethods.get(owner)?.has(key)) return;
    const descriptor=Object.getOwnPropertyDescriptor(owner,key),original=descriptor?.value;
    if (typeof original!=='function' || (!descriptor.writable && !descriptor.configurable)) return;
    function nativeShortcutMethod(...args) {
      const app=selectApp(this,args);
      if (!isShortcutApp(app)) return original.apply(this,args);
      const depth=shortcutIdentityDepth.get(app)||0;
      shortcutIdentityDepth.set(app,depth+1);
      try {
        return resolve?.(app) || original.apply(this,args);
      }
      finally {
        if (depth) shortcutIdentityDepth.set(app,depth);
        else shortcutIdentityDepth.delete(app);
      }
    }
    Object.defineProperty(owner,key,{...descriptor,value:nativeShortcutMethod});
    if (!shortcutNativeMethods.has(owner)) shortcutNativeMethods.set(owner,new Map());
    shortcutNativeMethods.get(owner).set(key,()=>{
      if (owner[key]===nativeShortcutMethod) Object.defineProperty(owner,key,descriptor);
    });
  }
  function customArtworkMask(overview) {
    // Steam stores JPG slots in bits 0–3 and PNG slots in bits 4–7.
    const flags = Number(overview?.custom_images_found);
    return (flags | (flags >>> 4)) & 15;
  }

  let restoreShortcutLogo;
  const logoPositions=new Map();
  const pendingLogoRefresh=new Set();
  function refreshFocusedLogo(id){
    if(stopped||viewedApp()!==id||pendingLogoRefresh.has(id))return;
    pendingLogoRefresh.add(id);
    queueMicrotask(()=>{
      pendingLogoRefresh.delete(id);
      if(stopped||viewedApp()!==id)return;
      for(const fiber of steamDataFibers()){
        const header=fiber.stateNode;
        if(typeof header?.FetchCustomLogoPosition!=='function'||typeof header.forceUpdate!=='function'||
            (Number(header.props?.overview?.appid)>>>0)!==id||header.state?.bEditMode)continue;
        header.forceUpdate();
      }
    });
  }
  function linkedLogoPosition(store,overview){
    const id=Number(overview.appid)>>>0,native=Number(linked(id)?.steam_appid);
    if(!native||store.GetCustomLogoPosition?.(overview))return;
    if(logoPositions.has(native))return logoPositions.get(native);
    const key='PhalkNonSteamLibrary.logoPosition.v2.'+native;
    const saved=cacheRead(key);
    if(saved&&Date.now()-saved.at<7*86400000){
      logoPositions.set(native,saved.position);
      return saved.position;
    }
    function remember(details){
      const position=details?.libraryAssets?.logoPosition;
      const valid=position&&['UpperLeft','UpperCenter','CenterCenter','BottomLeft','BottomCenter'].includes(position.pinnedPosition)&&
        [position.nWidthPct,position.nHeightPct].every(value=>value>0&&value<=100);
      const result=valid?{...position}:undefined;
      logoPositions.set(native,result);
      if(details)cacheWrite(key,{at:Date.now(),position:result});
      return result;
    }
    const details=store.GetAppDetails?.(native);
    if(details)return remember(details);
    if(viewedApp()===id&&store.RequestAppDetails){
      logoPositions.set(native,undefined);
      Promise.resolve(store.RequestAppDetails(native)).then(data=>{
        if(!stopped&&remember(data)&&Number(linked(id)?.steam_appid)===native)
          refreshFocusedLogo(id);
      }).catch(error=>log('Steam logo position',error));
    }
  }
  function installShortcutLogoPosition() {
    const store = window.appDetailsStore;
    const original = store?.GetLogoImages;
    if (typeof original !== 'function' || restoreShortcutLogo) return;
    function getLogoImages(overview, ...args) {
      const images = original.call(this, overview, ...args);
      // Steam uses undefined for default positioning and null to hide the logo.
      // Our shortcut classification bypasses its conversion from null to undefined.
      if (isShortcutApp(overview) && images?.logoPosition == null &&
          images.rgLogoImages?.length && (customArtworkMask(overview) & 4)) {
        return {...images, logoPosition: linkedLogoPosition(store,overview)};
      }
      return images;
    }
    store.GetLogoImages = getLogoImages;
    restoreShortcutLogo = () => {
      if (store.GetLogoImages === getLogoImages) store.GetLogoImages = original;
      restoreShortcutLogo = undefined;
    };
  }
  function restoreShortcutClassification() {
    restoreShortcutLogo?.();
    restoreIconObserver?.();
    for (const undo of shortcutClassificationPatches.values()) undo();
    shortcutClassificationPatches.clear();
    for (const methods of shortcutNativeMethods.values()) for (const undo of methods.values()) undo();
    shortcutNativeMethods.clear();
  }
  function installShortcutClassification(app) {
    if (!app) return;
    preserveShortcutMethod(app,'GetGameID',self=>self);
    preserveShortcutMethod(app,'GetPreservedState',self=>self);
    let owner=app;
    while (owner && !Object.hasOwn(owner,'BIsModOrShortcut')) owner=Object.getPrototypeOf(owner);
    if (!owner || shortcutClassificationPatches.has(owner)) return;
    const descriptor=Object.getOwnPropertyDescriptor(owner,'BIsModOrShortcut');
    const original=descriptor?.value;
    if (typeof original!=='function' || (!descriptor.writable && !descriptor.configurable)) return;
    function classify(...args) {
      if (isShortcutApp(this) && !shortcutIdentityDepth.has(this)) return false;
      return original.apply(this,args);
    }
    Object.defineProperty(owner,'BIsModOrShortcut',{...descriptor,value:classify});
    shortcutClassificationPatches.set(owner,()=>{
      if (owner.BIsModOrShortcut===classify) Object.defineProperty(owner,'BIsModOrShortcut',descriptor);
    });
  }
  function classifyLibraryShortcuts(apps) {
    installShortcutLogoPosition();
    preserveShortcutMethod(window.appStore,'GetIconURLForApp',(_self,args)=>args[0],storeShortcutIcon);
    observeShortcutIcons();
    loadStoreShortcutIcons();
    if (!apps?.values) return;
    for (const app of apps.values()) {
      if (isShortcutApp(app)) installShortcutClassification(app);
    }
  }
  // @HOME_PLAYTIME@
  function acceptLinks(value){if(!value||typeof value!=='object')return;let changed=false;for(const id of new Set([...Object.keys(steamLinks),...Object.keys(value)])){if(JSON.stringify(steamLinks[id])!==JSON.stringify(value[id])){changed=true;restoreMetadata(Number(id));metadata.delete(Number(id));metadataRetry.delete(Number(id));}}steamLinks=value;for(const [id,row] of rows){if(row.source==='ra-template'&&(row.steamApp||0)!==officialApp(id))unpublishManualRow(id);}cacheWrite(cachedLinksKey,value);refreshOfficialIcons();if(linksReady){syncSelectedController(viewedApp());scheduleControllerSync();}if(changed)refreshFriendsGameplayInfo();const id=Number(viewedApp())>>>0;if(changed&&id>=0x80000000&&linked(id)?.steam_appid){scanDue.delete(String(id));scan(true);}}
  async function loadLinks(){const state=await rpc('GetSteamLinks');if(state?.error)throw Error(state.error);acceptLinks(state?.links);return steamLinks;}
  function publishLibraryData(){publishNativeActivity?.(viewedApp());}
  function mediaKey(link){return igdbPrefix+'media.native.'+encodeURIComponent(String(link.igdb_id||matchName(link.overrides?.name||link.name)));}
  function getMedia(id){const link=linked(id);if(!link||link.steam_appid)return [];if(Array.isArray(link.media)&&link.media.length)return link.media;const key=mediaKey(link);if(!gallery.has(key))gallery.set(key,cacheRead(key)||null);return gallery.get(key)?.value||[];}
  async function fetchMedia(id,link){
    if(!link||link.steam_appid)return;
    const key=mediaKey(link),old=gallery.get(key)||cacheRead(key);
    if(old&&Date.now()-old.at<7*cacheDay&&(!link.igdb_id||old.urlChecked))return;
    if(!link.igdb_id&&Array.isArray(link.media)&&link.media.length)return;
    if(mediaInflight.has(key))return mediaInflight.get(key);
    if(Date.now()<(mediaRetry.get(key)||0))return;
    mediaRetry.set(key,Date.now()+30000);
    const task=(async()=>{try{
      let game;
      if (link.igdb_id) {
        game=await rpc('GetIgdbMedia',{game_id:String(link.igdb_id)});
      } else {
        const term=link.overrides?.name||link.name;
        const result=await searchIgdb(term);
        if (!result || result.error) return;
        const hits=matchIgdb(result,term);
        if (hits.length===1) game=hits[0];
      }
      const current=linked(id);if(!game||stopped||!current||current.steam_appid||mediaKey(current)!==key)return;
      if(!Array.isArray(game.media))return;
      const entry={at:Date.now(),value:game.media,url:igdbGameUrl(game.url),urlChecked:!!link.igdb_id};gallery.set(key,entry);cacheWrite(key,entry);
      if(JSON.stringify(old?.value||[])!==JSON.stringify(entry.value)){publishLibraryData();retryCommunityData(id);}
    }catch(e){log('IGDB media',e);}finally{mediaInflight.delete(key);}})();
    mediaInflight.set(key,task);return task;
  }
  function igdbGameUrl(value) {
    if (typeof value!=='string') return;
    try {
      const url=new URL(value);
      if (url.origin==='https://www.igdb.com' && /^\/games\/[a-z0-9-]+\/?$/i.test(url.pathname)) {
        return url.origin+url.pathname;
      }
    } catch {}
  }
  function shortcutIgdbDestination(id) {
    const link=linked(id);
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0);
    const name=link?.overrides?.name||link?.name||app?.display_name;
    return name?'https://www.phalk.net/profiles/game?name='+encodeURIComponent(name):'https://www.phalk.net/profiles/game';
  }
  function openShortcutProfile(id){
    const destination=shortcutIgdbDestination(id),ui=window.SteamUIStore;
    const navigator=ui?.ActiveWindowInstance?.Navigator||ui?.WindowStore?.MainWindowInstance?.Navigator||window.tempNavStore?.GetNavigator?.();
    if(typeof navigator?.SteamWeb==='function'){navigator.SteamWeb(destination);return;}
    window.open?.(destination,'_blank','noopener');
  }
  const libraryCommunityLinkTypes=new Set(['GameHub','GameHubDiscussions','GameHubGuides','HelpAppPage','CommunityFriendsThatPlay']);
  let installedLibraryUrlStore,restoreLibraryUrls;
  function installLibraryUrls() {
    const store=window.urlStore;
    if (!store || installedLibraryUrlStore===store ||
        typeof store.BuildStoreAppURL!=='function'||typeof store.ResolveURL!=='function'||
        typeof store.BuildSteamURL!=='function') return;
    restoreLibraryUrls?.();
    const saved=[];
    function hook(key,wrap) {
      const descriptor=Object.getOwnPropertyDescriptor(store,key);
      const original=store[key];
      const method=wrap(original);
      store[key]=method;
      saved.push(()=>{
        if (store[key]!==method)return;
        if (descriptor) Object.defineProperty(store,key,descriptor);
        else delete store[key];
      });
    }
    restoreLibraryUrls=()=>{
      for(const undo of saved.reverse())undo();
      installedLibraryUrlStore=undefined;restoreLibraryUrls=undefined;
    };
    try {
      hook('BuildStoreAppURL',original=>function(appid,source,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||source!=='primarylinks')return original.call(this,appid,source,...args);
        const native=officialApp(id);
        return native?original.call(this,native,source,...args):shortcutIgdbDestination(id);
      });
      for(const key of ['ResolveURL','BuildSteamURL'])hook(key,original=>function(kind,appid,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||!libraryCommunityLinkTypes.has(kind))return original.call(this,kind,appid,...args);
        const native=officialApp(id);
        if(kind==='CommunityFriendsThatPlay')return original.call(this,kind,native||appid,...args);
        return native?original.call(this,kind,native,...args):shortcutIgdbDestination(id);
      });
      installedLibraryUrlStore=store;
    } catch(error) {
      restoreLibraryUrls();
      log('Library link resolver',error);
    }
  }
  function infoFromLink(link,details={}){const o=link.overrides||{},split=x=>String(x||'').split(',').map(s=>s.trim()).filter(Boolean);return {name:o.name||details?.name||link.name||'',description:o.description||String(details?.description||'').replace(/<[^>]*>/g,' '),developers:o.developers?split(o.developers):Array.isArray(details?.developers)?details.developers:split(details?.developers),publishers:o.publishers?split(o.publishers):Array.isArray(details?.publishers)?details.publishers:split(details?.publishers),release_date:o.release_date||details?.release_date||''};}
  function immediateInfo(id){const link=linked(id);if(!link)return;const old=metadata.get(id);if(old)return old;const info=infoFromLink(link);if(!link.steam_appid||info.description){metadata.set(id,info);return info;}}
  const linked=id=>steamLinks[String(Number(id)>>>0)];
  const autoLinkRetry=new Map(),ambiguousLinks=new Map();
  // Recheck each existing IGDB-only link once after this migration is installed.
  const igdbSteamCheckRevision='igdb-steam-once-2';
  const pendingIgdbSteamCheck=link=>!!link?.igdb_id&&!link?.steam_appid&&link?.steam_check_revision!==igdbSteamCheckRevision;
  const finishedIgdbSteamCheck=link=>!!link?.igdb_id&&link?.steam_check_revision===igdbSteamCheckRevision;
  const ambiguousLinkStatus='Could not link automatically because multiple games have the same name.';
  const matchName=name=>String(name||'').normalize('NFKC').trim().replace(/\s+/g,' ').toLocaleLowerCase();
  function cleanTitle(name){
    // Strip ™ before NFKC turns it into the letters TM.
    return String(name||'').replace(/[®™©℠]/gu,'').normalize('NFKC')
      .replace(/\(\s*(?:r|tm|c|sm)\s*\)|\bTM\b/gi,'')
      .replace(/['’‘ʼ`´]/gu,'')
      .replace(/[\p{P}\p{Z}\s\u2212]+/gu,' ').trim();
  }
  // Shorter queries only find candidates. Automatic links must match the entire title.
  function titleKey(name){
    return cleanTitle(name).toLowerCase().replace(/ /g,'');
  }
  function steamEditionTitle(name){
    return cleanTitle(name).replace(/\b(game of the year|goty) edition$/i,'$1');
  }
  function steamMatchKey(name){
    const title=String(name||'').trim().normalize('NFKC');
    const prefix=title.match(/^([a-z0-9]{2,8})\s*:\s*(.+)$/i);
    if(prefix){
      const words=cleanTitle(prefix[2]).split(' ');
      const initials=words.map(word=>word[0]).join('').toLowerCase();
      if(initials===prefix[1].toLowerCase())return titleKey(steamEditionTitle(prefix[2]));
    }
    return titleKey(steamEditionTitle(title));
  }
  function anniversaryBase(name){
    const match=String(name).trim().match(/^(.+?)\s*(?:[:-]|[\u2010-\u2015])\s*\d+\s+year celebration$/i);
    return match?.[1].trim();
  }
  function releaseYear(game){
    return String(game?.release_date||'').match(/\b\d{4}\b/)?.[0];
  }
  function developerNames(game){
    const value=game?.developers;
    return Array.isArray(value)?value:String(value||'').split(',');
  }
  function steamSearchTerms(name,includeShorter=false){
    const full=String(name||'').trim();
    const cleaned=cleanTitle(full);
    const fullTitles=cleaned&&cleaned!==full?[full,cleaned]:[full];
    const queries=[...fullTitles];
    const words=full.split(/\s+/);
    const base=full.split(/\s+[-\u2010-\u2015\u2212]\s+|:\s+/)[0].trim();
    if(base.length>=3&&base!==full)queries.push(base);
    if((includeShorter||queries.length===fullTitles.length)&&words.length>=5){
      const shorter=words.slice(0,Math.ceil(words.length*0.65)).join(' ');
      if(!queries.some(term=>matchName(term)===matchName(shorter)))queries.push(shorter);
    }
    return {fullTitles,queries};
  }
  async function confirmedSteamGame(appid,expectedTitle){
    if(!appid)return;
    const details=await rpc('SteamGameDetails',{appid:String(appid)});
    if(details?.error)throw Error(details.error);
    if(details?.type!=='game')return;
    if(expectedTitle&&steamMatchKey(details.name)!==steamMatchKey(expectedTitle))return;
    return details;
  }
  async function findSteamMatches(name,stillRelevant,onAmbiguous,steamOnly=false){
    const wanted=steamMatchKey(name);
    if(!wanted)return [];
    const {fullTitles,queries}=steamSearchTerms(name);
    const anniversary=anniversaryBase(name);
    const edition=steamEditionTitle(name);
    if(!queries.includes(edition))queries.push(edition);
    let candidate,expectedTitle=name;
    for(const term of queries){
      if(!stillRelevant())return [];
      const result=await rpc('SearchSteamGames',{term});
      if(result?.error)throw Error(result.error);
      const matches=itemsOf(result).filter(item=>steamMatchKey(item.name)===wanted);
      const unique=[...new Map(matches.map(item=>[item.appid,item])).values()];
      if(unique.length>1)return unique;
      if(unique.length===1){candidate=unique[0];break;}
    }
    if(!stillRelevant())return [];
    if(!candidate&&!steamOnly){
      // Only a recognized anniversary label permits a separate base-title lookup.
      for(const term of anniversary?[...fullTitles,anniversary]:fullTitles){
        if(!stillRelevant())return [];
        candidate=await rpc('GetSteamGridDBSteamAppId',{term});
        if(candidate?.error)throw Error(candidate.error);
        if(candidate?.appid||candidate?.ambiguous){
          expectedTitle=term===anniversary?anniversary:undefined;
          break;
        }
      }
    }
    if(candidate?.ambiguous&&stillRelevant())onAmbiguous?.();
    if(!candidate?.appid||!stillRelevant())return [];
    const details=await confirmedSteamGame(candidate.appid,expectedTitle);
    return details?[details]:[];
  }
  let pendingLinkReload;
  function clearLinkReload(){
    pendingLinkReload=undefined;
  }
  function finishGameLink(id,links,manual=false){
    id=Number(id)>>>0;
    ambiguousLinks.delete(id);
    const previous=officialApp(id);
    acceptLinks(links);
    metadata.delete(id);
    metadataRetry.delete(id);
    metadataInflight.delete(id);
    if(manual){
      const link=linked(id);
      if(link?.steam_appid||link?.igdb_id)pendingArtwork.add(id);
      else pendingArtwork.delete(id);
    }
    if(stopped||(viewedApp()!==id&&lastSelection!==id))return;
    const native=officialApp(id);
    if(native!==previous)refreshFocusedLogo(id);
    clearLinkReload();
    const link=linked(id);
    pendingLinkReload=native&&native!==previous&&!link?.igdb_id&&!link?.dont_link?{id,native}:undefined;
    if(sizeApp===id)resetInstallSize();
    publishLibraryData();
    refreshViewedMetadata();
    if(pendingLinkReload){
      const pending=pendingLinkReload;
      Promise.resolve(metadataInflight.get(id)).then(()=>reloadLinkedPage(pending));
    }
  }
  async function autoLinkViewed(){
    if(stopped||!qolSettings.autoLink)return;
    let claimed,toastId;try{
      const id=viewedApp(),apps=window.appStore?.m_mapApps;if(!apps)return;
      if(!id||id<0x80000000||linked(id)?.dont_link||linked(id)?.steam_appid||finishedIgdbSteamCheck(linked(id))||Date.now()<(autoLinkRetry.get(id)||0)){
        return;
      }
      const app=apps.get(id)||apps.get(id|0),name=String(app?.display_name||'').trim(),wanted=steamMatchKey(name);
      if(wanted.length<2||autoInflight.has(id))return;autoInflight.set(id,true);claimed=id;
      autoLinkRetry.set(id,Date.now()+300000);
      const local=[];
      for(const [key,value] of apps){const native=Number(value?.appid??key)>>>0;if(native>0&&native<0x80000000&&steamMatchKey(value?.display_name)===wanted)local.push({appid:native,name:value.display_name});}
      const stillRelevant=()=>!stopped&&qolSettings.autoLink&&!manualLinkSearches.has(id)&&
        !linked(id)?.dont_link&&!linked(id)?.steam_appid&&String(app?.display_name||'').trim()===name&&
        viewedApp()===id;
      const igdbLink=linked(id),recheckIgdb=pendingIgdbSteamCheck(igdbLink),igdbId=Number(igdbLink?.igdb_id)||0;
      let matches=local,ambiguous=false;
      // A single owned Steam game can hide another game with the same title.
      if(local.length<=1){
        toastId='auto-link-'+id;
        const remote=await findSteamMatches(name,stillRelevant,()=>{ambiguous=true;});
        matches=local.concat(remote);
      }
      const unique=[...new Map(matches.map(item=>[Number(item.appid),item])).values()];
      if(!stillRelevant())return;
      const markIgdbRecheck=async()=>{
        if(!recheckIgdb)return;
        const result=await rpc('MarkAutomaticSteamLinkCheck',{payload:JSON.stringify({
          appid:id,igdb_id:igdbId,revision:igdbSteamCheckRevision
        })});
        if(!result?.ok)throw Error(result?.error||'Could not save the one-time Steam check.');
        if(result.links)acceptLinks(result.links);
      };
      const reportAmbiguity=()=>{
        ambiguousLinks.set(id,name);
        showGlobalToast('auto-link-'+id,ambiguousLinkStatus,{duration:4000});
        toastId=undefined;
      };
      if(ambiguous||unique.length>1){
        await markIgdbRecheck();
        return reportAmbiguity();
      }
      if(unique.length===0)await markIgdbRecheck();
      ambiguousLinks.delete(id);
      if(unique.length===0&&!linked(id)?.overrides?.description&&!linked(id)?.igdb_id){
        toastId='auto-link-'+id;
        const found=await searchIgdb(name);
        if(found?.error){log('IGDB',found.error);autoLinkRetry.set(id,Date.now()+30000);return;}
        const games=matchIgdb(found,name);
        if(stopped||viewedApp()!==id||manualLinkSearches.has(id)||!qolSettings.autoLink||
          linked(id)?.dont_link||linked(id)?.steam_appid||linked(id)?.overrides?.description||games.length===0)return;
        if(games.length>1)return reportAmbiguity();
        const game=games[0],overrides={};
        for(const k of ['name','description','developers','publishers','release_date'])if(game[k])overrides[k]=game[k];
        if(!Object.keys(overrides).length)return;
        Object.assign(overrides,linked(id)?.overrides || {});
        const saved=await rpc('SetSteamLink',{payload:JSON.stringify({appid:id,name:game.name,overrides,igdb_id:game.id,media:game.media})});
        if(saved?.ok){finishGameLink(id,saved.links);showGlobalToast(toastId,'Linked with IGDB.',{duration:3500});toastId=undefined;}
        return;
      }
      const match=unique[0];
      if(!match||!stillRelevant())return;
      const result=await rpc('SetAutomaticSteamLink',{payload:JSON.stringify({appid:id,steam_appid:match.appid,name:match.name})});
      if(result?.ok){
        autoInflight.delete(id);
        claimed=undefined;
        finishGameLink(id,result.links);
        if(toastId){showGlobalToast(toastId,'Linked with Steam.',{duration:3500});toastId=undefined;}
      }
    }catch(e){if(claimed!==undefined)autoLinkRetry.set(claimed,Date.now()+30000);console.warn('[PhalkLocalAchievements] automatic link',e);if(toastId){showGlobalToast(toastId,'Could not link this game automatically.',{duration:4000});toastId=undefined;}}
    finally{
      if(toastId)showGlobalToast(toastId,'');
      if(claimed!==undefined)autoInflight.delete(claimed);
      if(!stopped){
        if(claimed!==undefined&&viewedApp()===claimed&&linked(claimed))refreshViewedMetadata();
      }
    }
  }
  const artworkRetry = new Map();
  const artworkMaskCheckAt = new Map();
  const artworkKnownMasks = new Map();
  const pendingArtwork = new Set();
  let artworkFocus, artworkSince, artworkBusy = false;

  function artworkCacheKey(id,app,link){
    return id+':'+(link?.steam_appid||(link?.igdb_id?'igdb:'+link.igdb_id:matchName(app.display_name)));
  }

  async function fillArtwork(id, app, native, manual=false) {
    const accountId = () => String(window.appStore?.m_cm?.steamid?.GetAccountID?.() ||
      window.friendStore?.currentUserSteamID?.GetAccountID?.() || '');
    const account = accountId();
    if (!account) return;
    const link=linked(id);
    const title=String(app.display_name||'').trim();
    const artworkKey=artworkCacheKey(id,app,link);
    const current = () => !stopped && (manual||artworkFocus===id&&viewedApp()===id) &&
      accountId()===account && artworkCacheKey(id,app,linked(id))===artworkKey &&
      (link?.steam_appid||link?.igdb_id||ambiguousLinks.get(id)!==title);
    if(!current())return;
    const readMask = async () => {
      const state = await rpc('ShortcutArtworkMask', {payload: JSON.stringify({account, appid: String(id)})});
      if (!Number.isInteger(state?.mask)) throw Error('Steam grid unavailable');
      return state.mask;
    };
    let occupied = await readMask();
    artworkKnownMasks.set(artworkKey, occupied);
    const missing = slot => {
      const overview = window.appStore?.m_mapApps?.get(id) || window.appStore?.m_mapApps?.get(id|0);
      return overview && !(occupied & (1 << slot));
    };
    let igdb;
    const artworkName = link?.overrides?.name || link?.name || title;
    const slots=[0,1,2,3].filter(missing),toastId='artwork-'+id;
    let completed=0,updated=0,failed=0,sourceLabel='Steam',finishedNormally=true,igdbSearchStarted=0;
    const artworkProgress=source=>{
      if(source==='Searching IGDB artwork'){
        if(sourceLabel!==source)igdbSearchStarted=Date.now();
        sourceLabel=source;
        const remaining=5000-(Date.now()-igdbSearchStarted);
        if(remaining<=0){showGlobalToast(toastId,'');return;}
        const percent=slots.length?Math.floor(completed*100/slots.length):100;
        showGlobalToast(toastId,source+'... '+percent+'%',{duration:remaining});
        return;
      }
      sourceLabel=source;
      igdbSearchStarted=0;
      const percent=slots.length?Math.floor(completed*100/slots.length):100;
      // Never leave a progress toast pinned if an RPC or provider stops responding.
      showGlobalToast(toastId,source+'... '+percent+'%',{duration:30000});
    };
    if(slots.length)artworkProgress('Preparing game artwork');
    try {
    let ambiguous=false,skipFallback=false;
    if(slots.length&&!native&&!link?.igdb_id){
      artworkProgress('Searching Steam artwork');
      const matches=await findSteamMatches(title,current,()=>{ambiguous=true;}).catch(error=>{
        log('Steam artwork lookup',error);
        return [];
      });
      if(!current()||ambiguous||matches.length>1){finishedNormally=false;return;}
      if(matches.length===1&&!link?.dont_link)native=Number(matches[0].appid);
    }
    for (const slot of slots) {
      if (!current()){finishedNormally=false;return;}
      try {
        let image;
        if (native) {
          artworkProgress('Downloading Steam artwork');
          image = await artworkResult('GetSteamArtwork', {payload: JSON.stringify({appid: native, slot})});
        }
        if (!image?.data && current() && missing(slot)) {
          if(skipFallback)continue;
          if(!igdb&&!link?.igdb_id){
            // An explicit Steam ID permits Steam artwork, but a fallback by
            // name must still be unambiguous.
            if(link?.steam_appid){
              const matches=await findSteamMatches(artworkName,current,()=>{ambiguous=true;});
              if(!current()){finishedNormally=false;return;}
              if(ambiguous||matches.length>1||matches.length===1&&Number(matches[0].appid)!==native){
                skipFallback=true;continue;
              }
            }
            igdb=artworkIgdbGame(id,title).catch(error=>{log('IGDB artwork',error);return {};});
          }
          if(igdb&&(await igdb).ambiguous){skipFallback=true;continue;}
          if(!current()){finishedNormally=false;return;}
          const assetType = slot === 1 ? 'hero' : slot === 2 ? 'logo' : slot === 0 || slot === 3 ? 'grid' : '';
          const dimension = slot === 0 ? '600x900' : slot === 3 ? '920x430' : 'all';
          if (assetType&&!link?.igdb_id) {
            artworkProgress('Downloading SteamGridDB artwork');
            image = await artworkResult('GetSteamGridDBArtwork', {payload: JSON.stringify({
              name: artworkName, asset_type: assetType, dimension, unlinked:!native&&!link?.igdb_id
            })}).catch(error=>{
              log('SteamGridDB artwork',error);
              return null;
            });
            if(image?.ambiguous){skipFallback=true;continue;}
          }
        }
        if (!image?.data && current() && missing(slot)) {
          artworkProgress('Searching IGDB artwork');
          if (!igdb) igdb = artworkIgdbGame(id, app.display_name);
          const game = await igdb;
          let candidates;
          if (slot === 2) {
            const result = game?.id && await artworkWithTimeout(rpc('GetIgdbLogos', {game_id: String(game.id)}), 'IGDB logo search',5000);
            candidates = Array.isArray(result?.logos) ? result.logos : Object.values(result?.logos || {});
          } else {
            candidates = slot === 0 ? [game?.cover] : (game?.media || [])
            .filter(item => item.kind === 'artwork' || item.kind === 'screenshot')
            .sort((a, b) => Number(b.kind === 'artwork') - Number(a.kind === 'artwork'))
              .map(item => item.image);
          }
          if (!candidates.some(Boolean)) log('IGDB artwork unavailable', id, slot);
          for (const name of candidates.slice(0, 4)) {
            if (!current() || !missing(slot)){finishedNormally=false;return;}
            if (!name || !/^[a-z0-9_-]+$/i.test(name)) continue;
            artworkProgress('Downloading IGDB artwork');
            image = await prepareIgdbArtwork(name, slot);
            if (image) break;
          }
        }
        if (image?.data?.length > 1365 && current() && missing(slot)) {
          occupied |= await readMask();
          if (!current() || !missing(slot)) continue;
          const result=await SteamClient.Apps.SetCustomArtworkForApp(Number(app.appid), image.data, image.format, slot);
          if(result!==false){
            updated++;
            occupied |= 1 << slot;
            if(slot===2)refreshFocusedLogo(id);
            artworkKnownMasks.set(artworkKey, occupied);
            await rpc('ReportArtwork', {message: id + ' slot ' + slot + ' submitted'});
          }
        }
      } catch (error) {
        failed++;
        log('Steam artwork', error);
        Promise.resolve(rpc('ReportArtwork', {message: id + ' slot ' + slot + ' ' + String(error)}))
          .catch(reportError=>log('Artwork report',reportError));
      } finally {
        completed++;
        if(completed<slots.length&&current())artworkProgress(sourceLabel);
      }
    }
    } finally {
      if(!current())artworkRetry.delete(artworkKey);
      if(finishedNormally&&completed===slots.length&&slots.length&&updated)showGlobalToast(toastId,'Updated '+updated+' game artwork item'+(updated===1?'':'s')+(failed?'; some artwork could not be downloaded.':'')+' 100%',{duration:3500});
      else if(finishedNormally&&completed===slots.length&&failed)showGlobalToast(toastId,'Could not download game artwork.',{duration:4000});
      else clearGlobalToast(toastId);
    }
  }

  async function artworkIgdbGame(id, name) {
    return artworkWithTimeout((async()=>{
      const link = linked(id);
      let game;
      if (link?.igdb_id) {
        game = await rpc('GetIgdbMedia', {game_id: String(link.igdb_id)});
      } else {
        const searchKey=igdbPrefix+'search.popularity.v1.'+encodeURIComponent(matchName(name));
        let result;
        try{result=await artworkWithTimeout(searchIgdb(name),'IGDB search',5000);}
        catch(error){igdbSearchInflight.delete(searchKey);throw error;}
        const matches = matchIgdb(result, name);
        if(matches.length>1)return {ambiguous:true};
        game = matches[0];
      }
      if (game?.error) log('IGDB artwork', game.error);
      return {id: link?.igdb_id || game?.id, cover: game?.cover, media: game?.media?.length ? game.media : link?.media};
    })(), 'IGDB game search',5000);
  }

  function artworkWithTimeout(promise, label, timeoutMs=15000) {
    let timer;
    return Promise.race([
      Promise.resolve(promise),
      new Promise((_, reject)=>{timer=setTimeout(()=>reject(Error(label+' timed out.')),timeoutMs);})
    ]).finally(()=>clearTimeout(timer));
  }

  async function artworkResult(method, args) {
    const steamGrid=method==='GetSteamGridDBArtwork';
    const deadline=Date.now()+(steamGrid?65000:30000);
    const job = await artworkWithTimeout(rpc(method, args), method+' request',steamGrid?50000:15000);
    if(job?.ambiguous)return job;
    if (!job?.token) return;
    let result;
    do {
      if(Date.now()>=deadline)throw Error(method+' timed out.');
      await new Promise(resolve => setTimeout(resolve, 250));
      result = await artworkWithTimeout(rpc('PollSteamArtwork', {token: job.token}), method+' download');
    } while (result?.pending);
    return result;
  }

  async function prepareIgdbArtwork(name, slot) {
    const image = await artworkResult('GetIgdbArtwork', {image: name});
    if (!image?.data) return;
    const [width, height] = slot === 0 ? [600, 900] : slot === 1 ? [3840, 1240] : [920, 430];
    const response = await fetch('data:image/' + image.format + ';base64,' + image.data);
    const bitmap = await createImageBitmap(await response.blob());
    try {
      if (slot === 2) {
        if (image.format !== 'png') return;
        const scale = Math.min(1, 1280 / bitmap.width, 720 / bitmap.height);
        const canvas = document.createElement('canvas');
        canvas.width = Math.max(1, Math.round(bitmap.width * scale));
        canvas.height = Math.max(1, Math.round(bitmap.height * scale));
        canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
        return {format: 'png', data: canvas.toDataURL('image/png').split(',')[1]};
      }
      const ratio = bitmap.width / bitmap.height;
      if (bitmap.width < width / (slot === 1 ? 5 : 3)) return;
      if (slot === 0 ? ratio >= 1 : ratio < 1.2) return;
      const canvas = document.createElement('canvas');
      canvas.width = width;
      canvas.height = height;
      const ctx = canvas.getContext('2d');
      const cropWidth = Math.min(bitmap.width, bitmap.height * width / height);
      const cropHeight = Math.min(bitmap.height, bitmap.width * height / width);
      ctx.drawImage(bitmap, (bitmap.width - cropWidth) / 2, (bitmap.height - cropHeight) / 2,
        cropWidth, cropHeight, 0, 0, width, height);
      return {format: 'jpg', data: canvas.toDataURL('image/jpeg', 0.93).split(',')[1]};
    } finally { bitmap.close(); }
  }

  async function checkArtworkReset(id, key) {
    const previous = artworkKnownMasks.get(key);
    if (!previous) return;
    const account = String(window.appStore?.m_cm?.steamid?.GetAccountID?.() ||
      window.friendStore?.currentUserSteamID?.GetAccountID?.() || '');
    if (!account) return;
    const state = await rpc('ShortcutArtworkMask', {payload: JSON.stringify({account, appid: String(id)})});
    if (!Number.isInteger(state?.mask) || artworkFocus !== id || viewedApp() !== id) return;
    if ((previous & ~state.mask) !== 0) {
      artworkKnownMasks.set(key, state.mask);
      artworkRetry.delete(key);
      artworkMaskCheckAt.delete(key);
      watchArtwork(id);
    }
  }

  function watchArtwork(id) {
    if (id !== artworkFocus) {
      artworkFocus = id;
      artworkSince = Date.now();
    }
    if(artworkBusy||!window.SteamClient?.Apps?.SetCustomArtworkForApp)return;
    // Saving a link may close the properties dialog and briefly change focus.
    const manual=pendingArtwork.size>0;
    if(manual){
      id=pendingArtwork.values().next().value;
      pendingArtwork.delete(id);
    }
    if(!id||id<0x80000000||(!manual&&Date.now()-artworkSince<450))return;
    const apps = window.appStore?.m_mapApps;
    const app = apps?.get(id) || apps?.get(id|0);
    if (!app?.display_name) return;
    const link=linked(id);
    const native=Number(link?.steam_appid);
    const igdbId=link?.igdb_id;
    if(!native&&!igdbId&&ambiguousLinks.get(id)===String(app.display_name).trim())return;
    const key=artworkCacheKey(id,app,link);
    if (!manual&&Date.now() < (artworkRetry.get(key) || 0)) {
      if (Date.now() >= (artworkMaskCheckAt.get(key) || 0)) {
        artworkMaskCheckAt.set(key, Date.now() + 1500);
        checkArtworkReset(id, key).catch(error => log('Artwork reset check', error));
      }
      return;
    }
    artworkRetry.set(key, Date.now() + 300000);
    artworkBusy = true;
    fillArtwork(id, app, native, manual).catch(error => log('Steam artwork', error))
      .finally(() => { artworkBusy = false; });
  }

  let sizeApp, sizeSource, sizeBytes, originalSize;
  const installSizeRequests=new Map();
  const installSizePrefix='PhalkNonSteamLibrary.installSize.v3.';
  // Retire the previous size caches before the first lookup. Keep new entries
  // across plugin reloads and leave the Steam links and other caches intact.
  try{
    const oldPrefixes=['PhalkNonSteamLibrary.installSize.v1.','PhalkNonSteamLibrary.installSize.v2.','PhalkNonSteamLibrary.steamDownloads.v1'];
    for(let index=localStorage.length-1;index>=0;index--){
      const key=localStorage.key(index);
      if(key&&oldPrefixes.some(prefix=>key.startsWith(prefix)))localStorage.removeItem(key);
    }
  }catch(error){log('Install size cache cleanup',error);}
  const manualLinkSearches=new Set();
  const installSizeRetry=new Map();
  let installLanguage;
  const languageReady=Promise.resolve().then(()=>window.SteamClient?.Settings?.GetCurrentLanguage?.())
    .then(value=>typeof value==='string'?value:value?.strShortName)
    .catch(()=>undefined)
    .then(value=>installLanguage=value?.toLowerCase()||'english');
  const languageKey=()=>installLanguage&&installLanguage!=='english'?installLanguage+'.':'';
  const installSizeKey=source=>installSizePrefix+source;
  function readInstallSize(native){
    const entry=cacheRead(installSizeKey(native));
    return Number.isSafeInteger(entry?.bytes)&&entry.bytes>0?entry:undefined;
  }
  function installSizeSource(id){
    return !stopped&&(window.PhalkEpicGames?.installSizeSource?.(id)||window.PhalkGOG?.installSizeSource?.(id));
  }
  function saveInstallBytes(source,bytes){
    if(stopped||!Number.isSafeInteger(bytes)||bytes<=0)return false;
    cacheWrite(installSizeKey(source),{bytes,at:Date.now()});
    installSizeRetry.delete(source);
    if(sizeSource===source)syncInstallSize(viewedApp());
    return true;
  }
  const barPanels=new Map(),barObservers=new Map();
  // The native details panel mounts before the selection watcher runs.
  const barPanelSelector='.DX26wbzR1iU-';
  const sizeCaptionToken='#AppDetails_SectionTitle_DiskSpaceRequired';
  let barLocalize;
  function barText(token,fallback){
    const label=barLocalize?.(token);
    return label&&label!==token?label:fallback;
  }
  function formatCachedSize(bytes){
    const units=['B','KB','MB','GB','TB'];
    let unit=0;
    while(bytes>=1024&&unit<units.length-1){bytes/=1024;unit++;}
    return bytes.toLocaleString(undefined,{maximumFractionDigits:2})+' '+units[unit];
  }
  function barAchievementProgress(id,user){
    if(!user)return;
    const current=String(account)===user&&rows.get(id);
    const compiled=current&&schemaCache.get(id);
    if(compiled?.row===current&&current)return compiled;
    const row=current||cacheRead(rowKey(user,id))?.row||cacheRead(manualRowKey(user,id));
    if(!row?.achievements?.length||row.manualEligible&&!row.manualOptIn)return;
    const valid=row.achievements.filter(item=>item?.id&&item.name);
    const unlocked=valid.filter(item=>Object.hasOwn(row.unlocks||{},item.id)).length;
    return {unlocked,total:valid.length};
  }
  function barCloudText(fields){
    const state=fields.eCloudStatus;
    const names={0:'Unknown',3:'Synchronized',4:'Checking',5:'OutOfSync',6:'Uploading',7:'Downloading',8:'SyncFailed',9:'Conflict'};
    const name=names[state];
    if(!name)return;
    const text=barText('#AppDetails_CloudStatus_'+name,name.replace(/([a-z])([A-Z])/g,'$1 $2'));
    return (state===6||state===7)&&Number.isFinite(fields.nCloudProgressPercent)
      ?text+' '+Math.round(fields.nCloudProgressPercent)+'%':text;
  }
  function removeBarRows(host){
    for(const mount of barPanels.get(host)?.values()||[])mount.remove();
    barPanels.delete(host);
  }
  function updateBarPanel(host){
    const key=Object.keys(host).find(name=>name.startsWith('__reactFiber$'));
    const fiber=key&&host[key];
    const panel=fiber?.return?.stateNode;
    const {overview,details,onSeek}=panel?.props||{};
    const id=Number(overview?.appid)>>>0;
    if(stopped||!host.isConnected||typeof panel?.BUserHasContentToClaim!=='function'||id<0x80000000||!details||
       (Number(details.unAppID)>>>0)!==id)return removeBarRows(host);
    const user=String(window.appStore?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.()||'');
    const outgoing=barPanels.get(host)||new Map();
    const wanted=new Map();
    const native=selector=>host.querySelector(':scope > '+selector+':not([data-phalk-bar])');
    const firstNative=native('*');
    const add=(key,title,value,style,anchor)=>wanted.set(key,{title,value,style,anchor});
    const source=installSizeSource(id);
    if(source&&(details.bHasAnyLocalContent||!details.lDiskSpaceRequiredBytes)){
      const cached=readInstallSize(source);
      if(cached||Date.now()>=(installSizeRetry.get(source)||0)){
        let field=fiber.child;
        while(field&&!(typeof field.type==='function'&&String(field.type).includes(sizeCaptionToken)))field=field.sibling;
        const row=field?.type({...field.memoizedProps,details:{...details,bHasAnyLocalContent:false,lDiskSpaceRequiredBytes:cached?.bytes||1}});
        const label=row?.props?.label||barText(sizeCaptionToken,'Space Required');
        const value=cached?(typeof row?.props?.children==='string'?row.props.children:formatCachedSize(cached.bytes)):'Retrieving...';
        add('size',label,value,'-VCaHeSjjEY-',firstNative);
      }
    }
    const watch=cloudWatches.get(id);
    if(!panel.context?.IN_GAMEPADUI&&watch?.fields&&(!watch.user||String(watch.user)===user)&&
       details.bHasAnyLocalContent&&!host.querySelector('.zYBiAqKq8tI-:not([data-phalk-bar])')){
      const value=barCloudText(watch.fields);
      if(value)add('cloud',barText('#AppDetails_SectionTitle_CloudStatus','Cloud Status'),value,'zYBiAqKq8tI- JSJnzULAMjE-',firstNative);
    }
    const sameUser=user&&user===playAccount;
    const play=sameUser&&playtimeDetailsValue(id,details);
    const minutes=Number(play?.minutes??(details.nPlaytimeForever||overview.minutes_playtime_forever||(sameUser&&playTimes[id|0]?.[0])));
    const last=Number(play?.lastPlayed??(details.rtLastTimePlayed||overview.rt_last_time_played));
    const timeRow=native('.lMK7gi3by4c-');
    const achievementRow=native('.HKa8vVMXnTk-');
    if(minutes>0&&last>=31536000&&last<8640000000000&&!(details.nPlaytimeForever&&details.rtLastTimePlayed>=31536000)){
      add('last',barText('#AppDetails_SectionTitle_LastPlayed','Last Played'),new Date(last*1000).toLocaleDateString(),'-VCaHeSjjEY-',timeRow||achievementRow);
    }
    if(minutes>0&&!timeRow&&typeof overview.selected_per_client_data?.playtime_left!=='number'&&!details.unTimedTrialSecondsAllowed){
      const value=minutes<60?minutes+' min':(minutes/60).toLocaleString(undefined,{maximumFractionDigits:1})+' h';
      add('play',barText('#AppDetails_SectionTitle_PlayTime','Play Time'),value,'lMK7gi3by4c-',achievementRow);
    }
    if(onSeek&&!achievementRow){
      const progress=barAchievementProgress(id,user);
      if(progress?.total&&(overview.installed||progress.unlocked)){
        add('achievements',barText('#AppDetails_SectionTitle_Achievements','Achievements'),progress.unlocked+'/'+progress.total,'HKa8vVMXnTk-',null);
      }
    }
    for(const [key,mount] of outgoing)if(!wanted.has(key)){mount.remove();outgoing.delete(key);}
    for(const [key,{title,value,style,anchor}] of wanted){
      let mount=outgoing.get(key);
      if(mount?.parentNode!==host){
        const doc=host.ownerDocument;
        mount=doc.createElement('div');
        mount.dataset.phalkBar=key;
        mount.className='pcJlQbCSw0s- '+style;
        const content=doc.createElement('div');
        content.className='gQw-04bIsx0-';
        const caption=doc.createElement('div');
        caption.className='uTs6uvkNsJc-';
        const amount=doc.createElement('div');
        amount.className='_2a1N51LfkC0- _4EzdSLE1Rtk-';
        content.append(caption,amount);
        mount.append(content);
        outgoing.set(key,mount);
        host.insertBefore(mount,anchor?.parentNode===host?anchor:null);
      }
      const content=mount.firstChild;
      if(content.firstChild.textContent!==title)content.firstChild.textContent=title;
      if(content.lastChild.textContent!==value)content.lastChild.textContent=value;
    }
    if(outgoing.size)barPanels.set(host,outgoing);
    else barPanels.delete(host);
  }
  function watchBarPanels(){
    for(const doc of steamDataDocuments()){
      if(!doc?.defaultView||barObservers.has(doc))continue;
      const observer=new doc.defaultView.MutationObserver(records=>{
        const panels=new Set();
        for(const record of records){
          const host=record.target.closest?.(barPanelSelector);
          if(host)panels.add(host);
          for(const node of record.addedNodes){
            if(node.nodeType!==1)continue;
            if(node.matches(barPanelSelector))panels.add(node);
            for(const child of node.querySelectorAll(barPanelSelector))panels.add(child);
          }
        }
        for(const host of panels)updateBarPanel(host);
        for(const host of barPanels.keys())if(!host.isConnected)removeBarRows(host);
      });
      observer.observe(doc,{childList:true,subtree:true});
      barObservers.set(doc,observer);
      for(const host of doc.querySelectorAll(barPanelSelector))updateBarPanel(host);
    }
    for(const [doc,observer] of barObservers)if(!doc.defaultView||doc.defaultView.closed){
      observer.disconnect();
      barObservers.delete(doc);
    }
  }
  function stopBarPanels(){
    for(const observer of barObservers.values())observer.disconnect();
    barObservers.clear();
    for(const host of barPanels.keys())removeBarRows(host);
  }
  async function loadBarLabels(){
    const url=steamModules().urls.find(value=>value.includes('chunk~3126832f23.js'));
    barLocalize=url?(await import(url))._t:window.LocalizationManager?.LocalizeString?.bind(window.LocalizationManager);
    for(const host of barPanels.keys())updateBarPanel(host);
  }
  async function fetchStoreSize(source){
    const [provider,account,...parts]=source.split('.');
    const method=provider==='gog'?'GOGRPC':'EpicGamesRPC';
    const payload=JSON.stringify({action:'size',account,app_name:parts.join('.')});

    try{
      while(!stopped){
        const result=await rpc(method,{payload});
        if(!result?.pending){
          if(!saveInstallBytes(source,Number(result?.bytes)))installSizeRetry.set(source,Date.now()+300000);
          return;
        }
        await new Promise(resolve=>setTimeout(resolve,500));
      }
    }catch(error){
      installSizeRetry.set(source,Date.now()+300000);
      log('Store install size',error);
    }finally{
      installSizeRequests.delete(source);
      for(const host of barPanels.keys())updateBarPanel(host);
    }
  }
  function applyInstallSize(id,details){
    if(!details||!sizeBytes||sizeApp!==(Number(id)>>>0))return;
    if(!originalSize)originalSize={bHasAnyLocalContent:details.bHasAnyLocalContent,lDiskSpaceRequiredBytes:details.lDiskSpaceRequiredBytes};
    details.bHasAnyLocalContent=false;
    details.lDiskSpaceRequiredBytes=sizeBytes;
  }
  function publishInstallSize(){
    if(stopped||!sizeBytes)return false;
    const store=window.appDetailsStore;
    const data=store?.m_mapAppData?.get(sizeApp)||store?.m_mapAppData?.get(sizeApp|0);
    const current=data?.details;
    if(!current||typeof store.AppDetailsChanged!=='function')return false;
    if(current.bHasAnyLocalContent||current.lDiskSpaceRequiredBytes!==sizeBytes){
      const next={...current};
      applyInstallSize(sizeApp,next);
      store.AppDetailsChanged(next);
      refreshPlayBar(sizeApp);
    }
    return true;
  }
  function reloadLinkedPage(pending){
    if(pendingLinkReload!==pending)return;
    const {id,native}=pending;
    if(stopped||officialApp(id)!==native){
      clearLinkReload();
      return;
    }
    if(viewedApp()!==id){
      clearLinkReload();
      return;
    }
    const ui=window.SteamUIStore;
    const histories=[ui?.WindowStore?.MainWindowInstance?.History,ui?.ActiveWindowInstance?.History,window.tempNavStore?.m_history];
    const router=histories.find(history=>typeof history?.replace==='function'&&
      Number(history.location?.pathname?.match(/^\/library\/app\/(\d+)\/?$/)?.[1])===id);
    if(!router){
      clearLinkReload();
      return;
    }
    const location={...router.location};
    // Leave the details route for one frame so Steam unmounts the old page.
    router.replace('/library/home');
    const home=router.location;
    const reopen=()=>{
      if(pendingLinkReload!==pending)return;
      if(router.location===home&&home.pathname==='/library/home')router.replace(location);
      clearLinkReload();
    };
    if(typeof window.requestAnimationFrame==='function')window.requestAnimationFrame(()=>window.requestAnimationFrame(reopen));
    else setTimeout(reopen,32);
  }
  function resetInstallSize(){
    const store=window.appDetailsStore;
    const data=store?.m_mapAppData?.get(sizeApp)||store?.m_mapAppData?.get(sizeApp|0);
    const restore=originalSize;
    originalSize=undefined;
    sizeApp=undefined;
    sizeSource=undefined;
    sizeBytes=undefined;
    if(data?.details&&restore)store.AppDetailsChanged({...data.details,...restore});
  }
  function syncInstallSize(id){
    const source=installSizeSource(id);
    const changed=sizeApp!==id||sizeSource!==source;
    if(changed){
      resetInstallSize();
      sizeApp=id;
      sizeSource=source;
    }
    if(!source)return;
    const cached=readInstallSize(source);
    if(changed&&(!cached||Date.now()-cached.at>=cacheDay)&&Date.now()>=(installSizeRetry.get(source)||0)){
      if(!installSizeRequests.has(source))installSizeRequests.set(source,fetchStoreSize(source));
    }
    if(!cached)return;
    sizeBytes=cached.bytes;
    publishInstallSize();
  }
  function watchSelectedShortcut(){
    if(stopped)return;clearTimeout(panelTimer);
    try{
      const id=viewedApp();
      syncInstallSize(id);
      watchBarPanels();
      for(const host of barPanels.keys())updateBarPanel(host);
    }catch(error){log('Install size display',error);}
    installShortcutLogoPosition();
    try{watchFriendIcons();}catch(error){log('Friend game icons',error);}
    try { watchArtwork(viewedApp()); } catch (error) { log("Artwork focus", error); }
    try{installActivityLinks();installFriendsGameplayInfo();watchControllerPanelDetails();const id=viewedApp(),changed=lastSelection!==id;watchExternalPlaytimeFocus(id);if(changed){lastSelection=id;pollCloudStatus(runningShortcuts());}syncSelectedController(id);syncControllerPanel(id);if(changed){if(id>0)prepareSelected(id,true);if(id>=0x80000000){const info=immediateInfo(id);if(info&&!officialApp(id))applyMetadata(id,info,false);installNativeActivity();installCommunityLoader();retryCommunityData(id);publishLibraryData();priorityPending=true;refreshOfficialIcons();scan();refreshViewedMetadata();if(linksReady)autoLinkViewed();}}}
    catch(e){log('Selected shortcut',e);}finally{if(!stopped)panelTimer=setTimeout(watchSelectedShortcut,100);}
  }
  function queryClients() {
    if (!clients.size || Date.now()-clientScanAt>=30000) {
    clientScanAt=Date.now();
    const documents = [];
    try { for (const w of globalThis.SteamUIStore?.WindowStore?.SteamUIWindows || []) if (w?.BrowserWindow?.document) documents.push(w.BrowserWindow.document); } catch {}
    if (typeof document !== 'undefined') documents.push(document);
    for (const doc of documents) try {
      let inspected = 0;
      for (const el of doc.querySelectorAll('div')) {
        const key = Object.keys(el).find(k => k.startsWith('__reactFiber')); if (!key) continue;
        let fiber = el[key];
        for (let n=0; fiber && n<400; n++, fiber=fiber.return) {
          const props = fiber.memoizedProps;
          for (const value of [props?.client, props?.value]) if (typeof value?.getQueryCache === 'function' && typeof value?.setQueryData === 'function') clients.add(value);
        }
        if (++inspected >= 20) break;
      }
    } catch {}
    }
    for (const client of clients) if (!subscriptions.has(client)) try {
      const off = client.getQueryCache().subscribe(event => {
        if(event?.type==='observerRemoved'){achievementIconObservers.get(event.observer)?.();return;}
        if(event?.type==='observerAdded'){
          const key=event.query?.queryKey;
          if(key?.[0]==='achievements'&&['schema','schema_v2'].includes(key[2])&&rows.has(Number(key[1])>>>0)){
            queueMicrotask(()=>{if(!stopped&&(event.query.observers||[]).includes(event.observer))watchAchievementIconObserver(event.observer);});
          }
          return;
        }
        if (event?.type !== 'updated') return;
        const queryKey=event.query?.queryKey;
        if(Array.isArray(queryKey)&&queryKey[0]==='StoreItem'&&queryKey[2]==='default_info'){
          const id=Number(String(queryKey[1]).replace(/^app_/,''))>>>0;
          if(id>=0x80000000&&id===viewedApp()&&event.query?.state?.data?.visible!==true){
            queueMicrotask(()=>{if(!stopped&&id===viewedApp())seedNativeStoreItem(id,client,queryKey[3]);});
          }
          return;
        }
        if (!Array.isArray(queryKey)||queryKey[0]!=='achievements') return;
        const key = JSON.stringify(queryKey), value = pinned.get(key);
        if (!value || !rows.has(value.id)) return;
        if (event.query?.state?.data===value.data || JSON.stringify(event.query?.state?.data) === value.text) return;
        const now = Date.now(); if (now - value.start > 10000) { value.start = now; value.count = 0; }
        if (++value.count <= 5) queueMicrotask(() => { try { if (!stopped && pinned.get(key)===value && rows.has(value.id)) client.setQueryData(value.key, value.data); } catch {} });
      });
      subscriptions.set(client, off);
    } catch {}
    return [...clients];
  }
  function nativeActivityDay(dayBegin,events){
    const sorted=[...events].sort((a,b)=>Number(b.rtEventTime)-Number(a.rtEventTime));
    return {m_rtDayBegin:dayBegin,m_rgEvents:sorted,get dayBegin(){return this.m_rtDayBegin;},get allEvents(){return this.m_rgEvents;},get events(){return this.m_rgEvents.filter(e=>{try{return e?.BCanRender?.()??e?.BIsValid?.()??true;}catch{return false;}});},BHasEvents(){return this.events.length>0;},get isValid(){return this.BHasEvents();},GetLatestEventTime(){return this.m_rgEvents[0]?.rtEventTime??dayBegin;},GetEarliestEventTime(){return this.m_rgEvents.at(-1)?.rtEventTime??dayBegin;},SortEvents(){this.m_rgEvents.sort((a,b)=>b.rtEventTime-a.rtEventTime);},AddEvent(e){this.m_rgEvents.push(e);}};
  }
  const localActivityCache=new Map(), igdbEvents=new Map(), igdbEventsInflight=new Map(), igdbEventsRetry=new Map(), igdbHighlights=new Map(), igdbHighlightsInflight=new Map(), igdbHighlightsRetry=new Map();
  const activityLinkNavigators=new Map();
  const newsSourceDocuments=new Set();
  let localNewsModel,newsStore,libraryNewsTracker;
  const activityNewsHooks=new Map();
  const newsSourceRoute='steam://openurlforpid/0/';
  function hookActivityNews(store,key,handler){
    const original=store[key];
    if(typeof original!=='function')return;
    const hook=function(...args){return handler.apply(this,[original,...args]);};
    store[key]=hook;
    if(!activityNewsHooks.has(store))activityNewsHooks.set(store,[]);
    activityNewsHooks.get(store).push(()=>{
      if(store[key]===hook)store[key]=original;
    });
  }
  function installActivityNewsData(){
    const store=window.partnerEventStore,tracker=window.libraryEventStore;
    if(store!==newsStore){
      for(const restore of activityNewsHooks.get(newsStore)||[])restore();
      activityNewsHooks.delete(newsStore);
      newsStore=store;localNewsModel=undefined;
      if(store){
        hookActivityNews(store,'GetClanEventModel',function(original,gid){
          return localNewsModel&&localNewsModel.GID===gid?localNewsModel:original.call(this,gid);
        });
        hookActivityNews(store,'LoadAdjacentPartnerEventsByEvent',function(original,event,...args){
          if(typeof event?.GID==='string'&&event.GID.startsWith('phalk_igdb_'))return Promise.resolve([]);
          return original.call(this,event,...args);
        });
      }
    }
    if(tracker!==libraryNewsTracker){
      for(const restore of activityNewsHooks.get(libraryNewsTracker)||[])restore();
      activityNewsHooks.delete(libraryNewsTracker);
      libraryNewsTracker=tracker;
      if(tracker)for(const key of ['TrackEventShownToUserByGID','TrackEventClickedByUserByGID']){
        hookActivityNews(tracker,key,function(original,gid,...args){
          if(typeof gid!=='string'||!gid.startsWith('phalk_igdb_'))return original.call(this,gid,...args);
        });
      }
    }
  }
  function newsWebUrl(value){
    if(typeof value!=='string'||!value.trim())return;
    try{
      const url=new URL(value.replaceAll('&amp;','&'));
      if((url.protocol==='http:'||url.protocol==='https:')&&!url.username&&!url.password)return url;
    }catch{}
  }
  function newsYoutubeId(value){
    if(typeof value!=='string')return;
    const url=newsWebUrl(value.startsWith('//')?'https:'+value:value);
    if(!url)return;
    const host=url.hostname.replace(/^(?:www|m)\./,'');
    let id;
    if(host==='youtu.be')id=url.pathname.split('/')[1];
    else if(host==='youtube.com'||host==='youtube-nocookie.com'){
      id=url.pathname==='/watch'?url.searchParams.get('v'):
        url.pathname.match(/^\/(?:embed|shorts|live)\/([\w-]+)\/?$/)?.[1];
    }
    if(typeof id==='string'&&/^[\w-]{11}$/.test(id))return id;
  }
  function prepareLocalNews(id,gid,event){
    if(typeof newsStore?.RegisterClanEvents!=='function')return;
    const {preview,phalkIgdb:item}=event;
    const source=(newsWebUrl(item.url)||newsWebUrl(shortcutIgdbDestination(id)))?.href;
    const description=preview.strSummary;
    const body=description.replace(/<iframe\b[^>]*\bsrc\s*=\s*(["'])(.*?)\1[^>]*>\s*<\/iframe\s*>/gi,
      (frame,_quote,url)=>newsYoutubeId(url)?'':frame).trim().replaceAll('[','\\[');
    const links=[item.url,...Object.values(item.urls||{}),
      ...(description.match(/(?:https?:)?\/\/[^\s<>"'\[\]()]+/gi)||[]).map(url=>url.replace(/[.,!?;]+$/,''))];
    const videos=[...new Set(links.map(newsYoutubeId).filter(Boolean))];
    // The news reader renders its own YouTube player for this BBCode tag.
    const notes=[body,...videos.map(video=>'[previewyoutube='+video+';full][/previewyoutube]')].filter(Boolean).join('\n\n');
    // Use Steam's model factory in an isolated store so local IDs never enter
    // the official event indexes or trigger requests for adjacent announcements.
    const local=new newsStore.constructor();
    local.RegisterClanEvents([{
      gid,appid:0,clan_steamid:String(103582791429521408n+BigInt(id)),
      event_name:preview.strTitle,event_notes:notes,
      event_type:12,rtime32_start_time:preview.rtPostTime,published:true,unlisted:true,
      jsondata:JSON.stringify({localized_subtitle:['IGDB'],read_more_link:source&&newsSourceRoute+source})
    }]);
    const model=local.GetClanEventModel(gid);
    if(!model)return;
    // Keep the shortcut on the library route only, so the news reader
    // has no game or clan artwork to show in its header.
    model.clanSteamID?.SetAccountID?.(0);
    // Local entries have no Steam announcement to vote on or mark as read.
    model.AnnouncementGID=undefined;
    model.bOldAnnouncement=true;
    return model;
  }
  function onNewsSourceClick(event){
    const link=localNewsModel?.jsondata.read_more_link;
    if(!link||event.target?.closest?.('a[href]')?.getAttribute('href')!==link)return;
    const source=newsWebUrl(link.slice(newsSourceRoute.length));
    if(!source)return;
    const ui=window.SteamUIStore,store=ui?.WindowStore;
    const navigator=store?.GetWindowInstanceFromWindow?.(event.currentTarget.defaultView)?.Navigator||
      store?.MainWindowInstance?.Navigator||ui?.ActiveWindowInstance?.Navigator||window.tempNavStore?.GetNavigator?.();
    const open=navigator?.type==='desktop'?navigator.SteamWeb:navigator?.ExternalWeb;
    if(typeof open!=='function')return;
    // Steam's generic link handler sends this URL through WebChat. Open the
    // current local item's source directly with the native browser navigator.
    event.preventDefault();
    event.stopImmediatePropagation();
    open.call(navigator,source.href);
  }
  function syncNewsSourceDocuments(documents){
    for(const doc of newsSourceDocuments)if(!documents.has(doc)){
      doc.removeEventListener('click',onNewsSourceClick,true);
      newsSourceDocuments.delete(doc);
    }
    for(const doc of documents)if(typeof doc?.addEventListener==='function'&&!newsSourceDocuments.has(doc)){
      doc.addEventListener('click',onNewsSourceClick,true);
      newsSourceDocuments.add(doc);
    }
  }
  function installActivityLinks(){
    installActivityNewsData();
    const ui=window.SteamUIStore,main=ui?.WindowStore?.MainWindowInstance;
    const active=ui?.ActiveWindowInstance;
    const candidates=new Map([[main?.Navigator,main],[active?.Navigator,active||main]]);
    const fallback=window.tempNavStore?.GetNavigator?.();
    if(fallback&&!candidates.has(fallback))candidates.set(fallback,active||main);
    const popupName=ui?.MainInstanceUIMode===4?'SP BPM_uid0':'SP Desktop_uid0';
    syncNewsSourceDocuments(new Set([
      main?.BrowserWindow?.document,active?.BrowserWindow?.document,
      window.g_PopupManager?.GetExistingPopup?.(popupName)?.window?.document,
      window.document
    ]));
    for(const [navigator,restore] of activityLinkNavigators)if(!candidates.has(navigator))restore();
    for(const [navigator,instance] of candidates){
      if(typeof navigator?.App!=='function'||activityLinkNavigators.has(navigator))continue;
      const original=navigator.App,steamWeb=navigator.SteamWeb,externalWeb=navigator.ExternalWeb;
      const history=()=>instance?.History||window.tempNavStore?.m_history;
      const selected=()=>Number(history()?.location?.pathname?.match(/\/library\/app\/(\d+)/)?.[1]||viewedApp())>>>0;
      function app(...args){
        const id=Number(args[0])>>>0,gid=args[1]?.gidPartnerEvent;
        const shortcut=selected(),router=history(),location=router?.location;
        if(typeof gid==='string'&&gid.startsWith('phalk_igdb_'+id+'_')){
          const days=localActivityCache.get(id)?.value.appActivityByDay||[];
          for(const day of days){
            const event=day.allEvents.find(event=>event.announcementGID===gid&&event.phalkIgdb);
            if(!event)continue;
            localNewsModel=prepareLocalNews(id,gid,event);
            if(localNewsModel){
              if(shortcut===id&&location?.pathname?.startsWith('/library/app/')){
                return router.replace({...location,state:{...location.state,event_to_show:{appid:id,eventid:gid}}});
              }
              return original.apply(this,args);
            }
            return;
          }
          return;
        }
        if(gid&&id&&id===officialApp(shortcut)&&location?.pathname?.startsWith('/library/app/')){
          // Keep the shortcut route and give Steam's news modal the official AppID.
          return router.replace({...location,state:{...location.state,event_to_show:{appid:id,eventid:gid}}});
        }
        return original.apply(this,args);
      }
      function libraryWeb(originalWeb){
        return function(url,...args){
          const id=selected(),destination=typeof url==='string'?url.replace(/^steam:\/\/openurl(?:_external|forpid\/0)?\//,''):'';
          const source=localNewsModel?.jsondata.read_more_link?.slice(newsSourceRoute.length);
          if(destination&&((source&&newsWebUrl(destination)?.href===source)||
              id>=0x80000000&&!officialApp(id)&&destination===shortcutIgdbDestination(id))){
            if(navigator.type!=='desktop')return externalWeb?.call(this,destination);
            return steamWeb?.call(this,destination);
          }
          return originalWeb.call(this,url,...args);
        };
      }
      const openSteamWeb=typeof steamWeb==='function'?libraryWeb(steamWeb):steamWeb;
      const openExternalWeb=typeof externalWeb==='function'?libraryWeb(externalWeb):externalWeb;
      navigator.App=app;navigator.SteamWeb=openSteamWeb;navigator.ExternalWeb=openExternalWeb;
      activityLinkNavigators.set(navigator,()=>{
        if(navigator.App===app)navigator.App=original;
        if(navigator.SteamWeb===openSteamWeb)navigator.SteamWeb=steamWeb;
        if(navigator.ExternalWeb===openExternalWeb)navigator.ExternalWeb=externalWeb;
        activityLinkNavigators.delete(navigator);
      });
    }
  }
  function restoreActivityLinks(){
    syncNewsSourceDocuments(new Set());
    for(const restore of activityLinkNavigators.values())restore();
    for(const hooks of activityNewsHooks.values())for(const restore of hooks)restore();
    activityNewsHooks.clear();
    localNewsModel=undefined;newsStore=undefined;libraryNewsTracker=undefined;
  }
  async function fetchIgdbEvents(id,link){
    if(!link?.igdb_id||link.steam_appid||officialApp(id))return;
    const key=igdbPrefix+'events.'+String(link.igdb_id),memory=igdbEvents.get(id),prior=String(memory?.game)===String(link.igdb_id)?memory:cacheRead(key);
    if(prior&&String(prior.game)===String(link.igdb_id)){if(igdbEvents.get(id)!==prior){igdbEvents.set(id,prior);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();}if(prior.withUrls&&Date.now()-prior.at<cacheDay)return;}
    if(igdbEventsInflight.has(id)||Date.now()<(igdbEventsRetry.get(id)||0))return;
    igdbEventsRetry.set(id,Date.now()+300000);
    const fingerprint=String(link.igdb_id),task=rpc('GetIgdbEvents',{game_id:Number(link.igdb_id)}).then(result=>{
      const current=linked(id);if(result?.error){log('IGDB feed',result.error);return;}if(stopped||!current||current.steam_appid||String(current.igdb_id)!==fingerprint||!result?.items||typeof result.items!=='object')return;
      const entry={at:Date.now(),game:fingerprint,items:itemsOf(result),withUrls:true};igdbEvents.set(id,entry);cacheWrite(key,entry);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();
    }).catch(e=>log('IGDB events',e)).finally(()=>igdbEventsInflight.delete(id));
    igdbEventsInflight.set(id,task);return task;
  }

  async function fetchIgdbHighlights(id,link){
    if(!link?.igdb_id||link.steam_appid||officialApp(id))return;
    const key=igdbPrefix+'highlights.v3.'+String(link.igdb_id),memory=igdbHighlights.get(id),prior=String(memory?.game)===String(link.igdb_id)?memory:cacheRead(key);
    if(prior&&String(prior.game)===String(link.igdb_id)){if(igdbHighlights.get(id)!==prior){igdbHighlights.set(id,prior);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();}if(Date.now()-prior.at<cacheDay)return;}
    if(igdbHighlightsInflight.has(id)||Date.now()<(igdbHighlightsRetry.get(id)||0))return;
    igdbHighlightsRetry.set(id,Date.now()+300000);
    const fingerprint=String(link.igdb_id),task=rpc('GetIgdbHighlights',{game_id:Number(link.igdb_id)}).then(result=>{
      const current=linked(id);if(result?.error){log('IGDB feed',result.error);return;}if(stopped||!current||current.steam_appid||String(current.igdb_id)!==fingerprint||!result?.items||typeof result.items!=='object')return;
      const entry={at:Date.now(),game:fingerprint,items:itemsOf(result)};igdbHighlights.set(id,entry);cacheWrite(key,entry);localActivityCache.delete(id);publishNativeActivity?.(id);publishLibraryData();
    }).catch(e=>log('IGDB highlights',e)).finally(()=>igdbHighlightsInflight.delete(id));
    igdbHighlightsInflight.set(id,task);return task;
  }

  function activityTime(value){
    if(value==null||value==='')return 0;
    let t=Number(value);
    if(!Number.isFinite(t))t=Date.parse(String(value).replace(' ','T'))/1000;
    if(t>1e12)t/=1000;
    return Number.isFinite(t)&&t>0?Math.floor(t):0;
  }
  function nativeActivityData(id,base){
    const row=rows.get(id),actor=window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid;
    const user=actor?.ConvertTo64BitString?.(),valid=!!user&&row?.achievements?.length;
    const link=linked(id),isLocal=!officialApp(id)&&link?.igdb_id,matching=map=>isLocal&&String(map.get(id)?.game)===String(link.igdb_id)?map.get(id).items||[]:[],events=[...matching(igdbEvents),...matching(igdbHighlights)];
    if(!valid&&!events.length&&base)return base;
    const days=new Map(),source=base?.m_mapActivityByDay;
    if(source?.entries)for(const [key,day] of source.entries())days.set(Number(key),[...(day.events||day.allEvents||day.m_rgEvents||[])]);
    const sameActor=e=>e.eEventType===2&&e.steamIDActor?.ConvertTo64BitString?.()===user;
    const existingIds=new Set([...days.values()].flat().filter(sameActor).flatMap(e=>(e.achievements||e.m_rgAchievements||[]).map(a=>apiKey(a.strID))));
    let compiled;
    if(valid){
      compiled=compiledRow(id,user,row);
      const schema=compiled.schema.groups[0]?.achievements||[];
      const unlocks=new Map(),rarity=new Map(row.achievements.map(a=>[a.id,a.global_pct]));
      for(const a of schema){
        const time=activityTime(row.unlocks?.[a.api_name]);if(!time||existingIds.has(apiKey(a.api_name)))continue;
        const day=new Date(time*1000);day.setHours(0,0,0,0);const key=day.getTime()/1000;let group=unlocks.get(key);if(!group)unlocks.set(key,group=[]);
        group.push({strID:a.api_name,strName:a.name,strDescription:a.description,strImage:a.icon_achieved,flAchieved:rarity.get(a.api_name),rtUnlocked:time,bAchieved:true,bHidden:!!a.hidden});
      }
      for(const [key,items] of unlocks){
        const list=days.get(key)||[],own=list.filter(sameActor),combined=[...own.flatMap(e=>e.achievements||e.m_rgAchievements||[]),...items].sort((a,b)=>Number(b.rtUnlocked||0)-Number(a.rtUnlocked||0));
        const times=combined.map(a=>Number(a.rtUnlocked)).filter(t=>t>0),latest=Math.max(...times,...own.map(e=>Number(e.rtEventTime)||0)),oldest=Math.min(...times);
        const e={gameid:String(id),appid:id,unUniqueID:'phalk_ach_'+id+'_'+key,rtEventTime:latest,steamIDActor:actor,steamIDTarget:actor,eEventType:2,bIsGameActivity:false,commentThreads:[],activeThread:0,m_rtOldestAchievement:oldest,m_rgAchievements:combined,get achievements(){return this.m_rgAchievements;},GetAppIds(){return [this.appid];},BIsValid:()=>true,BCanRender:()=>true,GetParentalFeature:()=>own[0]?.GetParentalFeature?.()??0,BSupportsCommentThreads:()=>false,BUserCanDelete:()=>false,GetActiveCommentThread:()=>null,GetCacheEntries:()=>[],LoadDetails:async()=>false};
        days.set(key,[...list.filter(x=>!sameActor(x)),e]);
      }
    }
    for(const item of events){
      const time=activityTime(item.time);if(!time||!item.name)continue;
      const day=new Date(time*1000);day.setHours(0,0,0,0);const key=day.getTime()/1000,list=days.get(key)||[];
      const gid='phalk_igdb_'+id+'_'+item.id;
      // Steam's type 12 text card reads strCategory directly instead of
      // building a localization key from the event type.
      const description=String(item.description||'').replace(/&nbsp;|&#160;/gi,' ');
      const preview={eType:12,strCategory:'IGDB',strTitle:String(item.name),strSubTitle:description,strSummary:description,rgCapsuleImages:[],gid,clanAccountID:0,appid:id,rtPostTime:time};
      const event={gameid:String(id),appid:id,unUniqueID:gid,announcementGID:gid,rtEventTime:time,eEventType:1002,steamIDActor:actor,preview,phalkIgdb:item,BCanRender:()=>true,BIsValid:()=>true,IsEventLoaded:()=>false,GetEvent:async()=>null,GetParentalFeature:()=>0,GetCacheEntries:()=>[],LoadDetails:async()=>false};
      days.set(key,[...list,event]);
    }
    const signature=JSON.stringify([id,user,valid,events,base?.m_bNoMoreHistoryAvailable,[...days].map(([k,v])=>[k,v.map(e=>[e.unUniqueID,e.rtEventTime,e.eEventType,(e.achievements||e.m_rgAchievements||[]).map(a=>[a.strID,a.rtUnlocked,a.strName,a.strDescription,a.strImage,a.flAchieved])])])]);
    const cached=localActivityCache.get(id);if(cached?.signature===signature&&cached.base===base&&cached.row===row&&cached.compiled===compiled)return cached.value;
    const map=new Map([...days].map(([k,e])=>[k,nativeActivityDay(k,e)])),ordered=[...map.values()].sort((a,b)=>b.dayBegin-a.dayBegin).filter(d=>d.BHasEvents());
    const value={m_unAppID:id,m_mapActivityByDay:map,m_AchievementMap:base?.m_AchievementMap||new Map(),m_rgCachedUserNewsEvents:[],m_rgCachedGameActivityEvents:[],m_bNoMoreHistoryAvailable:base?.m_bNoMoreHistoryAvailable??true,m_rtEarliestUserNewsTime:base?.earliest_user_news_time??4294967295,m_rtEarliestGameActivityTime:base?.earliest_game_activity_time??4294967295,m_rtLatestUserNewsTime:base?.latest_user_news_time??0,m_rtLatestGameActivityTime:base?.latest_game_activity_time??0,get earliest_user_news_time(){return this.m_rtEarliestUserNewsTime;},get earliest_game_activity_time(){return this.m_rtEarliestGameActivityTime;},get latest_user_news_time(){return this.m_rtLatestUserNewsTime;},get latest_game_activity_time(){return this.m_rtLatestGameActivityTime;},get appActivityByDay(){return ordered;},get lastAddedEventType(){return ordered[0]?.events[0]?.eEventType||0;},get lastAddedPartnerEvent(){return base?.lastAddedPartnerEvent||null;},BHasEvents(){return ordered.length>0;},GetActivityCache:()=>[],GetAchievementMapCache:()=>'[]',GetUserNewsCache:()=>[],GetGameActivityCache:()=>[],GetNewestActivityTime(){return ordered[0]?.GetLatestEventTime()||0;},GetOldestActivityTime(){return ordered.at(-1)?.GetEarliestEventTime()||4294967295;},LoadDetails:async()=>false,SortEvents(){for(const day of map.values())day.SortEvents();}};
    localActivityCache.set(id,{signature,base,row,compiled,value});if(localActivityCache.size>64)localActivityCache.delete(localActivityCache.keys().next().value);return value;
  }
  function shortcutStoreItem(id){
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id),info=immediateInfo(id),name=info?.name||app?.display_name||linked(id)?.name||'';
    if(!name)return;
    return {item_type:0,id,success:1,visible:true,name,store_url_path:'',store_url_slug:'',appid:id,type:0,included_types:[],included_appids:[],content_descriptorids:[]};
  }
  function seedNativeStoreItem(id,client,scope){
    const data=shortcutStoreItem(id);if(!data)return;
    for(const c of client?[client]:queryClients())try{
      const base=['StoreItem','app_'+id,'default_info'],keys=[scope?[...base,scope]:base,...(c.getQueryCache?.().getAll?.()||[]).filter(q=>q.queryKey?.[0]===base[0]&&q.queryKey?.[1]===base[1]&&q.queryKey?.[2]===base[2]).map(q=>q.queryKey)];
      for(const key of keys){const previous=c.getQueryState?.(key)?.data;if(previous?.visible!==true||previous?.name!==data.name)c.setQueryData(key,data);}
    }catch{}
  }
  let friendsGameplayInfoDispose;
  function refreshFriendsGameplayInfo(){
    const id=Number(viewedApp())>>>0;if(id<0x80000000)return;
    for(const client of queryClients())try{
      for(const query of client.getQueryCache().getAll()){
        const key=query.queryKey;
        if(Array.isArray(key)&&key[0]==='FriendsGameplayInfo'&&(Number(key[2])>>>0)===id)
          client.invalidateQueries({queryKey:key,exact:true});
      }
    }catch(e){log('Friends gameplay refresh',e);}
  }
  function installFriendsGameplayInfo(){
    if(friendsGameplayInfoDispose)return;
    const service=window.MILLENNIUM_API?.findModuleExport?.(value=>value&&typeof value.GetFriendsGameplayInfo==='function'&&typeof value.GetNicknameList==='function');
    if(!service)return;
    const original=service.GetFriendsGameplayInfo;
    function linkedGameplayInfo(transport,request,...args){
      try{
        const body=request?.Body?.(),id=Number(body?.toObject?.()?.appid)>>>0;
        if(id>=0x80000000){const native=officialApp(id);if(native)body.set_appid(native);}
      }catch(e){log('Friends gameplay link',e);}
      return original.call(this,transport,request,...args);
    }
    service.GetFriendsGameplayInfo=linkedGameplayInfo;
    friendsGameplayInfoDispose=()=>{if(service.GetFriendsGameplayInfo===linkedGameplayInfo)service.GetFriendsGameplayInfo=original;};
    refreshFriendsGameplayInfo();
  }
  const friendIconLookups=new Map(),friendIcons=new Map();
  let nextFriendIconScan=0;
  function friendGameTitle(placeholder){
    const key=Object.keys(placeholder).find(name=>name.startsWith('__reactFiber$'));
    for(let fiber=key&&placeholder[key];fiber;fiber=fiber.return){
      const friend=fiber.stateNode?.props?.friend||fiber.memoizedProps?.friend;
      const persona=friend?.persona;
      if(!persona)continue;
      if(!persona.is_in_nonsteam_game||persona.m_unGamePlayedAppID)return '';
      return String(persona.GetCurrentGameName?.()||persona.m_strGameExtraInfo||'').trim();
    }
    return '';
  }
  function friendGameIcon(title){
    const search=title;
    const key=titleKey(title);
    if(key.length<2||title.length>200)return;
    let entry=friendIconLookups.get(key);
    if(!entry||entry.until<=Date.now()){
      entry={until:Date.now()+300000};
      friendIconLookups.set(key,entry);
      const current=()=>!stopped&&friendIconLookups.get(key)===entry;
      findSteamMatches(title,current,undefined,true).then(async matches=>{
        if(!current())return;
        if(matches.length===1){
          entry.appid=Number(matches[0].appid);
          return;
        }
        const icon=await artworkResult('GetSteamGridDBArtwork',{payload:JSON.stringify({
          name:search,asset_type:'icon',dimension:'all'
        })});
        if(current()&&icon?.data&&['png','jpg'].includes(icon.format)){
          entry.icon='data:image/'+icon.format+';base64,'+icon.data;
        }
      }).catch(error=>log('Friend game icon',error));
    }
    const info=entry.appid&&window.appInfoStore?.GetAppInfo?.(entry.appid);
    const url=entry.icon||achievementIcon(info?.icon_url)||(entry.appid&&gameIcon(entry.appid));
    if(url&&url!==entry.failedUrl)return {url,entry};
  }
  function removeFriendIcon(placeholder){
    const icon=friendIcons.get(placeholder);
    if(!icon)return;
    icon.image.remove();
    placeholder.style.display=icon.display;
    friendIcons.delete(placeholder);
  }
  function watchFriendIcons(){
    if(stopped||Date.now()<nextFriendIconScan)return;
    nextFriendIconScan=Date.now()+1000;
    const visible=new Set();
    for(const doc of steamDataDocuments(true)){
      for(const placeholder of doc.querySelectorAll('.FriendInGameIcon > .FriendInGameIcon_NA')){
        const title=friendGameTitle(placeholder);
        if(!title)continue;
        const icon=friendGameIcon(title);
        if(!icon)continue;
        visible.add(placeholder);
        const previous=friendIcons.get(placeholder);
        if(previous?.url===icon.url&&previous.image.isConnected)continue;
        removeFriendIcon(placeholder);
        const image=doc.createElement('img');
        image.className='gameIcon';
        image.alt=title;
        image.draggable=false;
        image.style.display='none';
        const record={image,url:icon.url,display:placeholder.style.display};
        friendIcons.set(placeholder,record);
        image.onload=()=>{
          if(stopped||friendIcons.get(placeholder)!==record||friendGameTitle(placeholder)!==title)return;
          placeholder.style.display='none';
          image.style.display='';
        };
        image.onerror=()=>{
          icon.entry.failedUrl=icon.url;
          if(friendIcons.get(placeholder)===record)removeFriendIcon(placeholder);
        };
        placeholder.after(image);
        image.src=icon.url;
      }
    }
    for(const placeholder of friendIcons.keys())if(!visible.has(placeholder))removeFriendIcon(placeholder);
    for(const [key,entry] of friendIconLookups)if(entry.until<=Date.now())friendIconLookups.delete(key);
  }
  function stopFriendIcons(){
    for(const placeholder of friendIcons.keys())removeFriendIcon(placeholder);
    friendIconLookups.clear();
  }
  function installNativeActivity(){
    if(activityDispose)return;
    const api=window.MILLENNIUM_API;let store;
    if(webpack)try{store=webpack(15983)?.yX;}catch{}
    store=store||window.appActivityStore||globalThis.appActivityStore;
    if(!store&&api?.findModuleExport)try{store=api.findModuleExport(v=>v&&typeof v.GetAppActivity==='function'&&typeof v.RestoreActivity==='function');}catch{}
    if(!store||typeof store.GetAppActivity!=='function')return;
    const old=store.GetAppActivity,guards=[],originalEntries=new Map(),published=new Map(),restored=new Set();let disposed=false;
    function patched(appid,...args){
      const id=Number(appid)>>>0;
      if(id<0x80000000){
        const current=old.call(this,appid,...args);
        if(!isManualRow(rows.get(id))&&rows.get(id)?.source!=='phalk-local'){
          if(!published.has(id))return current;
          const base=originalEntries.get(id);
          if(this.m_mapAppActivity?.get(id)===published.get(id)){
            if(base===undefined)this.m_mapAppActivity.delete(id);
            else this.m_mapAppActivity.set(id,base);
          }
          published.delete(id);originalEntries.delete(id);localActivityCache.delete(id);
          return this.m_mapAppActivity?.get(id)??base;
        }
        if(current!==published.get(id)||!originalEntries.has(id))originalEntries.set(id,current);
        const value=nativeActivityData(id,originalEntries.get(id));
        if(value&&this.m_mapAppActivity&&current!==value){this.m_mapAppActivity.set(id,value);published.set(id,value);}
        return value;
      }
      const native=officialApp(id),map=this.m_mapAppActivity,current=map?.get(id);
      const link=linked(id);
      if (linksReady && !native && link?.igdb_id) {
        // The native feed supplies its own AppID, even when Big Picture has no route.
        fetchIgdbEvents(id,link);
        fetchIgdbHighlights(id,link);
      }
      if(current!==published.get(id)||!originalEntries.has(id))originalEntries.set(id,current);
      if(!native&&!restored.has(id)&&typeof this.RestoreCachedActivity==='function'){
        restored.add(id);Promise.resolve().then(()=>disposed?undefined:this.RestoreCachedActivity(id)).then(()=>{if(!disposed){patched.call(this,id);}},e=>log('Restore shortcut activity',e));
      }
      const base=native?old.call(this,native,...args):originalEntries.get(id),value=nativeActivityData(id,base);
      if(map?.set&&current!==value){map.set(id,value);published.set(id,value);}return value;
    }
    store.GetAppActivity=patched;
    publishNativeActivity=id=>{const key=Number(id)>>>0;if(key>=0x80000000||isManualRow(rows.get(key))||rows.get(key)?.source==='phalk-local'||published.has(key))try{patched.call(store,id);}catch(e){log('Activity publish',e);}};
    for(const name of ['FetchLatestActivity','FetchLatestActivityFromServer','FetchActivityHistory','RequestRestoreActivity','RestoreActivity','MergeLatestActivityFromServer','MergeActivityHistory','SaveActivity']){const fn=store[name];if(typeof fn!=='function')continue;const wrapper=function(appid,...args){const id=Number(appid)>>>0;if(id<0x80000000)return fn.call(this,appid,...args);if(name==='SaveActivity'){openShortcutProfile(id);return Promise.resolve();}const native=officialApp(id);return native?fn.call(this,native,...args):Promise.resolve();};store[name]=wrapper;guards.push([name,fn,wrapper]);}
    activityDispose=()=>{disposed=true;publishNativeActivity=undefined;if(store.GetAppActivity===patched)store.GetAppActivity=old;for(const [name,fn,wrapper] of guards)if(store[name]===wrapper)store[name]=fn;for(const [id,value] of published){const map=store.m_mapAppActivity;if(map?.get(id)===value){const original=originalEntries.get(id);if(original===undefined)map.delete(id);else map.set(id,original);}}localActivityCache.clear();};publishNativeActivity(viewedApp());log('Native activity data adapter installed');
  }
  function communityGameIcon(id) {
    const store=window.appStore;
    const app=store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
    const icon=gameIcon(id);
    if (icon) return icon;
    try {
      return achievementIcon(store?.GetIconURLForApp?.(app));
    } catch {}
  }
  async function communityCreatorAvatar(id) {
    let icon=communityGameIcon(id);
    if (icon || typeof window.SteamClient?.Apps?.RequestIconDataForApp!=='function') return icon||'';
    // Steam can publish a shortcut's icon data asynchronously after the first request.
    for (let retry=0;retry<4&&!stopped;retry++) {
      await new Promise(resolve=>setTimeout(resolve,125));
      icon=communityGameIcon(id);
      if (icon) return icon;
    }
    return '';
  }
  function communityPayload(id,page,avatar=''){
    if(Number(page)>1)return {vecContent:[],mapVotes:new Map()};
    const vecContent=getMedia(id).slice(0,1000).flatMap((item,i)=>{
      const image=/^[\w-]+$/.test(item.image||'')?item.image:null,video=/^[\w-]+$/.test(item.video||'')?item.video:null;
      if(!image&&!video)return [];
      const thumb=video?'https://i.ytimg.com/vi/'+video+'/hqdefault.jpg':'https://images.igdb.com/igdb/image/upload/t_screenshot_big/'+image+'.jpg';
      return [{published_file_id:String(900000000000000+id*10000+i),type:video?4:(item.type||item.kind)==='artwork'?3:5,title:item.title||'IGDB',description:item.description||'',preview_image_url:thumb,full_image_url:video?thumb:'https://images.igdb.com/igdb/image/upload/t_1080p/'+image+'.jpg',image_width:Number(item.width)||960,image_height:Number(item.height)||540,youtube_video_id:video,comment_count:null,votes_for:null,content_descriptorids:[],spoiler_tag:false,rating_stars:0,maybe_inappropriate_sex:0,maybe_inappropriate_violence:0,creator:{name:'IGDB',steamid:'76561200107748829',avatar,online_state:0},reactions:[]}];
    });return {vecContent,mapVotes:new Map()};
  }
  const communityLayoutTimers=new Set();
  const communityLayoutOriginals=new WeakMap();
  const communityLayoutElements=new Set();
  function constrainIgdbCommunityGallery(){
    const selector='img[src*="images.igdb.com/igdb/image/upload/"]',docs=new Set();
    if(typeof document!=='undefined')docs.add(document);
    try{for(const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[])if(entry?.BrowserWindow?.document)docs.add(entry.BrowserWindow.document);}catch{}
    try{const doc=window.g_PopupManager?.GetExistingPopup?.('SP BPM_uid0')?.window?.document;if(doc)docs.add(doc);}catch{}
    for(const doc of docs){
      const viewport=doc.documentElement?.clientWidth||0;if(!viewport)continue;
      for(const image of doc.querySelectorAll?.(selector)||[]){
        let column;
        for(let node=image;node?.parentElement;node=node.parentElement){
          const width=node.getBoundingClientRect?.().width||0;
          if(width>=viewport*.55&&width<=viewport*.9){column=node;break;}
        }
        if(!column)continue;
        const columnWidth=column.getBoundingClientRect().width;
        let gallery;
        for(let node=image.parentElement;node&&node!==column;node=node.parentElement){
          if((node.getBoundingClientRect?.().width||0)>columnWidth*1.1){gallery=node;break;}
        }
        if(!gallery)continue;
        if(!communityLayoutOriginals.has(gallery)){
          communityLayoutOriginals.set(gallery,{width:gallery.style.width,maxWidth:gallery.style.maxWidth,boxSizing:gallery.style.boxSizing,flexWrap:gallery.style.flexWrap});
          communityLayoutElements.add(gallery);
        }
        gallery.style.width='100%';
        gallery.style.maxWidth=columnWidth+'px';
        gallery.style.boxSizing='border-box';
        const display=doc.defaultView?.getComputedStyle?.(gallery).display;
        if(display==='flex'||display==='inline-flex')gallery.style.flexWrap='wrap';
      }
    }
  }
  function scheduleCommunityLayoutFix(){
    for(const delay of [0,80,240,600]){const timer=setTimeout(()=>{communityLayoutTimers.delete(timer);if(!stopped)constrainIgdbCommunityGallery();},delay);communityLayoutTimers.add(timer);}
  }
  const communityLoaders=new Map();
  function findCommunityDataLoader() {
    const api=window.MILLENNIUM_API;
    try {
      const type=api?.findModuleExport?.(value=>
        typeof value?.prototype?.LoadCommunityContentAndVotes==='function');
      if (type?.prototype?.LoadCommunityContentAndVotes) return type.prototype;
    } catch {}
    for (const fiber of steamDataFibers()) {
      const loader=fiber.stateNode?.m_loader;
      const proto=loader&&Object.getPrototypeOf(loader);
      if (typeof proto?.LoadCommunityContentAndVotes==='function') return proto;
    }
  }
  // Read the native data consumers from the desktop and Big Picture windows.
  function steamDataDocuments(includePopups=false){
    const documents=new Set();
    if (typeof document!=='undefined') documents.add(document);
    try {
      for (const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[]) {
        if (entry?.BrowserWindow?.document) documents.add(entry.BrowserWindow.document);
      }
    } catch {}
    for (const name of ['SP Desktop_uid0','SP BPM_uid0']) {
      try {
        const doc=window.g_PopupManager?.GetExistingPopup?.(name)?.window?.document;
        if (doc) documents.add(doc);
      } catch {}
    }
    if (includePopups) {
      try {
        for (const popup of window.g_PopupManager?.GetPopups?.()||[]) {
          if (popup?.window?.document) documents.add(popup.window.document);
        }
      } catch {}
    }
    return documents;
  }
  function* steamDataFibers(includePopups=false,selector='div') {
    for (const doc of steamDataDocuments(includePopups)) {
      const visited=new Set();
      for (const element of doc.querySelectorAll?.(selector)||[]) {
        const key=Object.keys(element).find(name=>name.startsWith('__reactFiber$'));
        for (let fiber=key&&element[key];fiber&&!visited.has(fiber);fiber=fiber.return) {
          visited.add(fiber);
          yield fiber;
        }
      }
    }
  }
  let nativeDownloadFormatter,downloadFormatterPending;
  function isDownloadFormatter(value){
    if(typeof value!=='function')return false;
    const code=String(value);
    return ['bUseBinary1K','bValueIsRate','bValueIsInBytes',
      'nMinimumDigitsAfterDecimal'].every(key=>code.includes(key));
  }
  function loadDownloadFormatter(){
    if(nativeDownloadFormatter||downloadFormatterPending||stopped)return;
    downloadFormatterPending=(async()=>{
      const api=window.MILLENNIUM_API;
      try{
        const found=api?.findModuleExport?.(isDownloadFormatter);
        if(isDownloadFormatter(found)){nativeDownloadFormatter=found;return;}
      }catch{}
      const {urls}=steamModules();
      // Prefer the known module, but discover by signature after Steam updates.
      const candidates=urls.slice().sort((a,b)=>
        Number(b.includes('chunk~b980797e15.js'))-
        Number(a.includes('chunk~b980797e15.js')));
      for(const url of candidates){
        if(stopped)return;
        try{
          const response=await fetch(url);
          if(!response.ok)continue;
          const code=await response.text();
          if(!code.includes('nMinimumDigitsAfterDecimal')||
             !code.includes('bValueIsRate'))continue;
          const module=await import(url);
          const found=Object.values(module).find(isDownloadFormatter);
          if(found){nativeDownloadFormatter=found;return;}
        }catch{}
      }
    })();
  }
  function formatDownloadSpeed(bytes){
    if(!Number.isFinite(bytes)||bytes<0)return '';
    if(!nativeDownloadFormatter){loadDownloadFormatter();return '';}
    try{
      const bits=!!window.settingsStore?.GetClientSetting?.('download_rate_bits_per_s')?.[0];
      return nativeDownloadFormatter(bytes*(bits?8:1),{
        nDigitsAfterDecimal:1,bUseBinary1K:false,
        bValueIsInBytes:!bits,bValueIsRate:true
      });
    }catch{return '';}
  }
  const downloadListTypes=new WeakMap();
  function downloadListType(type,props){
    if(typeof type!=='function'||!props?.item||typeof props.strName!=='string')return type;
    if(downloadListTypes.has(type))return downloadListTypes.get(type);
    const code=String(type);
    if(!code.includes('nNetworkBytesPerSecond')||
       !code.includes('#DisplayStatus_Percent_Fmt')){
      downloadListTypes.set(type,type);
      return type;
    }
    function DownloadListStatus(props){
      const result=type(props);
      if(stopped||!props.item?.BIsSelectedClientLocal?.())return result;
      const id=Number(props.item.appid)>>>0;
      const items=window.downloadsStore?.m_DownloadItems?.get('0')||[];
      const job=items.find(item=>item.phalkDownloadSource&&
        (Number(item.appid)>>>0)===id);
      if(!job?.active||job.paused||!job.phalkDownloadSpeed)return result;
      if(typeof result?.props?.status!=='string')return result;
      const speed=formatDownloadSpeed(job.phalkDownloadSpeed);
      if(!speed)return result;
      return window.SP_REACT.cloneElement(result,{
        status:result.props.status+' ('+speed+')'
      });
    }
    downloadListTypes.set(type,DownloadListStatus);
    return DownloadListStatus;
  }
  const downloadDetailsPrototypes=new Map();
  function restoreDownloadDetails(){
    for(const [proto,patch] of downloadDetailsPrototypes){
      if(proto.GetDetailsText===patch.wrapped)proto.GetDetailsText=patch.original;
    }
    downloadDetailsPrototypes.clear();
  }
  function patchDownloadDetails(component){
    const proto=Object.getPrototypeOf(component);
    if(!proto||downloadDetailsPrototypes.has(proto)||typeof proto.GetDetailsText!=='function')return;
    const original=proto.GetDetailsText;
    const wrapped=function(...args){
      const overview=this.props?.overview;
      if(!stopped&&overview?.BIsSelectedClientLocal?.()&&!this.props?.strGameActionDetailsOverride&&!this.state?.unGameActionID){
        const id=Number(overview.appid)>>>0;
        if(window.PhalkGOG?.isPreparingDownload?.(id)||
           window.PhalkEpicGames?.isPreparingDownload?.(id)){
          return 'Preparing to download...';
        }
        const items=window.downloadsStore?.m_DownloadItems?.get('0')||[];
        const job=items.find(item=>item.phalkDownloadSource&&(Number(item.appid)>>>0)===id);
        if(job&&(job.active||job.paused)){
          const percent=Number(job.overall_percent_complete);
          if(Number.isFinite(percent)){
            const text=Math.trunc(Math.max(0,Math.min(100,percent)))+'%';
            const speed=job.active&&!job.paused?formatDownloadSpeed(job.phalkDownloadSpeed):'';
            return speed?text+' ('+speed+')':text;
          }
        }
      }
      return original.apply(this,args);
    };
    proto.GetDetailsText=wrapped;
    downloadDetailsPrototypes.set(proto,{original,wrapped});
  }
  function refreshPlayBar(id,syncOverview){
    if(id==null||stopped)return;
    const key=Number(id)>>>0;
    const components=new Set();
    for(const fiber of steamDataFibers()){
      const component=fiber.stateNode;
      if(typeof component?.forceUpdate!=='function'||components.has(component))continue;
      const props=component.props;
      const page=typeof props?.renderChildrenFunc==='function'&&typeof component.RegisterForAppDetails==='function';
      const button=component.m_elActionButtonRef&&typeof component.FocusActionButton==='function';
      const bar=component.state&&'nGameActionDetailsOverride' in component.state;
      const status=typeof component.GetProgressBarPct==='function'&&typeof component.GetDetailsText==='function';
      if(!page&&!button&&!bar&&!status)continue;
      const overview=props?.overview;
      if((Number(overview?.appid??props?.details?.unAppID??props?.appid)>>>0)!==key)continue;
      components.add(component);
      if(status)patchDownloadDetails(component);
      if(overview)syncOverview?.(overview);
      component.forceUpdate();
    }

  }
  const retriedCommunityLoaders=new WeakSet();
  function retryCommunityData(id) {
    if (!linked(id)) return;
    for (const fiber of steamDataFibers()) {
      const loader=fiber.stateNode?.m_loader;
      if (!loader || (Number(loader.m_unAppID)>>>0)!==id ||
          typeof loader.LoadAdditionalContent!=='function' ||
          !communityLoaders.has(Object.getPrototypeOf(loader)) ||
          retriedCommunityLoaders.has(loader) || ![3,4].includes(loader.m_loadingState) ||
          loader.m_vecCards?.length) continue;
      if (!officialApp(id) && !getMedia(id).length) continue;
      retriedCommunityLoaders.add(loader);
      loader.m_nNextPage=1;
      loader.m_loadingState=0;
      loader.LoadAdditionalContent();
    }
  }
  function installCommunityLoader() {
    const proto=findCommunityDataLoader();
    if (!proto || communityLoaders.has(proto)) return;
    const original=proto.LoadCommunityContentAndVotes;
    async function load(appid,page,...args) {
      const id=Number(appid)>>>0;
      if (id<0x80000000) return original.call(this,appid,page,...args);
      const native=officialApp(id);
      if (native) return original.call(this,native,page,...args);
      const link=linked(id);
      if (!link || Number(page)>1) return communityPayload(id,page);
      if (!getMedia(id).length) await fetchMedia(id,link);
      const avatar=getMedia(id).length?await communityCreatorAvatar(id):'';
      const payload=communityPayload(id,page,avatar);
      if(payload.vecContent.length)scheduleCommunityLayoutFix();
      return payload;
    }
    proto.LoadCommunityContentAndVotes=load;
    communityLoaders.set(proto,()=>{
      if (proto.LoadCommunityContentAndVotes===load) proto.LoadCommunityContentAndVotes=original;
    });
  }
  // @ACHIEVEMENTS_1@
  function viewedApp() {
    try {
      if(window.SteamUIStore?.MainInstanceUIMode===4){
        const surface=window.g_PopupManager?.GetExistingPopup('SP BPM_uid0')?.window;
        const bpmPath=surface?.location?.pathname||'', route=bpmPath.match(/\/library\/app\/(\d+)/);
        if(route)return Number(route[1])>>>0;
        let el=surface?.document?.activeElement;
        for(let n=0;el&&n<8;n++,el=el.parentElement){
          for(const value of [el.getAttribute?.('data-appid'),el.getAttribute?.('data-app-id'),el.getAttribute?.('href')]){
            const match=String(value||'').match(/^(\d{1,10})$/)||String(value||'').match(/\/app\/(\d{1,10})/);if(match)return Number(match[1])>>>0;
          }
          for(const key of Object.keys(el))if(key.startsWith('__reactFiber')||key.startsWith('__reactProps')){
            let fiber=el[key];for(let depth=0;fiber&&depth<8;depth++,fiber=fiber.return){const p=fiber.memoizedProps||fiber,id=p?.appid??p?.appId??p?.overview?.appid??p?.app?.appid;if(Number.isInteger(Number(id))&&Number(id)!==0)return Number(id)>>>0;}
          }
        }
        return undefined;
      }
      const surface=window.SteamUIStore?.MainWindow?.BrowserWindow;
      const path=window.MainWindowBrowserManager?.m_lastLocation?.pathname || surface?.location?.pathname || window.location?.pathname || '';
      const match=path.match(/\/library\/app\/(\d+)/);return match?Number(match[1])>>>0:undefined;
    }catch{return undefined;}
  }
  function restoreMetadata(id){
    const saved=metadataOriginal.get(id);if(!saved)return;
    try{if(saved.data.descriptionsData===saved.writtenDescriptions)saved.data.descriptionsData=saved.descriptions;if(saved.data.associationData===saved.writtenAssociations)saved.data.associationData=saved.associations;if(saved.overview&&saved.overview.display_name===saved.writtenName)saved.overview.display_name=saved.name;if(saved.overview&&saved.overview.rt_original_release_date===saved.writtenDate)saved.overview.rt_original_release_date=saved.originalDate;if(saved.overview&&saved.overview.rt_steam_release_date===saved.writtenDate)saved.overview.rt_steam_release_date=saved.steamDate;}catch{}
    metadataOriginal.delete(id);
  }
  function applyMetadata(id,info,notify=true,providedData){
    const store=window.appDetailsStore,app=providedData||store?.GetAppData?.(id)||store?.GetAppData?.(id|0);if(!app)return false;
    const overview=window.appStore?.GetAppOverviewByAppID?.(id),old=metadataOriginal.get(id);
    if(officialApp(id)&&app.descriptionsData!==old?.writtenDescriptions&&
        (app.descriptionsData?.strSnippet||app.descriptionsData?.strFullDescription)){
      restoreMetadata(id);
      return false;
    }
    if(old&&old.data===app&&old.signature===JSON.stringify(info)&&app.descriptionsData===old.writtenDescriptions&&app.associationData===old.writtenAssociations)return true;
    if(old&&old.data!==app)restoreMetadata(id);
    const saved=metadataOriginal.get(id)||{data:app,descriptions:app.descriptionsData,associations:app.associationData,overview,name:overview?.display_name,originalDate:overview?.rt_original_release_date,steamDate:overview?.rt_steam_release_date};
    const descriptions={strSnippet:info.description||'',strFullDescription:info.description||''},associations={rgDevelopers:(info.developers||[]).map(strName=>({strName,strURL:null})),rgPublishers:(info.publishers||[]).map(strName=>({strName,strURL:null})),rgFranchises:[]};
    app.descriptionsData=descriptions;app.associationData=associations;
    // Keep the actual shortcut name and identity intact.
    const date=releaseTime(info.release_date),writtenDate=Number.isFinite(date)?Math.floor(date/1000):undefined;
    if(overview&&writtenDate){overview.rt_original_release_date=writtenDate;overview.rt_steam_release_date=writtenDate;}
    Object.assign(saved,{signature:JSON.stringify(info),writtenDescriptions:descriptions,writtenAssociations:associations,writtenName:info.name,writtenDate});metadataOriginal.set(id,saved);
    if(notify)publishLibraryData();return true;
  }
  function prepareSteamMetadata(id,native){
    if(!linksReady||autoInflight.has(id)||manualLinkSearches.has(id))return false;
    if(metadataInflight.has(id))return metadataInflight.get(id);
    const cached=metadata.get(id);
    if(cached)applyMetadata(id,cached);
    const store=window.appDetailsStore;
    const app=store?.GetAppData?.(id)||store?.GetAppData?.(id|0);
    if(app?.descriptionsData?.strSnippet||app?.descriptionsData?.strFullDescription||
        Date.now()<(metadataRetry.get(id)||0))return true;
    metadataRetry.set(id,Date.now()+300000);
    const task=rpc('SteamGameDetails',{appid:native}).then(data=>{
      if(stopped||metadataInflight.get(id)!==task||data?.error||!data?.description||officialApp(id)!==native)return;
      const info=infoFromLink(linked(id),data);
      metadata.set(id,info);
      applyMetadata(id,info);
    }).catch(error=>log('Steam game details',error)).finally(()=>{
      if(metadataInflight.get(id)!==task)return;
      metadataInflight.delete(id);

    });
    metadataInflight.set(id,task);
    return task;
  }
  async function refreshViewedMetadata(){
    if(stopped)return;clearTimeout(linkTimer);
    try{const id=viewedApp(),link=linked(id);if(!link)return;
      const native=officialApp(id);
      if(native){
        prepareSteamMetadata(id,native);
        return;
      }
      const cached=immediateInfo(id);if(cached)applyMetadata(id,cached);if(linksReady){fetchMedia(id,link);fetchIgdbEvents(id,link);fetchIgdbHighlights(id,link);}
      // Existing IGDB links may have only a subset of the fields saved. Preserve edits
      // and fill the missing fields from the exact IGDB record in memory.
      const o=link.overrides||{},needs=link.igdb_id&&['description','developers','publishers','release_date'].some(k=>!o[k]);
      if(linksReady&&needs&&!metadataInflight.has(id)&&Date.now()>=(metadataRetry.get(id)||0)){
        metadataRetry.set(id,Date.now()+300000);const fingerprint=JSON.stringify(link);
        const task=searchIgdb(o.name||link.name).then(result=>{
          if(stopped||JSON.stringify(linked(id))!==fingerprint||result?.error)return;
          const game=itemsOf(result).find(item=>String(item.id)===String(link.igdb_id));if(!game)return;
          const info=infoFromLink(link,game);metadata.set(id,info);applyMetadata(id,info);
        }).catch(e=>log('IGDB metadata',e)).finally(()=>{
          if(metadataInflight.get(id)===task)metadataInflight.delete(id);
        });
        metadataInflight.set(id,task);
      }
    }finally{if(!stopped){clearTimeout(linkTimer);linkTimer=setTimeout(refreshViewedMetadata,3000);}}
  }
  // @ACHIEVEMENTS_2@
  // @RETRO_ACHIEVEMENTS@
  // @EPIC_ACHIEVEMENTS@
  // @GOG_ACHIEVEMENTS@
  function steamId(input){const text=String(input||'').trim(), match=text.match(/(?:store\.steampowered\.com\/app\/|steamcommunity\.com\/app\/|steamdb\.info\/app\/|s\.team\/a\/)(\d+)/i);const n=Number(match?.[1]||text);return Number.isInteger(n)&&n>0&&n<0x80000000?n:undefined;}
  // Settings use Steam's own dialog controls. Resolve the loaded ES module by
  // its component signatures, since both filenames and exports can change.
  const formStyles={
    page:{padding:'16px',minWidth:0},
    section:{display:'grid',gap:'12px',marginBottom:'24px',minWidth:0},
    field:{display:'grid',gap:'6px',minWidth:0},
    input:{width:'100%',boxSizing:'border-box',minWidth:0},
    actions:{display:'grid',gridTemplateColumns:'repeat(auto-fit,minmax(min(100%, 180px),1fr))',gap:'8px'},
    status:{margin:0,whiteSpace:'pre-line',overflowWrap:'anywhere'}
  };
  let nativeSettingsControls,nativeSettingsPending;
  function settingsControlExports(source){
    if(!source.includes('DialogToggleField_NewUIContainer')||!source.includes('DialogSettingsSection')||!source.includes('DialogInput DialogInputPlaceholder'))return null;
    const exports=new Map();
    for(const block of source.matchAll(/\bexport\s*\{([^{}]+)\}(?!\s*from\b)/g)){
      for(const item of block[1].split(',')){
        const match=item.trim().match(/^([\w$]+)(?:\s+as\s+([\w$]+))?$/);
        if(match)exports.set(match[1],match[2]||match[1]);
      }
    }
    const names={
      toggle:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{let [\w$]+=[\w$]+\(`ToggleField`/)?.[1],
      section:source.match(/function ([\w$]+)\([^)]*\)\{[^{}]*\{label:[^}]+\}=[^;]+;return[^;]{0,260}`DialogSettingsSection`/)?.[1],
      button:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{return[^{}]+\{type:`button`,[^}]+`DialogButton`,`_DialogLayout`,`Secondary`/)?.[1],
      primary:source.match(/([\w$]+)\s*=\s*[\w$.]+\.forwardRef\(function\([^)]*\)\{return[^{}]+\{preferredFocus:!0,[^}]+`DialogButton`,`_DialogLayout`,`Primary`/)?.[1],
      input:source.match(/([\w$]+)\.prototype,`OnInputRef`,null/)?.[1],
      textarea:source.match(/([\w$]+)\.prototype,`InternalOnInput`,null/)?.[1],
      label:source.match(/([\w$]+)=[\w$]+\(`DialogLabel _DialogLayout`\)/)?.[1],
      heading:source.match(/([\w$]+)=[\w$]+\(`DialogControlsSectionHeader`/)?.[1],
      body:source.match(/([\w$]+)=[\w$]+\(`DialogBodyText`\)/)?.[1]
    };
    const resolved=Object.fromEntries(Object.entries(names).map(([key,name])=>[key,exports.get(name)]));
    return resolved.toggle&&resolved.section&&resolved.button&&resolved.input?resolved:null;
  }
  function steamModules(){
    const isModule=url=>{
      if(!/\/(?:chunk~[^/?]+|library)\.js(?:\?|$)/i.test(url))return false;
      try{
        if(!window.location?.href)return true;
        const candidate=new URL(url,window.location.href),current=new URL(window.location.href);
        return candidate.protocol===current.protocol&&candidate.host===current.host;
      }catch{return false;}
    };
    const urls=[...new Set([...(window.performance?.getEntriesByType?.('resource')||[]).map(entry=>entry.name),
      ...Array.from(document.scripts||[],script=>script.src)].filter(isModule))];
    return {urls,isModule};
  }
  async function discoverSettingsControls(){
    if(typeof fetch!=='function')return null;
    const {urls,isModule}=steamModules();
    // The current build's dialog module is tried first. Other loaded modules
    // are inspected only if its filename changes in a Steam update.
    urls.sort((a,b)=>Number(b.includes('chunk~1fa4b8f2ff.js'))-Number(a.includes('chunk~1fa4b8f2ff.js')));
    async function inspect(url){
      try{
        const response=await fetch(url);if(!response.ok)return null;
        const keys=settingsControlExports(await response.text());if(!keys)return null;
        const module=await import(url);
        const controls=Object.fromEntries(Object.entries(keys).map(([key,name])=>[key,name&&module[name]]));
        return controls.toggle&&controls.section&&controls.button&&controls.input?controls:null;
      }catch{return null;}
    }
    const known=urls.find(url=>url.includes('chunk~1fa4b8f2ff.js'));
    if(known){const found=await inspect(known);if(found)return found;}
    const library=urls.find(url=>/\/library\.js(?:\?|$)/i.test(url));
    let dependencies=[];
    if(library){
      try{
        const response=await fetch(library);
        if(response.ok){
          const source=await response.text();
          dependencies=[...new Set([...source.matchAll(/["'](\.\/chunk~[^"'\s]+\.js(?:\?[^"'\s]+)?)["']/g)]
            .map(match=>new URL(match[1],library).href).filter(isModule))];
        }
      }catch{}
    }
    const preferred=dependencies.find(url=>url.includes('chunk~1fa4b8f2ff.js')&&url!==known);
    if(preferred){const found=await inspect(preferred);if(found)return found;}
    const candidates=[...new Set([...urls,...dependencies])].filter(url=>url!==known&&url!==preferred&&url!==library);
    for(let i=0;i<candidates.length;i+=6){
      const results=await Promise.all(candidates.slice(i,i+6).map(inspect));
      const found=results.find(Boolean);if(found)return found;
    }
    return null;
  }
  function loadSettingsControls(){
    if(nativeSettingsControls)return Promise.resolve(nativeSettingsControls);
    if(!nativeSettingsPending)nativeSettingsPending=discoverSettingsControls().then(controls=>{
      if(controls)nativeSettingsControls=controls;return controls;
    }).catch(()=>null).finally(()=>{nativeSettingsPending=null;});
    return nativeSettingsPending;
  }
  function createSettingsUI(React,controls={}){
    const h=React.createElement;
    const heading=(label,tag='h3')=>h(controls.heading||tag,controls.heading?null:{className:'DialogControlsSectionHeader'},label);
    return {
      heading,
      section(label,...children){return controls.section?h(controls.section,{label,style:formStyles.section},...children):
        h('section',{className:'DialogSettingsSection DialogControlsSection',style:formStyles.section},heading(label),...children);},
      button(label,{primary=false,...props}={}){const Native=(primary&&controls.primary)||controls.button;
        return h(Native||'button',{type:'button',...(!Native?{className:'DialogButton _DialogLayout '+(primary?'Primary':'Secondary')}:{}),...props},label);},
      text(label,value,onChange,{tag='input',key=label,...props}={}){
        const inputProps={value:value??'',onChange:event=>onChange(event.target.value),...props};
        if(tag==='input'&&controls.input)return h(controls.input,{key,label,...inputProps});
        const Native=tag==='textarea'?controls.textarea:null;
        return h('label',{key,className:'DialogInputLabelGroup _DialogLayout',style:formStyles.field},label,
          h(Native||tag,{className:'DialogInput DialogInputPlaceholder DialogTextInputBase',style:formStyles.input,...inputProps}));
      },
      toggle(label,checked,onChange,props={}){return controls.toggle?h(controls.toggle,{label,checked:!!checked,onChange,controlled:true,useToggleRail:true,...props}):
        h('label',{className:'DialogToggleField _DialogLayout',style:{display:'flex',alignItems:'center',gap:'8px'}},
          h('input',{type:'checkbox',role:'switch',checked:!!checked,onChange:event=>onChange(event.target.checked),...props}),label);},
      status(value,props={}){return h(controls.body||'p',{style:formStyles.status,...(!controls.body?{className:'DialogBodyText'}:{}),...props},value);}
    };
  }
  function settingsSection(label,open,children,onToggle){
    const h=window.SP_REACT.createElement;
    const expanded=window.SteamUIStore?.MainInstanceUIMode===4;
    const props={className:'DialogSettingsSection DialogControlsSection',style:{...formStyles.section,padding:'12px 16px',borderRadius:'4px'}};
    const header={className:'DialogControlsSectionHeader',style:{fontWeight:600}};
    const content=Array.isArray(children)?children:[children];
    if(expanded)return h('section',props,h('div',header,label),...content);
    return h('details',{...props,open,onToggle},
      h('summary',{...header,style:{...header.style,cursor:'pointer',userSelect:'none'}},label),...content);
  }
  function useSettingsUI(){
    const React=window.SP_REACT;
    const [,setLoaded]=React.useState(0);
    React.useEffect(()=>{
      let active=true;
      if(!nativeSettingsControls)loadSettingsControls().then(controls=>{if(active&&controls)setLoaded(1);});
      return()=>{active=false;};
    },[]);
    return createSettingsUI(React,nativeSettingsControls);
  }
  async function gameLinkResults(source,items){
    const counts=new Map();
    for(const item of items){
      const key=titleKey(item.name);
      counts.set(key,(counts.get(key)||0)+1);
    }
    const results=await Promise.all(items.map(async item=>{
      const key=titleKey(item.name);
      if(!key||counts.get(key)<2)return {source,item};
      let details=item;
      if(source==='steam'){
        try{details=await rpc('SteamGameDetails',{appid:String(item.appid)});}
        catch(error){log('Game link details',error);details={};}
      }
      const year=releaseYear(details);
      const developer=developerNames(details).join(', ').trim();
      return {source,item,subtitle:[year,developer].filter(Boolean).join(' · ')};
    }));
    const labels=new Map();
    for(const result of results){
      if(result.subtitle===undefined)continue;
      const key=titleKey(result.item.name)+'|'+result.subtitle;
      labels.set(key,(labels.get(key)||0)+1);
    }
    for(const result of results){
      if(result.subtitle===undefined)continue;
      const key=titleKey(result.item.name)+'|'+result.subtitle;
      if(!result.subtitle||labels.get(key)>1){
        const id=source==='steam'?'AppID '+result.item.appid:'IGDB '+result.item.id;
        result.subtitle=[result.subtitle,id].filter(Boolean).join(' · ');
      }
    }
    return results;
  }
  function GamePropertiesPanel({appid}) {
    const React=window.SP_REACT,h=React.createElement;
    const entry=linked(appid)||{},shortcut=appid>=0x80000000;
    const game=window.appStore?.GetAppOverviewByAppID?.(appid)||window.appStore?.m_mapApps?.get(appid|0);
    const [fields,setFields]=React.useState(()=>({...entry.overrides}));
    const [steamApp,setSteamApp]=React.useState(String(entry.steam_appid||''));
    const [igdb,setIgdb]=React.useState(()=>({id:entry.igdb_id,media:entry.media,name:entry.name}));
    const [search,setSearch]=React.useState(game?.display_name||entry.name||'');
    const [results,setResults]=React.useState([]);
    const [linkStatus,setLinkStatus]=React.useState(()=>
      !entry.steam_appid&&!entry.dont_link&&qolSettings.autoLink&&
      ambiguousLinks.get(Number(appid)>>>0)===String(game?.display_name||'').trim()?ambiguousLinkStatus:'');
    const [musicStatus,setMusicStatus]=React.useState('');
    const [track,setTrack]=React.useState(null);
    const [playing,setPlaying]=React.useState(false);
    const [dontPlayMusic,setDontPlayMusic]=React.useState(entry.dont_play_music===true);
    const [dontLink,setDontLink]=React.useState(entry.dont_link===true);
    const [playtime,setPlaytime]=React.useState({minutes:'',recent:'',lastPlayed:''});
    const [playtimeStatus,setPlaytimeStatus]=React.useState('Loading playtime override...');
    const [playtimeBusy,setPlaytimeBusy]=React.useState(false);
    const playtimeAccount=window.appStore?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.();
    const previewOwner=React.useRef({});
    const trackRefresh=React.useRef(null);
    const trackingDownload=React.useRef(false);
    React.useEffect(()=>{
      let active=true,timer;
      const api=window.BigPictureGameMusic;
      api?.gameOptions?.(String(appid)).then(options=>{if(active)setDontPlayMusic(options?.dont_play_music===true);})
        .catch(error=>{if(active)setMusicStatus(error.message||String(error));});
      async function refreshTrack() {
        clearTimeout(timer);
        try {
          const result=await api?.trackInfo?.(String(appid));
          if(!active)return;
          setTrack(result||{available:false});
          if(result?.downloading){
            trackingDownload.current=true;
            timer=setTimeout(refreshTrack,1500);
          }else if(trackingDownload.current){
            trackingDownload.current=false;
            setMusicStatus(result?.downloadError||(result?.stage==='done'&&result.available?'Download complete. The new track is saved.':''));
          }
        }catch(error){
          if(active)setMusicStatus(error.message||String(error));
        }
      }
      trackRefresh.current=refreshTrack;
      refreshTrack();
      return ()=>{
        active=false;clearTimeout(timer);
        trackRefresh.current=null;
        api?.stopPreview?.(previewOwner.current);
      };
    },[appid]);
    React.useEffect(()=>{
      let active=true;
      if(!shortcut||!playtimeAccount){setPlaytimeStatus('Steam account is not available.');return()=>{active=false;};}
      rpc('GetPlaytimeOverride',{account:String(playtimeAccount),appid}).then(data=>{
        if(!active)return;
        const saved=loadPlaytimeOverrides(playtimeAccount)[appid|0];
        if(saved)data={minutes:saved.minutes,recent:saved.recent,last_played:saved.lastPlayed};
        if(!data||data.error)throw Error(data?.error||'Could not read localconfig.vdf.');
        const date=Number(data?.last_played)>0?new Date(Number(data.last_played)*1000):null;
        const localDate=date&&!Number.isNaN(date.getTime())?new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,16):'';
        setPlaytime({minutes:String(data?.minutes||0),recent:String(data?.recent||0),lastPlayed:localDate});
        setPlaytimeStatus(saved?'Values read from the saved playtime override.':'Values read from localconfig.vdf.');
      }).catch(error=>{if(active)setPlaytimeStatus(error.message||'Could not read localconfig.vdf.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    const [query,setQuery]=React.useState('');
    const [panelBusy,setPanelBusy]=React.useState(false);
    const lock=React.useRef(false);
    const {page,field,actions}=formStyles;
    const ui=useSettingsUI();
    const run=async (setStatus,work)=>{
      if (lock.current) return;
      lock.current=true;setPanelBusy(true);setStatus('');
      try { await work(); } catch(error) { setStatus(error.message||String(error)); }
      finally { lock.current=false;setPanelBusy(false); }
    };
    const action=(label,callback)=>ui.button(label,{disabled:panelBusy,onClick:callback});
    const text=(label,value,onChange,tag='input')=>ui.text(label,value,onChange,{tag});
    const sourceCacheKey='PhalkLocalAchievements.sources.v2.'+languageKey()+String(playtimeAccount||'')+'.'+appid;
    const initialSourceCache=cacheRead(sourceCacheKey)||{};
    const initialSources=Array.isArray(initialSourceCache.sources)?initialSourceCache.sources:[];
    const [achievementSources,setAchievementSources]=React.useState(()=>initialSources);
    const [achievementSourceRows,setAchievementSourceRows]=React.useState(()=>initialSourceCache.sourceRows||{});
    const [sourceChoice,setSourceChoice]=React.useState(()=>initialSourceCache.selected||'');
    const [sourceBusy,setSourceBusy]=React.useState(false);
    const [sourceStatus,setSourceStatus]=React.useState('');
    const [sourceLoaded,setSourceLoaded]=React.useState(()=>initialSourceCache.known===true||initialSources.length>0);
    React.useEffect(()=>{
      let active=true;
      if(!shortcut||!playtimeAccount)return()=>{active=false;};
      rpc('GetCachedAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})}).then(data=>{
        if(!active||data?.error)return;
        const cached=cacheRead(sourceCacheKey)||{};
        const sourceRows={...(cached.sourceRows||{})},current=rows.get(appid);
        if(current?.source&&!sourceRows[current.source])sourceRows[current.source]={id:current.source,row:current};
        const sources=(Array.isArray(data.sources)?data.sources:[]).map(item=>({...item,...(sourceRows[item.id]?.row?{row:sourceRows[item.id].row}:{})}));
        const currentSource=sources.some(item=>item.id===current?.source)?current.source:'';
        const selected=data.selected||cached.selected||currentSource||sources[0]?.id||(data.known?'none':'');
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);
        if(selected)setSourceChoice(selected);
        setSourceLoaded(data.known===true||sources.length>0||cached.known===true);
        cacheWrite(sourceCacheKey,{...cached,known:data.known===true||cached.known===true,sources,sourceRows,selected:selected||cached.selected||''});
      }).catch(error=>{if(active)setSourceStatus(error.message||'Could not load saved achievement sources.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    function clearAutomaticAchievementRow(){
      unpublishManualRow(appid,true,false,true);runningSessions.delete(appid);restoredRows.add(appid);
      try{localStorage.removeItem(rowKey(playtimeAccount,appid));}catch{}
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
    }
    function publishAchievementSource(source,sourceRows=achievementSourceRows){
      if(source==='none'){clearAutomaticAchievementRow();return true;}
      const row=sourceRows[source]?.row;
      if(!row?.achievements?.length)return false;
      const next={...row,appid:String(appid),unlocks:row.unlocks||{}};
      unpublishManualRow(appid,true,false,true);
      observeLocalAchievementSource(appid,next);
      rows.set(appid,next);runningSessions.delete(appid);
      persistRow(String(playtimeAccount),appid,next);
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
      return true;
    }
    async function selectAchievementSource(source){
      if(sourceBusy)return;
      const previous=sourceChoice;
      const previousRow=rows.get(appid);
      setSourceChoice(source);setSourceBusy(true);setSourceStatus('');
      if(!publishAchievementSource(source))clearAutomaticAchievementRow();
      cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:source});
      try{
        while(busy&&!stopped)await new Promise(resolve=>setTimeout(resolve,50));
        if(stopped||String(account)!==String(playtimeAccount)){setSourceChoice(previous);return;}
        const response=await rpc('SetAchievementSourceSelection',{payload:JSON.stringify({account:String(playtimeAccount),appid,source})});
        if(response?.error)throw Error(response.error);
        await scan(true,appid);
        setSourceStatus('Achievement source updated.');
      }catch(error){
        setSourceChoice(previous);
        cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:previous});
        const currentRow=rows.get(appid);
        if(previousRow&&currentRow!==previousRow){rows.delete(appid);runningSessions.delete(appid);
          if(isManualRow(previousRow))saveManualRow(appid,previousRow,account);
          else{rows.set(appid,previousRow);persistRow(String(playtimeAccount),appid,previousRow);clearTimeout(nativeTimer);updateNative();publishLibraryData();}}
        else if(!previousRow)clearAutomaticAchievementRow();
        setSourceStatus(error.message||'Could not change the achievement source.');
      }
      finally{setSourceBusy(false);}
    }
    async function rescanAchievementSources(){
      if(sourceBusy)return;
      setSourceBusy(true);setSourceStatus('Rescanning achievement sources...');
      try{
        while(busy&&!stopped)await new Promise(resolve=>setTimeout(resolve,50));
        if(stopped||String(account)!==String(playtimeAccount))return;
        const reset=await rpc('SetAchievementSourceSelection',{payload:JSON.stringify({account:String(playtimeAccount),appid,source:''})});
        if(reset?.error)throw Error(reset.error);
        await scan(true,appid);
        const data=await rpc('DiscoverAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})});
        if(data?.error)throw Error(data.error);
        const sources=Array.isArray(data?.sources)?data.sources:[];
        const sourceRows=Object.fromEntries(sources.map(item=>[item.id,item]));
        const selected=data?.selected||(sources[0]?.id||'none');
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);setSourceChoice(selected);setSourceLoaded(true);
        cacheWrite(sourceCacheKey,{known:true,sources,sourceRows,selected});
        publishAchievementSource(selected,sourceRows);
        setSourceStatus(sources.length?'Achievement sources rescanned.':'No achievement sources found.');
      }catch(error){setSourceStatus(error.message||'Could not rescan achievement sources.');}
      finally{setSourceBusy(false);}
    }
    const accordion=(label,open,...children)=>settingsSection(label,open,
      h('div',{style:{display:'grid',gap:'12px',paddingTop:'12px'}},...children));
    async function savePreference(key,value){
      if(key==='dont_play_music'){
        const response=await window.BigPictureGameMusic?.setGameOptions?.(String(appid),value);
        if(!response?.ok)throw Error(response?.error||'Could not save game music preference.');
        setDontPlayMusic(value);
        setMusicStatus(value?'Music playback disabled for this game.':'Music playback enabled for this game.');
        return;
      }
      const response=await rpc('SetShortcutPreferences',{payload:JSON.stringify({appid,dont_play_music:dontPlayMusic,dont_link:value})});
      if(!response?.ok)throw Error(response?.error||'Could not save game preferences.');
      ambiguousLinks.delete(Number(appid)>>>0);
      acceptLinks(response.links||{});setDontLink(value);
      setLinkStatus(value?'Automatic linking disabled for this game.':'Automatic linking enabled for this game.');
    }
    function lookup(source) {
      return run(setLinkStatus,async()=>{
        setResults([]);
        const id=Number(appid)>>>0;
        manualLinkSearches.add(id);
        let response;
        try{
          if(source==='steam'){
            const {queries}=steamSearchTerms(search,true);
            const found=new Map();
            for(const term of queries){
              if(term.length<2)continue;
              response=await rpc('SearchSteamGames',{term});
              if(response?.error)throw Error(response.error);
              for(const item of itemsOf(response))if(item?.appid&&!found.has(String(item.appid)))found.set(String(item.appid),item);
              if(found.size>=15)break;
            }
            const entries=[...found.values()];
            setResults(await gameLinkResults(source,entries));
            if(!entries.length)setLinkStatus('No Steam results found. Try a shorter title or Search IGDB.');
            return;
          }
          response=await searchIgdb(search);
        }finally{
          manualLinkSearches.delete(id);
        }
        if(response?.error) throw Error(response.error);
        const entries=itemsOf(response);
        setResults(await gameLinkResults(source,entries));
        if(!entries.length)setLinkStatus('No matching games found.');
      });
    }
    function choose(source,item) {
      if(source==='steam'){
        setSteamApp(String(item.appid));
        setIgdb({name:item.name});
      }else{
        setSteamApp('');
        setIgdb({id:item.id,media:item.media,name:item.name});
        setFields(Object.fromEntries(['name','description','developers','publishers','release_date']
          .map(key=>[key,item[key]||''])));
      }
      setResults([]);
      setLinkStatus('Selected '+item.name+'. Save to apply the link.');
    }
    function save(remove=false) {
      return run(setLinkStatus,async()=>{
        const native=steamId(steamApp);
        if(!remove&&steamApp.trim()&&!native)throw Error('Enter a valid Steam AppID or store URL.');
        const request=remove?{appid,remove:true}:{appid,steam_appid:native,name:igdb.name||game?.display_name||'',
          overrides:fields,igdb_id:igdb.id,media:igdb.media};
        const response=await rpc('SetSteamLink',{payload:JSON.stringify(request)});
        if(!response?.ok)throw Error(response?.error||'Could not save game details.');
        if(remove)autoLinkRetry.delete(Number(appid)>>>0);
        finishGameLink(appid,response.links||{},true);
        if(remove){setFields({});setSteamApp('');setIgdb({});}
        setLinkStatus(remove?'Link and overrides removed.':'Game link saved.');
      });
    }
    function music() {
      return run(setMusicStatus,async()=>{
        const api=window.BigPictureGameMusic;
        if(!api)throw Error('Game music is not ready yet.');
        await api.replaceMusic(String(appid),query);
        trackingDownload.current=true;
        setMusicStatus('Download started. The previous track is kept if the download fails.');
        await trackRefresh.current?.();
      });
    }
    function removeSavedTrack() {
      return run(setMusicStatus,async()=>{
        await removeGameMusic(appid);
        setPlaying(false);trackingDownload.current=false;setTrack({available:false});
        setMusicStatus('Saved track removed.');
      });
    }
    async function savePlaytime(){
      if(playtimeBusy)return;
      setPlaytimeBusy(true);setPlaytimeStatus('');
      try{
        const date=playtime.lastPlayed?new Date(playtime.lastPlayed):null;
        const minutes=Number(playtime.minutes),recent=Number(playtime.recent),lastPlayed=date?Math.floor(date.getTime()/1000):0;
        if(!playtime.minutes.trim()||!playtime.recent.trim()||![minutes,recent,lastPlayed].every(n=>Number.isInteger(n)&&n>=0&&n<=2147483647))
          throw Error('Enter whole minutes and a valid date.');
        const response=await rpc('SavePlaytimeOverride',{payload:JSON.stringify({account:String(playtimeAccount),appid,minutes,recent,last_played:lastPlayed})});
        if(!response?.ok)throw Error(response?.error||'Could not save playtime.');
        if(!publishPlaytimeOverride(playtimeAccount,appid,minutes,recent,lastPlayed))
          throw Error('Saved to localconfig.vdf, but the active account changed. Reopen properties.');
        setPlaytimeStatus('Playtime saved.');
      }catch(error){setPlaytimeStatus(error.message||'Could not save playtime override.');}
      finally{setPlaytimeBusy(false);}
    }
    function listen() {
      const api=window.BigPictureGameMusic;
      if(playing){api?.stopPreview(previewOwner.current);return;}
      return run(setMusicStatus,async()=>{
        if(!api)throw Error('Game music is not ready yet.');
        const started=await api.playPreview(String(appid),previewOwner.current,()=>setPlaying(false));
        setPlaying(started);
      });
    }
    const trackName=track?.title||(track?.video?'YouTube video '+track.video:'Untitled saved track');
    const stages={queued:'Waiting to download',searching:'Searching YouTube',downloading:'Downloading',
      processing:'Trimming silence and normalizing audio',saving:'Saving audio'};
    const stage=stages[track?.stage]||'Preparing download';
    const percent=Number.isFinite(track?.progress)?Math.min(100,Math.max(0,track.progress)):
      ['downloading','processing'].includes(track?.stage)?0:null;
    const [localFiles,setLocalFiles]=React.useState(null);
    React.useEffect(()=>{
      let active=true;
      setLocalFiles(null);
      if(shortcut&&playtimeAccount&&sourceChoice==='phalk-local'&&!sourceBusy){
        rpc('LocalAchievementFiles',{payload:JSON.stringify({account:String(playtimeAccount),appid})}).then(data=>{
          if(!active)return;
          setLocalFiles(data?.files||null);
          if(data?.error)setSourceStatus(data.error);
        }).catch(error=>{if(active)setSourceStatus(error.message||String(error));});
      }
      return()=>{active=false;};
    },[shortcut,playtimeAccount,appid,sourceChoice,sourceBusy]);
    async function openAchievementFile(kind){
      setSourceStatus('');
      try{
        const result=await rpc('LocalAchievementFiles',{payload:JSON.stringify({account:String(playtimeAccount),appid,open:kind})});
        if(!result?.ok)throw Error(result?.error||'Could not open the achievement file.');
      }catch(error){setSourceStatus(error.message||String(error));}
    }
    const sourceSection=shortcut?accordion('Achievement source',false,
      ui.button(sourceBusy?'Rescanning...':'Rescan Achievement Sources',{disabled:sourceBusy,onClick:rescanAchievementSources}),
      sourceLoaded?h('div',{style:{display:'grid',gap:'8px'}},
        ...achievementSources.map(item=>ui.toggle(item.label,sourceChoice===item.id,checked=>{if(checked)selectAchievementSource(item.id);},{key:item.id,disabled:sourceBusy})),
        ui.toggle('Disable achievements for this game',sourceChoice==='none',checked=>{if(checked)selectAchievementSource('none');},{disabled:sourceBusy})):null,
      sourceChoice==='phalk-local'&&localFiles?Object.entries(localFiles).map(([kind,path])=>
        h('div',{key:kind,style:field},
          ui.status((kind==='progress'?'Progress file':'Achievement definitions')+': '+path,{style:{...formStyles.status,overflowWrap:'anywhere'}}),
          ui.button(kind==='progress'?'Open progress file':'Open definitions file',{onClick:()=>openAchievementFile(kind)}))):null,
      sourceStatus?ui.status(sourceStatus,{role:'status'}):null):null;
    return h('div',{style:page},
      accordion('Game preferences',true,
        ui.toggle("Don't play music for this game",dontPlayMusic,value=>run(setMusicStatus,()=>savePreference('dont_play_music',value))),
        shortcut&&ui.toggle("Don't link this game",dontLink,value=>run(setLinkStatus,()=>savePreference('dont_link',value)))),
      shortcut&&accordion('Game link',false,
        text('Find a game',search,setSearch),
        h('div',{style:actions},action('Search Steam',()=>lookup('steam')),action('Search IGDB',()=>lookup('igdb'))),
        ui.status(linkStatus,{role:'status'}),
        results.length?h('div',{style:actions},...results.map(({source,item,subtitle})=>
          ui.button(subtitle?h('span',{style:{display:'block',lineHeight:'1.35',padding:'6px 0'}},
            item.name,h('span',{style:{display:'block',fontSize:'0.85em',opacity:0.85}},subtitle)):item.name,
            {key:source+':'+(item.appid||item.id),disabled:panelBusy,onClick:()=>choose(source,item)}))):null,
        text('Steam AppID or store URL',steamApp,setSteamApp),
        igdb.id?ui.status('IGDB game ID: '+igdb.id):null,
        ...Object.entries({name:'Name override',description:'Description override',developers:'Developers (comma-separated)',
          publishers:'Publishers (comma-separated)',release_date:'Release date override'}).map(([key,label])=>
          text(label,fields[key],value=>setFields({...fields,[key]:value}),key==='description'?'textarea':'input')),
        h('div',{style:actions},action('Save link',()=>save()),entry.steam_appid||entry.igdb_id||Object.keys(entry.overrides||{}).length?action('Remove link and overrides',()=>save(true)):null),
        ),
      sourceSection,
      accordion('Game music',false,
        ui.status(!track?'Loading saved track...':track.available?'Saved track: '+trackName:'No saved track'),
        track?.available?action(playing?'Stop preview':'Listen to saved track',listen):null,
        track?.available&&!track?.downloading?action('Remove saved track',removeSavedTrack):null,
        text('YouTube URL or search term (optional)',query,setQuery),
        ui.button('Download / Replace Music',{disabled:panelBusy||track?.downloading,onClick:music}),
        track?.downloading?h('div',{style:field},
          ui.status(stage+(percent===null?'...':' - '+Math.floor(percent)+'%'),{role:'status'}),
          h('progress',{max:100,...(percent===null?{}:{value:percent}),'aria-label':stage})):
          ui.status(track?.downloadError||musicStatus||'',{role:'status'})),
      shortcut&&accordion('Playtime',false,
        text('Total minutes',playtime.minutes,value=>setPlaytime({...playtime,minutes:value})),
        text('Minutes in the last two weeks',playtime.recent,value=>setPlaytime({...playtime,recent:value})),
        ui.text('Last played',playtime.lastPlayed,value=>setPlaytime({...playtime,lastPlayed:value}),{type:'datetime-local'}),
        ui.button('Save playtime',{disabled:playtimeBusy||!playtimeAccount||!playtime.minutes||!playtime.recent,onClick:savePlaytime}),
        ui.status(playtimeStatus,{role:'status'})));
  }

  const propertyPageLists=new Map();
  const renderedPropertyPages=new WeakMap();
  let propertyTimer,shortcutWindowTimer;
  const gamePropertiesPath=/^\/app\/([+-]?\d+)\/properties(?:\/|$)/;
  function* mountedPropertyRouters() {
    const roots=new Set(), inspected=new Set();
    function readPages(fiber) {
      const pages=fiber?.memoizedProps?.pages;
      if (!Array.isArray(pages)) return;
      const appPage=pages.find(page=>typeof page?.link==='string'&&gamePropertiesPath.test(page.link));
      if (appPage) return {pages,appid:Number(appPage.link.match(gamePropertiesPath)[1])>>>0};
    }
    function readPager(fiber,source) {
      const props=fiber?.memoizedProps;
      if (typeof props?.onPageRequested!=='function'||typeof props.page!=='string') return;
      const page=source.pages.find(item=>item?.link===props.page||item?.route===props.page);
      if (page?.link) return {...source,page:page.link,navigate:props.onPageRequested};
    }
    function* inspect(fiber) {
      if(inspected.has(fiber))return;
      inspected.add(fiber);
      const source=readPages(fiber);
      if(!source)return;
      // Capability and route checks also work when Big Picture inserts
      // wrapper fibers between the properties router and its pager.
      const queue=[];
      if (fiber.child) queue.push([fiber.child,0]);
      while(queue.length){
        const [child,depth]=queue.shift();
        const pager=readPager(child,source);
        if(pager){yield pager;return;}
        if(child.sibling)queue.push([child.sibling,depth]);
        if(child.child&&depth<5)queue.push([child.child,depth+1]);
      }
    }
    for(const fiber of steamDataFibers(true)){
      let root=fiber;
      while(root.return)root=root.return;
      const current=root.stateNode?.current;
      if(current){roots.add(current);continue;}
      const source=readPages(fiber.return);
      const pager=source&&readPager(fiber,source);
      if(pager)yield pager;
    }
    // DOM nodes can point at the previous alternate after a route change.
    // Follow the committed root, including React portals in pop-up windows.
    for(const root of roots){
      const stack=[root];
      while(stack.length){
        const fiber=stack.pop();
        yield* inspect(fiber);
        if(fiber.sibling)stack.push(fiber.sibling);
        if(fiber.child)stack.push(fiber.child);
      }
    }
  }
  const launchEditors=new Map();
  const shortcutObservers=new Map();
  function watchShortcutPanel(doc){
    if(!doc?.body||!doc.defaultView||shortcutObservers.has(doc))return;
    function inspect(){
      for(const input of doc.querySelectorAll('input')){
        const raw=input.value;
        if(!raw.startsWith('--headless '))continue;
        const name=raw.match(/\slaunch\s+"([^"]+)"/i)?.[1];
        const provider=/gog-launch\.ps1"/i.test(raw)?window.PhalkGOG:
          /epic-launch\.ps1"/i.test(raw)?window.PhalkEpicGames:null;
        const id=provider?.shortcutId?.(name);
        if(id&&launchParts({strLaunchOptions:raw},name))editShortcut(input,id,name);
      }
    }
    const observer=new doc.defaultView.MutationObserver(inspect);
    observer.observe(doc.body,{childList:true,subtree:true,attributes:true,attributeFilter:['value']});
    shortcutObservers.set(doc,observer);
    inspect();
  }
  function observeShortcutWindows(){
    if(stopped||window.SteamUIStore?.MainInstanceUIMode===4){
      shortcutWindowTimer=undefined;
      return;
    }
    shortcutWindowTimer=setTimeout(observeShortcutWindows,1);
    watchShortcutPanel(document);
    for(const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[])
      watchShortcutPanel(entry?.BrowserWindow?.document);
    for(const popup of window.g_PopupManager?.GetPopups?.()||[])
      watchShortcutPanel(popup?.window?.document);
    for(const [doc,observer] of shortcutObservers){
      if(!doc.defaultView||doc.defaultView.closed){
        observer.disconnect();
        shortcutObservers.delete(doc);
      }
    }
  }
  function launchParts(details,name){
    const raw=details?.strShortcutLaunchOptions||details?.strLaunchOptions||'';
    const match=/^(--headless\s+"[^"]+"(?:\s+-NoProfile\s+-ExecutionPolicy\s+Bypass\s+-File\s+"[^"]+")?\s+launch\s+"([^"]+)")(?:\s+(.*))?$/i.exec(raw);
    if(match?.[2]===name)return {base:match[1],extra:match[3]||''};
  }
  async function writeLaunch(id,name,base,read,isNew){
    const current=isNew?null:launchParts(await read(id),name);
    if(!isNew&&!current)return;
    if(!launchParts({strLaunchOptions:base},name))return;
    await window.SteamClient.Apps.SetShortcutLaunchOptions(id,base+(current?.extra?' '+current.extra:''));
  }
  function editShortcut(input,id,name){
      let container=input.parentElement;
      while(container&&container.querySelectorAll('input:not([type=checkbox])').length<4)container=container.parentElement;
      if(!container||launchEditors.has(container))return;
      const fields=[...container.querySelectorAll('input:not([type=checkbox])')];
      if(fields.length!==4||fields[3]!==input||!fields[1].value.toLowerCase().endsWith('conhost.exe'))return;
      const rows=fields.map(field=>{
        let row=field;
        while(row.parentElement!==container&&row.parentElement.querySelectorAll('input').length===1)row=row.parentElement;
        return row;
      });
      if(rows.some(row=>row.querySelector('[role=checkbox],[role=switch]')))return;
      const doc=input.ownerDocument;
      const label=doc.createElement('label');
      label.textContent='Game launch parameters';
      label.style.display='block';
      label.style.marginTop='16px';
      const editor=doc.createElement('input');
      editor.className=input.className;
      editor.style.cssText=input.style.cssText;
      editor.style.display='block';
      editor.style.width='100%';
      editor.style.boxSizing='border-box';
      editor.style.margin='8px 0 16px';
      editor.style.outline='none';
      editor.value=launchParts({strLaunchOptions:input.value},name).extra;
      label.append(editor);
      rows[3].before(label);
      const previous=rows.map(row=>row.style.display);
      rows.slice(1).forEach(row=>row.style.display='none');
      editor.onkeydown=event=>{if(event.key==='Enter'){event.preventDefault();editor.blur();}};
      editor.onchange=async()=>{
        const value=editor.value.trim();
        const current=launchParts({strLaunchOptions:input.value},name);
        if(!current||/[\r\n\0&|<>^%]/.test(value)||value.split('"').length%2===0){
          editor.setCustomValidity('Invalid launch parameters');
          editor.reportValidity();
          return;
        }
        editor.setCustomValidity('');
        const command=current.base+(value?' '+value:'');
        await window.SteamClient.Apps.SetShortcutLaunchOptions(id,command);
        Object.getOwnPropertyDescriptor(doc.defaultView.HTMLInputElement.prototype,'value').set.call(input,command);
        input.dispatchEvent(new doc.defaultView.Event('input',{bubbles:true}));
      };
      launchEditors.set(container,()=>{
        label.remove();
        rows.slice(1).forEach((row,i)=>row.style.display=previous[i+1]);
      });
  }
  function currentSteamAccount(){
    return String(window.friendStore?.currentUserSteamID?.GetAccountID?.()||window.appStore?.m_cm?.steamid?.GetAccountID?.()||'');
  }
  function invisibleKey(account,appid){
    return 'PhalkNonSteamLibrary.invisible.v1.'+account+'.'+(Number(appid)>>>0);
  }
  const invisibleDelay=2000;
  function installInvisibleLaunch(){
    const apps=window.SteamClient?.Apps;
    if(typeof apps?.RunGame!=='function')return;
    const original=apps.RunGame;
    let session,registration;
    const notify=message=>showGlobalToast('invisible-launch',message,{duration:5000});
    function clearSession(){
      if(!session)return;
      clearTimeout(session.timer);
      clearTimeout(session.restoreTimer);
      session=undefined;
    }
    function restore(){
      const current=session;
      clearSession();
      if(!current?.previous||currentSteamAccount()!==current.account||current.status.GetPersonaState()!==7)return;
      if([...runningShortcuts()].some(id=>cacheRead(invisibleKey(current.account,id))===true))return;
      if(current.previous===3)current.status.SetUserAway();
      else current.status.SetUserOnline();
    }
    function finish(id){
      if(!session?.games.delete(id)||session.games.size)return;
      clearTimeout(session.timer);
      session.restoreTimer=setTimeout(restore,invisibleDelay);
    }
    function lifetime({unAppID,bRunning}){
      const id=Number(unAppID)>>>0,game=session?.games.get(id);
      if(!game||!game.started)return;
      if(bRunning===true){
        game.lifetimeEvent=true;
        game.running=true;
      }
      if(bRunning===false)finish(id);
    }
    function checkSession(){
      const current=session;
      if(!current||!current.games.size)return;
      const {account,status,games}=current;
      const now=Date.now(),invisible=status.GetPersonaState()===7;
      if(account!==currentSteamAccount()||(!invisible&&(current.readyAt||now>=current.deadline))){
        if([...games.values()].some(game=>!game.started))notify('Launch cancelled. Steam did not confirm Invisible status.');
        clearSession();
        return;
      }
      if(invisible&&!current.readyAt)current.readyAt=now+invisibleDelay;
      const running=runningShortcuts();
      for(const [id,game] of games){
        if(!game.started){
          if(!current.readyAt||now<current.readyAt)continue;
          game.started=now;
          showGlobalToast('invisible-launch','');
          try{
            Promise.resolve(original.apply(game.target,game.args)).catch(()=>{
              if(session===current&&games.get(id)===game&&!game.running)finish(id);
            });
          }catch(error){finish(id);notify('Could not launch this game.');continue;}
        }
        if(running.has(id))game.running=true;
        else if(game.running&&!game.lifetimeEvent)finish(id);
        else if(!game.running&&now-game.started>=30000){
          // An unconfirmed launch may still be pending. Keep the account invisible.
          current.previous=undefined;
          finish(id);
          notify('Steam did not confirm the launch. Your status is still Invisible.');
        }
      }
      if(session===current&&games.size){
        const waiting=[...games.values()].some(game=>!game.started);
        current.timer=setTimeout(checkSession,waiting?100:500);
      }
    }
    function runGame(...args){
      const gameId=String(args[0]),account=currentSteamAccount();
      if(!account||!/^\d{1,20}$|^-\d{1,10}$/.test(gameId))return original.apply(this,args);
      const number=BigInt(gameId);
      const id=Number(number>0xffffffffn?number>>32n:number)>>>0;
      if(id<0x80000000||cacheRead(invisibleKey(account,id))!==true)return original.apply(this,args);
      const friends=window.g_FriendsUIApp;
      const status=friends?.GetCurrentUserStatusInterface?.();
      const previous=status?.GetPersonaState?.();
      if(previous===0&&friends?.FriendStore?.BIsOfflineMode?.())return original.apply(this,args);
      if(![1,3,4,7].includes(previous)||typeof status?.SetUserInvisible!=='function'){
        notify('Launch cancelled. Steam Friends status is unavailable.');
        return;
      }
      if(session&&(session.account!==account||session.status!==status||session.readyAt&&previous!==7))clearSession();
      if(!session){
        const prior=previous===4?friends.FriendStore?.GetPersonaStatePreference?.()||1:previous;
        session={account,status,previous:prior===7?undefined:prior,games:new Map(),deadline:Date.now()+5000};
        if(previous!==7){
          try{status.SetUserInvisible();}
          catch{
            clearSession();
            notify('Launch cancelled. Steam could not switch to Invisible.');
            return;
          }
        }
      }
      if(session.games.has(id))return;
      clearTimeout(session.restoreTimer);
      session.games.set(id,{target:this,args});
      if(!session.readyAt||Date.now()<session.readyAt)notify('Waiting for Invisible status before launching…');
      if(session.games.size===1)checkSession();
    }
    try{
      apps.RunGame=runGame;
      if(apps.RunGame!==runGame)return;
      registration=window.SteamClient?.GameSessions?.RegisterForAppLifetimeNotifications?.(lifetime);
    }catch(error){log('Invisible launch',error);}
    if(apps.RunGame!==runGame)return;
    return ()=>{
      if(apps.RunGame===runGame)apps.RunGame=original;
      registration?.unregister?.();
      if(session?.games.size){
        if([...session.games.values()].some(game=>game.started))clearSession();
        else restore();
      }
    };
  }
  const stopInvisibleLaunch=installInvisibleLaunch();
  function ShortcutPrivacyPanel({appid}){
    const React=window.SP_REACT,h=React.createElement;
    const ui=useSettingsUI();
    const store=window.appStore;
    const app=store?.GetAppOverviewByAppID?.(appid)||store?.m_mapApps?.get(appid)||store?.m_mapApps?.get(appid|0);
    const collections=window.collectionStore;
    const available=isShortcutApp(app)&&typeof collections?.BIsHidden==='function'&&typeof collections?.SetAppsAsHidden==='function';
    const [hidden,setHidden]=React.useState(()=>available&&!!collections.BIsHidden(app.appid));
    const [error,setError]=React.useState('');
    const account=currentSteamAccount(),key=invisibleKey(account,appid);
    const [invisible,setInvisible]=React.useState(()=>cacheRead(key)===true);
    React.useEffect(()=>{setInvisible(cacheRead(key)===true);},[key]);
    function changeInvisible(value){
      if(!cacheWrite(key,value)){setError('Could not save the Invisible setting.');return;}
      setError('');
      setInvisible(value);
    }
    React.useEffect(()=>{
      if(!available)return;
      const refresh=()=>setHidden(!!collections.BIsHidden(app.appid));
      refresh();
      const timer=setInterval(refresh,500);
      return()=>clearInterval(timer);
    },[available,collections,app?.appid]);
    async function change(value){
      setError('');
      try{
        await collections.SetAppsAsHidden([app.appid],value);
        const current=!!collections.BIsHidden(app.appid);
        setHidden(current);
        if(current!==value)setError('Steam could not change the visibility of this game.');
      }catch{setError('Steam could not change the visibility of this game.');}
    }
    return h('div',{style:formStyles.page},ui.section('Library visibility',
      ui.toggle('Hide this game in my library',hidden,change,{disabled:!available}),
      ui.status('Hidden games are available under View → Hidden Games. Friends can still see when you play.'),
      !available?ui.status('Steam library controls are unavailable.',{role:'alert'}):null),
      ui.section('Friends',
        ui.toggle('Appear invisible while playing this game',invisible,changeInvisible,{disabled:!account||!stopInvisibleLaunch}),
        ui.status('Launch from the Steam library. Your whole account appears offline to friends. The plugin waits 2 seconds after Steam confirms Invisible before launching, then 2 seconds after you quit before restoring your status.'),
        !stopInvisibleLaunch?ui.status('Steam launch controls are unavailable.',{role:'alert'}):null,
        error?ui.status(error,{role:'alert'}):null));
  }
  const privacyRoute='/app/:appid/properties/privacy';
  const cloudRoute='/app/:appid/properties/phalklibrary-cloud-saves';
  function addPropertyPages(tabs,appid,nativePage){
    const React=window.SP_REACT;
    const base=nativePage.match(gamePropertiesPath)[0].replace(/\/$/,'');
    const route='/app/:appid/properties/phalklibrary';
    const link=base+'/phalklibrary';
    const manualRoute='/app/:appid/properties/phalklibrary-manual-achievements';
    const added=[];
    if(appid>=0x80000000&&!tabs.some(tab=>tab?.route===privacyRoute||tab?.link===base+'/privacy')){
      const privacyTab={title:'Privacy',route:privacyRoute,link:base+'/privacy',
        content:React.createElement(ShortcutPrivacyPanel,{key:appid,appid})};
      const recording=tabs.findIndex(tab=>tab?.route==='/app/:appid/properties/gamerecording');
      tabs.splice(recording<0?tabs.length:recording+1,0,privacyTab);
      added.push(privacyTab);
    }
    if(!tabs.some(tab=>tab?.route===route)){
      const tab={title:'Phalk Non-Steam Library',route,link,content:React.createElement(GamePropertiesPanel,{key:appid,appid})};
      tabs.push(tab);added.push(tab);
    }
    if(appid>0&&!tabs.some(tab=>tab?.route===manualRoute)){
      const manualTab={title:'Manual Achievements',route:manualRoute,
        link:base+'/phalklibrary-manual-achievements',
        content:React.createElement(ManualAchievementPropertiesPanel,{key:appid,appid})};
      const baseIndex=tabs.findIndex(tab=>tab?.route===route);
      tabs.splice(baseIndex>=0?baseIndex+1:tabs.length,0,manualTab);added.push(manualTab);
    }
    if(appid>0&&supportsCloudSavesApp(appid)&&!tabs.some(tab=>tab?.route===cloudRoute)){
      const cloudTab={title:'Cloud Saves',route:cloudRoute,
        link:base+'/phalklibrary-cloud-saves',
        content:React.createElement(CloudSavesPropertiesPanel,{key:appid,appid})};
      const manualIndex=tabs.findIndex(tab=>tab?.route===manualRoute);
      tabs.splice(manualIndex>=0?manualIndex+1:tabs.length,0,cloudTab);added.push(cloudTab);
    }
    return added;
  }
  function propertyRouterProps(props){
    if(!Array.isArray(props?.pages)||!window.SP_REACT?.createElement)return props;
    const page=props.pages.find(item=>typeof item?.link==='string'&&gamePropertiesPath.test(item.link));
    if(!page)return props;
    // Steam resolves the active route while rendering, before the pager is mounted.
    const tabs=props.pages.slice();
    const appid=Number(page.link.match(gamePropertiesPath)[1])>>>0;
    const added=addPropertyPages(tabs,appid,page.link);
    if(!added.length)return props;
    renderedPropertyPages.set(tabs,added);
    return {...props,pages:tabs};
  }
  function extendGameProperties() {
    const React=window.SP_REACT;
    if (!React?.createElement) return;
    for(const [container,restore] of launchEditors){
      if(!container.isConnected){restore();launchEditors.delete(container);}
    }
    const currentLists=new Set();
    for (const {pages:tabs,appid,page:nativePage,navigate} of mountedPropertyRouters()) {
      currentLists.add(tabs);
      const rendered=renderedPropertyPages.get(tabs);
      if(rendered&&!propertyPageLists.has(tabs))propertyPageLists.set(tabs,{tabs:rendered});
      const record=propertyPageLists.get(tabs);
      if(record){
        record.navigate=navigate;
        record.page=nativePage;
        const cloudTab=record.tabs.find(tab=>tab.route===cloudRoute);
        if(cloudTab&&tabs.includes(cloudTab)&&!supportsCloudSavesApp(appid)){
          tabs.splice(tabs.indexOf(cloudTab),1);
          record.tabs=record.tabs.filter(tab=>tab!==cloudTab);
          if(nativePage===cloudTab.link)navigate(tabs.find(tab=>tab?.link)?.link);
          continue;
        }
        const added=addPropertyPages(tabs,appid,nativePage);
        if(added.length){record.tabs.push(...added);navigate(nativePage);}
        continue;
      }
      const added=addPropertyPages(tabs,appid,nativePage);
      if(!added.length)continue;
      propertyPageLists.set(tabs,{tabs:added,navigate,page:nativePage});
      navigate(nativePage);
    }
    for (const [tabs,{tabs:added}] of propertyPageLists) {
      if (currentLists.has(tabs)) continue;
      for(const tab of added){const index=tabs.indexOf(tab);if(index>=0)tabs.splice(index,1);}
      propertyPageLists.delete(tabs);
    }
  }
  function removeGameProperties() {
    for(const observer of shortcutObservers.values())observer.disconnect();
    shortcutObservers.clear();
    clearTimeout(shortcutWindowTimer);
    shortcutWindowTimer=undefined;
    for(const restore of launchEditors.values())restore();
    launchEditors.clear();
    clearTimeout(propertyTimer);

    for (const [tabs,{tabs:added,navigate,page}] of propertyPageLists) {
      for(const tab of added){const index=tabs.indexOf(tab);if(index>=0)tabs.splice(index,1);}
      const target=added.some(tab=>page===tab.link)?tabs.find(item=>item?.link)?.link:page;
      if (target) try{navigate(target);}catch{}
    }
    propertyPageLists.clear();
  }
  const contextMenuPatches=new Map();
  const contextMenuKey='phalk-nonsteam-library-menu';
  function restoreContextMenu(menu,patch) {
    if(patch.manageWrapper&&menu.BuildManageSubmenu===patch.manageWrapper){
      if(patch.originalManage)menu.BuildManageSubmenu=patch.originalManage;
      else delete menu.BuildManageSubmenu;
    }
    for(const [target,key,old,value] of patch.fields.reverse()){
      if(target[key]===value)target[key]=old;
    }
  }
  function clearContextMenus() {
    for(const [menu,patch] of contextMenuPatches)restoreContextMenu(menu,patch);
    contextMenuPatches.clear();
  }
  function pathParent(path){return String(path||'').replace(/[\\/]+$/,'').replace(/[\\/][^\\/]+$/,'');}
  function pathLeaf(path){return String(path||'').replace(/[\\/]+$/,'').split(/[\\/]/).pop()||'';}
  function importSearchTerms(executable,extraName){
    const parent1=pathParent(executable);
    const folder=pathLeaf(parent1);
    const base=pathLeaf(executable).replace(/\.[^.]+$/,'');
    const splitCamel=value=>String(value||'').replace(/([a-z])([A-Z])/g,'$1 $2').replace(/([A-Z]+)([A-Z][a-z])/g,'$1 $2');
    const generic=/^(games?|jogos?|roms?|emulators?|emuladores?|downloads?|desktop|program files( \(x86\))?|steam|epic|gog|pc|windows|win(32|64)|x(64|86)|bin|binaries|build|release|app)$/i;
    const clean=value=>splitCamel(String(value||''))
      .replace(/[_.-]+/g,' ')
      .replace(/\b(x64|x86|win32|win64|windows|pc|shipping|game|games|jogo|jogos|bin|binaries|client|launcher|dx11|dx12|gog|epic)\b/ig,' ')
      .replace(/\s+/g,' ')
      .trim();
    const values=[clean(folder),folder,extraName,clean(base),base];
    const terms=[];
    for(const value of values){
      const v=String(value||'').trim();
      if(v.length>=2&&!generic.test(v)&&!terms.some(item=>item.toLowerCase()===v.toLowerCase()))terms.push(v);
    }
    const filtered=terms.some(t=>t.length>=4)?terms.filter(t=>t.length>=4):terms;
    return {terms:filtered,folder,base};
  }
  function resolveImportModalDocument(){
    const candidates=[];
    if(typeof steamDocuments==='function'){
      try{for(const d of steamDocuments())if(d?.body)candidates.push(d);}catch{}
    }
    if(window.document?.body)candidates.push(window.document);
    return candidates.find(d=>d.hasFocus?.()&&d.body?.isConnected)
      || candidates.find(d=>d.body?.isConnected)
      || window.document;
  }
  function openIgdbPickerPopup(executable,initialResults,folder,base){
    if(typeof window.open!=='function')return null;
    const popup=window.open('about:blank','phalk_igdb_picker','width=740,height=560,resizable=yes,scrollbars=yes');
    if(!popup||popup.closed)return null;
    return new Promise(resolve=>{
      let settled=false;
      const finish=value=>{
        if(settled)return;
        settled=true;
        clearInterval(watchClosed);
        try{popup.close();}catch{}
        resolve(value);
      };
      const watchClosed=setInterval(()=>{if(popup.closed)finish(null);},300);
      const doc=popup.document;
      doc.open();
      doc.write(`<!doctype html><html><head><meta charset="utf-8"><title>Choose the game</title><style>
        body{margin:0;padding:18px;background:#17202a;color:#f5f5f5;font:14px Arial,sans-serif;display:flex;flex-direction:column;gap:12px;height:100vh;box-sizing:border-box}
        .meta{color:#b8bcbf;font-size:12px;word-break:break-all}
        .row{display:flex;gap:8px}
        input{flex:1;padding:9px 12px;border:1px solid #44515f;border-radius:3px;background:#0f161d;color:#fff;font:inherit}
        button{padding:10px 14px;border:0;border-radius:3px;background:#293746;color:#fff;font:inherit;cursor:pointer;text-align:left}
        button:hover{background:#3d5368}
        .list{flex:1;overflow:auto;display:grid;gap:6px;align-content:start}
        .footer{display:flex;justify-content:flex-end;gap:8px}
        .secondary{background:#465565}
      </style></head><body>
        <h2 style="margin:0;font-size:20px">Choose the game</h2>
        <div class="meta"></div>
        <form class="row" id="searchForm"><input id="q" type="text" placeholder="Search IGDB manually..." /><button type="submit">Search</button></form>
        <div class="list" id="list"></div>
        <form class="row" id="customForm"><input id="customName" type="text" placeholder="Or enter a custom game name..." /><button type="submit">Add Local</button></form>
        <div class="footer"><button type="button" class="secondary" id="cancelBtn">Cancel</button></div>
      </body></html>`);
      doc.close();
      const localOption={id:null,name:'Add as local game: '+(base||pathLeaf(executable)),_isLocal:true};
      const metaEl=doc.querySelector('.meta');
      if(metaEl)metaEl.textContent='Executable: '+pathLeaf(executable)+' · Folder: '+folder;
      const listEl=doc.getElementById('list');
      const inputEl=doc.getElementById('q');
      const customEl=doc.getElementById('customName');
      const renderItems=items=>{
        listEl.innerHTML='';
        const all=[...(Array.isArray(items)?items.filter(isIgdbMainGame).sort(rankIgdbPopularity).slice(0,10):[]),localOption];
        for(const game of all){
          const btn=doc.createElement('button');
          btn.type='button';
          btn.textContent=game.name+(game.release_date?' · '+String(game.release_date).slice(0,4):'');
          btn.onclick=()=>finish(game);
          listEl.appendChild(btn);
        }
      };
      doc.getElementById('searchForm').addEventListener('submit',event=>{
        event.preventDefault();
        const term=String(inputEl?.value||'').trim();
        if(!term)return;
        Promise.resolve()
          .then(()=>searchIgdb(term))
          .then(raw=>renderItems(itemsOf(raw).filter(isIgdbMainGame).sort(rankIgdbPopularity).slice(0,10)))
          .catch(()=>renderItems([]));
      });
      doc.getElementById('customForm').addEventListener('submit',event=>{
        event.preventDefault();
        const customName=String(customEl?.value||'').trim();
        if(!customName)return;
        finish({id:null,name:customName,_isLocal:true});
      });
      doc.getElementById('cancelBtn').addEventListener('click',()=>finish(null));
      if(inputEl)inputEl.value=folder||base||'';
      if(customEl)customEl.value=folder||base||'';
      renderItems(initialResults);
    });
  }
  async function showImportGameChoices(executable,results,folder,base){
    let game=await openIgdbPickerPopup(executable,results,folder,base);
    if(game===undefined){
      const doc=resolveImportModalDocument(),host=doc.createElement('div');
      host.style.cssText='position:fixed;inset:0;z-index:2147483647;background:#0009;display:flex;align-items:center;justify-content:center;padding:24px';
      const panel=doc.createElement('div');panel.style.cssText='width:min(680px,90vw);max-height:80vh;overflow:hidden;background:#1b2838;color:#f5f5f5;border:1px solid #44515f;border-radius:4px;box-shadow:0 12px 40px #0009;padding:22px;display:flex;flex-direction:column;gap:14px;font:14px Arial,sans-serif';
      const title=doc.createElement('h2');title.textContent='Choose the game';title.style.cssText='margin:0;font-size:22px';
      const description=doc.createElement('div');description.textContent='Executable: '+pathLeaf(executable)+' · Folder: '+folder;description.style.cssText='color:#b8bcbf';
      const list=doc.createElement('div');list.style.cssText='display:grid;gap:6px;overflow:auto;min-height:0';
      const buttons=[];let closed=false;
      const close=()=>{if(closed)return;closed=true;host.remove();};
      const cancel=doc.createElement('button');cancel.textContent='Cancel';cancel.style.cssText='align-self:flex-end;padding:9px 18px;border:0;border-radius:3px;background:#465565;color:white;cursor:pointer';cancel.onclick=close;
      const selected=new Promise(resolve=>{
        const localOption={id:null,name:'Add as local game: '+(base||pathLeaf(executable)),_isLocal:true};
        const options=[...results,localOption];
        for(const item of options){
          const option=doc.createElement('button');option.type='button';option.textContent=item.name+(item.release_date?' · '+String(item.release_date).slice(0,4):'');
          option.style.cssText='text-align:left;padding:12px 14px;border:0;border-radius:3px;background:#293746;color:#fff;font:inherit;cursor:pointer';
          option.onmouseenter=()=>option.style.background='#3d5368';option.onmouseleave=()=>option.style.background='#293746';
          option.onclick=()=>{close();resolve(item);};buttons.push(option);list.append(option);
        }
        host.addEventListener('click',event=>{if(event.target===host){close();resolve(null);}});
        cancel.onclick=()=>{close();resolve(null);};
      });
      panel.append(title,description,list,cancel);host.append(panel);doc.body.append(host);
      game=await selected;
    }
    if(!game)return;
    const apps=window.SteamClient?.Apps;if(!apps?.AddShortcut)throw Error('Steam shortcut creation is unavailable.');
    const shortcut=await apps.GetShortcutDataForPath(executable);
    const titleText=String(game.name||shortcut?.strAppName||base||pathLeaf(executable)).trim();
    const appId=Number(await apps.AddShortcut(titleText,executable,shortcut?.strArguments||'',shortcut?.strCmdline||folder))>>>0;
    if(!appId)throw Error('Steam did not create the shortcut.');
    await apps.SetShortcutName?.(appId,titleText);
    apps.SetAppName?.(appId,titleText);
    apps.SetShortcutStartDir?.(appId,pathParent(executable));
    showGlobalToast('import-games-'+appId,'Added '+titleText+' to Steam.',{duration:4000});
  }
  async function importGamesFromExecutable(){
    const system=window.SteamClient?.System,apps=window.SteamClient?.Apps;
    if(!system?.OpenFileDialog||!apps?.GetShortcutDataForPath)throw Error('Steam’s executable picker is unavailable.');
    let selected;
    try{selected=await system.OpenFileDialog({strTitle:'Import Games',rgFilters:[{strFileTypeName:'Executable files',rFilePatterns:['*.exe'],bUseAsDefault:true},{strFileTypeName:'All files',rFilePatterns:['*.*']} ]});}
    catch(error){
      const detail=typeof error==='string'?error:[error?.message,error?.error,error?.reason].find(value=>typeof value==='string'&&value.trim());
      if(!detail||/cancel(?:led|ed)?|abort/i.test(detail))return;
      throw new Error(detail);
    }
    const executable=typeof selected==='string'?selected.trim():'';
    if(!executable)return;
    const shortcut=await apps.GetShortcutDataForPath(executable);
    const {terms,folder,base}=importSearchTerms(executable,shortcut?.strAppName);
    showGlobalToast('import-games','Checking game manifests...',{duration:30000});
    for(const provider of [window.PhalkGOG,window.PhalkEpicGames]){
      if(typeof provider?.detectExistingInstall!=='function')continue;
      let match;
      try{match=await provider.detectExistingInstall(executable);}
      catch(error){console.warn('[PhalkNonSteamLibrary] manifest check',error);}
      if(match){
        try{showGlobalToast('import-games','Importing '+match.title+' from '+match.store+'...');await provider.importDetectedGame(match.app_name,match.install_path);showGlobalToast('import-games','Imported '+match.title+'.',{duration:4000});}
        catch(error){showGlobalToast('import-games',error.message||'Could not import the detected game.',{duration:5000});}
        return;
      }
    }
    showGlobalToast('import-games','Searching IGDB...',{duration:30000});
    const found=new Map();
    for(const term of terms){
      try{for(const game of itemsOf(await searchIgdb(term)))if(game?.id&&isIgdbMainGame(game)&&!found.has(String(game.id)))found.set(String(game.id),game);}catch(error){console.warn('[PhalkNonSteamLibrary] import IGDB search',error);}
    }
    const results=[...found.values()].sort(rankIgdbPopularity).slice(0,40);
    if(!results.length)showGlobalToast('import-games','No IGDB matches found. You can add it as a local game.',{duration:4500});
    showGlobalToast('import-games','Choose the matching game.',{duration:3000});
    await showImportGameChoices(executable,results,folder,base);
  }
  function launchImportGame(){
    importGamesFromExecutable().catch(error=>{
      console.warn('[PhalkNonSteamLibrary] Import Games',error);
      const message=typeof error==='string'?error:[error?.message,error?.error,error?.reason].find(value=>typeof value==='string'&&value.trim());
      if(message)showGlobalToast('import-games',message,{duration:5000});
    });
  }
  function nativeMenuItem(fiber) {
    const component=window.MILLENNIUM_API?.MenuItem;
    if(component)return component;
    const stack=fiber.child?[fiber.child]:[];
    while(stack.length){
      const child=stack.pop();
      const props=child.memoizedProps;
      if(typeof child.type!=='string'&&child.type&&typeof props?.onSelected==='function'&&
          props.children!=null)return child.type;
      if(child.child)stack.push(child.child);
      if(child.sibling)stack.push(child.sibling);
    }
  }
  async function removeGameMusic(id){
    const api=window.BigPictureGameMusic;
    if(typeof api?.removeTrack!=='function')throw Error('Game music is not ready yet.');
    const response=await api.removeTrack(String(id));
    if(!response?.ok)throw Error(response?.error||'Could not remove the saved track.');
  }
  function BigPictureProperties({appid,closeModal,ModalRoot}){
    const React=window.SP_REACT,h=React.createElement;
    const ui=useSettingsUI();
    const panels=[
      ['Phalk Non-Steam Library',GamePropertiesPanel],
      ['Manual Achievements',ManualAchievementPropertiesPanel]
    ];
    if(supportsCloudSavesApp(appid))panels.push(['Cloud Saves',CloudSavesPropertiesPanel]);
    if(appid>=0x80000000)panels.push(['Privacy',ShortcutPrivacyPanel]);
    const [selected,setSelected]=React.useState(()=>GamePropertiesPanel);
    const scroll=React.useRef(null);
    React.useEffect(()=>{if(scroll.current)scroll.current.scrollTop=0;},[selected]);
    const Panel=panels.some(([,component])=>component===selected)?selected:GamePropertiesPanel;
    const disconnected=Panel!==ShortcutPrivacyPanel&&backendQueue.retryAfter>Date.now();
    return h(ModalRoot,{closeModal,onCancel:closeModal,bOKDisabled:true},
      h('div',{style:{width:'100%',minWidth:0,boxSizing:'border-box',margin:'0 auto',maxHeight:'68vh',display:'flex',flexDirection:'column',gap:'12px'}},
        ui.heading('Game Properties','h2'),
        h('div',{style:{display:'grid',gridTemplateColumns:'repeat('+Math.min(panels.length,3)+',minmax(0,1fr))',gap:'12px'}},
          ...panels.map(([label,component])=>ui.button(label,{key:label,primary:Panel===component,onClick:()=>setSelected(()=>component)}))),
        h('div',{ref:scroll,style:{minHeight:0,minWidth:0,overflow:'auto',paddingRight:'12px'}},
          disconnected?ui.status(disconnectedMessage,{role:'alert'}):h(Panel,{appid}))));
  }
  function openBigPictureProperties(appid){
    const api=window.MILLENNIUM_API;
    const exports=Object.values(getWebpack()?.c||{}).flatMap(module=>Object.values(module.exports||{}));
    const show=exports.find(value=>typeof value==='function'&&String(value).includes('bNeverPopOut')&&String(value).includes('bForcePopOut'));
    const ModalRoot=exports.find(value=>typeof value==='function'&&String(value).includes('bCloseAfterOK')&&String(value).includes('bHideCloseIcon'))||api?.ModalRoot;
    const open=show||api?.showModal;
    if(!ModalRoot||!open)throw Error('Steam modal unavailable');
    const target=window.g_PopupManager?.GetExistingPopup?.('SP BPM_uid0')?.window||window;
    return open(window.SP_REACT.createElement(BigPictureProperties,{appid,ModalRoot}),target,{bNeverPopOut:true});
  }
  function extendBigPictureMenu() {
    const React=window.SP_REACT;
    if(!React?.createElement)return;
    const active=new Set();
    for(const fiber of steamDataFibers(true)){
      const menu=fiber.stateNode;
      if(!menu?.props?.bInGamepadUI||typeof menu.GetTargetApps!=='function'||
          typeof menu.GetPrimaryActionMenuItem!=='function'||typeof menu.forceUpdate!=='function')continue;
      active.add(menu);
      const apps=menu.GetTargetApps();
      const id=apps?.length===1?Number(apps[0]?.appid)>>>0:0;
      const current=menu.props.additionalActions;
      const actions=Array.isArray(current)?current:current==null?[]:[current];
      const previous=contextMenuPatches.get(menu);
      if(previous?.appid===id)continue;
      if(previous){
        restoreContextMenu(menu,previous);
        contextMenuPatches.delete(menu);
      }
      if(!id||actions.some(action=>action?.key===contextMenuKey))continue;
      const Item=nativeMenuItem(fiber);
      if(!Item)continue;
      const action=React.createElement(Item,{key:contextMenuKey,
        onSelected:async()=>{
          try{await openBigPictureProperties(id);}
          catch(error){log('Game Properties',error);window.alert?.(String(error));}
        }},'Phalk Non-Steam Library Properties');
      const patch={appid:id,fields:[]};
      const buildManage=menu.BuildManageSubmenu;
      if(typeof buildManage==='function'){
        function withPhalk(...args){
          const manage=buildManage.apply(this,args);
          return React.createElement(React.Fragment,null,manage,action);
        }
        if(Object.hasOwn(menu,'BuildManageSubmenu'))patch.originalManage=buildManage;
        menu.BuildManageSubmenu=withPhalk;
        patch.manageWrapper=withPhalk;
        contextMenuPatches.set(menu,patch);
        menu.forceUpdate();
        continue;
      }
      const decorated=new WeakMap();
      function update(target,key){
        const old=target?.[key];
        if(!old||typeof old!=='object')return;
        let value=decorated.get(old);
        if(!value){
          const existing=old.additionalActions;
          const list=Array.isArray(existing)?existing:existing==null?[]:[existing];
          if(list.some(entry=>entry?.key===contextMenuKey))return;
          value={...old,additionalActions:[...list,action]};
          decorated.set(old,value);
        }
        target[key]=value;
        patch.fields.push([target,key,old,value]);
      }
      // The menu's MobX render is read-only. Pass the command through the
      // native additionalActions prop and let Steam render and focus it.
      contextMenuPatches.set(menu,patch);
      update(fiber,'memoizedProps');
      update(fiber,'pendingProps');
      update(fiber.alternate,'memoizedProps');
      update(fiber.alternate,'pendingProps');
      update(menu,'props');
      menu.forceUpdate();
    }
    for(const [menu,patch] of contextMenuPatches){
      if(active.has(menu))continue;
      restoreContextMenu(menu,patch);
      contextMenuPatches.delete(menu);
    }
  }
  let restorePowerMenu;
  const wrappedAddGameMenus=new WeakMap();
  const addGameAnchorMatches=new WeakMap();
  function wrapAddGameSubmenu(original){
    if(wrappedAddGameMenus.has(original))return wrappedAddGameMenus.get(original);
    const React=window.SP_REACT;
    function AddGameSubmenu(props){
      const rendered=original(props);
      if(!React?.isValidElement?.(rendered)||!rendered.props)return rendered;
      const children=React.Children.toArray(rendered.props.children);
      if(!children.length||children.some(child=>child?.key==='phalk-import-games-item'))return rendered;
      const anchor=children.find(child=>child?.props&&typeof child.props.onSelected==='function');
      if(!anchor)return rendered;
      const item=React.cloneElement(anchor,{key:'phalk-import-games-item',onSelected:launchImportGame},'Import Game [Phalk NSL]');
      const index=children.indexOf(anchor);
      const next=children.slice();next.splice(index+1,0,item);
      return React.cloneElement(rendered,null,...next);
    }
    wrappedAddGameMenus.set(original,AddGameSubmenu);
    return AddGameSubmenu;
  }
  function gamesMenuProps(props){
    const items=props?.menuItems;
    if(!Array.isArray(items)||!items.some(item=>item?.name==='#Menu_AddNonSteam')||items.some(item=>item?.phalkImportGame))return props;
    const separator=items.findIndex(item=>item?.name==='Separator1');
    const index=separator>=0?separator+1:items.findIndex(item=>item?.name==='#Menu_AddNonSteam')+1;
    const next=items.slice();
    next.splice(index,0,{name:'Import Game [Phalk NSL]',phalkImportGame:true,onClick:launchImportGame});
    return {...props,menuItems:next};
  }
  function powerMenuProps(props){
    const children=props?.children;
    if(window.SteamUIStore?.MainInstanceUIMode!==4||!props?.label||!Array.isArray(children))return props;
    if(!children.some(child=>['#Shutdown','#Quit_Shutdown'].includes(child?.props?.strDisplayNameLocToken)))return props;
    const React=window.SP_REACT;
    const options=children.flatMap(child=>child?.type===React.Fragment?child.props.children:child)
      .flatMap(child=>child?.type===React.Fragment?child.props.children:child);
    // Steam hides the account actions when the session is locked.
    const signOut=options.find(child=>child?.props?.tone==='destructive'&&typeof child.props.onSelected==='function');
    if(!signOut)return props;
    const item=React.createElement(signOut.type,{key:'phalk-windows-signout',tone:'destructive',
      onSelected:async()=>{
        try{
          const result=await rpc('LogOffWindows');
          if(!result?.ok)throw Error(result?.error||'Could not sign out of Windows.');
        }catch(error){log('Windows sign out',error);window.alert?.(String(error));}
      }},'Sign out of Windows');
    function insertAfterExit(list){
      const index=list.findIndex(child=>child?.props?.strDisplayNameLocToken==='#ExitSteam');
      if(index>=0){
        if(list.some(child=>child?.key===item.key))return list;
        const next=list.slice();
        next.splice(index+1,0,item);
        return next;
      }
      return list.map(child=>{
        if(child?.type!==React.Fragment||!Array.isArray(child.props.children))return child;
        return React.cloneElement(child,null,insertAfterExit(child.props.children));
      });
    }
    return {...props,children:insertAfterExit(children)};
  }
  async function installPowerMenu(){
    if(!/^Win/i.test(window.navigator?.platform||'')||restorePowerMenu)return;
    const {urls}=steamModules();
    const runtimeUrl=urls.find(url=>url.includes('chunk~9302435e81.js'));
    let runtime;
    if(runtimeUrl){
      const module=await import(runtimeUrl);
      runtime=module.t?.();
    }else{
      runtime=Object.values(getWebpack()?.c||{}).map(module=>module.exports)
        .find(value=>typeof value?.jsxs==='function'&&value.Fragment===window.SP_REACT?.Fragment);
    }

    if(stopped||restorePowerMenu||typeof runtime?.jsxs!=='function')return;
    const originalJsx=runtime.jsx,originalJsxs=runtime.jsxs;
    const addGameAnchor='#BottomBar_AddNonSteam';
    const isAddGameSubmenu=type=>{
      if(typeof type!=='function')return false;
      if(!addGameAnchorMatches.has(type))addGameAnchorMatches.set(type,String(type).includes(addGameAnchor));
      return addGameAnchorMatches.get(type);
    };
    const render=(original)=>function(type,props,...args){
      if(!stopped&&props?.item&&typeof props.strName==='string')type=downloadListType(type,props);
      if(!stopped&&isAddGameSubmenu(type))type=wrapAddGameSubmenu(type);
      if(!stopped&&props?.details)type=cloudStatusRow(type,props.details);
      if(!stopped&&type==='span'&&window.SteamUIStore?.MainInstanceUIMode===4)props=bigPictureCloudLabel(props);
      if(!stopped&&props?.pages)props=propertyRouterProps(props);
      if(!stopped)props=gamesMenuProps(props);
      if(!stopped&&props?.label&&Array.isArray(props.children))props=powerMenuProps(props);
      return original.call(this,type,props,...args);
    };
    const jsx=typeof originalJsx==='function'?render(originalJsx):null;
    const jsxs=render(originalJsxs);
    if(jsx)runtime.jsx=jsx;
    runtime.jsxs=jsxs;
    restorePowerMenu=()=>{if(jsx&&runtime.jsx===jsx)runtime.jsx=originalJsx;if(runtime.jsxs===jsxs)runtime.jsxs=originalJsxs;};
  }
  function watchGameProperties() {
    if(stopped)return;
    try{
      if(window.SteamUIStore?.MainInstanceUIMode===4){
        if(propertyPageLists.size)removeGameProperties();
        extendBigPictureMenu();
      }else{
        if(contextMenuPatches.size)clearContextMenus();
        if(shortcutWindowTimer===undefined)observeShortcutWindows();
        extendGameProperties();
      }
    }catch(error){log('Game properties and context menu',error);}
    propertyTimer=setTimeout(watchGameProperties,350);
  }
  // Adapt only shortcut controller metadata; restore the original values on unload.
  let controllerTimer,controllerMap,controllerMapUndo;
  let controllerPanelStore,controllerPanelStoreUndo;
  const controllerPanelRecords=new Map();
  function restoreControllerPanel(){
    for(const [data,record] of controllerPanelRecords){
      record.dispose?.();
      if(record.modified&&data.details?.bStorePagePublished===true){
        data.details={...data.details,bStorePagePublished:record.original};
      }
    }
    controllerPanelRecords.clear();
  }
  function prepareControllerDetails(record,details){
    if(!details||stopped)return;
    if(details.bStorePagePublished!==true){
      record.original=details.bStorePagePublished;
      details.bStorePagePublished=true;
      record.modified=true;
    }
  }
  function attachControllerObserver(id,data){
    if(!data||stopped||(Number(id)>>>0)<0x80000000||controllerPanelRecords.has(data))return;
    const record={modified:false};
    controllerPanelRecords.set(data,record);
    // Steam and playtime overrides both replace this MobX property. Intercept
    // the assignment before observers run, including existing subscriptions.
    const admin=Object.getOwnPropertySymbols(data).map(key=>data[key])
      .find(value=>value?.values_?.has?.('details')&&typeof value.intercept_==='function');
    record.dispose=admin?.intercept_(change=>{
      if(change.name==='details'&&change.newValue){
        try{prepareControllerDetails(record,change.newValue);applyInstallSize(id,change.newValue);applyCloudDetails(id,change.newValue);}
        catch(e){log('Controller panel update',e);}
      }
      return change;
    });
  }
  function syncControllerPanel(id,data){
    const key=Number(id)>>>0;
    if(key<0x80000000||stopped)return;
    const map=window.appDetailsStore?.m_mapAppData;
    data=data||map?.get(key)||map?.get(key|0);
    if(!data)return;
    if(!controllerPanelRecords.has(data))attachControllerObserver(key,data);
    const fields=cloudWatches.get(key)?.fields;
    const needsCloud=data.details?.bHasAnyLocalContent&&fields&&cloudFields.some(field=>data.details[field]!==fields[field]);
    if(data.details&&(data.details.bStorePagePublished!==true||needsCloud)){
      // Replace the reference so an already mounted panel renders again.
      const next={...data.details};
      prepareControllerDetails(controllerPanelRecords.get(data),next);
      if(needsCloud)applyCloudDetails(key,next);
      data.details=next;
    }
  }
  function watchControllerPanelDetails(){
    const store=window.appDetailsStore;
    if(store===controllerPanelStore)return;
    controllerPanelStoreUndo?.();
    restoreControllerPanel();
    controllerPanelStoreUndo=undefined;
    controllerPanelStore=store;
    if(typeof store?.GetAppData!=='function')return;
    const original=store.GetAppData;
    function getControllerData(id,...args){
      const data=original.call(this,id,...args);
      try{if(data&&!controllerPanelRecords.has(data))syncControllerPanel(id,data);}
      catch(e){log('Controller panel details',e);}
      return data;
    }
    store.GetAppData=getControllerData;
    controllerPanelStoreUndo=()=>{
      if(store.GetAppData===getControllerData)store.GetAppData=original;
    };
    for(const [id,data] of store.m_mapAppData||[])syncControllerPanel(id,data);
  }
  const controllerSaved=new WeakMap(), controllerCache=new Map(), controllerPending=new Set(), controllerRetry=new Map();
  const controllerCategoryIds=[28,18,55,56,57,58,59,60];
  function sameControllerCategories(a,b){return a.size===b.size&&[...a].every(id=>b.has(id));}
  function controllerValues(app){
    const categories=app?.m_setStoreCategories;
    if(!categories||typeof categories.has!=='function'||typeof categories[Symbol.iterator]!=='function')return;
    return {categories:new Set(categories),support:app.xbox_controller_support};
  }
  function controllerTarget(app){
    const id=Number(app?.appid)>>>0;if(id<0x80000000)return;
    if(!stopped)installShortcutClassification(app);
    const current=controllerValues(app);if(!current)return;
    const old=controllerSaved.get(app),original={categories:new Set(current.categories),support:current.support};
    if(old){
      for(const key of controllerCategoryIds){
        if(current.categories.has(key)!==old.written.categories.has(key))continue;
        if(old.original.categories.has(key))original.categories.add(key);else original.categories.delete(key);
      }
      if(current.support===old.written.support)original.support=old.original.support;
    }
    if(stopped||!linksReady)return {current,original,written:original,restore:true};
    const native=Number(linked(id)?.steam_appid)||0;
    const source=native&&window.appStore?.GetAppOverviewByAppID?.(native);
    const real=source&&Number(source.appid)===native?source:null;
    const cached=native&&!real?cachedControllerDetails(native):null;
    if(native&&!real&&(!cached||Date.now()-cached.at>=86400000)&&viewedApp()===id)controllerDetails(native);
    const has=key=>native?(real?!!real.BHasStoreCategory?.(key):cached?cached.categories.has(key):key===28):key===28;
    const categories=new Set(original.categories);
    for(const key of controllerCategoryIds){if(has(key))categories.add(key);else categories.delete(key);}
    const support=native&&real&&Number.isFinite(real.xbox_controller_support)&&real.xbox_controller_support>=0?real.xbox_controller_support:categories.has(28)?2:categories.has(18)?1:0;
    return {current,original,written:{categories,support}};
  }
  function writeController(app,target){
    const {current,original,written,restore}=target;
    if(!sameControllerCategories(current.categories,written.categories))app.m_setStoreCategories=written.categories;
    if(current.support!==written.support)app.xbox_controller_support=written.support;
    if(restore)controllerSaved.delete(app);else controllerSaved.set(app,{original,written});
  }
  function controllerChanged(target){return target.current.support!==target.written.support||!sameControllerCategories(target.current.categories,target.written.categories);}
  function publishController(apps,key,app,target){
    if(!target)return;
    if(!controllerChanged(target)){writeController(app,target);return;}
    // Steam itself publishes a new overview through its shallow observable map
    // when non-observable fields change. Keep native class and observable state.
    const next=app.BHasObservables?.()?Object.assign(new app.constructor(),app):Object.create(Object.getPrototypeOf(app),Object.getOwnPropertyDescriptors(app));
    writeController(next,target);
    // Preserve the original values tracked by the other data providers.
    const play=playOriginal.get(Number(app.appid)|0),metadata=metadataOriginal.get(Number(app.appid)>>>0);
    if(play?.app===app)play.app=next;
    if(metadata?.overview===app)metadata.overview=next;
    apps.set(key,next);
    controllerSaved.delete(app);
  }
  function watchControllerMap(apps){
    if(apps===controllerMap)return;
    controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=apps;
    if(typeof apps?.intercept_==='function')controllerMapUndo=apps.intercept_(change=>{
      // New native overviews must carry the metadata before Steam publishes them.
      try{if(change.newValue&&!stopped&&linksReady){const target=controllerTarget(change.newValue);if(target)writeController(change.newValue,target);}}
      catch(e){log('Incoming controller metadata',e);}
      return change;
    });
  }
  function stopControllers(){
    clearTimeout(controllerTimer);restoreControllerPanel();controllerPanelStoreUndo?.();controllerPanelStoreUndo=undefined;controllerPanelStore=undefined;controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=undefined;
    const apps=window.appStore?.m_mapApps;if(!apps)return;
    for(const [key,app] of [...apps])if(controllerSaved.has(app)){
      const target=controllerTarget(app);if(target)publishController(apps,key,app,target);
    }
  }
  const controllerCachePrefix='PhalkLocalAchievements.controller.v1.';
  function scheduleControllerSync(){if(stopped)return;clearTimeout(controllerTimer);controllerTimer=setTimeout(syncControllers,0);}
  function syncSelectedController(id){
    const key=Number(id)>>>0,apps=window.appStore?.m_mapApps;
    if(key<0x80000000||!apps||!linksReady)return;
    watchControllerMap(apps);
    const mapKey=apps.has(key)?key:key|0,app=apps.get(mapKey);
    if(app)publishController(apps,mapKey,app,controllerTarget(app));
  }
  function cachedControllerDetails(native){
    if(!controllerCache.has(native)){
      const saved=cacheRead(controllerCachePrefix+native);
      if(saved&&Number.isFinite(saved.at)&&Array.isArray(saved.categories)&&saved.categories.every(Number.isInteger))
        controllerCache.set(native,{at:saved.at,categories:new Set(saved.categories)});
    }
    return controllerCache.get(native);
  }
  function controllerDetails(native){
    if(controllerPending.has(native)||Date.now()<(controllerRetry.get(native)||0))return;
    controllerPending.add(native);controllerRetry.set(native,Date.now()+300000);
    Promise.resolve().then(()=>rpc('SteamGameDetails',{appid:native})).then(data=>{
      if(stopped||data?.error||!Array.isArray(data?.categories))return;
      const categories=data.categories.map(x=>Number(x.id)).filter(Number.isInteger),at=Date.now();
      controllerCache.set(native,{at,categories:new Set(categories)});
      cacheWrite(controllerCachePrefix+native,{at,categories});
      syncSelectedController(viewedApp());scheduleControllerSync();
    }).catch(e=>log('Controller metadata',e)).finally(()=>controllerPending.delete(native));
  }
  function syncControllers(){
    try{
      const apps=window.appStore?.m_mapApps;watchControllerMap(apps);
      if(!apps||!linksReady)return;
      for(const [key,app] of [...apps]){const target=controllerTarget(app);if(target)publishController(apps,key,app,target);}
    }catch(e){log('Controller compatibility',e);}
    finally{if(!stopped){clearTimeout(controllerTimer);controllerTimer=setTimeout(syncControllers,window.appStore?.m_mapApps?.size&&linksReady?5000:250);}}
  }
  const qolSettingsKey='PhalkLocalAchievements.settings.v1';
  const storedQolSettings=cacheRead(qolSettingsKey);
  const qolSettings={
    autoLink:storedQolSettings?.autoLink!==false,
    achievementToasts:storedQolSettings?.achievementToasts!==false
  };
  let settingsPanel;
  function registerLibrarySettings() {
    const React=window.SP_REACT;
    if (!React?.createElement) return;
    const h=React.createElement;
    function Settings() {
      const [settings,setSettings]=React.useState({...qolSettings});
      const [testing,setTesting]=React.useState(false);
      const [status,setStatus]=React.useState('');
      const [cleaning,setCleaning]=React.useState(false);
      const [cleanupStatus,setCleanupStatus]=React.useState('');
      const inProgress=React.useRef(false);
      function change(key,value) {
        const next={...qolSettings,[key]:value};
        if (!cacheWrite(qolSettingsKey,next)) {
          setStatus('Could not save the setting.');
          return;
        }
        Object.assign(qolSettings,next);
        setSettings(next);
        setStatus('');
        if (key==='autoLink' && value && linksReady) autoLinkViewed();
      }
      async function cleanUp() {
        if(cleaning)return;
        setCleaning(true);setCleanupStatus('');
        try {
          const prefixes=[
            'PhalkLocalAchievements.rows.v1.','PhalkLocalAchievements.rows.v3.',
            'PhalkLocalAchievements.sources.v2.',
            'PhalkLocalAchievements.igdb.','PhalkLocalAchievements.officialIcons.',
            'PhalkLocalAchievements.steamTemplates.','PhalkLocalAchievements.controller.',
            'PhalkNonSteamLibrary.library.v1.','PhalkNonSteamLibrary.iconCheck.v1.',
            'PhalkNonSteamLibrary.logoPosition.v2.',
            'PhalkNonSteamLibrary.autoAddCheck.v1.','PhalkNonSteamLibrary.musicOptions.v1.',
            'HomePlaytime.'
          ];
          logoPositions.clear();
          const keys=[];
          for(let i=0;i<localStorage.length;i++){const key=localStorage.key(i);if(key&&prefixes.some(prefix=>key.startsWith(prefix)))keys.push(key);}
          for(const key of keys)localStorage.removeItem(key);
          setCleanupStatus('Steam cache cleared. Cached data will rebuild as you browse your library.');
        } catch(error) {
          setCleanupStatus(error.message||String(error));
        } finally { setCleaning(false); }
      }
      async function test() {
        if (inProgress.current) return;
        inProgress.current=true;
        setTesting(true);
        setStatus('');
        try {
          const result=await testLocalAchievement();
          setStatus('Notification sent to Steam: '+result.achievement+(result.game?' - '+result.game:'')+'.');
        } catch(error) {
          setStatus(error.message||String(error));
        } finally {
          inProgress.current=false;
          setTesting(false);
        }
      }
      const ui=useSettingsUI();
      const checkbox=(key,label)=>ui.toggle(label,settings[key],value=>change(key,value));
      const accordion=(label,description,...children)=>settingsSection(label,label==='Library preferences',
        description?[ui.status(description),...children]:children);
      const Music=window.BigPictureGameMusic?.SettingsPanel;
      return h('div',{style:formStyles.page},
        ui.heading('Phalk Non-Steam Library','h2'),
        ui.section('Library preferences',
          checkbox('autoLink','Automatically link shortcuts to Steam games')),
        accordion('Achievement notifications','',
          checkbox('achievementToasts','Show achievement notifications during gameplay'),
          ui.button(testing?'Finding an achievement...':'Test popup',{primary:true,disabled:testing,onClick:test}),
          ui.status(status,{role:'status','aria-live':'polite'})),
        accordion('External accounts','',
          h(EpicAchievementsSettings),h(GOGAchievementsSettings),h(RetroAchievementsSettings)),
        accordion('Game music','',
          Music?h(Music):ui.status('Game music is unavailable.')),
        window.PhalkEpicGames?.settingsSection?.(),
        window.PhalkGOG?.settingsSection?.(),
        accordion('Maintenance','',
          ui.status('Clear cached achievements, IGDB lookups, icons, controller details, and playtime data. Plugin settings, connected accounts, and game links are kept. Cached data will rebuild as you browse your library.'),
          ui.button(cleaning?'Cleaning up...':'Clean Up',{disabled:cleaning,onClick:cleanUp}),
          ui.status(cleanupStatus,{role:'status','aria-live':'polite'})));
    }
    window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS ||= {};
    const Icon=window.MILLENNIUM_API?.IconsModule?.Settings;
    settingsPanel={title:'Phalk Non-Steam Library',icon:Icon?h(Icon):null,content:h(Settings)};
    window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS[pluginName]=settingsPanel;
  }
  function removeLibrarySettings() {
    const panels=window.MILLENNIUM_SIDEBAR_NAVIGATION_PANELS;
    if (panels && panels[pluginName]===settingsPanel) delete panels[pluginName];
    settingsPanel=undefined;
  }
  window.PhalkNonSteamLibrary={refresh:()=>scan(true),callBackend,writeLaunch,refreshPlayBar,createLibraryCache,setStoreShortcutIcon,restoreCloudPreferences,setPlaytimeOverride:publishPlaytimeOverride,showToast:showGlobalToast,clearToast:id=>showGlobalToast(id,''),formStyles,settingsSection,useSettingsUI,createSettingsUI,settingsControlExports,onDismount(){stopped=true;restoreDownloadDetails();stopInvisibleLaunch?.();stopFriendIcons();stopBarPanels();restorePowerMenu?.();syncInstallSize(0);for(const item of globalToastState.items.values())clearTimeout(item.timer);globalToastState.items.clear();globalToastState.node?.remove();globalToastState.node=null;for(const restore of achievementIconObservers.values())restore();for(const id of rows.keys())unpublishManualRow(id);removeLibrarySettings();stopControllers();restoreShortcutClassification();window.BigPictureGameMusic?.onDismount?.();removeGameProperties();clearContextMenus();clearTimeout(runningTimer);runningSessions.clear();for(const id of cloudWatches.keys())clearCloudWatch(id);clearTimeout(panelTimer);clearTimeout(scanTimer);clearTimeout(nativeTimer);clearTimeout(linkTimer);friendsGameplayInfoDispose?.();activityDispose?.();restoreActivityLinks?.();restoreLibraryUrls?.();restoreIconUrlResolver();for(const undo of communityLoaders.values())undo();communityLoaders.clear();for(const timer of communityLayoutTimers)clearTimeout(timer);communityLayoutTimers.clear();for(const gallery of communityLayoutElements){const original=communityLayoutOriginals.get(gallery);if(original){gallery.style.width=original.width;gallery.style.maxWidth=original.maxWidth;gallery.style.boxSizing=original.boxSizing;gallery.style.flexWrap=original.flexWrap;}}communityLayoutElements.clear();stopHomePlaytime();for(const id of metadataOriginal.keys())restoreMetadata(id);for(const off of subscriptions.values())try{off?.()}catch{};}};
  installPowerMenu().catch(error=>log('Power menu',error));
  installLibraryUrls();
  classifyLibraryShortcuts(window.appStore?.m_mapApps);
  try{watchControllerPanelDetails();}catch(e){log('Controller panel initialization',e);}
  loadBarLabels().catch(error=>log('Details bar captions',error));
  try{watchBarPanels();}catch(e){log('Details bar',e);}
  log('Standalone frontend started');
  scheduleControllerSync();
  panelTimer=setTimeout(watchSelectedShortcut,0);
  nativeTimer=setTimeout(updateNative,0); scanTimer=setTimeout(scan,0);
  runningTimer=setTimeout(scanRunning,0);
  playTimer=setTimeout(refreshPlaytime,0);
  panelTimer=setTimeout(watchSelectedShortcut,0);
  loadLinks().then(()=>{if(!stopped){linksReady=true;syncSelectedController(viewedApp());scheduleControllerSync();publishLibraryData();refreshViewedMetadata();autoLinkViewed();}}).catch(e=>console.warn('[PhalkLocalAchievements] links',e));
  linkTimer=setTimeout(refreshViewedMetadata,0);
  propertyTimer=setTimeout(watchGameProperties,0);
  startGameMusic();
  registerLibrarySettings();
  return window.PhalkNonSteamLibrary;
}});
(async()=>{const module=PluginEntryPointMain();Object.assign(window.PLUGIN_LIST[pluginName],module,{__millennium_internal_plugin_name_do_not_use_or_change__:pluginName});await module.default();if(typeof MILLENNIUM_BACKEND_IPC!=='undefined')MILLENNIUM_BACKEND_IPC.postMessage(1,{pluginName});})();

]==========]
-- END FRONTEND

-- BEGIN FRONTEND
local frontend = [==========[
function startStoreLibrary({
  source,globalName,rpcName,storageName,storeName,collectionName,
  prepareName,tools,toolName,executableKey,libraryHelp
}){
  const isGog=source==='gog';
  const patchKey='__phalk'+globalName.slice(5)+'Patched';
  const lifecycleKey='__phalk'+globalName.slice(5)+'Lifecycle';
  window[globalName]?.onDismount?.();
  const storageKey='PhalkNonSteamLibrary.'+storageName+'.shortcuts.v1';
  const installPathKey='PhalkNonSteamLibrary.'+storageName+'.installPath.v1';
  const api=window.MILLENNIUM_API;
  const appIds=new Map();
  let games=[], defaultInstallPath='', configuredInstallPath='', autoAddNewGamesEnabled=false, stopped=false, patchUndo=[], statusTimer, menuTimer, settingsTimer, startTimer, autoAddLoadTimer, autoAddTimer, lastJob, settingsSection, addAllRunning=false, autoAddRunning=false;
  try { for(const [name,id] of Object.entries(JSON.parse(localStorage.getItem(storageKey)||'{}'))) appIds.set(name,Number(id)>>>0); } catch {}
  const accountId=()=>String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
  function decodeResult(value){
    if(value&&typeof value==='object'&&'returnValue'in value)value=value.returnValue;
    if(typeof value==='string'){try{value=JSON.parse(value);if(typeof value==='string')value=JSON.parse(value);}catch{}}
    return value;
  }
  function rpc(action,extra={},direct=false) {
    const client=typeof Millennium!=='undefined'?Millennium:(window.Millennium||api?.Millennium);
    if(!client?.callServerMethod) throw Error('Millennium backend RPC is unavailable.');
    const args={payload:JSON.stringify({account:accountId(),action,...extra})};
    const shared=window.PhalkNonSteamLibrary?.callBackend;
    // Save status and preferences must remain responsive while library jobs run.
    const task=shared&&!direct?shared(client,rpcName,args):client.callServerMethod('PhalkNonSteamLibrary',rpcName,args);
    return Promise.resolve(task).then(decodeResult);
  }
  function launchArguments(launch, name){
    const executable=String((isGog?launch.executable:launch.powershell)||'').replace(/\//g,'\\');
    const script=isGog?launch.script:String(launch.script||'').replace(/\//g,'\\');
    return '--headless "'+executable+'" -NoProfile -ExecutionPolicy Bypass -File "'+script+'" launch "'+name+'"';
  }
  function saveIds(){try{localStorage.setItem(storageKey,JSON.stringify(Object.fromEntries(appIds)));}catch{}}
  function savedInstallPath(){try{return String(localStorage.getItem(installPathKey)||configuredInstallPath||defaultInstallPath).trim();}catch{return configuredInstallPath||defaultInstallPath;}}
  const libraryCache=window.PhalkNonSteamLibrary.createLibraryCache(source,accountId);
  const installedPaths=libraryCache.paths;
  const jobListeners = new Set();
  function byId(id){
    if(libraryCache.restore()){
      games=[];
      clearTimeout(startTimer);
      startTimer=setTimeout(loadInstalledState,0);
    }
    const name=shortcutName(id);
    if(name===undefined)return;
    const game=games.find(row=>row.app_name===name);
    if(game)return game;
    const path=installedPaths.get(name);
    return {app_name:name,title:libraryCache.titles.get(name)||name,
      installed:path?true:libraryCache.ready?false:undefined,install_path:path||''};
  }
  function installState(id){return byId(id)?.installed;}
  function shortcutName(id){
    const target=Number(id)>>>0;
    for(const [name,appId] of appIds)if((Number(appId)>>>0)===target)return name;
  }
  const cloudControls=createCloudControls(storeName,shortcutName,rpc);
  async function detectExistingInstall(executable){
    if(!games.length)try{await reload();}catch{}
    const normalize=value=>String(value||'').replace(/\//g,'\\').replace(/\\+$/,'').toLowerCase();
    const target=normalize(executable);
    for(const game of games){
      const path=normalize(game.external_install_path||game.install_path);
      if(path&&target.startsWith(path+'\\'))return {store:storeName,app_name:game.app_name,title:game.title,install_path:game.external_install_path||game.install_path};
    }
  }
  async function importDetectedGame(name,path){
    let game=games.find(item=>item.app_name===name);
    if(!game||game.hidden){await reload();game=games.find(item=>item.app_name===name);}
    if(!game)throw Error('This '+storeName+' game is not present in the connected account library.');
    await startOperation('import',game,path);
    while(!stopped&&lastJob?.app_name===name&&['running','paused'].includes(lastJob.state))await new Promise(resolve=>setTimeout(resolve,400));
    if(stopped||(lastJob?.app_name===name&&lastJob.state!=='done'))throw Error(lastJob?.error||'Could not import the '+storeName+' game.');
    const updated=(await reload()).find(item=>item.app_name===name)||game;
    const launch=await rpc('launcher');if(launch?.error)throw Error(launch.error);
    let id=appIds.get(name);
    if(!id||!overviewFor(id)){
      id=await createStoreShortcut(updated,launch);
      if(!id)throw Error('Steam did not create the '+storeName+' shortcut.');
    }
    else await updateShortcut(id,updated,launch);
    saveIds();await addToCollection([id]);refreshSteam();return id;
  }
  function readShortcut(appId){
    return new Promise(resolve=>{
      let settled=false,registration;
      const finish=details=>{if(settled)return;settled=true;clearTimeout(timer);queueMicrotask(()=>registration?.unregister?.());resolve(details);};
      const timer=setTimeout(()=>finish(undefined),2500);
      try{registration=window.SteamClient?.Apps?.RegisterForAppDetails?.(appId,details=>finish(details));}catch{finish(undefined);}
    });
  }
  async function discoverShortcuts(force=false){
    if(!games.length)return;
    if(!force&&appIds.size)return;
    const candidates=(window.appStore?.allApps||[]).map(app=>Number(app.appid)>>>0).filter(id=>id>=0x80000000);
    const gameNames=new Set(games.map(game=>game.app_name));
    for(let start=0;start<candidates.length;start+=20){
      const batch=candidates.slice(start,start+20),details=await Promise.all(batch.map(readShortcut));
      batch.forEach((id,index)=>{
        const item=details[index];
        const exe=String(item?.strShortcutExe||'').replace(/"/g,'').toLowerCase();
        const args=String(item?.strShortcutLaunchOptions||item?.strLaunchOptions||'');
        if(!/(^|[\\/])conhost\.exe$/i.test(exe)||!args.includes('--headless')||!args.toLowerCase().includes(source+'-launch.ps1'))return;
        for(const name of gameNames){
          if(new RegExp(`(?:^|\\s)launch\\s+"?${name}"?(?:\\s|$)`,'i').test(args)){appIds.set(name,id);break;}
        }
      });
    }
    saveIds();
  }
  const overviewStatus=new WeakMap();
  function overviewFor(id){
    const store=window.appStore;
    return store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
  }
  function localDownloadData(overview){
    if(!overview)return;
    const selected=overview.GetPerClientData?.('selected');
    const local=selected&&overview.BIsPerClientDataLocal?.(selected)?selected:overview.local_per_client_data;
    const clients=Array.isArray(overview.per_client_data)?overview.per_client_data:[];
    return local||clients.find(client=>overview.BIsPerClientDataLocal?.(client));
  }
  function syncOverview(overview){
    const game=byId(overview?.appid);
    if(!game)return;
    const job=starting?.app_name===game.app_name?starting:
      lastJob?.app_name===game.app_name&&lastJob.stage!=='manifest'&&['running','paused'].includes(lastJob.state)?lastJob:null;
    if(!job&&game.installed===undefined)return;
    const data=localDownloadData(overview);
    if(!data)return;
    const previous=overviewStatus.get(data);
    const owned=previous!==undefined&&previous===data.display_status;
    const operation=lastJob?.app_name===game.app_name&&lastJob.action!=='prepare';
    const managed=operation&&[2,7,18,22].includes(data.display_status);
    // Steam owns running, launching, streaming and stopping states.
    if(!owned&&!managed&&data.display_status!=null&&![8,9,11,20].includes(data.display_status)){
      overviewStatus.delete(data);
      return;
    }
    if(!job&&game.installed&&game.update_available){
      data.installed=true;
      data.display_status=20; // Steam's UpdateRequired state.
      data.status_percentage=0;
      overviewStatus.set(data,20);
      return;
    }
    if(!job&&game.installed){
      if(owned||managed||data.display_status===9||data.display_status===20){
        data.display_status=11;
        data.status_percentage=0;
      }
      data.installed=true;
      overviewStatus.delete(data);
      return;
    }
    const display=job?(job.action==='uninstall'?2:job.state==='paused'?(game.installed?18:22):7):9;
    data.installed=!!game.installed;
    data.display_status=display;
    data.status_percentage=job?.progress||0;
    overviewStatus.set(data,display);
    if(!data.installed)overview.size_on_disk=undefined;
  }
  function refreshSteam(){
    const collection=window.collectionStore;
    if(collection&&typeof collection.OnAppOverviewChange==='function'&&api?.beforePatch&&!collection[patchKey]){
      const undo=api.beforePatch(collection,'OnAppOverviewChange',args=>{
        const apps=args?.[0];
        if(Array.isArray(apps))queueMicrotask(()=>{for(const app of apps)syncOverview(app);});
      });
      collection[patchKey]=true;patchUndo.push(()=>{undo?.();delete collection[patchKey];});
    }
    const changed=[];
    for(const id of appIds.values()){
      const overview=overviewFor(id);
      const data=localDownloadData(overview);
      const before=data&&[data.display_status,data.status_percentage,data.installed].join(':');
      syncOverview(overview);
      if(data&&before!==[data.display_status,data.status_percentage,data.installed].join(':'))changed.push(overview);
    }
    if(changed.length)collection?.OnAppOverviewChange?.(changed,[]);
    publishDownloadItem();
  }
  function currentDownloadItem(){
    if(stopped)return;
    const job=lastJob,id=job&&appIds.get(job.app_name);
    if(id===undefined||!['running','paused'].includes(job.state)||job.stage!=='game'||job.action==='uninstall')return;
    return {appid:id,phalkDownloadName:job.app_name,phalkDownloadSource:source,overall_percent_complete:job.progress||0,
        phalkDownloadSpeed:job.state==='running'&&Number.isFinite(job.download_speed)
          ?Math.round(job.download_speed*1048576):undefined,
        active:job.state==='running',paused:job.state==='paused',completed:false,queue_index:0,
        deferred_time:0,completed_time:0,buildid:0,target_buildid:1,update_result:0,update_error:'',
        // Steam indexes Content, Workshop and Shader even when only Content is active.
        // Each content type also needs all seven progress stages for the Downloads view.
        update_type_info:Array.from({length:3},(_,type)=>({has_update:type===0,completed:false,
          progress:Array.from({length:7},()=>({bytes_in_progress:0,bytes_total:0}))})),
        overall_estimated_time_remaining_sec:-1};
  }
  function publishDownloadItem(){
    const map=window.downloadsStore?.m_DownloadItems;
    if(!map?.set)return;
    // The native callback replaces this list on every Steam download update.
    // Merge both external stores at that boundary so their items never disappear.
    let adapter=map.__phalkDownloadItemsAdapter;
    if(!adapter){
      const original=map.set,sources=new Map();
      function setItems(key,value){
        if(key==='0'&&Array.isArray(value)){
          const items=value.filter(item=>!item.phalkDownloadSource&&!item.phalkDownloadName);
          let position=items.reduce((max,item)=>Math.max(max,Number(item.queue_index)||0),-1)+1;
          for(const factory of sources.values()){
            const item=factory();
            if(item)items.push({...item,queue_index:position++});
          }
          value=items;
        }
        return original.call(this,key,value);
      }
      adapter={sources,original,setItems};
      map.__phalkDownloadItemsAdapter=adapter;
      map.set=setItems;
    }
    if(!adapter.sources.has(source)){
      patchUndo.push(()=>{
        adapter.sources.delete(source);
        map.set('0',map.get('0')||[]);
        if(!adapter.sources.size&&map.set===adapter.setItems){
          map.set=adapter.original;
          delete map.__phalkDownloadItemsAdapter;
        }
      });
    }
    adapter.sources.set(source,currentDownloadItem);
    map.set('0',map.get('0')||[]);
  }
  async function pauseJob(){const result=await rpc('pause');if(result?.error)throw Error(result.error);publishJob(result.job);}
  async function resumeJob(){const result=await rpc('resume');if(result?.error)throw Error(result.error);publishJob(result.job);}
  async function stopAfterSteam(name,gameId){
    let result=await rpc('stop',{app_name:name,game_id:gameId});
    while(result?.pending&&!stopped){
      await new Promise(resolve=>setTimeout(resolve,500));
      result=await rpc('poll-stop',{app_name:name});
    }
    if(result?.error)throw Error(result.error);
  }
  function patchInstallActions(){
    const installs=window.SteamClient?.Installs,downloads=window.SteamClient?.Downloads;
    function replace(target,key,callback){
      if(!target||typeof target[key]!=='function')return;
      const original=target[key];
      function wrapped(...args){return callback.call(this,original,args);}
      target[key]=wrapped;patchUndo.push(()=>{if(target[key]===wrapped)target[key]=original;});
    }
    function stopShortcut(original,args){
      const result=original.apply(this,args);
      const gameId=String(args[0]);
      if(!/^\d{1,20}$/.test(gameId))return result;
      const id=Number(BigInt(gameId)>>32n);
      const game=byId(id);
      if(game?.installed&&String(window.appStore?.GetAppOverviewByAppID?.(id)?.GetGameID?.())===gameId){
        stopAfterSteam(game.app_name,gameId).catch(reportError);
      }
      return result;
    }
    replace(window.SteamClient?.Apps,'TerminateApp',stopShortcut);
    replace(window.SteamClient?.Apps,'CancelLaunch',stopShortcut);
    replace(installs,'OpenInstallWizard',(original,args)=>{
      const ids=Array.isArray(args[0])?args[0]:[args[0]],ours=ids.filter(id=>byId(id)),theirs=ids.filter(id=>!byId(id));
      if(!ours.length)return original.apply(installs,args);
      if(theirs.length)original.call(installs,theirs,...args.slice(1));
      for(const id of ours){const game=byId(id);startOperation(game.installed?'update':'install',game).catch(reportError);}
    });
    replace(installs,'OpenUninstallWizard',(original,args)=>{
      const ids=Array.isArray(args[0])?args[0]:[args[0]],ours=ids.filter(id=>byId(id)),theirs=ids.filter(id=>!byId(id));
      if(!ours.length)return original.apply(installs,args);
      if(theirs.length)original.call(installs,theirs,...args.slice(1));
      for(const id of ours){
        const game=byId(id);
        if(game?.installed||(lastJob?.app_name===game?.app_name&&['running','paused'].includes(lastJob?.state)))startOperation('uninstall',game).catch(reportError);
      }
    });
    replace(downloads,'ResumeAppUpdate',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      if(lastJob?.app_name===game.app_name&&lastJob.state==='paused')resumeJob().catch(reportError);
      else startOperation(game.installed?'update':'install',game).catch(reportError);
    });
    // Steam's main Pause button toggles all downloads, not PauseAppUpdate.
    replace(downloads,'EnableAllDownloads',(original,args)=>{
      const result=original.apply(downloads,args);
      const job=lastJob, game=job&&byId(appIds.get(job.app_name));
      if(!game||job.stage!=='game')return result;
      const client=args[1], local=window.appStore?.GetAppOverviewByAppID?.(appIds.get(job.app_name))?.local_per_client_data;
      if(client!=null&&String(client)!=='0'&&String(client)!==String(local?.clientid))return result;
      if(args[0]===false&&job.state==='running')pauseJob().catch(reportError);
      else if(args[0]===true&&job.state==='paused')resumeJob().catch(reportError);
      return result;
    });
    replace(downloads,'QueueAppUpdate',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      if(lastJob?.app_name===game.app_name&&lastJob.state==='paused')resumeJob().catch(reportError);
      else startOperation(game.installed?'update':'install',game).catch(reportError);
    });
    replace(downloads,'PauseAppUpdate',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      if(lastJob?.app_name===game.app_name)pauseJob().catch(reportError);
    });
    replace(downloads,'RemoveFromDownloadList',(original,args)=>{
      const game=byId(args[0]);
      if(!game)return original.apply(downloads,args);
      if(lastJob?.app_name===game.app_name)cancelJob().catch(reportError);
    });
  }
  const menuPatches=new Map();
  function restoreMenu(menu,record){
    if(menu.BuildManageSubmenu===record.wrapped)menu.BuildManageSubmenu=record.original;
  }
  function menuItemType(fiber){
    const stack=fiber?.child?[fiber.child]:[];
    while(stack.length){
      const node=stack.pop(),props=node.memoizedProps;
      if(typeof node.type!=='string'&&node.type&&typeof props?.onSelected==='function'&&props.children!=null)return node.type;
      if(node.child)stack.push(node.child);
      if(node.sibling)stack.push(node.sibling);
    }
  }
  function menuDocuments(){
    const docs=new Set([document]);
    for(const entry of window.SteamUIStore?.WindowStore?.SteamUIWindows||[]){
      if(entry.BrowserWindow?.document)docs.add(entry.BrowserWindow.document);
    }
    for(const popup of window.g_PopupManager?.GetPopups?.()||[]){
      if(popup.window?.document)docs.add(popup.window.document);
    }
    return docs;
  }
  function hasUninstall(children){
    return Array.isArray(children)&&children.some(child=>child?.key==='Uninstall'||hasUninstall(child?.props?.children));
  }
  function labelUninstall(children,React){
    return Array.isArray(children)?children.map(child=>{
      if(child?.key==='Uninstall')return React.cloneElement(child,undefined,'Uninstall [Phalk NSL]');
      const nested=child?.props?.children;
      return Array.isArray(nested)?React.cloneElement(child,undefined,...labelUninstall(nested,React)):child;
    }):children;
  }
  function hasImportExisting(children){
    return Array.isArray(children)&&children.some(child=>child?.key==='ImportExistingInstall'||hasImportExisting(child?.props?.children));
  }
  let importFolderDialog;
  function askInstallFolder(game,doc=document){
    if(importFolderDialog){importFolderDialog.close();importFolderDialog=undefined;}
    return new Promise(resolve=>{
      const host=doc.createElement('div');
      host.setAttribute('role','presentation');
      Object.assign(host.style,{position:'fixed',inset:'0',zIndex:'2147483647',display:'flex',alignItems:'center',justifyContent:'center',padding:'20px',background:'rgba(0,0,0,.72)',fontFamily:'Arial, sans-serif'});
      const panel=doc.createElement('div');
      panel.setAttribute('role','dialog');panel.setAttribute('aria-modal','true');panel.setAttribute('aria-labelledby','phalk-'+source+'-import-title');
      Object.assign(panel.style,{width:'min(520px, 100%)',boxSizing:'border-box',padding:'24px',background:'#202b3a',color:'#f5f5f5',border:'1px solid #536273',borderRadius:'6px',boxShadow:'0 12px 36px rgba(0,0,0,.55)'});
      const title=doc.createElement('div');title.id='phalk-'+source+'-import-title';title.textContent='Import Installed Game';
      Object.assign(title.style,{fontSize:'20px',fontWeight:'600',marginBottom:'10px'});
      const description=doc.createElement('div');description.textContent='Select the existing folder for '+String(game.title||game.app_name)+'.';
      Object.assign(description.style,{fontSize:'14px',lineHeight:'1.5',color:'#c6d4df',marginBottom:'16px'});
      const input=doc.createElement('input');input.type='text';input.value=String(game.external_install_path||'');input.placeholder='C:\\Games\\Game';input.setAttribute('aria-label','Existing game folder');
      Object.assign(input.style,{flex:'1',minWidth:'0',boxSizing:'border-box',padding:'10px 12px',border:'1px solid #75889a',borderRadius:'3px',background:'#111923',color:'#fff',fontSize:'14px'});
      const folderRow=doc.createElement('div');Object.assign(folderRow.style,{display:'flex',gap:'8px',alignItems:'stretch'});
      const browse=doc.createElement('button');browse.type='button';browse.textContent='Browse';Object.assign(browse.style,{padding:'9px 14px',border:'0',borderRadius:'3px',background:'#465565',color:'#fff',fontSize:'14px',cursor:'pointer'});
      const browseStatus=doc.createElement('div');Object.assign(browseStatus.style,{fontSize:'12px',color:'#e06c75',marginTop:'8px',minHeight:'0'});
      browse.addEventListener('click',async()=>{
        const system=doc.defaultView?.SteamClient?.System||window.SteamClient?.System;
        if(typeof system?.OpenFileDialog!=='function'){browseStatus.textContent='Steam folder picker is unavailable.';return;}
        browse.disabled=true;
        browseStatus.textContent='';
        try{const selected=await system.OpenFileDialog({strTitle:'Select existing game folder',strInitialFile:input.value.trim(),bChooseDirectory:true});if(selected){input.value=String(selected);input.focus();}}
        catch(error){console.warn('[Phalk '+collectionName+'] folder picker',error);browseStatus.textContent=error?.message||'Could not open the Steam folder picker.';}
        finally{browse.disabled=false;}
      });
      const buttons=doc.createElement('div');Object.assign(buttons.style,{display:'flex',justifyContent:'flex-end',gap:'10px',marginTop:'18px'});
      const buttonStyle={padding:'9px 16px',border:'0',borderRadius:'3px',fontSize:'14px',cursor:'pointer'};
      const cancel=doc.createElement('button');cancel.type='button';cancel.textContent='Cancel';Object.assign(cancel.style,{...buttonStyle,background:'#465565',color:'#fff'});
      const submit=doc.createElement('button');submit.type='button';submit.textContent='Import';Object.assign(submit.style,{...buttonStyle,background:'#1a9fff',color:'#fff',fontWeight:'600'});
      let closed=false;
      const close=value=>{if(closed)return;closed=true;host.remove();if(importFolderDialog?.host===host)importFolderDialog=undefined;resolve(value);};
      importFolderDialog={host,close:()=>close(null)};
      cancel.addEventListener('click',()=>close(null));
      submit.addEventListener('click',()=>close(input.value.trim()));
      host.addEventListener('click',event=>{if(event.target===host)close(null);});
      input.addEventListener('keydown',event=>{if(event.key==='Enter'){event.preventDefault();close(input.value.trim());}else if(event.key==='Escape'){event.preventDefault();close(null);}});
      folderRow.append(input,browse);buttons.append(cancel,submit);panel.append(title,description,folderRow,browseStatus,buttons);host.append(panel);doc.body.append(host);
      doc.defaultView?.requestAnimationFrame?.(()=>{input.focus();input.select();});
    });
  }
  function contextMenus(){
    const React=window.SP_REACT;
    if(!React?.createElement||!React.cloneElement)return;
    const visited=new Set(),active=new Set();
    for(const doc of menuDocuments()){
      for(const element of doc.querySelectorAll('div')){
        const key=Object.keys(element).find(name=>name.startsWith('__reactFiber$'));
        for(let fiber=key&&element[key];fiber&&!visited.has(fiber);fiber=fiber.return){
          visited.add(fiber);
          const menu=fiber.stateNode;
          if(typeof menu?.BuildManageSubmenu!=='function'||typeof menu.GetOnSelectFunctionForAppActions!=='function'||
             typeof menu.GetTargetApps!=='function'||typeof menu.forceUpdate!=='function')continue;
          const targets=menu.GetTargetApps();
          if(targets?.length!==1||!byId(targets[0]?.appid))continue;
          active.add(menu);
          if(menuPatches.has(menu))continue;
          const Item=api?.MenuItem||menuItemType(fiber);
          if(!Item)continue;
          const original=menu.BuildManageSubmenu;
          function wrapped(apps,client,...rest){
            const result=original.call(this,apps,client,...rest);
            const children=result?.props?.children;
            if(result?.type===React.Fragment&&children?.[1]?.key==='phalk-nonsteam-library-menu'){
              return React.cloneElement(result,null,extendManageGroup.call(this,children[0],apps,client),children[1]);
            }
            return extendManageGroup.call(this,result,apps,client);
          }
          function extendManageGroup(group,apps,client){
            const game=apps?.length===1&&byId(apps[0]?.appid);
            if(!game||!group?.props)return group;
            const children=React.Children.toArray(group.props.children);
            if(game.installed||(lastJob?.app_name===game.app_name&&['running','paused'].includes(lastJob?.state))){
              if(game.installed)children.push(React.createElement(Item,{key:'PhalkUpdate',onSelected:()=>startOperation('update',game).catch(reportError)},(game.update_available?'Update available':'Check for updates')+' [Phalk NSL]'));
              if(hasUninstall(children))return React.cloneElement(group,undefined,...labelUninstall(children,React));
              // Steam confirms the action before calling OpenUninstallWizard.
              const onSelected=this.GetOnSelectFunctionForAppActions('Uninstall',apps,client);
              const item=React.createElement(Item,{key:'Uninstall',onSelected},'Uninstall [Phalk NSL]');
              return React.cloneElement(group,undefined,...children,item);
            }
            if(hasImportExisting(children))return group;
            const onSelected=()=>{
              askInstallFolder(game,doc).then(path=>{if(path)startOperation('import',game,path).catch(reportError);}).catch(reportError);
            };
            const item=React.createElement(Item,{key:'ImportExistingInstall',onSelected},'Import Installed Game [Phalk NSL]');
            return React.cloneElement(group,undefined,...children,item);
          }
          menu.BuildManageSubmenu=wrapped;
          menuPatches.set(menu,{original,wrapped});
          menu.forceUpdate();
        }
      }
    }
    for(const [menu,record] of menuPatches){
      if(active.has(menu))continue;
      restoreMenu(menu,record);
      menuPatches.delete(menu);
    }
  }
  function watchContextMenus(){
    if(stopped)return;
    if(appIds.size||menuPatches.size){
      try{contextMenus();}catch(error){console.warn('[Phalk '+collectionName+'] context menu',error);}
    }
    menuTimer=setTimeout(watchContextMenus,350);
  }
  async function reload(prepare=false){
    const user=accountId();
    let data=await rpc('library');if(data?.error)throw Error(data.error);
    if(prepare&&data?.needsPreparation){
      await startOperation('prepare',{app_name:prepareName});
      while(!stopped&&lastJob?.state==='running')await new Promise(resolve=>setTimeout(resolve,300));
      if(stopped||lastJob?.state!=='done')throw Error(lastJob?.error||tools+' preparation cancelled.');
      data=await rpc('library');
      if(data?.error||data?.needsPreparation)throw Error(data?.error||tools+' preparation failed.');
    }
    if(stopped||user!==accountId())return [];
    if(!Array.isArray(data?.games))throw Error('Invalid library response.');
    games=data.games;
    libraryCache.replace(Object.fromEntries(games.filter(game=>game.installed)
      .map(game=>[game.app_name,game.install_path])),games);
    refreshSteam();
    await discoverShortcuts();
    refreshSteam();return games;
  }
  function waitForShortcut(id,timeout=1500){
    const until=Date.now()+timeout;
    return new Promise(resolve=>{const check=()=>{if(overviewFor(id)||Date.now()>=until)return resolve();setTimeout(check,50);};check();});
  }
  async function createStoreShortcut(game,launch){
    const apps=window.SteamClient?.Apps;
    if(!apps?.AddShortcut)throw Error('Steam shortcut creation is unavailable.');
    const hidden=isGog&&game.hideInSteam===true;
    const collections=window.collectionStore;
    if(hidden&&typeof collections?.SetAppsAsHidden!=='function')throw Error('Steam cannot hide this GOG shortcut right now.');
    const conhost=String(launch.conhost).replace(/\//g,'\\');
    const id=Number(await apps.AddShortcut(game.title,conhost,'',''))>>>0;
    if(!id)return;
    if(hidden){
      // Steam needs the app overview before it can add a shortcut to Hidden Games.
      try{
        await waitForShortcut(id);
        const overview=overviewFor(id);
        if(!overview)throw Error('Steam did not load the new shortcut in time.');
        await collections.SetAppsAsHidden([overview.appid],true);
        if(collections.BIsHidden?.(overview.appid)===false)throw Error('Steam could not hide the new shortcut.');
      }catch(error){
        await apps.RemoveShortcut(id);
        throw error;
      }
    }
    appIds.set(game.app_name,id);
    window.PhalkNonSteamLibrary.setStoreShortcutIcon(id,source);
    await updateShortcut(id,game,launch,true);
    return id;
  }
  async function updateShortcut(id,game,launch,isNew=false){
    const apps=window.SteamClient?.Apps;if(!apps)return;
    await waitForShortcut(id);
    const conhost=String(launch.conhost||'').replace(/\//g,'\\');
    const args=launchArguments(launch,game.app_name);
    apps.SetShortcutName?.(id,game.title);
    if(conhost)apps.SetShortcutExe?.(id,conhost);
    apps.SetShortcutStartDir?.(id,game.installed?game.install_path||'':'');
    await window.PhalkNonSteamLibrary.writeLaunch(id,game.app_name,args,readShortcut,isNew);
  }
  async function addAll(){
    if(addAllRunning)throw Error(storeName+' library synchronization is already running.');
    addAllRunning=true;
    try{
      const list=await reload(true);
      const currentCollection=window.collectionStore?.userCollections?.find(item=>item.displayName===collectionName);
      if(currentCollection&&!currentCollection.AsDragDropCollection?.())throw Error('A collection named '+collectionName+' already exists and cannot be edited. Rename it or choose a normal collection.');
      const launch=await rpc('launcher');if(launch?.error)throw Error(launch.error);
      let added=0;
      for(const game of list){
        if(appIds.has(game.app_name)){
          const existingId=appIds.get(game.app_name);
          if(overviewFor(existingId)){
            await updateShortcut(existingId,game,launch);
            continue;
          }
        }
        if(appIds.has(game.app_name))window.PhalkNonSteamLibrary.setStoreShortcutIcon(appIds.get(game.app_name));
        appIds.delete(game.app_name);
        if(await createStoreShortcut(game,launch))added++;
      }
      await addToCollection([...appIds.values()]);
      refreshSteam();
      return added;
    }finally{
      saveIds();
      addAllRunning=false;
    }
  }
  const autoAddIntervalMs=5*60*1000;
  function scheduleAutoAdd(delay=autoAddIntervalMs){
    clearTimeout(autoAddTimer);
    if(stopped||!autoAddNewGamesEnabled)return;
    autoAddTimer=setTimeout(async()=>{await checkForNewGames();scheduleAutoAdd(autoAddIntervalMs);},delay);
  }
  async function checkForNewGames(){
    if(stopped||!autoAddNewGamesEnabled||autoAddRunning||addAllRunning||starting||lastJob?.state==='running')return;
    autoAddRunning=true;
    try{await addAll();libraryCache.markAutoAdd();}catch(error){reportError(error);}finally{autoAddRunning=false;}
  }
  async function loadAutoAddPreference(){
    if(stopped)return;
    if(!accountId()){autoAddLoadTimer=setTimeout(loadAutoAddPreference,1000);return;}
    try{
      const value=await rpc('settings');
      if(value?.error)throw Error(value.error);
      autoAddNewGamesEnabled=value?.autoAddNewGames===true;
      if(autoAddNewGamesEnabled)scheduleAutoAdd(libraryCache.autoAddDelay(autoAddIntervalMs));
    }catch{autoAddLoadTimer=setTimeout(loadAutoAddPreference,5000);}
  }
  async function saveAutoAddPreference(enabled){
    const value=await rpc('set-auto-add',{enabled:enabled===true});
    if(value?.error)throw Error(value.error);
    autoAddNewGamesEnabled=value?.autoAddNewGames===true;
    if(autoAddNewGamesEnabled)scheduleAutoAdd(0);
    else clearTimeout(autoAddTimer);
    return autoAddNewGamesEnabled;
  }
  async function addToCollection(ids){
    const collection=window.collectionStore;if(!collection||!ids.length)return;
    const wanted=new Set(ids.map(id=>Number(id)>>>0));
    const apps=(window.appStore?.allApps||[]).filter(app=>wanted.has(Number(app.appid)>>>0));
    if(!apps.length)return;
    const existing=collection.userCollections?.find(item=>item.displayName===collectionName);
    if(!existing){await collection.NewUnsavedCollection(collectionName,undefined,apps).Save();return;}
    const editable=existing.AsDragDropCollection?.();if(!editable)return;
    const present=new Set((existing.allApps||[]).map(app=>Number(app.appid)>>>0));
    const missing=apps.filter(app=>!present.has(Number(app.appid)>>>0));
    if(missing.length){editable.AddApps(missing);await existing.Save();}
  }
  async function removeAll(){
    const collections=window.collectionStore?.userCollections||[];
    const collection=Array.from(collections).find(item=>(item.displayName||item.m_strName||item.name)===collectionName);
    const ids=new Set([...appIds.values()].map(id=>Number(id)>>>0));
    for(const app of collection?.allApps||collection?.visibleApps||[]){const id=Number(typeof app==='number'?app:app.appid)>>>0;if(id>=0x80000000)ids.add(id);}
    const count=ids.size;
    if(!count)return 0;
    const apps=window.SteamClient?.Apps;if(typeof apps?.RemoveShortcut!=='function')throw Error('Steam shortcut removal is unavailable.');
    let removed=0;
    for(const id of ids){
      await Promise.resolve(apps.RemoveShortcut(id));
      window.PhalkNonSteamLibrary.setStoreShortcutIcon(id);
      removed++;
      if(removed%25===0)await new Promise(resolve=>setTimeout(resolve,50));
    }
    appIds.clear();saveIds();refreshSteam();
    return removed;
  }
  let starting=false;
  function isPreparingDownload(id){
    if(stopped)return false;
    const job=starting||lastJob;
    if(!job||job.state!=='running'||
       !['install','update'].includes(job.action)||
       job.stage==='game')return false;
    const appId=appIds.get(job.app_name);
    return appId!==undefined&&(Number(appId)>>>0)===(Number(id)>>>0);
  }
  function reportError(error){
    console.warn('[Phalk '+collectionName+']',error);
    for(const listener of jobListeners)listener(error.message||String(error));
  }
  function publishJob(job){
    if(stopped||!job)return;
    const changed=lastJob?.app_name!==job.app_name||lastJob?.action!==job.action||
      lastJob?.state!==job.state||lastJob?.stage!==job.stage||lastJob?.progress!==job.progress||
      lastJob?.download_speed!==job.download_speed;
    lastJob=job;
    const name=job.app_name;
    const game=games.find(row=>row.app_name===name);
    if((job.state==='done'&&job.action!=='prepare')||(isGog&&job.action==='import'&&job.install_path)){
      libraryCache.update(name,job.install_path);
      if(game){
        game.installed=installedPaths.has(name);
        game.install_path=job.install_path||'';
        game.update_available=false;
      }
      const id=appIds.get(name);
      if(id!==undefined){
        try{
          Promise.resolve(window.SteamClient?.Apps?.SetShortcutStartDir?.(id,job.install_path||'')).catch(reportError);
        }catch(error){reportError(error);}
      }
    }

    refreshSteam();
    if(changed)window.PhalkNonSteamLibrary?.refreshPlayBar?.(appIds.get(name),syncOverview);
    if(changed&&job.action==='update'&&['done','error'].includes(job.state)){
      const message=job.error||(job.current?'Game is up to date.':'Update completed.');
      window.PhalkNonSteamLibrary?.showToast?.('update-'+source,(game?.title||name)+' - '+message,{duration:5000});
    }
    const message=job.error||[game?.title||name,job.action,job.stage,job.state,
      job.state==='running'?job.progress+'%':''].filter(Boolean).join(' ? ');
    for(const listener of jobListeners)listener(message);
    clearTimeout(statusTimer);
    if(job.state==='running')statusTimer=setTimeout(installStatusPoll,job.stage==='game'?1500:300);
  }
  async function installStatusPoll(){
    if(stopped||lastJob?.state!=='running')return;
    const current=lastJob;
    try{
      const result=await rpc('poll');
      if(lastJob!==current)return;
      if(result?.error||!result?.job)throw Error(result?.error||storeName+' operation unavailable.');
      publishJob(result.job);
    }catch(error){
      reportError(error);
      if(!stopped&&lastJob===current)statusTimer=setTimeout(installStatusPoll,4000);
    }
  }
  async function cancelJob(){
    const result=await rpc('cancel');
    if(result?.error)throw Error(result.error);
    publishJob(result?.job);
  }
  async function startOperation(operation,game,path){
    if(starting||(['running','paused'].includes(lastJob?.state)&&!(operation==='uninstall'&&lastJob.app_name===game.app_name)))throw Error('Another '+storeName+' operation is already running.');
    const pending=operation==='install'||operation==='update'||operation==='uninstall';
    starting=pending?{app_name:game.app_name,action:operation,stage:'starting',state:'running',progress:0}:true;
    try{
      if(pending){
        refreshSteam();
        window.PhalkNonSteamLibrary?.refreshPlayBar?.(appIds.get(game.app_name),syncOverview);
      }
      const result=await rpc('start',{operation,app_name:game.app_name,
        install_path:operation==='install'?savedInstallPath():path});
      if(result?.error||!result?.job)throw Error(result?.error||'Could not start '+tools+'.');
      starting=false;
      publishJob(result.job);
    }finally{
      if(starting){
        starting=false;
        if(pending&&!stopped){
          refreshSteam();
          window.PhalkNonSteamLibrary?.refreshPlayBar?.(appIds.get(game.app_name),syncOverview);
        }
      }
    }
  }
  function registerSettings(){
    if(settingsSection)return;
    const React=window.SP_REACT;if(!React?.createElement)return;
    const h=React.createElement;
    function Panel(){
      const [path,setPath]=React.useState('');
      const [executable,setExecutable]=React.useState('');
      const [cometExe,setCometExe]=React.useState('');
      const [connected,setConnected]=React.useState(false);
      const [autoAdd,setAutoAdd]=React.useState(false);
      const [importHidden,setImportHidden]=React.useState(false);
      const [keepHidden,setKeepHidden]=React.useState(true);
      const [busy,setBusy]=React.useState(false);
      const [message,setMessage]=React.useState('');
      const [confirmRemove,setConfirmRemove]=React.useState(false);
      const ui=window.PhalkNonSteamLibrary?.useSettingsUI?.(React)||window.PhalkNonSteamLibrary?.createSettingsUI?.(React)||{};
      React.useEffect(()=>{
        const update=message=>setMessage(message);
        jobListeners.add(update);
        if(lastJob?.state==='running')update(lastJob.app_name+' ? '+lastJob.progress+'%');
        return ()=>jobListeners.delete(update);
      },[]);
      React.useEffect(()=>{
        let active=true;
        const report=error=>{if(active)setMessage(error.message||String(error));};
        rpc('settings').then(value=>{
          if(!active)return;
          defaultInstallPath=String(value?.defaultInstallPath||'');
          configuredInstallPath=String(value?.installPath||'');
          autoAddNewGamesEnabled=value?.autoAddNewGames===true;
          if(autoAddNewGamesEnabled)scheduleAutoAdd(libraryCache.autoAddDelay(autoAddIntervalMs));
          setPath(savedInstallPath());
          setExecutable(String(value?.[executableKey]||''));
          if(isGog)setCometExe(String(value?.cometPath||''));
          setConnected(value?.connected===true);
          setAutoAdd(autoAddNewGamesEnabled);
          if(isGog){
            setImportHidden(value?.importHiddenGames===true);
            setKeepHidden(value?.keepHiddenInSteam!==false);
          }
          setMessage(value?.connected?storeName+' account connected.':'Connect '+storeName+' in External accounts first.');
        }).catch(report);
        reload().catch(report);
        return()=>{active=false;};
      },[]);
      async function refresh(){setBusy(true);setMessage('Loading the '+storeName+' library and installed games...');try{const data=await reload();setMessage(`${data.length} game(s) found.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      async function save(){
        setBusy(true);
        try{
          const value=path.trim()||defaultInstallPath, exe=executable.trim();
          if(!value||value.length>1024||/[\r\n\0"]/.test(value))throw Error('Invalid install folder.');
          if(exe.length>1024||/[\r\n\0"]/.test(exe))throw Error('Invalid '+toolName+' executable path.');
          const settings={install_path:value,[isGog?'gogdl_path':'legendary_path']:exe};
          if(isGog)settings.comet_path=cometExe.trim();
          const result=await rpc('save-settings',settings);
          if(result?.error)throw Error(result.error);
          localStorage.setItem(installPathKey,value);
          configuredInstallPath=value;
          setPath(value);
          if(isGog)setCometExe(result?.cometPath||'');
          setExecutable(result?.[executableKey]||exe);
          const launch=await rpc('launcher');
          if(!launch?.error)for(const [name,id] of appIds){
            if(!overviewFor(id))continue;
            await window.PhalkNonSteamLibrary.writeLaunch(id,name,launchArguments(launch,name),readShortcut,false);
          }
          setMessage(collectionName+' settings saved.');
        }catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}
      }
      async function toggleAutoAdd(value){setAutoAdd(value);try{const enabled=await saveAutoAddPreference(value);setAutoAdd(enabled);setMessage(enabled?'Auto-add new games is enabled. New games are checked every five minutes.':'Auto-add new games is disabled.');}catch(error){setAutoAdd(!value);setMessage(error.message||String(error));}}
      async function saveHiddenImport(importHiddenGames,keepHiddenInSteam){
        setBusy(true);
        try{
          const result=await rpc('set-hidden-import',{importHiddenGames,keepHiddenInSteam});
          if(!result?.ok)throw Error(result?.error||'Could not save GOG settings.');
          setImportHidden(importHiddenGames);
          setKeepHidden(keepHiddenInSteam);
          games=[];
          setMessage('Hidden game settings saved for new shortcuts.');
        }catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}
      }
      async function confirmRemoveAll(){setBusy(true);try{const count=await removeAll();setConfirmRemove(false);setMessage(`${count||0} ${storeName} shortcut(s) removed. Installed game files were not changed.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      return h('div',{style:window.PhalkNonSteamLibrary?.formStyles?.page},
        ui.section?.(storeName+' Library',ui.status?.(libraryHelp),
          ui.button?.(busy?'Please wait...':'Refresh library',{disabled:busy||!connected,onClick:refresh}),
          ui.button?.('Add all',{primary:true,disabled:busy||!connected,onClick:async()=>{setBusy(true);try{const n=await addAll();setMessage(`${n} game(s) added to the ${collectionName} collection.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}}),
          ui.button?.('Remove all',{disabled:busy,onClick:()=>setConfirmRemove(true)}),
          ui.toggle?.('Auto-add new games',autoAdd,toggleAutoAdd,{disabled:busy||!connected}),
          isGog?ui.toggle?.('Import hidden GOG games',importHidden,value=>saveHiddenImport(value,keepHidden),{disabled:busy||!connected}):null,
          isGog?ui.toggle?.('Keep them hidden in Steam',keepHidden,value=>saveHiddenImport(importHidden,value),{disabled:busy||!connected||!importHidden}):null,
          confirmRemove?h('div',{style:{display:'flex',alignItems:'center',gap:'10px',flexWrap:'wrap'}},ui.status?.('Remove '+storeName+' shortcuts from Steam? Installed files will remain on disk.'),ui.button?.('Confirm removal',{primary:true,disabled:busy,onClick:confirmRemoveAll}),ui.button?.('Cancel',{disabled:busy,onClick:()=>setConfirmRemove(false)})):null,
          ['running','paused'].includes(lastJob?.state)?ui.button?.('Cancel operation',{onClick:()=>cancelJob().catch(reportError)}):null,
          ui.status?.(message,{role:'status','aria-live':'polite'})),
        ui.section?.('Installation',ui.text?.('Base folder for new installs',path,setPath,{placeholder:'Example: D:\\Games\\'+storeName}),
          isGog?ui.text?.('Comet executable',cometExe,setCometExe,{placeholder:'Default Comet executable path'}):null,
          ui.text?.(toolName+' executable',executable,setExecutable,{placeholder:'Default '+toolName+' executable path'}),
          ui.button?.('Save settings',{disabled:busy,onClick:save}),
          ui.status?.(tools+' downloads automatically when first needed. Use Import Installed Game [Phalk NSL] from an uninstalled '+storeName+' game context menu to register files already on disk.')));
    }
    function StoreSettings(){
      const [open,setOpen]=React.useState(false);
      const expanded=window.SteamUIStore?.MainInstanceUIMode===4;
      return window.PhalkNonSteamLibrary.settingsSection(collectionName,open,
        expanded||open?h(Panel):null,event=>setOpen(event.currentTarget.open));
    }
    settingsSection=()=>h(StoreSettings);
  }
  function ensureSettingsSection(){
    if(stopped||settingsSection)return;
    registerSettings();
    if(!settingsSection)settingsTimer=setTimeout(ensureSettingsSection,500);
  }
  async function loadInstalledState(){
    if(stopped||!appIds.size)return;
    const user=accountId();
    if(!user){startTimer=setTimeout(loadInstalledState,1000);return;}
    if(starting||['running','paused'].includes(lastJob?.state)){
      startTimer=setTimeout(loadInstalledState,5000);
      return;
    }
    if(libraryCache.restore()){
      games=[];
      refreshSteam();
    }
    const revision=libraryCache.revision;
    const result=await rpc('installed').catch(()=>null);
    if(stopped)return;
    if(user!==accountId()||revision!==libraryCache.revision||result?.error||!libraryCache.replace(result?.paths,games)){
      clearTimeout(startTimer);
      startTimer=setTimeout(loadInstalledState,2500);
      return;
    }
    window.PhalkNonSteamLibrary.restoreCloudPreferences(window[globalName],appIds,result.cloudPreferences,user);
    refreshSteam();
    startTimer=setTimeout(loadInstalledState,5*60*1000);
  }
  async function start(){
    if(stopped)return;
    ensureSettingsSection();
    patchInstallActions();
    watchContextMenus();
    if(appIds.size){patchUndo.push(libraryCache.hydrateSteam(appIds,refreshSteam));loadInstalledState();}
    loadAutoAddPreference();
  }
  window[globalName]={refresh:reload,addAll,removeAll,installState,isPreparingDownload,...cloudControls,detectExistingInstall,importDetectedGame,shortcutId:name=>appIds.get(name),readShortcut,installSizeSource:id=>libraryCache.sizeSource(byId(id)),settingsSection:()=>{ensureSettingsSection();return settingsSection?.()||null;},onDismount(){stopped=true;const downloads=window.downloadsStore?.m_DownloadItems;if(downloads?.set)downloads.set('0',(downloads.get('0')||[]).filter(item=>!appIds.has(item.phalkDownloadName)));clearTimeout(statusTimer);clearTimeout(menuTimer);clearTimeout(settingsTimer);clearTimeout(startTimer);clearTimeout(autoAddLoadTimer);clearTimeout(autoAddTimer);for(const [menu,record] of menuPatches)restoreMenu(menu,record);menuPatches.clear();settingsSection=undefined;for(const undo of patchUndo.reverse())try{undo?.();}catch{};}};
  const core=window.PhalkNonSteamLibrary;
  if(core&&typeof core.onDismount==='function'&&!core[lifecycleKey]){
    const original=core.onDismount;function wrapped(){window[globalName]?.onDismount?.();return original.apply(this,arguments);}
    core.onDismount=wrapped;core[lifecycleKey]=true;patchUndo.push(()=>{if(core.onDismount===wrapped)core.onDismount=original;delete core[lifecycleKey];});
  }
  start();
}
]==========]
-- END FRONTEND

return true
