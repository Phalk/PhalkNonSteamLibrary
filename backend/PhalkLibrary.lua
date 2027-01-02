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
int RemoveDirectoryW(const unsigned short*);
unsigned long GetFileAttributesW(const unsigned short*);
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

local captures = {}
local sequence = 0
function M.capture(component, label)
  local storage = require('Storage')
  local directory = storage.path('temp','process')
  assert(storage.ensureDirectory(directory))
  sequence = sequence + 1
  local path = storage.path('temp','process',os.time()..'-'..sequence..'.tmp')
  captures[path] = {component=component,label=label}
  return path
end

local function finishCapture(handle)
  local path = captures[handle]
  if not path then return end
  captures[handle] = nil
  local entry = captures[path]
  captures[path] = nil
  pcall(function()
    local file = io.open(path,'rb')
    local tail = ''
    if file then
      local size = file:seek('end') or 0
      file:seek('set',math.max(0,size-8192))
      tail = file:read(8192) or ''
      file:close()
    end
    require('Storage').appendLog(entry.component,entry.label..' '..tail)
  end)
  if entry.label:match("^stop%-") or entry.label:match("^sync%-") then os.remove(path) end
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
  if captures[log] then captures[handle] = log end
  if job then managedJobs[handle] = job end
  return handle
end

function M.detach(handle)
  local path = captures[handle]
  captures[handle], captures[path] = nil, nil
  os.remove(path)
  k.CloseHandle(handle)
end

function M.poll(handle)
  if k.WaitForSingleObject(handle, 0) == 258 then return nil end
  local code = ffi.new('unsigned long[1]')
  if k.GetExitCodeProcess(handle, code) == 0 then
    closeManagedJob(handle)
    closePausedHandles(handle)
    finishCapture(handle); k.CloseHandle(handle)
    return false, 'Cannot read process status'
  end
  local job = managedJobs[handle]
  if job then
    local count, err = activeProcesses(job)
    if count == nil then
      closeManagedJob(handle)
      closePausedHandles(handle)
      finishCapture(handle); k.CloseHandle(handle)
      return false, err
    end
    if count > 0 then return nil end
  end
  closeManagedJob(handle)
  closePausedHandles(handle)
  finishCapture(handle); k.CloseHandle(handle)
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
  finishCapture(handle); k.CloseHandle(handle)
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
        finishCapture(handle); k.CloseHandle(handle)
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
  finishCapture(handle); k.CloseHandle(handle)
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
int GetFileSizeEx(void*, long long*);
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
    'stop-', 'cloud-open-', 'cloud-sync-', 'install-'
  }) do
    if name:sub(1, #prefix) == prefix then
      local id = name:sub(#prefix + 1):match('^([%w%._%-]+)%.log$')
      if id and not id:find('..', 1, true) then return true end
    end
  end
  return false
end

function M.cleanStoreLogs(directories)
  local fs = require('fs')
  if type(directories) ~= 'table' then
    directories = {directories}
  end

  local now = ffi.new('uint64_t[1]')
  k.GetSystemTimeAsFileTime(now)
  local retention = ffi.new('uint64_t', 7 * 86400 * 10000000)
  local cutoff = now[0] - retention
  local candidates, totalBytes = {}, 0

  for _, directory in ipairs(directories) do
    if type(directory) == 'string' and fs.is_directory(directory) then
      local entries = fs.list(directory)
      if type(entries) == 'table' then
        for _, entry in ipairs(entries) do
          local name = type(entry) == 'table' and entry.name
          if type(name) == 'string' and recognizedLog(name) then
            local path = fs.join(directory, name)
      -- Exclusive access prevents deleting or rotating active process logs.
      local handle = k.CreateFileW(wide(path), 0x10080, 0,
        nil, 3, 0x00200000, nil)

      if handle ~= ffi.cast('void*', -1) then
        local attributes = ffi.new('PHALK_FILE_ATTRIBUTES')
        local modified = ffi.new('uint64_t[1]')
        local size = ffi.new('long long[1]')

        local valid =
          k.GetFileInformationByHandleEx(handle, 9,
            attributes, ffi.sizeof(attributes)) ~= 0 and
          bit.band(tonumber(attributes.attributes), 0x410) == 0 and
          k.GetFileTime(handle, nil, nil, modified) ~= 0 and
          k.GetFileSizeEx(handle, size) ~= 0 and
          size[0] >= 0

        if valid then
          local bytes = tonumber(size[0])
          candidates[#candidates + 1] = {
            handle = handle,
            modified = modified[0],
            bytes = bytes
          }
          totalBytes = totalBytes + bytes
        else
          k.CloseHandle(handle)
        end
          end
        end
      end
    end
  end
end

  -- Oldest completed logs are discarded first.
  table.sort(candidates, function(a, b)
    return a.modified < b.modified
  end)

  local count = #candidates
  local removed = 0
  local maxFiles = 50
  local maxBytes = 50 * 1024 * 1024
  local maxFileBytes = 5 * 1024 * 1024

  for _, candidate in ipairs(candidates) do
    local expired = candidate.modified < cutoff
    local oversized = candidate.bytes > maxFileBytes
    local overBudget = count > maxFiles or totalBytes > maxBytes

    if expired or oversized or overBudget then
      local disposition = ffi.new('int[1]', 1)
      if k.SetFileInformationByHandle(candidate.handle, 4,
          disposition, ffi.sizeof(disposition)) ~= 0 then
        removed = removed + 1
        count = count - 1
        totalBytes = totalBytes - candidate.bytes
      end
    end

    k.CloseHandle(candidate.handle)
  end

  return removed
end

function M.safePath(path)
  if type(path) ~= 'string' or not path:match('^%a:[/\\]')
      or path:find('%c') then
    return false, 'Invalid cleanup path'
  end

  local normalized = path:gsub('/', '\\')
  local current = normalized:sub(1, 3)

  for part in normalized:sub(4):gmatch('[^\\]+') do
    if part == '.' or part == '..' or part:find('[:<>|?*"]')
        or part:match('[%. ]$') then
      return false, 'Invalid cleanup path component'
    end

    current = current .. (current:sub(-1) == '\\' and '' or '\\') .. part
    local attributes = tonumber(k.GetFileAttributesW(wide(current)))

    if attributes == 4294967295 then
      local err = tonumber(k.GetLastError())
      if err ~= 2 and err ~= 3 then
        return false, 'Could not inspect cleanup path: ' .. err
      end
    elseif bit.band(attributes, 0x400) ~= 0 then
      return false, 'Cleanup path contains a reparse point'
    end

  end

  return true
end

function M.removeOwnedFile(path)
  local safe, err = M.safePath(path)
  if not safe then return false, err end

  local handle = k.CreateFileW(wide(path), 0x10080, 0,
    nil, 3, 0x00200000, nil)

  if handle == ffi.cast('void*', -1) then
    local code = tonumber(k.GetLastError())
    if code == 2 or code == 3 then return true end
    return false, 'Could not open legacy file exclusively: ' .. code
  end

  local attributes = ffi.new('PHALK_FILE_ATTRIBUTES')
  if k.GetFileInformationByHandleEx(handle, 9,
      attributes, ffi.sizeof(attributes)) == 0 then
    local code = tonumber(k.GetLastError())
    k.CloseHandle(handle)
    return false, 'Could not inspect legacy file: ' .. code
  end

  if bit.band(tonumber(attributes.attributes), 0x410) ~= 0 then
    k.CloseHandle(handle)
    return false, 'Refusing to remove a directory or reparse point'
  end

  local disposition = ffi.new('int[1]', 1)
  local removed = k.SetFileInformationByHandle(handle, 4,
    disposition, ffi.sizeof(disposition)) ~= 0
  local code = not removed and tonumber(k.GetLastError()) or 0
  k.CloseHandle(handle)

  if not removed then
    return false, 'Could not remove legacy file: ' .. code
  end

  return true
end

function M.removeOwnedTree(path)
  local fs = require('fs')
  local safe, err = M.safePath(path)
  if not safe then return false, err end

  local attributes = tonumber(k.GetFileAttributesW(wide(path)))
  if attributes == 4294967295 then
    local code = tonumber(k.GetLastError())
    if code == 2 or code == 3 then return true end
    return false, 'Could not inspect legacy directory: ' .. code
  end

  if bit.band(attributes, 0x400) ~= 0 then
    return false, 'Refusing to remove a reparse point'
  end

  if bit.band(attributes, 16) == 0 then
    return M.removeOwnedFile(path)
  end

  local entries = fs.list(path)
  if type(entries) ~= 'table' then
    return false, 'Could not enumerate legacy directory'
  end

  for _, entry in ipairs(entries) do
    local name = type(entry) == 'table' and entry.name
    if type(name) ~= 'string' or name == ''
        or name == '.' or name == '..'
        or name:find('[/\\:]') then
      return false, 'Invalid legacy directory entry'
    end

    local ok, why = M.removeOwnedTree(fs.join(path, name))
    if not ok then return false, why end
  end

  if k.RemoveDirectoryW(wide(path)) == 0 then
    return false, 'Could not remove legacy directory: ' .. tonumber(k.GetLastError())
  end

  return true
end

function M.move(source, destination, durable)
  local flags = durable and 9 or 1
  if k.MoveFileExW(wide(source), wide(destination), flags) == 0 then
    return false, 'Could not replace file: ' .. tonumber(k.GetLastError())
  end
  return true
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
  startdir = 'start_dir', launchoptions = 'launch_options', lastplaytime = 'last_play_time',
  timeadded = 'added_at', dateadded = 'added_at', timeacquired = 'added_at', firstplaytime = 'first_played'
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
local storage=require('Storage')
local M={dir=storage.root}
function M.ensure()
  if not fs.is_directory(M.dir) then fs.create_directories(M.dir) end
end
function M.path(name) return fs.join(M.dir,name) end

function M.log(message, component)
  pcall(storage.appendLog, component or 'diagnostic', tostring(message))
end

M.validAccount = storage.validAccount
M.readJson = storage.readJson
M.writeJson = storage.writeJson

function M.encode(value)
  return (tostring(value or ''):gsub('([^%w%-%_%.%~])', function(c) return string.format('%%%02X', c:byte()) end))
end

function M.storeShortcut(game)
  local args = game.launch_options or ''
  if not args:match('^%s*%-%-headless%s') then return end
  local provider = args:lower():match('[/\\](%a+)%-launch%.ps1"')
  local name = args:match('%slaunch%s+"([%w%._%-]+)"%f[%s%z]')
  if not name or (provider ~= 'epic' and provider ~= 'gog') then return end
  if provider == 'gog' and not name:match('^%d+$') then return end
  return provider, name
end

function M.accountFiles(prefix)
  local function path(account)
    return storage.accountPath(account, prefix .. '.json')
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
    return storage.writeJson(path(account), data)
  end
  return read, save
end

function M.decodeResponse(response)
  if not response or tonumber(response.status) ~= 200 or type(response.body) ~= 'string' or
      #response.body > 12 * 1024 * 1024 or not response.body:match('^%s*{.*}%s*$') then return nil end
  local ok, value = pcall(json.decode, response.body)
  if ok and type(value) == 'table' then return value end
end

local function download_igdb_credentials(path)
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
function M.initializeStorage()
  local process = require('phalk_process')

  for _, category in ipairs({
    'config', 'data', 'cache', 'tools',
    'media', 'runtime', 'logs', 'temp'
  }) do
    local safe, err = process.safePath(storage.path(category))
    if not safe then error(err) end
  end

  storage.initialize()

  local ok, err = require('Upgrade').runBackend()
  if not ok then
    error('Phalk storage upgrade failed: ' .. tostring(err))
  end
end

function M.initialize()
  storage.initialize()
  local credentials=storage.path('config', 'igdb-credentials.txt')
  if not fs.is_file(credentials) then download_igdb_credentials(credentials) end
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

function M.request(method, url, body, headers, timeout)
  local ok, http = pcall(require, 'http')
  if not ok then return nil, 'HTTP service unavailable' end
  local options = { method = method, timeout = timeout or 20, headers = headers or {} }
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

-- Keep store timestamps in their original format until the focused game is opened.
function M.acquisitionDate(record)
  if type(record)~='table' then return nil end
  return record.acquiredAt or record.acquisitionDate or record.grantDate or record.purchaseDate
    or record.purchasedAt or record.datePurchased or record.dateAdded or record.addedAt
    or record.acquired_at or record.purchase_date or record.date_added or record.added_at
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
    if not done then os.remove(log); return {bytes=0} end
    local raw = readTail(log, 2*1024*1024)
    os.remove(log)
    local ok, info = pcall(require('json').decode, raw:match('(%b{})') or '')
    if not ok or type(info) ~= 'table' then return {bytes=0} end
    return {bytes=sizeOf(info, name) or 0}
  end
  return query, stop
end

function M.infoLookup(spawnStage, readTail)
  local jobs={}
  local function stop()
    for name,job in pairs(jobs) do process.abort(job.handle);jobs[name]=nil end
  end
  local function query(account,name,executable,args)
    local job=jobs[name]
    if job and job.account~=account then return {error='Another account is using this metadata lookup.'} end
    if not job then
      local request={account=account,name=name}
      local ok,err=spawnStage(request,'info',executable,args,'info-'..name)
      if not ok then return {error=err} end
      jobs[name]=request;job=request
    end
    local done=process.poll(job.handle)
    if done==nil then
      if os.time()-job.started<45 then return {pending=true} end
      local stopped,err=process.terminate(job.handle)
      if not stopped then return {error=err} end
      jobs[name]=nil
      return {error='Game metadata lookup timed out.'}
    end
    local log=job.log;jobs[name]=nil
    if not done then os.remove(log);return {error='Game metadata lookup failed.'} end
    local raw=readTail(log,2*1024*1024);os.remove(log)
    local ok,info=pcall(require('json').decode,raw:match('(%b{})') or '')
    if not ok or type(info)~='table' then return {error='Game metadata was invalid.'} end
    return {info=info}
  end
  return query,stop
end

function M.spawnStage(root, job, stage, executable, args, tag, category)
  if category ~= 'gog' and category ~= 'epic' then
    return nil, 'Invalid log category'
  end

  local log = process.capture(category, tag)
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
  local handle, err = process.spawn(exe, {'-NoProfile', '-NonInteractive', '-Command', script}, process.capture(store.name:lower(), 'stop-' .. name))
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
  if action ~= 'install' and action ~= 'uninstall' and action ~= 'import' and action ~= 'prepare' and action ~= 'update' and action ~= 'repair' then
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
  if action == 'install' or action == 'uninstall' or action == 'update' or action == 'repair' then
    local installed, err = store.installedGames()
    if not installed then return nil, err end
    local game = installed[appName]
    if action == 'update' or action == 'repair' then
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
    elseif job.stage == 'verify' and job.started and os.time() - job.started > 10 then
      local stopped, err = process.terminate(job.handle)
      if stopped then
        job.handle, job.state, job.error = nil, 'error', store.tools .. ' verification timed out.'
      else
        job.error = err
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
  local output = job.log
  if done then ok, advanced, err = pcall(store.advanceJob, job) end
  if output then os.remove(output) end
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
  config.log(store.name .. ' update: ' .. (message:gsub('[%c]', ' ')), store.name:lower())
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
  local storage=require('Storage')
  return storage.path('data'),storage.path('data','links.json')
end
local function valid_id(v,shortcut)
  local n=tonumber(v); if not n or n~=math.floor(n) then return nil end
  if shortcut and (n<2147483648 or n>=4294967296) then return nil end
  if not shortcut and (n<=0 or n>=2147483648) then return nil end
  return n
end
local function key(n) return string.format('%.0f',n) end
local function save(data)
  local _,path=paths()
  return require('Storage').writeJson(path,data)
end
function M.get()
  local _,path=paths();local stored=read(path)
  if fs.is_file(path) and (not stored or type(stored.links)~='table') then return {version=2,links={},error='The links file is invalid. Existing data was left intact.'} end
  if stored then
    if stored.version~=2 then return {version=2,links={},error='Unsupported links file version.'} end
    return stored
  end
  return {version=2,links={}}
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
    if prior and (prior.dont_link or prior.dont_play_music or prior.store_url) then
      data.links[id]={name='',overrides={},dont_link=prior.dont_link==true,dont_play_music=prior.dont_play_music==true,store_url=prior.store_url,store_provider=prior.store_provider}
    end
  else
    local native=valid_id(req.steam_appid,false)
    if req.steam_appid~=nil and tostring(req.steam_appid)~='' and not native then return {error='Enter a valid Steam AppID'} end
    local overrides={}; for _,field in ipairs({'name','description','developers','publishers','release_date'}) do
      local value=type(req.overrides)=='table' and req.overrides[field] or nil
      if type(value)=='string' then value=value:match('^%s*(.-)%s*$');if #value>3000 then return {error='Field is too long'} end;if value~='' then overrides[field]=value end end
    end
    if not native and not next(overrides) then return {error='Enter a Steam game or provide at least one override'} end
    local prior=data.links[id] or {};data.links[id]={steam_appid=native,name=tostring(req.name or ''):sub(1,300),overrides=overrides,igdb_id=tonumber(req.igdb_id) or prior.igdb_id,media=clean_media(req.media) or prior.media,dont_play_music=prior.dont_play_music==true,dont_link=prior.dont_link==true,store_url=prior.store_url,store_provider=prior.store_provider}
  end
  local ok,err=save(data);if not ok then return {error='Could not save: '..tostring(err)} end
  return {ok=true,links=data.links}
end
function M.set_store_url(req)
  local shortcut=valid_id(req.appid,true)
  local provider=req.provider
  local url=type(req.url)=='string' and req.url or ''
  if not shortcut or (provider~='gog' and provider~='epic') then return {error='Invalid store shortcut'} end
  local valid=provider=='gog' and url:match('^https://www%.gog%.com/en/game/[%w_%-]+$')
    or provider=='epic' and url:match('^https://store%.epicgames%.com/p/[%w_/%-]+$')
  if not valid then return {error='Invalid store URL'} end
  local data=M.get();if data.error then return {error=data.error} end
  local id=key(shortcut);local record=data.links[id] or {name='',overrides={}}
  record.store_provider=provider;record.store_url=url;data.links[id]=record
  local ok,err=save(data);if not ok then return {error=tostring(err)} end
  return {ok=true,store_url=url}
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
  local p=require('Storage').path('config', 'igdb-credentials.txt')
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
  local id,secret=credentials();if not id then return nil,nil,'Set Twitch and IGDB credentials in millennium/config/PhalkLibrary/config/igdb-credentials.txt.' end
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
-- Only confirmed award winners with dated ceremonies are included.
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
require('phalk_config').initializeStorage()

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
  local path = require('Storage').path('temp','artwork-' .. token .. '.tmp')
  local output = require('phalk_process').capture('diagnostic','artwork')
  args[#args+1] = '--output'
  args[#args+1] = path
  local handle, err = require('phalk_process').spawn(executable, args, output)
  if not handle then
    os.remove(output)
    log('Artwork process: '..tostring(err))
    return '{}'
  end
  artworkJobs[token] = {handle=handle,path=path,file=file,output=output}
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
  local path = require('Storage').path('temp','sgdb-' .. os.time() .. '-' .. artworkSequence .. '.tmp')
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

-- Artwork may use SGDB's first autocomplete result when there is no exact
-- title. This permissive path is intentionally separate from Steam linking.
local function steamGridResolveArtworkGame(name)
  local normalized = steamGridNormalize(name)
  if normalized == '' then return nil, nil, true end
  local cacheKey = normalized .. ':artwork-first'
  local cached = steamGridGameCache[cacheKey]
  if cached and os.time() - cached.at < 7 * 86400 then return cached.id end
  local result = steamGridRequest('GET', 'https://www.steamgriddb.com/api/public/search/autocomplete?term=' ..
    require('phalk_config').encode(name))
  if not result or result.success ~= true or type(result.data) ~= 'table' then return nil, nil, true end
  local first, exact
  for _, game in ipairs(result.data) do
    local id = type(game) == 'table' and tonumber(game.id)
    if id and id > 0 and id % 1 == 0 then
      if not first then first = id end
      if steamGridNormalize(game.name) == normalized then exact = id; break end
    end
  end
  local selected = exact or first
  if selected then steamGridGameCache[cacheKey] = {id=selected, at=os.time()} end
  return selected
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
  local gameId = steamGridResolveArtworkGame(name)
  if not gameId and request.unlinked == true then
    local title, year = name:match('^(.-)%s*%((%d%d%d%d)%)%s*$')
    if title and #title >= 2 then
      gameId = steamGridResolveArtworkGame(title)
      if not gameId then return '{}' end
    end
  end
  if not gameId and name ~= steamGridNormalize(name) then
    gameId = steamGridResolveArtworkGame(steamGridNormalize(name))
  end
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
  if job.output then os.remove(job.output) end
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

function CancelSteamArtwork(token)
  local job=artworkJobs[tostring(token or '')]
  if not job then return '{}' end
  require('phalk_process').abort(job.handle)
  os.remove(job.path)
  os.remove(job.output)
  artworkJobs[tostring(token or '')]=nil
  return '{}'
end

local function shortcutStores(account,mode)
  if not require('phalk_config').validAccount(account) then return '{}' end
  local path=fs.join(millennium.steam_path(),'userdata',account,'config','shortcuts.vdf')
  local providers,icons={},{}
  for _,game in ipairs(require('shortcuts').parse(path) or {}) do
    local exe=(game.exe or ''):lower():gsub('"',''):gsub('/','\\')
    local args=(game.launch_options or ''):lower()
    if game.appid>=2147483648 and exe:match('\\conhost%.exe$') and args:match('^%s*%-%-headless%s') and args:match('%slaunch%s') then
      local provider=args:match('[/\\](%a+)%-launch%.ps1"')
      local icon=(game.icon or ""):lower():gsub('"',''):gsub("/","\\"):gsub(",%s*0$","")
      if (provider=="gog" or provider=="epic") and (icon=="" or icon==exe) then icons[string.format("%.0f",game.appid)]=provider end
      if provider=='gog' or provider=='epic' then providers[string.format('%.0f',game.appid)]=provider end
    end
  end
  if mode=="icons" then return json.encode(icons) end
  if mode=="providers" then return json.encode(providers) end
  return json.encode({icons=icons,providers=providers})
end

function GetStoreShortcutIcons(account) return shortcutStores(account,"icons") end
function GetStoreShortcutProviders(account) return shortcutStores(account,"providers") end
function GetStoreShortcutState(account) return shortcutStores(account) end

function GetStoreShortcutStoreURL(payload)
  local ok,request=pcall(json.decode,payload or '')
  if not ok or type(request)~='table' or not require('phalk_config').validAccount(request.account) then return '{}' end
  local appid=tonumber(request.appid)
  if not appid or appid~=math.floor(appid) or appid<2147483648 or appid>=4294967296 then return '{}' end
  local provider,appName
  for _,game in ipairs(require('shortcuts').parse(fs.join(millennium.steam_path(),'userdata',request.account,'config','shortcuts.vdf')) or {}) do
    if game.appid==appid then
      local args=game.launch_options or ''
      provider=args:lower():match('[/\\](%a+)%-launch%.ps1"')
      appName=args:match('%f[%a]launch%s+"([^"]+)"') or args:match('%f[%a]launch%s+([%w%._%-]+)')
      break
    end
  end
  if (provider~='gog' and provider~='epic') or not appName then return '{}' end
  local key=string.format('%.0f',appid)
  local record=require('links').library().links[key]
  if record and record.store_provider==provider and type(record.store_url)=='string' then
    return json.encode({provider=provider,url=record.store_url})
  end
  local method=provider=='gog' and GOGRPC or EpicGamesRPC
  if type(method)~='function' then return json.encode({provider=provider}) end
  local called,raw=pcall(method,json.encode({action='store-url',account=request.account,app_name=appName}))
  if not called or type(raw)~='string' then return json.encode({provider=provider}) end
  local parsed,result=pcall(json.decode,raw)
  if not parsed or type(result)~='table' then return json.encode({provider=provider}) end
  if type(result.store_url)=='string' then
    local saved=require('links').set_store_url({appid=appid,provider=provider,url=result.store_url})
    if saved.ok then return json.encode({provider=provider,url=result.store_url}) end
  end
  return json.encode({provider=provider,pending=result.pending==true})
end

function SetStoreShortcutURL(payload)
  local ok,request=pcall(json.decode,payload or '')
  if not ok or type(request)~='table' then return json.encode({error='Invalid store URL request.'}) end
  return json.encode(require('links').set_store_url(request))
end

function GetStoreShortcutIconPaths()
  local root = fs.join(millennium.steam_path(), 'millennium', 'plugins', 'PhalkNonSteamLibrary', 'backend', 'assets')
  local paths = {
    epic = fs.join(root, 'epic-games.png'),
    gog = fs.join(root, 'gog.png')
  }
  for provider, path in pairs(paths) do
    if not fs.is_file(path) then paths[provider] = nil end
  end
  return json.encode(paths)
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

function GetUpgradeState()
  local state, err = require('Upgrade').readState()
  if not state then
    return json.encode({ok=false,error=tostring(err)})
  end

  return json.encode({
    ok=true,
    backendComplete=state.backendComplete,
    frontendComplete=state.frontendComplete
  })
end

function CompleteUpgradeFrontend()
  local ok, err = require('Upgrade').completeFrontend()
  return json.encode({ok=ok==true,error=err})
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
local frontendCacheScopes = {
  achievements = 'account',
  definitions = 'account',
  activity = 'account',
  igdb = 'global',
  metadata = 'account',
  library = 'account'
}

local function frontendCacheRequest(payload)
  if type(payload)~='string' or #payload>8*1024*1024
      or not payload:match('^%s*{') then return nil end

  local ok,req=pcall(json.decode,payload)
  if not ok or type(req)~='table'
      or type(req.namespace)~='string' then return nil end

  local scope=frontendCacheScopes[req.namespace]
  if scope=='global' then
    if req.account~='global' then return nil end
  elseif scope=='account' then
    if not require('Storage').validAccount(req.account) then return nil end
  else
    return nil
  end

  return req
end

function ClearFrontendCache(payload)
  local req = frontendCacheRequest(payload)
  if not req then
    return json.encode({error='Invalid cache request'})
  end
  local cleared, err = require('Storage').clearFrontendCache(
    req.account, req.namespace
  )
  return json.encode({ok = cleared == true, error = err})
end

local function libraryShortcutIndex(account)
  local path = fs.join(millennium.steam_path(), 'userdata', account, 'config', 'shortcuts.vdf')
  local index = {epic={}, gog={}}
  for _, game in ipairs(require('shortcuts').parse(path) or {}) do
    local exe = (game.exe or ''):lower():gsub('"',''):gsub('/','\\')
    local provider, name = require('phalk_config').storeShortcut(game)
    if game.appid >= 2147483648 and exe:match('\\conhost%.exe$') and provider then
      index[provider][name] = game.appid
    end
  end
  return index
end

function GetFrontendCache(payload)
  local req=frontendCacheRequest(payload)
  if not req then
    return json.encode({error='Invalid cache request'})
  end

  local entries,err=require('Storage').readFrontendCache(
    req.account,req.namespace
  )
  if not entries then return json.encode({error=err}) end
  local result = {ok=true,entries=entries}
  if req.namespace == 'library' then
    local ok, index = pcall(libraryShortcutIndex, req.account)
    if ok then result.shortcuts = index end
  end
  return json.encode(result)
end

function UpdateFrontendCache(payload)
  local req=frontendCacheRequest(payload)
  if not req or type(req.changes)~='table' then
    return json.encode({error='Invalid cache update'})
  end

  local ok,err=require('Storage').updateFrontendCache(
    req.account,req.namespace,req.changes
  )
  if not ok then return json.encode({error=err}) end
  return json.encode({ok=true})
end

local function userDocumentRequest(payload)
  if type(payload)~='string' or #payload>1024*1024 then return nil end
  local ok,req=pcall(json.decode,payload)
  if not ok or type(req)~='table' then return nil end
  if not require('Storage').validAccount(req.account) then return nil end
  if req.category~='activity-posts' and req.category~='manual-achievements'
      and req.category~='preferences' then return nil end
  return req
end

function GetUserDocument(payload)
  local req=userDocumentRequest(payload)
  if not req then return json.encode({error='Invalid storage request'}) end
  local entries,err=require('Storage').readUserDocument(req.account,req.category)
  if not entries then return json.encode({error=err}) end
  return json.encode({ok=true,entries=entries})
end

local function saveManualAchievementEntry(req)
  local storage=require('Storage')
  local row=req.value
  if req.action=='unlock' then
    local entries,err=storage.readUserDocument(req.account,req.category)
    if not entries then return json.encode({error=err}) end
    row=entries[req.key]
    if type(row)~='table' or row.manualOptIn~=true
        or row.source~=req.source or row.key~=req.sourceKey
        or type(row.unlocks)~='table' then
      return json.encode({error='Manual achievement source changed'})
    end
    if type(req.achievementId)~='string' or #req.achievementId>512
        or not req.achievementId:match('%S') or type(req.unlocked)~='boolean' then
      return json.encode({error='Invalid achievement operation'})
    end
    if req.unlocked then
      if type(req.time)~='number' or req.time~=math.floor(req.time)
          or req.time<0 or req.time>253402300799 then
        return json.encode({error='Invalid achievement timestamp'})
      end
      row.unlocks[req.achievementId]=req.time
    else
      row.unlocks[req.achievementId]=nil
    end
  elseif req.action~='set' or type(row)~='table' then
    return json.encode({error='Invalid manual achievement operation'})
  end
  if row.source~='local-template' and row.source~='ra-template' and row.source~='steam-template' then
    return json.encode({error='Invalid achievement source'})
  end
  if type(row.manualOptIn)~='boolean' or type(row.unlocks)~='table' then
    return json.encode({error='Invalid manual achievement progress'})
  end
  if type(row.key)~='string' or #row.key>512 or not row.key:match('%S') then
    return json.encode({error='Invalid achievement source key'})
  end
  local steamApp=row.steamApp or 0
  if type(steamApp)~='number' or steamApp<0 or steamApp>=2147483648
      or steamApp~=math.floor(steamApp) then
    return json.encode({error='Invalid linked Steam AppID'})
  end
  if req.action=='set' then
    local entries,err=storage.readUserDocument(req.account,req.category)
    if not entries then return json.encode({error=err}) end
    local previous=entries[req.key]
    if previous~=nil then
      if type(previous)~='table' or type(previous.unlocks)~='table' then
        return json.encode({error='Invalid stored achievement progress'})
      end
      if previous.source==row.source and previous.key==row.key
          and (previous.steamApp or 0)==steamApp then
        row.unlocks=previous.unlocks
      else
        row.unlocks={}
      end
    end
  end
  local unlocks,count={},0
  for key,time in pairs(row.unlocks) do
    count=count+1
    if count>10000 or type(key)~='string' or #key>512 or not key:match('%S')
        or type(time)~='number' or time~=math.floor(time)
        or time<0 or time>253402300799 then
      return json.encode({error='Invalid achievement unlock'})
    end
    unlocks[key]=time
  end
  local value={
    source=row.source,
    key=row.key,
    steamApp=steamApp,
    manualOptIn=row.manualOptIn,
    unlocks=unlocks
  }
  local ok,err=storage.writeUserEntry(req.account,req.category,req.key,value)
  if not ok then return json.encode({error=err}) end
  return json.encode({ok=true,value=value})
end

local function savePreferenceEntry(req)
  if req.action~='set' or type(req.key)~='string'
      or type(req.value)~='boolean' then
    return json.encode({error='Invalid preference'})
  end

  local key=req.key
  if key~='autoLink' and key~='achievementToasts' then
    local prefix,digits=key:match('^(%a+)%.(%d+)$')
    local id=digits and tonumber(digits)
    -- Invisible applies to shortcuts only; a primary version can also be a Steam game.
    local minimum=(prefix=='invisible' and 2147483648)
        or ((prefix=='primary' or prefix=='grouped') and 1)
    if not id or not minimum or tostring(id)~=digits
        or id<minimum or id>4294967295 then
      return json.encode({error='Invalid preference key'})
    end
  end

  local value=req.value
  local ok,err=require('Storage').writeUserEntry(
    req.account,'preferences',key,value
  )
  if not ok then return json.encode({error=err}) end
  return json.encode({ok=true,value=value})
end

function SetUserDocumentEntry(payload)
  local req=userDocumentRequest(payload)
  if not req then return json.encode({error='Invalid storage request'}) end
  if req.category=='preferences' then
    return savePreferenceEntry(req)
  end
  local id=type(req.key)=='string' and tonumber(req.key)
  if not id or not req.key:match('^%d+$') or tostring(id)~=req.key
      or id<1 or id>4294967295 then
    return json.encode({error='Invalid AppID'})
  end
  if req.category=='manual-achievements' then
    return saveManualAchievementEntry(req)
  end
  if id<2147483648 then
    return json.encode({error='Invalid shortcut ID'})
  end
  local storage=require('Storage')
  local entries,readError=storage.readUserDocument(req.account,req.category)
  if not entries then return json.encode({error=readError}) end
  local previous=entries[req.key] or {}
  if type(previous)~='table' then
    return json.encode({error='Invalid stored activity'})
  end
  local posts={}
  if req.action=='add' then
    if type(req.post)~='table' then
      return json.encode({error='Invalid activity post'})
    end
    posts[1]=req.post
    for _,post in ipairs(previous) do
      if post.id~=req.post.id then posts[#posts+1]=post end
    end
  elseif req.action=='remove' then
    if type(req.postId)~='string' or #req.postId>128
        or not req.postId:match('^[%w_%-]+$') then
      return json.encode({error='Invalid activity post ID'})
    end
    for _,post in ipairs(previous) do
      if post.id~=req.postId then posts[#posts+1]=post end
    end
  else
    return json.encode({error='Invalid activity operation'})
  end
  if type(posts)~='table' or #posts>1000 then
    return json.encode({error='Invalid activity posts'})
  end
  local clean,seen={},{}
  for key in pairs(posts) do
    if type(key)~='number' or key<1 or key>#posts or key~=math.floor(key) then
      return json.encode({error='Invalid activity list'})
    end
  end
  for _,post in ipairs(posts) do
    if type(post)~='table'
        or type(post.id)~='string' or #post.id>128
        or not post.id:match('^[%w_%-]+$') or seen[post.id]
        or type(post.time)~='number' or post.time<1
        or post.time~=math.floor(post.time) or post.time>os.time()+300
        or type(post.text)~='string' or #post.text>16384
        or not post.text:match('%S') then
      return json.encode({error='Invalid activity post'})
    end
    seen[post.id]=true
    clean[#clean+1]={id=post.id,time=post.time,text=post.text}
  end
  local value
  if #clean>0 then value=clean end
  local ok,err=storage.writeUserEntry(req.account,req.category,req.key,value)
  if not ok then return json.encode({error=err}) end
  return json.encode({ok=true,posts=clean})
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
  // Game links are loaded exclusively from backend storage.
  const itemsOf=result=>Array.isArray(result?.items)?result.items:
    result?.items&&typeof result.items==='object'?Object.values(result.items):[];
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
  const achievementSourceMemory=new Map();
  let achievementSourceOwner='';
  function sourceMemory(){
    const user=currentSteamAccount();
    if(achievementSourceOwner!==user){
      achievementSourceMemory.clear();
      achievementSourceOwner=user;
    }
    return achievementSourceMemory;
  }
  function achievementCacheNamespace(key){
    const prefix=key.startsWith(rowPrefix)?rowPrefix:
      key.startsWith('PhalkLocalAchievements.definitions.v1.')?
        'PhalkLocalAchievements.definitions.v1.':null;
    if(!prefix)return null;
    const user=currentSteamAccount();
    if(!user||!key.startsWith(prefix+languageKey()+user+'.'))return false;
    return prefix===rowPrefix?'achievements':'definitions';
  }
  function cacheRead(key){
    if(key.startsWith('PhalkLocalAchievements.sources.v2.')){
      const user=currentSteamAccount();
      if(!user||!key.startsWith('PhalkLocalAchievements.sources.v2.'+languageKey()+user+'.'))return null;
      return sourceMemory().get(key)||null;
    }
    if(key.startsWith('PhalkNonSteamLibrary.installSize.v3.')){
      loadFrontendCache('metadata');
      return readFrontendCache('metadata',key);
    }
    const namespace=achievementCacheNamespace(key);
    if(namespace===false)return null;
    if(namespace){
      loadFrontendCache(namespace);
      return readFrontendCache(namespace,key);
    }
    if(key.startsWith(igdbPrefix)){
      loadFrontendCache('igdb');
      return readFrontendCache('igdb',key);
    }
    return null;
  }
  function createLibraryCache(provider,accountId,onReady){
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
      const expectedOwner=owner,expectedRevision=revision;
      loadFrontendCache('library').then(state=>{
        if(stopped||!state?.loaded||!frontendCacheActive(state)||
            owner!==expectedOwner||owner!==accountId()||revision!==expectedRevision)return;
        const saved=readFrontendCache('library',key());
        const validPaths=saved?.paths&&typeof saved.paths==='object'&&
          !(Array.isArray(saved.paths)&&saved.paths.length)&&
          Object.values(saved.paths).every(path=>typeof path==='string'&&path);
        if(validPaths){
          paths.clear();titles.clear();
          for(const [name,path] of Object.entries(saved.paths))paths.set(name,path);
          for(const [name,title] of Object.entries(saved.titles||{})){
            if(typeof title==='string'&&title)titles.set(name,title);
          }
          ready=true;
        }
        onReady?.();
        if(ready)publishLibraryData();
      });
      return true;
    }
    function persist(){
      if(!owner||owner!==accountId()||!ready)return;
      const value={paths:Object.fromEntries(paths),titles:Object.fromEntries(titles)};
      loadFrontendCache('library');
      if(writeFrontendCache('library',key(),value)){
        const state=frontendCache('library');
        if(state?.dirty.size)loadFrontendCache('library').then(flushFrontendCache);
      }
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
      const last=readFrontendCache('library','PhalkNonSteamLibrary.autoAddCheck.v1.'+provider+'.'+owner);
      const elapsed=Date.now()-last;
      return elapsed>=0&&elapsed<interval?interval-elapsed:0;
    }
    function markAutoAdd(){
      if(owner&&owner===accountId()){
        loadFrontendCache('library');
        writeFrontendCache('library','PhalkNonSteamLibrary.autoAddCheck.v1.'+provider+'.'+owner,Date.now());
      }
    }
    function hydrateSteam(appIds,refresh){
      let timer,attempts=0;
      let pending=appIds;
      function apply(){
        refresh(undefined,pending===appIds?undefined:pending);
        const store=window.appStore;
        if(++attempts>=60||!appIds.size)return;

        const missing=new Map();
        for(const [name,id] of pending){
          const app=store?.GetAppOverviewByAppID?.(id);
          if(!app?.local_per_client_data&&!app?.GetPerClientData?.('selected'))missing.set(name,id);
        }
        pending=!window.collectionStore||store?.m_bIsInitialized===false?appIds:missing;
        if(pending.size)timer=setTimeout(apply,250);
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
  const storeIconProviders=new Map(),storeShortcutUrls=new Map(),storeUrlLookups=new Map(),customShortcutIcons=new Set();
  let iconOwner, restoreIconObserver, providersOwner;
  function setStoreShortcutIcon(id,provider,url){
    id=Number(id)>>>0;
    if(provider)storeIconProviders.set(id,provider);
    else{
      storeIconProviders.delete(id);
      storeShortcutUrls.delete(id);
      customShortcutIcons.delete(id);
    }
    if(typeof url==='string'&&url.startsWith('https://')){
      const changed=storeShortcutUrls.get(id)!==url;storeShortcutUrls.set(id,url);
      if(changed){
        const client=typeof Millennium!=='undefined'?Millennium:window.Millennium||api?.Millennium;
        if(client?.callServerMethod)try{Promise.resolve(client.callServerMethod('PhalkNonSteamLibrary','SetStoreShortcutURL',{
          payload:JSON.stringify({appid:id,provider,url})
        })).catch(error=>log('Store URL cache',error));}catch(error){log('Store URL cache',error);}
        const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0);
        if(app){publishOverview(app);window.collectionStore?.OnAppOverviewChange?.([app],[]);}
      }
    }
    syncShortcutLibraryLinks();
  }
  function storeShortcutIcon(app){
    const id=Number(app?.appid)>>>0;
    if(!isShortcutApp(app)||app.icon_hash||customShortcutIcons.has(id)||iconOwner!==currentSteamAccount())return;
    return storeIconUrls[storeIconProviders.get(id)];
  }
  function loadStoreShortcutIcons(){
    const user=currentSteamAccount();
    if(!user||user===iconOwner||typeof window.appStore?.GetIconURLForApp!=='function')return;
    if(iconOwner!==undefined)customShortcutIcons.clear();
    iconOwner=user;
    storeIconProviders.clear();
    storeShortcutUrls.clear();
    storeUrlLookups.clear();
    Promise.all([
      rpc('GetStoreShortcutState',{account:user}),
      rpc('GetStoreShortcutIconPaths')
    ]).then(([{icons={},providers={}},paths])=>{
      if(stopped||user!==iconOwner||user!==currentSteamAccount())return;
      const changed=[];
      const store=window.appStore;
      for(const [key,provider] of Object.entries(providers||{}))if(provider==='gog'||provider==='epic')storeIconProviders.set(Number(key)>>>0,provider);
      providersOwner=user;
      for(const [key,provider] of Object.entries(icons)){
        const id=Number(key)>>>0;
        if(!storeIconUrls[provider]||customShortcutIcons.has(id)||!paths?.[provider])continue;
        if(!storeIconProviders.has(id))storeIconProviders.set(id,provider);
        const app=store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
        if(app)changed.push(publishOverview(app));
        try{
          const result=window.SteamClient?.Apps?.SetShortcutIcon?.(id,paths[provider]);
          Promise.resolve(result).catch(error=>{customShortcutIcons.delete(id);log('Store icon persistence',error);});
        }catch(error){customShortcutIcons.delete(id);log('Store icon persistence',error);}
      }
      if(changed.length)window.collectionStore?.OnAppOverviewChange?.(changed,[]);
      if(typeof document!=="undefined")syncShortcutLibraryLinks();
      syncDuplicateGroups();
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
    if(key.startsWith('PhalkLocalAchievements.sources.v2.')){
      const user=currentSteamAccount();
      if(!user||!key.startsWith('PhalkLocalAchievements.sources.v2.'+languageKey()+user+'.'))return false;
      const memory=sourceMemory();
      memory.delete(key);
      memory.set(key,value);
      while(memory.size>32)memory.delete(memory.keys().next().value);
      return true;
    }
    if(key.startsWith('PhalkNonSteamLibrary.installSize.v3.')){
      loadFrontendCache('metadata');
      return writeFrontendCache('metadata',key,value);
    }
    const namespace=achievementCacheNamespace(key);
    if(namespace===false)return false;
    if(namespace){
      loadFrontendCache(namespace);
      return writeFrontendCache(namespace,key,value);
    }
    if(key.startsWith(igdbPrefix)){
      loadFrontendCache('igdb');
      return writeFrontendCache('igdb',key,value);
    }
    return false;
  }
  async function searchIgdb(term){
    await loadFrontendCache('igdb');
    if(stopped)return {error:'Superseded request'};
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
  // Official icon mappings use the account definitions cache.
  let selectedScan;
  const releaseTime=value=>Date.parse(/^\d{4}-\d{2}-\d{2}$/.test(value||'')?value+'T12:00:00':value||'');
  let runningTimer, toastStore;
  const runningSessions=new Map();
  // @CLOUD_SAVES@
  const rows = new Map(), clients = new Set(), subscriptions = new Map(), pinned = new Map();
  let steamLinks={};
  const metadata=new Map(), metadataOriginal=new Map(), metadataRetry=new Map();
  let activityDispose,publishNativeActivity,resetNativeActivity;
  const log = (...args) => console.info('[PhalkLocalAchievements]', ...args);
  // Keep the same queue across desktop/Big Picture transitions and plugin reloads.
  const backendQueue=window.__PhalkGameMusicBackendQueue ||= {tail:Promise.resolve()};
  const disconnectedMessage='Phalk backend disconnected. Restart Steam to reconnect.';
  function callBackend(client,method,args,stillRelevant){
    const run=async()=>{
      if(stopped||stillRelevant&&!stillRelevant())throw Error('Superseded request');
      if(backendQueue.retryAfter>Date.now())throw Error(disconnectedMessage);
      client=client||window.Millennium||window.MILLENNIUM_API?.Millennium;
      if(!client?.callServerMethod)throw Error('Millennium backend is starting.');
      // Launcher downloads have their own five-minute HTTP timeout.
      const storeRequest=method==='EpicGamesRPC'||method==='GOGRPC';
      let timeoutMs=60000;
      if(method==='ScanLocal')timeoutMs=15000;
      if(storeRequest&&/"action":"(start|status|poll)"/.test(args?.payload||''))timeoutMs=330000;
      let timer;
      try{
        const timeout=new Promise((_,reject)=>{
          timer=setTimeout(()=>{
            log('Backend timeout',method,timeoutMs,'ms');
            reject(Error('Backend timeout: '+method));
          },timeoutMs);
        });
        const result=await Promise.race([client.callServerMethod(pluginName,method,args),timeout]);
        backendQueue.retryAfter=0;
        return result;
      }catch(error){
        if(!/child disconnected|failed to send RPC to child/i.test(String(error)))throw error;
        backendQueue.retryAfter=Date.now()+5000;
        log('Backend disconnected',method,error);
        throw Error(disconnectedMessage);
      }finally{
        clearTimeout(timer);
      }
    };
    const pending=backendQueue.pending ||= [];
    const priority=method==='GetStoreShortcutState'||method==='GetStoreShortcutIconPaths'||
      (method==='ScanLocal'&&args?.payload?.includes('"running":true'))||
      method==='GetGameTime'||method==='GetUserDocument'||
      (method==='GetFrontendCache'&&/\"namespace\":\"(library|activity|achievements|definitions)\"/.test(args?.payload||''))||
      (['EpicGamesRPC','GOGRPC'].includes(method)&&args?.payload?.includes('"action":"installed"'));
    return new Promise((resolve,reject)=>{
      const item={run,resolve,reject,priority};
      const next=priority?pending.findIndex(entry=>!entry.priority):-1;
      if(next<0)pending.push(item);
      else pending.splice(next,0,item);
      if(backendQueue.draining)return;
      backendQueue.draining=true;
      backendQueue.tail=backendQueue.tail.then(async()=>{
        while(pending.length){
          const entry=pending.shift();
          try{entry.resolve(await entry.run());}
          catch(error){entry.reject(error);}
        }
        backendQueue.draining=false;
      });
    });
  }
  const rpc = (method, args = {}, priority = false, steamGridTimeout = 45000, shouldCancel = () => false) => {
    if(['ScanLocal','DiscoverAchievementSources','SteamGameDetails','GetSteamAchievementSchema'].includes(method)){
      if(!installLanguage)return languageReady.then(()=>rpc(method,args,priority,steamGridTimeout,shouldCancel));
      args=args.payload?{payload:JSON.stringify({...JSON.parse(args.payload),language:installLanguage})}:{...args,language:installLanguage};
    }
    const api = typeof Millennium !== 'undefined' ? Millennium : (window.Millennium || window.MILLENNIUM_API?.Millennium);
    const request=callBackend(api,method,args,()=>!shouldCancel());
    return request.then(value => {
      if (value && typeof value === 'object' && 'returnValue' in value) value = value.returnValue;
      if (typeof value === 'string') { try { value = JSON.parse(value); if (typeof value === 'string') value = JSON.parse(value); } catch {} }
      if(method==='GetSteamGridDBSteamAppId'||method==='GetSteamGridDBArtwork'){
        if(value?.pending&&value?.requestToken)return pollSteamGridDB(value.requestToken,steamGridTimeout,shouldCancel);
      }
      return value;
    });
  };

  const frontendCaches=new Map();
  const frontendCachePolicies={
    achievements:{account:true,days:30,count:2048,limit:8*1024*1024},
    definitions:{account:true,days:30,count:1024,limit:8*1024*1024},
    activity:{account:true,days:30,count:1024,limit:2*1024*1024},
    igdb:{account:false,days:30,count:1024,limit:8*1024*1024},
    metadata:{account:true,days:30,count:1024,limit:2*1024*1024},
    library:{account:true,days:7,count:32,limit:4*1024*1024}
  };

  let frontendCacheCleaning=false;
  function frontendCache(namespace){
    const policy=frontendCachePolicies[namespace];
    if(!policy||stopped||frontendCacheCleaning)return;
    const account=policy.account?currentSteamAccount():'global';
    if(!account)return;
    for(const [id,state] of frontendCaches){
      if(state.policy.account&&state.account!==currentSteamAccount())
        frontendCaches.delete(id);
    }
    const id=account+':'+namespace;
    if(!frontendCaches.has(id)){
      frontendCaches.set(id,{
        id,account,namespace,policy,
        entries:new Map(),dirty:new Map(),
        loaded:false,retryAfter:0
      });
    }
    return frontendCaches.get(id);
  }

  function frontendCacheActive(state){
    return !stopped&&!frontendCacheCleaning&&frontendCaches.get(state.id)===state&&
      (!state.policy.account||state.account===currentSteamAccount());
  }

  function trimFrontendCache(state){
    let bytes=0;
    const ordered=[...state.entries].sort((a,b)=>b[1].at-a[1].at);
    for(let i=0;i<ordered.length;i++){
      const [key,entry]=ordered[i];
      const size=JSON.stringify([key,entry]).length*4;
      if(i>=state.policy.count||bytes+size>state.policy.limit){
        state.entries.delete(key);
        state.dirty.delete(key);
      }else bytes+=size;
    }
  }

  function loadFrontendCache(namespace){
    const state=frontendCache(namespace);
    if(!state)return Promise.resolve();
    if(state.loaded)return Promise.resolve(state);
    if(state.loading)return state.loading;
    if(Date.now()<state.retryAfter)return Promise.resolve(state);

    state.loading=rpc('GetFrontendCache',{
      payload:JSON.stringify({
        account:state.account,namespace:state.namespace
      })
    }).then(result=>{
      if(!frontendCacheActive(state))return;
      if(!result?.ok)throw Error(result?.error||'Cache unavailable');
      for(const [key,entry] of Object.entries(result.entries||{})){
        if(!state.dirty.has(key)&&!state.entries.has(key)&&
            Number.isFinite(entry?.at)&&entry.value!==undefined)
          state.entries.set(key,entry);
      }
      if(namespace==='library')state.shortcuts=result.shortcuts;
      trimFrontendCache(state);
      state.loaded=true;
      state.retryAfter=0;
      return state;
    }).catch(()=>{
      state.retryAfter=Date.now()+30000;
      return state;
    }).finally(()=>{state.loading=undefined;});

    return state.loading;
  }

  function readFrontendCache(namespace,key){
    const state=frontendCache(namespace);
    if(!state)return null;
    const entry=state.entries.get(key);
    if(!entry)return null;
    const age=Date.now()-entry.at*1000;
    if(age< -1000||age>=state.policy.days*86400000){
      state.entries.delete(key);
      return null;
    }
    return entry.value;
  }

  function writeFrontendCache(namespace,key,value){
    const state=frontendCache(namespace);
    if(!state||typeof key!=='string'||!key||key.length>1024)return false;
    let raw;
    try{raw=JSON.stringify(value);}catch{return false;}
    if(raw===undefined||raw.length>1024*1024)return false;

    const previous=readFrontendCache(namespace,key);
    if(previous!==null&&JSON.stringify(previous)===raw)return true;

    const snapshot=JSON.parse(raw);
    state.entries.delete(key);
    state.entries.set(key,{at:Math.floor(Date.now()/1000),value:snapshot});
    state.dirty.set(key,{value:snapshot});

    trimFrontendCache(state);

    return true;
  }

  function removeFrontendCache(namespace,key){
    const state=frontendCache(namespace);
    if(!state)return;
    state.entries.delete(key);
    state.dirty.set(key,{remove:true});
  }

  async function flushFrontendCache(state){
    if(!frontendCacheActive(state)||state.flushing||state.loading||
        !state.dirty.size||Date.now()<state.retryAfter)return;

    if(!state.loaded){
      await loadFrontendCache(state.namespace);
      if(!frontendCacheActive(state)||!state.loaded||state.flushing)return;
    }

    state.flushing=true;
    const batch=new Map();
    let bytes=0;
    for(const [key,change] of state.dirty){
      const size=JSON.stringify([key,change]).length*4;
      if(batch.size>=256||bytes+size>6*1024*1024)break;
      batch.set(key,change);
      bytes+=size;
    }

    try{
      const result=await rpc('UpdateFrontendCache',{
        payload:JSON.stringify({
          account:state.account,namespace:state.namespace,
          changes:Object.fromEntries(batch)
        })
      });
      if(!result?.ok)throw Error(result?.error||'Cache write failed');
      for(const [key,change] of batch){
        if(state.dirty.get(key)===change)state.dirty.delete(key);
      }
    }catch{
      state.retryAfter=Date.now()+30000;
    }finally{
      state.flushing=false;
    }
  }

  function maintainFrontendCaches(){
    for(const [id,state] of frontendCaches){
      if(!frontendCacheActive(state)){
        frontendCaches.delete(id);
        continue;
      }
      if(state.dirty.size)flushFrontendCache(state);
    }
  }

  async function pollSteamGridDB(token,timeoutMs=45000,shouldCancel=()=>false){
    const deadline=Date.now()+timeoutMs;
    let completed=false;
    try{
      while(!stopped&&!shouldCancel()&&Date.now()<deadline){
        await new Promise(resolve=>setTimeout(resolve,250));
        if(stopped)break;
        const result=await rpc('PollSteamGridDB',{token});
        if(!result?.pending){
          completed=true;
          return result;
        }
      }
      return shouldCancel()?{cancelled:true}:{error:'SteamGridDB request timed out.'};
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
    // Steam stores JPG slots in bits 0\u20133 and PNG slots in bits 4\u20137.
    const flags = Number(overview?.custom_images_found);
    return (flags | (flags >>> 4)) & 15;
  }

  let restoreShortcutLogo;
  const logoPositions=new Map();
  const pendingLogoPositions=new Map();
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
    // Steam remains the source of native logo positioning.
    function remember(details){
      const position=details?.libraryAssets?.logoPosition;
      const valid=position&&['UpperLeft','UpperCenter','CenterCenter','BottomLeft','BottomCenter'].includes(position.pinnedPosition)&&
        [position.nWidthPct,position.nHeightPct].every(value=>value>0&&value<=100);
      const result=valid?{...position}:undefined;
      if(result)logoPositions.set(native,result);
      else logoPositions.delete(native);
      return result;
    }
    const details=store.GetAppDetails?.(native);
    if(details)return remember(details);
    if(logoPositions.has(native))return logoPositions.get(native);
    if(viewedApp()===id&&store.RequestAppDetails&&!pendingLogoPositions.has(native)){
      const request=Promise.resolve(store.RequestAppDetails(native)).then(data=>{
        if(!stopped&&remember(data)&&Number(linked(id)?.steam_appid)===native)
          refreshFocusedLogo(id);
      }).catch(error=>log('Steam logo position',error)).finally(()=>pendingLogoPositions.delete(native));
      pendingLogoPositions.set(native,request);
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
      if (isShortcutApp(overview) && images?.rgLogoImages?.length &&
          (customArtworkMask(overview) & 4)) {
        const position=linkedLogoPosition(store,overview);
        if(!store.GetCustomLogoPosition?.(overview))return {...images,logoPosition:position};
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
  let classifiedLibrary, groupQueue=Promise.resolve();
  const versionCounts=new Map();

  function classifyLibraryShortcuts(apps) {
    installShortcutLogoPosition();
    preserveShortcutMethod(window.appStore,'GetIconURLForApp',(_self,args)=>args[0],storeShortcutIcon);
    observeShortcutIcons();
    loadStoreShortcutIcons();
    if (!apps?.values||apps===classifiedLibrary) return;
    classifiedLibrary=apps;
    for (const app of apps.values()) {
      if (isShortcutApp(app)) installShortcutClassification(app);
    }
  }
  // @HOME_PLAYTIME@
  function acceptLinks(value){if(!value||typeof value!=='object')return;let changed=false;for(const id of new Set([...Object.keys(steamLinks),...Object.keys(value)])){if(JSON.stringify(steamLinks[id])!==JSON.stringify(value[id])){changed=true;restoreMetadata(Number(id));metadata.delete(Number(id));metadataRetry.delete(Number(id));}}steamLinks=value;for(const [id,row] of rows){if(row.source==='ra-template'&&(row.steamApp||0)!==officialApp(id))unpublishManualRow(id);}/* Links are persisted exclusively by the backend. */refreshOfficialIcons();if(linksReady){syncSelectedController(viewedApp());}if(changed)refreshFriendsGameplayInfo();const id=Number(viewedApp())>>>0;if(linksReady&&changed&&id>=0x80000000&&linked(id)?.steam_appid){scanDue.delete(String(id));scan(true);}}
  async function loadLinks(){const state=await rpc('GetSteamLinks');if(state?.error)throw Error(state.error);acceptLinks(state?.links);return steamLinks;}
  function publishLibraryData(){publishNativeActivity?.(viewedApp());}
  function mediaKey(link){return igdbPrefix+'media.native.'+encodeURIComponent(String(link.igdb_id||matchName(link.overrides?.name||link.name)));}
  function getMedia(id){
    const link=linked(id);
    if(!link||link.steam_appid)return [];
    if(Array.isArray(link.media)&&link.media.length)return link.media;
    const key=mediaKey(link);
    if(!gallery.has(key)){
      const cached=cacheRead(key);
      if(cached)gallery.set(key,cached);
    }
    return gallery.get(key)?.value||[];
  }
  async function fetchMedia(id,link){
    if(!link||link.steam_appid)return;
    const key=mediaKey(link);
    await loadFrontendCache('igdb');
    const current=linked(id);
    if(stopped||!current||current.steam_appid||mediaKey(current)!==key)return;
    const old=gallery.get(key)||cacheRead(key);
    if(old&&!gallery.has(key)){
      gallery.set(key,old);
      publishLibraryData();
      retryCommunityData(id);
    }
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
  const libraryCommunityLinkTypes=new Set(['SteamWorkshopPage','CommunityMarketApp','GameHub','GameHubDiscussions','GameHubGuides','HelpAppPage','CommunityFriendsThatPlay']);
  let installedLibraryUrlStore,restoreLibraryUrls,libraryLinkObserver,libraryLinkTimer;
  const hiddenLibraryLinks=new Map();
  const hiddenLibraryBars=new Map();
  const libraryLinkLabels={
    store:['#AppDetails_Links_Store','Store Page','Página da loja'],dlc:['#AppDetails_Links_DLC','DLC'],
    community:['#AppDetails_Links_Community','Community Hub','Central da Comunidade'],
    points:['#AppDetails_Links_PointsShop','Points Shop','Loja de pontos'],
    discussions:['#AppDetails_Link_Discussions','Discussions','Discussões'],
    guides:['#AppDetails_Link_Guides','Guides','Guias'],workshop:['#AppDetails_Link_Workshop','Workshop'],
    market:['#AppDetails_Link_Market','Market','Mercado'],support:['#AppDetails_Link_Support','Support','Suporte']
  };
  const dirtyLinkBars=new Set();
  const linkBarGames=new WeakMap();
  function markLinkLayout(slot){
    const bar=slot.closest?.('.dK5e9X-GnA8-');
    if(bar)dirtyLinkBars.add(bar);
  }
  function recalculateLinkBars(){
    for(const bar of dirtyLinkBars){
      if(!bar.isConnected)continue;
      const key=Object.keys(bar).find(name=>name.startsWith('__reactFiber'));
      for(let fiber=bar[key],depth=0;fiber&&depth<16;fiber=fiber.return,depth++){
        const panel=fiber.stateNode;
        if(typeof panel?.CalculateLinkPositions!=='function')continue;
        try{panel.CalculateLinkPositions();}
        catch(error){log('Library link layout',error);}
        break;
      }
    }
    dirtyLinkBars.clear();
  }
  function restoreLibrarySlot(node){
    const saved=hiddenLibraryLinks.get(node);
    if(!saved)return;
    Object.assign(saved.slot.style,saved.style);
    markLinkLayout(saved.slot);
    hiddenLibraryLinks.delete(node);
  }
  function restoreHiddenLibraryLinks(){
    libraryLinkObserver?.disconnect();libraryLinkObserver=undefined;
    if(typeof clearInterval==='function')clearInterval(libraryLinkTimer);libraryLinkTimer=undefined;
    for(const node of hiddenLibraryLinks.keys())restoreLibrarySlot(node);
    hiddenLibraryLinks.clear();
    recalculateLinkBars();
    for(const [node,visibility] of hiddenLibraryBars)if(node?.style)node.style.visibility=visibility;
    hiddenLibraryBars.clear();
  }
  function resolvedLibraryLink(kind,id){
    const urls=window.urlStore;if(!urls)return;
    try{
      if(kind==='store')return urls.BuildStoreAppURL?.(id,'primarylinks');
      if(kind==='dlc')return urls.BuildStoreAppDlcURL?.(id,'primarylinks');
      if(kind==='points')return urls.BuildAppPointsShopURL?.(id);
      const link={community:'GameHub',discussions:'GameHubDiscussions',guides:'GameHubGuides',workshop:'SteamWorkshopPage',market:'CommunityMarketApp',support:'HelpAppPage'}[kind];
      return link?urls.ResolveURL?.(link,id):undefined;
    }catch(error){log('Resolve library link',kind,id,error);return undefined;}
  }
  function fetchFocusedStoreURL(id,provider){
    if(storeShortcutUrls.has(id)||!provider||stopped)return;
    const saved=linked(id)?.store_url;
    if(typeof saved==='string'&&saved.startsWith('https://')){storeShortcutUrls.set(id,saved);return;}
    const active=storeUrlLookups.get(id);
    if(active&&(active.promise||Date.now()<active.retryAt))return;
    const state={promise:undefined,retryAt:Date.now()+60000};storeUrlLookups.set(id,state);
    const account=currentSteamAccount(),client=typeof Millennium!=='undefined'?Millennium:window.Millennium||window.MILLENNIUM_API?.Millennium;
    state.promise=callBackend(client,'GetStoreShortcutStoreURL',{payload:JSON.stringify({account,appid:id})},()=>!stopped&&viewedApp()===id)
      .then(value=>{
        let result=value?.returnValue??value;
        if(typeof result==='string')try{result=JSON.parse(result);}catch{}
        return result;
      }).then(result=>{
        if(stopped||viewedApp()!==id)return;
        if(typeof result?.url==='string'&&result.url.startsWith('https://')){
          storeShortcutUrls.set(id,result.url);state.retryAt=Infinity;
          const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0);
          if(app){const next=publishOverview(app);window.collectionStore?.OnAppOverviewChange?.([next||app],[]);}
          syncShortcutLibraryLinks();
        }else state.retryAt=Date.now()+(result?.pending?1000:60000);
      }).catch(error=>{state.retryAt=Date.now()+60000;if(!/Superseded request/.test(String(error)))log('Focused store URL',id,error);})
      .finally(()=>{state.promise=undefined;});
  }
  function syncShortcutLibraryLinks(){
    if(stopped)return;
    const id=Number(viewedApp())>>>0,provider=storeIconProviders.get(id);
    const managed=id>=0x80000000&&(provider||!officialApp(id));
    if(id>=0x80000000&&(provider==='gog'||provider==='epic'))fetchFocusedStoreURL(id,provider);
    const docs=steamDataDocuments(true);
    const bars=[...docs].flatMap(doc=>[...(doc.querySelectorAll?.('.dK5e9X-GnA8-')||[])]);
    for(const bar of bars){
      if(linkBarGames.get(bar)!==id){
        linkBarGames.set(bar,id);
        dirtyLinkBars.add(bar);
      }
    }
    if(!managed){
      for(const node of hiddenLibraryLinks.keys())restoreLibrarySlot(node);
      recalculateLinkBars();
      hiddenLibraryLinks.clear();
      for(const [bar,visibility] of hiddenLibraryBars)bar.style.visibility=visibility;
      hiddenLibraryBars.clear();return;
    }
    const kindsByLabel=new Map();
    for(const [kind,keys] of Object.entries(libraryLinkLabels))for(const label of keys){
      let text=label;
      if(label.startsWith('#'))try{text=window.LocalizationManager?.LocalizeString?.(label,true)||label;}catch{}
      kindsByLabel.set(String(text).trim().replace(/\s+/g,' ').toLocaleLowerCase(),kind);
    }
    const selector='.BkYwzsc5k-w-,.M2eIHz4lBSM-';
    const nodes=[...docs].flatMap(doc=>[...(doc.querySelectorAll?.(selector)||[])]);
    const matches=nodes.map(node=>{
      const key=Object.keys(node).find(key=>key.startsWith('__reactFiber'));
      for(let fiber=node[key],depth=0;fiber&&depth<16;fiber=fiber.return,depth++){
        const props=fiber.memoizedProps;
        if(!props?.label||(!('url' in props)&&!props.link))continue;
        if(props.link)return {node,destination:window.urlStore.ResolveURL(props.link,id)};
        if(props.url)return {node,destination:props.url};
        return {node,destination:resolvedLibraryLink('store',id)};
      }
      const kind=kindsByLabel.get(String(node.textContent||'').trim().replace(/\s+/g,' ').toLocaleLowerCase());
      return {node,destination:resolvedLibraryLink(kind,id)};
    });
    for(const bar of bars)if(!hiddenLibraryBars.has(bar)){hiddenLibraryBars.set(bar,bar.style.visibility);bar.style.visibility='hidden';}
    for(const {node,destination} of matches){
      const slot=node.matches?.('.M2eIHz4lBSM-')?node:node.closest?.('.uvXRQ054wNo-')||node;
      if(hiddenLibraryLinks.get(node)?.slot!==slot)restoreLibrarySlot(node);
      if(typeof destination==='string'&&destination.trim()){
        restoreLibrarySlot(node);
      }else if(!hiddenLibraryLinks.has(node)){
        // Steam measures the first slot even when its link is unavailable.
        const changes=slot===node?{display:'none'}:{
          visibility:'hidden',width:'0px',paddingInline:'0px',marginInlineEnd:'0px',
          overflow:'hidden',whiteSpace:'nowrap',pointerEvents:'none'
        };
        const style={};
        for(const key of Object.keys(changes))style[key]=slot.style[key]||'';
        hiddenLibraryLinks.set(node,{slot,style});
        Object.assign(slot.style,changes);
        markLinkLayout(slot);
      }
    }
    for(const node of hiddenLibraryLinks.keys())if(!node.isConnected)restoreLibrarySlot(node);
    recalculateLinkBars();
    for(const bar of hiddenLibraryBars.keys())if(!bar.isConnected)hiddenLibraryBars.delete(bar);
    if(matches.length&&(!provider||!storeUrlLookups.get(id)?.promise||shortcutStoreUrl(id)))for(const [bar,visibility] of hiddenLibraryBars)if(bar?.isConnected){bar.style.visibility=visibility;hiddenLibraryBars.delete(bar);}
  }
  function watchShortcutLibraryLinks(){
    restoreHiddenLibraryLinks();syncShortcutLibraryLinks();
    
    if(typeof setInterval==='function')libraryLinkTimer=setInterval(syncShortcutLibraryLinks,750);
  }
  function shortcutStoreUrl(id){
    return storeShortcutUrls.get(Number(id)>>>0)||linked(id)?.store_url;
  }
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
      restoreHiddenLibraryLinks();
      installedLibraryUrlStore=undefined;restoreLibraryUrls=undefined;
    };
    try {
      hook('BuildStoreAppURL',original=>function(appid,source,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||source!=='primarylinks')return original.call(this,appid,source,...args);
        const provider=storeIconProviders.get(id);
        if(provider==='gog'||provider==='epic')return shortcutStoreUrl(id);
        const native=officialApp(id);
        if(native)return original.call(this,native,source,...args);
        return undefined;
      });
      for(const key of ['BuildStoreAppDlcURL','BuildAppPointsShopURL']){
        if(typeof store[key]!=='function')continue;
        hook(key,original=>function(appid,...args){
          const id=Number(appid)>>>0;
          if(id<0x80000000)return original.call(this,appid,...args);
          const native=officialApp(id);
          if(native&&!storeIconProviders.has(id))return original.call(this,native,...args);
        });
      }
      for(const key of ['ResolveURL','BuildSteamURL'])hook(key,original=>function(kind,appid,...args){
        const id=Number(appid)>>>0;
        if(id<0x80000000||!libraryCommunityLinkTypes.has(kind))return original.call(this,kind,appid,...args);
        const provider=storeIconProviders.get(id);
        const native=provider==='gog'||provider==='epic'?undefined:officialApp(id);
        if(native)return original.call(this,kind,native,...args);
        if(kind==='GameHub')return shortcutIgdbDestination(id);
        if(kind==='GameHubDiscussions')return 'https://www.phalk.net/profiles/forum';
        return undefined;
      });
      installedLibraryUrlStore=store;
      watchShortcutLibraryLinks();
    } catch(error) {
      restoreLibraryUrls();
      log('Library link resolver',error);
    }
  }
  function infoFromLink(link,details={}){const o=link.overrides||{},split=x=>String(x||'').split(',').map(s=>s.trim()).filter(Boolean);return {name:o.name||details?.name||link.name||'',description:o.description||String(details?.description||'').replace(/<[^>]*>/g,' '),developers:o.developers?split(o.developers):Array.isArray(details?.developers)?details.developers:split(details?.developers),publishers:o.publishers?split(o.publishers):Array.isArray(details?.publishers)?details.publishers:split(details?.publishers),release_date:o.release_date||details?.release_date||''};}
  function immediateInfo(id){const link=linked(id);if(!link)return;const old=metadata.get(id);if(old)return old;const info=infoFromLink(link);if(!link.steam_appid||info.description){metadata.set(id,info);return info;}}
  const linked=id=>steamLinks[String(Number(id)>>>0)];
  const autoLinkRetry=new Map(),ambiguousLinks=new Map(),autoLinkErrors=new Map();
  const ambiguousLinkStatus='Could not link automatically because multiple games have the same name.';
  const matchName=name=>String(name||'').normalize('NFKC').trim().replace(/\s+/g,' ').toLocaleLowerCase();
  function cleanTitle(name){
    // Strip â„¢ before NFKC turns it into the letters TM.
    return String(name||'').replace(/[Â®â„¢Â©â„ ]/gu,'').normalize('NFKC')
      .replace(/\(\s*(?:r|tm|c|sm)\s*\)|\bTM\b/gi,'')
      .replace(/['\u2019\u2018\u02bc`\xb4]/gu,'')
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
    const details=await loadSteamDetails(appid);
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
      const result=await rpc('SearchSteamGames',{term},true);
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
        candidate=await rpc('GetSteamGridDBSteamAppId',{term},true);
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
    autoLinkErrors.delete(id);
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
  async function automaticLinkForShortcut(id,app,manual=false,shouldCancel=()=>false){
    id=Number(id)>>>0;
    const apps=window.appStore?.m_mapApps,name=String(app?.display_name||'').trim(),wanted=steamMatchKey(name);
    if(!apps||id<0x80000000||wanted.length<2||linked(id)?.dont_link||linked(id)?.steam_appid||linked(id)?.igdb_id)return 'skipped';
    const stillRelevant=()=>!stopped&&!shouldCancel()&&!manualLinkSearches.has(id)&&
      (manual||qolSettings.autoLink&&viewedApp()===id)&&
      !linked(id)?.dont_link&&!linked(id)?.steam_appid&&!linked(id)?.igdb_id&&
      String(app?.display_name||'').trim()===name;
    const local=[];
    for(const [key,value] of apps){const native=Number(value?.appid??key)>>>0;if(native>0&&native<0x80000000&&steamMatchKey(value?.display_name)===wanted)local.push({appid:native,name:value.display_name});}
    let matches=local,ambiguous=false;
    if(local.length<=1){
      const remote=await findSteamMatches(name,stillRelevant,()=>{ambiguous=true;});
      matches=local.concat(remote);
    }
    const unique=[...new Map(matches.map(item=>[Number(item.appid),item])).values()];
    if(!stillRelevant())return 'stale';
    const reportAmbiguity=()=>{
      ambiguousLinks.set(id,name);
      return 'ambiguous';
    };
    if(ambiguous||unique.length>1)return reportAmbiguity();
    ambiguousLinks.delete(id);
    if(unique.length===0){
      const found=await searchIgdb(name);
      if(found?.error)throw Error(found.error);
      const games=matchIgdb(found,name);
      if(!stillRelevant())return 'stale';
      if(games.length>1)return reportAmbiguity();
      if(games.length===0)return 'unmatched';
      const game=games[0],overrides={};
      for(const k of ['name','description','developers','publishers','release_date'])if(game[k])overrides[k]=game[k];
      if(!Object.keys(overrides).length)return 'unmatched';
      Object.assign(overrides,linked(id)?.overrides || {});
      const saved=await rpc('SetSteamLink',{payload:JSON.stringify({appid:id,name:game.name,overrides,igdb_id:game.id,media:game.media})});
      if(saved?.ok){finishGameLink(id,saved.links);if(!manual)showGlobalToast('auto-link-'+id,'Linked with IGDB.',{duration:3500});return 'igdb';}
      if(saved?.error)throw Error(saved.error);
      return 'unmatched';
    }
    const match=unique[0];
    if(!match||!stillRelevant())return 'stale';
    const result=await rpc('SetAutomaticSteamLink',{payload:JSON.stringify({appid:id,steam_appid:match.appid,name:match.name})});
    if(result?.ok){finishGameLink(id,result.links);if(!manual)showGlobalToast('auto-link-'+id,'Linked with Steam.',{duration:3500});return 'steam';}
    if(result?.error)throw Error(result.error);
    return 'unmatched';
  }
  async function autoLinkViewed(){
    if(stopped||!qolSettings.autoLink)return;
    let id,toastId;
    try{
      id=Number(viewedApp())>>>0;
      const app=window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0);
      if(!id||id<0x80000000||linked(id)?.dont_link||linked(id)?.steam_appid||linked(id)?.igdb_id||
          Date.now()<(autoLinkRetry.get(id)||0)||autoInflight.has(id))return;
      autoInflight.set(id,true);
      autoLinkRetry.set(id,Date.now()+300000);
      toastId='auto-link-'+id;
      const result=await automaticLinkForShortcut(id,app,false);
      if(result==='steam'||result==='igdb'||result==='ambiguous')toastId=undefined;
    }catch(error){
      if(id)autoLinkRetry.set(id,Date.now()+30000);
      console.warn('[PhalkLocalAchievements] automatic link',error);
      if(id)autoLinkErrors.set(id,{name:String(window.appStore?.m_mapApps?.get(id)?.display_name||'').trim(),message:error?.message||String(error)});
      toastId=undefined;
    }finally{
      if(toastId)showGlobalToast(toastId,'');
      if(id)autoInflight.delete(id);
      if(!stopped&&id===viewedApp()&&linked(id))refreshViewedMetadata();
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

  async function fillArtwork(id, app, native, manual=false, shouldCancel=()=>false) {
    const accountId = () => String(window.appStore?.m_cm?.steamid?.GetAccountID?.() ||
      window.friendStore?.currentUserSteamID?.GetAccountID?.() || '');
    const account = accountId();
    if (!account) return;
    const link=linked(id);
    const title=String(app.display_name||'').trim();
    const artworkKey=artworkCacheKey(id,app,link);
    const current = () => !stopped && !shouldCancel() && (manual||artworkFocus===id&&viewedApp()===id) &&
      accountId()===account && artworkCacheKey(id,app,linked(id))===artworkKey;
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
    let sgdbSteamAppId=0,sgdbLookupDone=false;
    // Artwork from Steam is only eligible when the shortcut already has an
    // explicit Steam link. Do not try to infer a Steam app from the title:
    // unresolved shortcuts should go straight to SGDB/IGDB fallbacks.
    for (const slot of slots) {
      if (!current()){finishedNormally=false;return;}
      try {
        let image;
        if (native) {
          artworkProgress('Downloading Steam artwork');
          image = await artworkResult('GetSteamArtwork', {payload: JSON.stringify({appid: native, slot})},shouldCancel);
        }
        if (!image?.data && current() && missing(slot)) {
          if(!igdb&&!link?.igdb_id){
            igdb=artworkIgdbGame(id,title,shouldCancel).catch(error=>{log('IGDB artwork',error);return {};});
          }
          if(!current()){finishedNormally=false;return;}
          const assetType = slot === 1 ? 'hero' : slot === 2 ? 'logo' : slot === 0 || slot === 3 ? 'grid' : '';
          const dimension = slot === 0 ? '600x900' : slot === 3 ? '920x430' : 'all';
          if (assetType) {
            if(!native&&!link?.steam_appid&&!link?.dont_link&&!sgdbLookupDone){
              sgdbLookupDone=true;
              const match=await artworkWithTimeout(
                rpc('GetSteamGridDBSteamAppId',{term:artworkName},true,5000,shouldCancel),
                'SteamGridDB Steam AppID lookup',5500
              ).catch(error=>{log('SteamGridDB Steam AppID lookup',error);return null;});
              const candidate=Number(match?.appid);
              if(Number.isInteger(candidate)&&candidate>0&&candidate<0x80000000)sgdbSteamAppId=candidate;
            }
            artworkProgress('Downloading SteamGridDB artwork');
            image = await artworkResult('GetSteamGridDBArtwork', {payload: JSON.stringify({
              name: artworkName, asset_type: assetType, dimension, unlinked:!native&&!link?.steam_appid
            })},shouldCancel).catch(error=>{
              log('SteamGridDB artwork',error);
              return null;
            });
            if(image?.ambiguous)image=null;
          }
        }
        if (!image?.data && current() && missing(slot)) {
          artworkProgress('Searching IGDB artwork');
          if (!igdb) igdb = artworkIgdbGame(id, app.display_name,shouldCancel);
          const game = await igdb;
          let candidates;
          if (slot === 2) {
            const result = game?.id && await artworkWithTimeout(rpc('GetIgdbLogos', {game_id: String(game.id)},true,45000,shouldCancel), 'IGDB logo search',5000);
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
            image = await prepareIgdbArtwork(name, slot,shouldCancel);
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
        if(shouldCancel()){finishedNormally=false;return;}
        failed++;
        log('Steam artwork', error);
        Promise.resolve(rpc('ReportArtwork', {message: id + ' slot ' + slot + ' ' + String(error)}))
          .catch(reportError=>log('Artwork report',reportError));
      } finally {
        completed++;
        if(completed<slots.length&&current())artworkProgress(sourceLabel);
      }
    }
    if(sgdbSteamAppId&&current()&&!link?.steam_appid&&!link?.dont_link){
      const saved=await rpc('SetAutomaticSteamLink',{payload:JSON.stringify({
        appid:id,steam_appid:sgdbSteamAppId,name:artworkName
      })}).catch(error=>{log('SteamGridDB Steam link',error);return null;});
      if(saved?.ok&&saved.links)acceptLinks(saved.links);
      else if(saved?.error)log('SteamGridDB Steam link',saved.error);
    }
    } finally {
      if(!current())artworkRetry.delete(artworkKey);
      if(finishedNormally&&completed===slots.length&&slots.length&&updated)showGlobalToast(toastId,'Updated '+updated+' game artwork item'+(updated===1?'':'s')+(failed?'; some artwork could not be downloaded.':'')+' 100%',{duration:3500});
      else if(finishedNormally&&completed===slots.length&&failed)showGlobalToast(toastId,'Could not download game artwork.',{duration:4000});
      else showGlobalToast(toastId,'');
    }
    return {updated,failed,completed,total:slots.length};
  }

  let storeArtworkBatchBusy=false;
  let activeStoreArtworkBatch;
  function cancelStoreArtworkBatch(){
    if(!activeStoreArtworkBatch)return false;
    activeStoreArtworkBatch.cancelled=true;
    return true;
  }
  async function linkAndDownloadStoreArt(items,onProgress,shouldCancel=()=>false){
    if(storeArtworkBatchBusy)throw Error('A store artwork operation is already running.');
    if(!linksReady)await loadLinks();
    const targets=[...new Set((Array.isArray(items)?items:[]).map(item=>Number(item?.appid)>>>0))]
      .map(id=>({id,app:window.appStore?.m_mapApps?.get(id)||window.appStore?.m_mapApps?.get(id|0)}))
      .filter(item=>item.id>=0x80000000&&item.app?.display_name);
    const total=targets.length;
    let completed=0,linkedCount=0,errors=0;
    const startedAt=Date.now();
    if(!total)return {total:0,completed:0,linked:0,errors:0};
    storeArtworkBatchBusy=true;
    const operation={cancelled:false};
    activeStoreArtworkBatch=operation;
    const cancelled=()=>operation.cancelled||shouldCancel();
    let acquired=false;
    try{
      while(artworkBusy&&!stopped&&!cancelled())await new Promise(resolve=>setTimeout(resolve,250));
      if(stopped)throw Error('Plugin stopped.');
      if(cancelled())return {total,completed,linked:linkedCount,errors,cancelled:true};
      artworkBusy=true;
      acquired=true;
      for(let index=0;index<total;index++){
        if(stopped)throw Error('Plugin stopped.');
        if(cancelled())break;
        const {id,app}=targets[index],title=String(app.display_name||'').trim();
        const reportProgress=state=>{
          const done=state==='complete'?completed:index;
          const elapsed=Date.now()-startedAt;
          const etaSeconds=done>0?Math.max(0,Math.round((elapsed/done)*(total-done)/1000)):null;
          try{onProgress?.({index:index+1,total,percent:Math.floor(done*100/total),title,state,etaSeconds});}catch{}
        };
        reportProgress('working');
        const before=linked(id);
        if(!before?.steam_appid&&!before?.igdb_id&&!before?.dont_link){
          try{await automaticLinkForShortcut(id,app,true,cancelled);}catch(error){if(!cancelled()){errors++;log('Store bulk link',id,error);}}
          if(cancelled())break;
          const after=linked(id);
          if(!before?.steam_appid&&!before?.igdb_id&&(after?.steam_appid||after?.igdb_id))linkedCount++;
        }
        try{const artwork=await fillArtwork(id,app,Number(linked(id)?.steam_appid)||undefined,true,cancelled);errors+=Number(artwork?.failed)||0;}
        catch(error){if(!cancelled()){errors++;log('Store bulk artwork',id,error);}}
        if(cancelled())break;
        completed++;
        reportProgress('complete');
      }
      return {total,completed,linked:linkedCount,errors,cancelled:cancelled()};
    }finally{
      if(acquired)artworkBusy=false;
      storeArtworkBatchBusy=false;
      if(activeStoreArtworkBatch===operation)activeStoreArtworkBatch=undefined;
      if(acquired&&!stopped)watchArtwork(viewedApp());
    }
  }

  async function artworkIgdbGame(id, name,shouldCancel=()=>false) {
    return artworkWithTimeout((async()=>{
      if(shouldCancel())return {cancelled:true};
      const link = linked(id);
      let game;
      if (link?.igdb_id) {
        game = await rpc('GetIgdbMedia', {game_id: String(link.igdb_id)},true,45000,shouldCancel);
      } else {
        const searchKey=igdbPrefix+'search.popularity.v1.'+encodeURIComponent(matchName(name));
        let result;
        try{result=await artworkWithTimeout(waitForArtworkCancellation(searchIgdb(name),shouldCancel),'IGDB search',5000);}
        catch(error){igdbSearchInflight.delete(searchKey);throw error;}
        if(shouldCancel())return {cancelled:true};
        const matches = matchIgdb(result, name);
        if(matches.length>1)return {ambiguous:true};
        game = matches[0];
      }
      if (game?.error) log('IGDB artwork', game.error);
      return {id: link?.igdb_id || game?.id, cover: game?.cover, media: game?.media?.length ? game.media : link?.media};
    })(), 'IGDB game search',5000);
  }

  function waitForArtworkCancellation(promise,shouldCancel){
    if(!shouldCancel)return promise;
    return new Promise((resolve,reject)=>{
      let settled=false,timer;
      const finish=(callback,value)=>{if(settled)return;settled=true;clearTimeout(timer);callback(value);};
      Promise.resolve(promise).then(value=>finish(resolve,value),error=>finish(reject,error));
      const check=()=>{
        if(shouldCancel())return finish(resolve,{cancelled:true});
        timer=setTimeout(check,100);
      };
      check();
    });
  }

  function artworkWithTimeout(promise, label, timeoutMs=15000) {
    let timer;
    return Promise.race([
      Promise.resolve(promise),
      new Promise((_, reject)=>{timer=setTimeout(()=>reject(Error(label+' timed out.')),timeoutMs);})
    ]).finally(()=>clearTimeout(timer));
  }

  async function artworkResult(method, args,shouldCancel=()=>false) {
    const steamGrid=method==='GetSteamGridDBArtwork';
    const deadline=Date.now()+(steamGrid?65000:30000);
    if(shouldCancel())return {cancelled:true};
    const job = await artworkWithTimeout(rpc(method,args,true,steamGrid?45000:45000,shouldCancel),method+' request',steamGrid?50000:15000);
    if(shouldCancel()){
      if(job?.token)await rpc('CancelSteamArtwork',{token:job.token},true).catch(()=>{});
      return {cancelled:true};
    }
    if(job?.ambiguous)return job;
    if (!job?.token) return;
    let result;
    do {
      if(shouldCancel()){
        await rpc('CancelSteamArtwork',{token:job.token},true).catch(()=>{});
        return {cancelled:true};
      }
      if(Date.now()>=deadline)throw Error(method+' timed out.');
      await new Promise(resolve => setTimeout(resolve, 250));
      result = await artworkWithTimeout(rpc('PollSteamArtwork',{token:job.token},true),method+' download');
    } while (result?.pending);
    if(shouldCancel())return {cancelled:true};
    return result;
  }

  async function prepareIgdbArtwork(name, slot,shouldCancel=()=>false) {
    const image = await artworkResult('GetIgdbArtwork',{image:name},shouldCancel);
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
  const manualLinkSearches=new Set();
  const installSizeRetry=new Map();
  let installLanguage;
  const readSteamLanguage=()=>Promise.resolve().then(()=>window.SteamClient?.Settings?.GetCurrentLanguage?.())
    .then(value=>typeof value==='string'?value:value?.strShortName)
    .then(value=>value?.toLowerCase());
  const languageReady=readSteamLanguage().catch(()=>undefined)
    .then(value=>installLanguage=value||'english');
  let activityLanguage;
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
    const label=barLocalize?.(token)||window.LocalizationManager?.LocalizeString?.(token,true);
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
    const row=current||cacheRead(rowKey(user,id))?.row||savedManualRow(id,user);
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
          if(record.target.closest?.(".dK5e9X-GnA8-"))syncShortcutLibraryLinks();
          for(const node of record.addedNodes){
            if(node.nodeType!==1)continue;
            if(node.matches(".dK5e9X-GnA8-")||node.querySelector?.(".dK5e9X-GnA8-"))syncShortcutLibraryLinks();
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
      checkActiveVersions(id);
      watchBarPanels();
      if(id!==lastSelection){installLibraryUrls();syncShortcutLibraryLinks();}
      for(const host of barPanels.keys())updateBarPanel(host);
    }catch(error){log('Install size display',error);}
    installShortcutLogoPosition();
    try{watchFriendIcons();}catch(error){log('Friend game icons',error);}
    try { watchArtwork(viewedApp()); } catch (error) { log("Artwork focus", error); }
    try{installActivityLinks();installFriendsGameplayInfo();watchControllerPanelDetails();const id=viewedApp(),changed=lastSelection!==id;watchExternalPlaytimeFocus(id);if(changed){lastSelection=id;
      if(focusedGameTime?.id!==id)focusedGameTime=undefined;pollCloudStatus(runningShortcuts());}if(changed)syncSelectedController(id);syncControllerPanel(id);if(changed){if(id>0)prepareSelected(id,true);if(id>=0x80000000){const info=immediateInfo(id);if(info&&!officialApp(id))applyMetadata(id,info,false);installNativeActivity();installCommunityLoader();retryCommunityData(id);publishLibraryData();priorityPending=true;refreshOfficialIcons();scan();refreshViewedMetadata();if(linksReady)autoLinkViewed();}}}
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
          if(key?.[0]==='achievements'&&rows.has(Number(key[1])>>>0)){
            const value=pinned.get(JSON.stringify(key));
            queueMicrotask(()=>{
              if(stopped||!rows.has(Number(key[1])>>>0))return;
              if(['schema','schema_v2'].includes(key[2])&&(event.query.observers||[]).includes(event.observer)){
                watchAchievementIconObserver(event.observer);
              }
              if(value&&pinned.get(value.k)===value)writeNativeQuery(client,value.key,value.data);
            });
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
        if (++value.count <= 5) queueMicrotask(() => { try { if (!stopped && pinned.get(key)===value && rows.has(value.id)) writeNativeQuery(client,value.key,value.data); } catch {} });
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
    await loadFrontendCache('igdb');
    const current=linked(id);
    if(stopped||!current||current.steam_appid||
        String(current.igdb_id)!==String(link.igdb_id))return;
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
    await loadFrontendCache('igdb');
    const current=linked(id);
    if(stopped||!current||current.steam_appid||
        String(current.igdb_id)!==String(link.igdb_id))return;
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
  function localPostAccount(){
    return String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
  }
  let localPostState;
  const localPostQueue=window.__PhalkLocalPostQueue||={tail:Promise.resolve()};
  // Disposable copy of dates and offline posts, shown while the backend answers.
  function loadActivityCache(){
    const state=frontendCache('activity');
    if(!state||state.loaded||state.loading||Date.now()<state.retryAfter)return;
    loadFrontendCache('activity').then(loaded=>{
      if(!loaded?.loaded||stopped)return;
      localActivityCache.clear();
      const id=Number(viewedApp())>>>0;
      if(id>=0x80000000)publishNativeActivity?.(id);
    });
  }
  function loadLocalPosts(account){
    if(stopped||!account||account!==localPostAccount())return Promise.reject(Error('Steam account changed.'));
    if(localPostState?.account===account)return localPostState.ready;
    const state={account,entries:{}};
    localPostState=state;
    state.ready=rpc('GetUserDocument',{payload:JSON.stringify({account,category:'activity-posts'})}).then(result=>{
      if(!result?.ok)throw Error(result?.error||'Could not load local activity.');
      if(stopped||localPostState!==state||account!==localPostAccount())throw Error('Steam account changed.');
      state.entries={...(result.entries||{})};
      state.loaded=true;
      localActivityCache.clear();
      const id=Number(viewedApp())>>>0;
      if(id>=0x80000000)publishNativeActivity?.(id);
      return state;
    }).catch(error=>{
      if(localPostState===state)localPostState=undefined;
      throw error;
    });
    return state.ready;
  }
  function readLocalPosts(account,id){
    if(!account||id<0x80000000||account!==localPostAccount())return [];
    loadActivityCache();
    const key='posts.'+id,cached=readFrontendCache('activity',key);
    if(localPostState?.account!==account||!localPostState.loaded)return Array.isArray(cached)?cached:[];
    const posts=localPostState.entries[String(id)];
    if(Array.isArray(posts)&&posts.length){writeFrontendCache('activity',key,posts);return posts;}
    if(cached!==null)removeFrontendCache('activity',key);
    return [];
  }
  function saveLocalPosts(account,id,operation){
    const task=localPostQueue.tail.then(async()=>{
      if(stopped||!account||account!==localPostAccount()||id<0x80000000)throw Error('Steam account changed.');
      const state=await loadLocalPosts(account);
      if(stopped||localPostState!==state||account!==localPostAccount())throw Error('Steam account changed.');
      const result=await rpc('SetUserDocumentEntry',{payload:JSON.stringify({
        account,category:'activity-posts',key:String(id),...operation
      })});
      if(!result?.ok)throw Error(result?.error||'Could not save local activity.');
      if(stopped||localPostState!==state||account!==localPostAccount())return true;
      const posts=Array.isArray(result.posts)?result.posts:[];
      if(posts.length)state.entries[String(id)]=posts;
      else{delete state.entries[String(id)];removeFrontendCache('activity','posts.'+id);}
      localActivityCache.delete(id);
      publishNativeActivity?.(id);
      return true;
    });
    localPostQueue.tail=task.catch(()=>{});
    return task;
  }
  async function postLocalActivity(id,account,text){
    id=Number(id)>>>0;
    if(stopped||!account||account!==localPostAccount()||id<0x80000000)throw Error('Steam account changed.');
    const body=typeof text==='string'?text.trim():'';
    if(!body)return;
    const now=Date.now();
    const post={id:now+'_'+Math.random().toString(36).slice(2),time:Math.floor(now/1000),text:body};
    await saveLocalPosts(account,id,{action:'add',post});
  }
  // Game time is loaded only for the active shortcut. Steam owns the feed renderer.
  let focusedGameTime;
  function gameTimeStamp(value){
    const time=activityTime(value);
    return time>0&&time<=4294967295?time:undefined;
  }
  function gameTimeKey(id){
    return localPostAccount()+':'+id;
  }
  function gameTimeCurrent(state){
    return !stopped&&focusedGameTime===state&&state.key===gameTimeKey(state.id)&&viewedApp()===state.id;
  }
  function saveGameTime(state,value,initial=false){
    const write=async()=>{
      if(!gameTimeCurrent(state))throw Error('Game selection changed.');
      const result=await rpc('SaveGameTime',{payload:JSON.stringify({
        account:state.account,appid:state.id,value,initial
      })},false,45000,()=>!gameTimeCurrent(state));
      if(!result?.saved)throw Error(result?.error||'Could not save game time.');
      if(gameTimeCurrent(state)){
        state.value=result.saved;
        writeFrontendCache('activity','dates.'+state.id,result.saved);
        localActivityCache.delete(state.id);
        publishNativeActivity?.(state.id);
      }
      return result.saved;
    };
    const task=state.writes.then(write);
    state.writes=task.catch(()=>{});
    return task;
  }
  function recordFirstPlay(id,stamp){
    const state=focusedGameTime;
    if(!state||state.id!==id||!gameTimeCurrent(state))return;
    const first=gameTimeStamp(stamp);
    if(!first||state.value?.firstEdited||state.value?.first||state.first)return;
    state.first=first;
    state.ready.then(value=>{
      if(gameTimeCurrent(state)&&!state.value?.first&&!state.value?.firstEdited)
        return saveGameTime(state,{...state.value,first});
    }).catch(error=>log('First play date',error));
  }
  function loadGameTime(id,original){
    const account=localPostAccount();
    if(!account||id<0x80000000||viewedApp()!==id||stopped)return;
    const key=gameTimeKey(id);
    if(focusedGameTime?.key===key)return focusedGameTime;
    const state={id,account,key,writes:Promise.resolve()};
    focusedGameTime=state;
    const app=window.appStore?.GetAppOverviewByAppID?.(id)||window.appStore?.m_mapApps?.get(id|0);
    const store=storeIconProviders.get(id);
    const library=store==='gog'?window.PhalkGOG:store==='epic'?window.PhalkEpicGames:undefined;
    const storeAdded=gameTimeStamp(library?.gameAddedDate?.(id));
    const nativeDates={};
    const actor=window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid;
    for(const day of original?.m_mapActivityByDay?.values?.()||[]){
      for(const event of day.allEvents||day.events||day.m_rgEvents||[]){
        if(event.steamIDActor?.ConvertTo64BitString?.()!==actor?.ConvertTo64BitString?.())continue;
        if(event.eEventType===3||event.eEventType===30){
          const field=event.eEventType===3?'added':'first';
          const stamp=gameTimeStamp(event.rtEventTime);
          if(stamp&&(!nativeDates[field]||stamp<nativeDates[field]))nativeDates[field]=stamp;
        }
      }
    }
    async function readFocusedDates(){
      let page=1;
      while(gameTimeCurrent(state)){
        const result=await rpc('GetGameTime',{payload:JSON.stringify({account,appid:id,storeAdded,page})},
          false,45000,()=>!gameTimeCurrent(state));
        if(result?.nextPage!==page+1)return result;
        page++;
      }
      throw Error('Game selection changed.');
    }
    state.ready=readFocusedDates().then(result=>{
      if(!gameTimeCurrent(state))throw Error('Game selection changed.');
      if(result?.error)throw Error(result.error);
      if(result?.saved)return result.saved;
      if(!result?.new)throw Error('Game time is unavailable.');
      const added=storeAdded||gameTimeStamp(result.storeAdded)||nativeDates.added||
        gameTimeStamp(app?.rt_time_acquired)||gameTimeStamp(app?.rt_time_added_to_library)||
        gameTimeStamp(app?.rt_time_added)||gameTimeStamp(result.steamAdded)||Math.floor(Date.now()/1000);
      const first=nativeDates.first||gameTimeStamp(app?.rt_first_time_played)||gameTimeStamp(result.steamFirst)||state.first;
      return saveGameTime(state,{added,first,hideAdded:false,hideFirst:false,firstEdited:false},true);
    }).then(value=>{
      if(gameTimeCurrent(state)&&state.value!==value){
        state.value=value;
        writeFrontendCache('activity','dates.'+id,value);
        localActivityCache.delete(id);
        publishNativeActivity?.(id);
      }
      return value;
    });
    state.ready.catch(error=>{
      if(gameTimeCurrent(state))log('Game time',error);
    });
    return state;
  }
  function addGameTimeEvents(days,id,actor,value){
    if(!value||!actor)return;
    // Steam checks store visibility before rendering the game name in both headlines.
    const displayAppId=officialApp(id)||id;
    const user=actor.ConvertTo64BitString?.();
    for(const [day,events] of days){
      days.set(day,events.filter(event=>![3,30].includes(event.eEventType)||
        event.steamIDActor?.ConvertTo64BitString?.()!==user));
    }
    for(const [field,type,hidden] of [['added',3,value.hideAdded],['first',30,value.hideFirst]]){
      const time=gameTimeStamp(value[field]);
      if(hidden||!time)continue;
      const date=new Date(time*1000);
      date.setHours(0,0,0,0);
      const day=date.getTime()/1000;
      const event={
        gameid:String(id),appid:displayAppId,unUniqueID:'phalk_time_'+id+'_'+field,
        rtEventTime:time,steamIDActor:actor,steamIDTarget:actor,eEventType:type,
        bIsGameActivity:false,commentThreads:[],activeThread:0,
        GetAppIds:()=>[id],GetFilteredAppIds:()=>[displayAppId],
        BIsValid:()=>true,BCanRender:()=>true,GetParentalFeature:()=>16,
        BSupportsCommentThreads:()=>false,BUserCanDelete:()=>false,
        GetActiveCommentThread:()=>null,GetCacheEntries:()=>[],LoadDetails:async()=>false
      };
      days.set(day,[...(days.get(day)||[]),event]);
    }
  }
  function nativeActivityData(id,base){
    const row=rows.get(id),actor=window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid;
    const user=actor?.ConvertTo64BitString?.(),valid=!!user&&row?.achievements?.length;
    const link=linked(id),isLocal=!officialApp(id)&&link?.igdb_id;
    const matching=map=>{
      const entry=map.get(id);
      if(!isLocal||String(entry?.game)!==String(link.igdb_id))return [];
      return itemsOf(entry).filter(item=>item&&typeof item==='object');
    };
    const events=[...matching(igdbEvents),...matching(igdbHighlights)];
    const account=localPostAccount();
    if(id>=0x80000000&&account&&localPostState?.account!==account){
      loadLocalPosts(account).catch(error=>log('Local activity storage',error));
    }
    const posts=readLocalPosts(account,id);
    if(id<0x80000000&&!valid&&!events.length&&base)return base;
    const days=new Map(),source=base?.m_mapActivityByDay;
    if(source?.entries)for(const [key,day] of source.entries())days.set(Number(key),[...(day.events||day.allEvents||day.m_rgEvents||[])]);
    if(id>=0x80000000){
      loadActivityCache();
      const fresh=focusedGameTime?.key===gameTimeKey(id)?focusedGameTime.value:undefined;
      addGameTimeEvents(days,id,actor,fresh||(account===localPostAccount()?readFrontendCache('activity','dates.'+id):null));
    }
    if(actor)for(const post of posts){
      const time=activityTime(post.time);
      if(!time||!post.id||typeof post.text!=='string')continue;
      const day=new Date(time*1000);day.setHours(0,0,0,0);
      const key=day.getTime()/1000,list=days.get(key)||[];
      const event={
        gameid:String(id),appid:id,unUniqueID:'phalk_post_'+post.id,
        rtEventTime:time,steamIDActor:actor,steamIDTarget:actor,
        eEventType:16,bIsGameActivity:false,commentThreads:[],activeThread:0,
        GetAppIds(){return [this.appid];},
        GetFilteredAppIds(){return [this.appid];},
        GetUserStatus(){return {statusText:post.text,time};},
        BIsValid:()=>true,BCanRender:()=>true,GetParentalFeature:()=>3,
        BSupportsCommentThreads:()=>false,
        BUserCanDelete:()=>!stopped&&account===localPostAccount(),
        GetActiveCommentThread:()=>null,GetCacheEntries:()=>[],LoadDetails:async()=>false,
        async DeleteOnServer(){
          await saveLocalPosts(account,id,{action:'remove',postId:post.id});
        }
      };
      days.set(key,[...list,event]);
    }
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
    const signature=JSON.stringify([id,user,activityLanguage,valid,events,base?.m_bNoMoreHistoryAvailable,[...days].map(([k,v])=>[k,v.map(e=>[e.unUniqueID,e.appid,e.rtEventTime,e.eEventType,(e.achievements||e.m_rgAchievements||[]).map(a=>[a.strID,a.rtUnlocked,a.strName,a.strDescription,a.strImage,a.flAchieved])])])]);
    const cached=localActivityCache.get(id);if(cached?.signature===signature&&cached.base===base&&cached.row===row&&cached.compiled===compiled)return cached.value;
    const map=new Map([...days].map(([k,e])=>[k,nativeActivityDay(k,e)])),ordered=[...map.values()].sort((a,b)=>b.dayBegin-a.dayBegin).filter(d=>d.BHasEvents());
    const value={m_unAppID:id,m_mapActivityByDay:map,m_AchievementMap:base?.m_AchievementMap||new Map(),m_rgCachedUserNewsEvents:[],m_rgCachedGameActivityEvents:[],m_bNoMoreHistoryAvailable:base?.m_bNoMoreHistoryAvailable??true,m_rtEarliestUserNewsTime:base?.earliest_user_news_time??4294967295,m_rtEarliestGameActivityTime:base?.earliest_game_activity_time??4294967295,m_rtLatestUserNewsTime:base?.latest_user_news_time??0,m_rtLatestGameActivityTime:base?.latest_game_activity_time??0,get earliest_user_news_time(){return this.m_rtEarliestUserNewsTime;},get earliest_game_activity_time(){return this.m_rtEarliestGameActivityTime;},get latest_user_news_time(){return this.m_rtLatestUserNewsTime;},get latest_game_activity_time(){return this.m_rtLatestGameActivityTime;},get appActivityByDay(){return ordered;},get lastAddedEventType(){return ordered[0]?.events[0]?.eEventType||0;},get lastAddedPartnerEvent(){return base?.lastAddedPartnerEvent||null;},BHasEvents(){return ordered.length>0;},GetActivityCache:()=>[],GetAchievementMapCache:()=>'[]',GetUserNewsCache:()=>[],GetGameActivityCache:()=>[],GetNewestActivityTime(){return ordered[0]?.GetLatestEventTime()||0;},GetOldestActivityTime(){return ordered.at(-1)?.GetEarliestEventTime()||4294967295;},LoadDetails:async()=>false,SortEvents(){for(const day of map.values())day.SortEvents();}};
    // Never share the mutable achievement map with native activity.
    value.m_AchievementMap=new Map(base?.m_AchievementMap||[]);
    // Serialize only original Steam data for official applications.
    if(id<0x80000000&&base){
      for(const name of ['GetActivityCache','GetAchievementMapCache','GetUserNewsCache','GetGameActivityCache']){
        if(typeof base[name]==='function')
          value[name]=(...args)=>base[name](...args);
      }
    }
    value.DeleteEvent=async event=>{
      if(posts.some(post=>'phalk_post_'+post.id===event?.unUniqueID)){
        await saveLocalPosts(account,id,{action:'remove',postId:event.unUniqueID.slice('phalk_post_'.length)});
        return;
      }
      if(id<0x80000000&&typeof base?.DeleteEvent==='function')return base.DeleteEvent(event);
    };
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
      for(const key of keys){const previous=c.getQueryState?.(key)?.data;if(previous?.visible!==true||previous?.name!==data.name)writeNativeQuery(c,key,data);}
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
  let localPostServiceDispose;
  function installLocalPostService(){
    if(localPostServiceDispose)return;
    const service=window.MILLENNIUM_API?.findModuleExport?.(value=>value&&typeof value.PostStatusToFriends==='function'&&typeof value.DeletePostedStatus==='function'&&typeof value.GetPostedStatus==='function');
    if(!service)return;
    const original=service.PostStatusToFriends;
    async function localPost(transport,request,...args){
      const body=request?.Body?.();
      const data=body?.toObject?.();
      if(!data||data.appid===undefined)throw Error('Could not identify activity AppID.');
      const id=Number(data.appid)>>>0;
      if(id<0x80000000)return original.call(this,transport,request,...args);
      const account=localPostAccount();
      if(stopped||!account)throw Error('Local activity unavailable.');
      await postLocalActivity(id,account,data.status_text);
    }
    service.PostStatusToFriends=localPost;
    if(service.PostStatusToFriends!==localPost)return;
    localPostServiceDispose=()=>{
      if(service.PostStatusToFriends===localPost)service.PostStatusToFriends=original;
      localPostServiceDispose=undefined;
    };
    Promise.resolve(rpc('ReportArtwork',{message:'[LocalActivity] Native post service intercepted'})).catch(()=>{});
  }
  function installNativeActivity(){
    try{installLocalPostService();}catch(e){log('Local post service',e);}
    if(activityDispose)return;
    const api=window.MILLENNIUM_API;let store;
    if(webpack)try{store=webpack(15983)?.yX;}catch{}
    store=store||window.appActivityStore||globalThis.appActivityStore;
    if(!store&&api?.findModuleExport)try{store=api.findModuleExport(v=>v&&typeof v.GetAppActivity==='function'&&typeof v.RestoreActivity==='function');}catch{}
    if(!store||typeof store.GetAppActivity!=='function')return;
    const old=store.GetAppActivity,guards=[],originalEntries=new Map(),published=new Map(),restored=new Set();let disposed=false,generation=0;
    function patched(appid,...args){
      if(stopped||disposed)return old.call(this,appid,...args);
      const id=Number(appid)>>>0;
      if(id<0x80000000){
        const current=old.call(this,appid,...args);
        if(!isManualRow(rows.get(id))&&rows.get(id)?.source!=='phalk-local'){
          localActivityCache.delete(id);
          return current;
        }
        // Official activity remains owned by Steam. Only decorate the returned view.
        return nativeActivityData(id,current);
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
        restored.add(id);
        const revision=generation;
        Promise.resolve().then(()=>{
          if(!stopped&&!disposed&&revision===generation)return this.RestoreCachedActivity(id);
        }).then(()=>{
          if(!stopped&&!disposed&&revision===generation)patched.call(this,id);
        },e=>log('Restore shortcut activity',e));
      }
      const original=originalEntries.get(id);
      if(viewedApp()===id)loadGameTime(id,original);
      const base=native?old.call(this,native,...args):original;
      const value=nativeActivityData(id,base);
      // Linked activity is presentation-only. Serialize only the shortcut's own native data.
      for(const name of ['GetActivityCache','GetAchievementMapCache','GetUserNewsCache','GetGameActivityCache']){
        value[name]=(...args)=>typeof original?.[name]==='function'
          ?original[name](...args)
          :name==='GetAchievementMapCache'?'[]':[];
      }
      if(map?.set&&current!==value){map.set(id,value);published.set(id,value);}return value;
    }
    store.GetAppActivity=patched;
    publishNativeActivity=id=>{
      if(stopped||disposed)return;
      const key=Number(id)>>>0;
      if(key>=0x80000000||isManualRow(rows.get(key))||rows.get(key)?.source==='phalk-local'||published.has(key))
        try{patched.call(store,id);}catch(e){log('Activity publish',e);}
    };
    for(const name of ['FetchLatestActivity','FetchLatestActivityFromServer','FetchActivityHistory','RequestRestoreActivity','RestoreActivity','MergeLatestActivityFromServer','MergeActivityHistory','SaveActivity']){const fn=store[name];if(typeof fn!=='function')continue;const wrapper=function(appid,...args){const id=Number(appid)>>>0;if(id<0x80000000)return fn.call(this,appid,...args);if(name==='SaveActivity'){openShortcutProfile(id);return Promise.resolve();}const native=officialApp(id);return native?fn.call(this,native,...args):Promise.resolve();};store[name]=wrapper;guards.push([name,fn,wrapper]);}
    resetNativeActivity=()=>{
      generation++;
      localPostState=undefined;
      focusedGameTime=undefined;
      const map=store.m_mapAppActivity;
      for(const [id,value] of published){
        if(map?.get(id)!==value)continue;
        const original=originalEntries.get(id);
        if(original===undefined)map.delete(id);
        else map.set(id,original);
      }
      published.clear();
      originalEntries.clear();
      restored.clear();
      localActivityCache.clear();
    };
    // Keep saved timestamps independent of the language used to render the feed.
    let languageRevision=0;
    const refreshActivityLanguage=async()=>{
      const revision=++languageRevision;
      const language=await readSteamLanguage().catch(()=>undefined);
      if(disposed||stopped||revision!==languageRevision||!language||language===activityLanguage)return;
      activityLanguage=language;
      for(const id of published.keys())if(id>=0x80000000)publishNativeActivity(id);
    };
    const registration=window.SteamClient?.Settings?.RegisterForSettingsChanges?.(refreshActivityLanguage);
    languageReady.then(language=>{
      if(!disposed&&!activityLanguage)activityLanguage=language;
    });
    activityDispose=()=>{
      disposed=true;
      registration?.unregister?.();
      localPostServiceDispose?.();
      publishNativeActivity=undefined;
      if(store.GetAppActivity===patched)store.GetAppActivity=old;
      for(const [name,fn,wrapper] of guards)if(store[name]===wrapper)store[name]=fn;
      resetNativeActivity();
      resetNativeActivity=undefined;
    };
    publishNativeActivity(viewedApp());
    log('Native activity data adapter installed');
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
      const overview=props?.overview??props?.item?.overview??props?.app;
      const row=props?.item?.appid??props?.appId??props?.appid;
      if(!page&&!button&&!bar&&!status&&!overview&&row==null)continue;
      if((Number(overview?.appid??props?.details?.unAppID??row)>>>0)!==key)continue;
      components.add(component);
      if(status)patchDownloadDetails(component);
      if(overview?.appid!=null)syncOverview?.(overview);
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
    try{
      if(saved.data.descriptionsData===saved.writtenDescriptions&&JSON.stringify(saved.data.descriptionsData)===saved.descriptionsText)
        saved.data.descriptionsData=saved.descriptions;
      if(saved.data.associationData===saved.writtenAssociations&&JSON.stringify(saved.data.associationData)===saved.associationsText)
        saved.data.associationData=saved.associations;
      if(saved.overview&&saved.writtenDate!==undefined){
        if(saved.overview.rt_original_release_date===saved.writtenDate)saved.overview.rt_original_release_date=saved.originalDate;
        if(saved.overview.rt_steam_release_date===saved.writtenDate)saved.overview.rt_steam_release_date=saved.steamDate;
      }
    }catch(error){log('Native metadata restore',id,error);}
    metadataOriginal.delete(id);
  }
  function applyMetadata(id,info,notify=true,providedData){
    if(stopped)return false;
    const store=window.appDetailsStore,app=providedData||store?.GetAppData?.(id)||store?.GetAppData?.(id|0);if(!app)return false;
    const overview=window.appStore?.GetAppOverviewByAppID?.(id),old=metadataOriginal.get(id);
    if(officialApp(id)&&app.descriptionsData!==old?.writtenDescriptions&&
        (app.descriptionsData?.strSnippet||app.descriptionsData?.strFullDescription)){
      restoreMetadata(id);
      return false;
    }
    if(old&&old.data===app&&old.overview===overview&&old.signature===JSON.stringify(info)&&
        app.descriptionsData===old.writtenDescriptions&&JSON.stringify(app.descriptionsData)===old.descriptionsText&&
        app.associationData===old.writtenAssociations&&JSON.stringify(app.associationData)===old.associationsText)return true;
    if(old)restoreMetadata(id);
    const saved={data:app,descriptions:app.descriptionsData,associations:app.associationData,overview,originalDate:overview?.rt_original_release_date,steamDate:overview?.rt_steam_release_date};
    const descriptions={strSnippet:info.description||'',strFullDescription:info.description||''},associations={rgDevelopers:(info.developers||[]).map(strName=>({strName,strURL:null})),rgPublishers:(info.publishers||[]).map(strName=>({strName,strURL:null})),rgFranchises:[]};
    app.descriptionsData=descriptions;app.associationData=associations;
    // Keep the actual shortcut name and identity intact.
    const date=releaseTime(info.release_date),writtenDate=Number.isFinite(date)?Math.floor(date/1000):undefined;
    if(overview&&writtenDate){overview.rt_original_release_date=writtenDate;overview.rt_steam_release_date=writtenDate;}
    Object.assign(saved,{
      signature:JSON.stringify(info),
      writtenDescriptions:app.descriptionsData,
      writtenAssociations:app.associationData,
      descriptionsText:JSON.stringify(app.descriptionsData),
      associationsText:JSON.stringify(app.associationData),
      writtenDate:overview&&writtenDate?writtenDate:undefined
    });
    metadataOriginal.set(id,saved);
    if(notify)publishLibraryData();return true;
  }
  const steamDetailsPending=new Map();
  function steamDetailsKey(native){
    return 'PhalkNonSteamLibrary.details.v1.'+languageKey()+native;
  }
  function cachedSteamDetails(native){
    const saved=readFrontendCache('metadata',steamDetailsKey(native));
    if(!saved||!Number.isFinite(saved.at)||Date.now()-saved.at>=cacheDay||
        Number(saved.data?.appid)!==Number(native))return;
    return saved.data;
  }
  async function loadSteamDetails(native){
    if(!installLanguage)await languageReady;
    const state=await loadFrontendCache('metadata');
    if(stopped||state&&!frontendCacheActive(state))return;
    const cached=cachedSteamDetails(native);
    if(cached)return cached;
    const key=steamDetailsKey(native);
    const requestKey=state?.account+':'+key;
    if(steamDetailsPending.has(requestKey))return steamDetailsPending.get(requestKey);
    const task=rpc('SteamGameDetails',{appid:native}).then(data=>{
      if(stopped||state&&!frontendCacheActive(state))return;
      if(data?.error||!data)return data;
      if(state&&Number(data.appid)===Number(native)){
        const {appid,type,name,description,developers,publishers,release_date,categories,has_achievements}=data;
        const details={appid,type,name,description,developers,publishers,release_date,has_achievements,
          categories:Array.isArray(categories)?categories.filter(item=>item?.id!=null).map(item=>({id:item.id})):undefined};
        if(writeFrontendCache('metadata',key,{at:Date.now(),data:details}))flushFrontendCache(state);
      }
      return data;
    }).finally(()=>steamDetailsPending.delete(requestKey));
    steamDetailsPending.set(requestKey,task);
    return task;
  }
  function prepareSteamMetadata(id,native){
    if(!linksReady||autoInflight.has(id)||manualLinkSearches.has(id))return false;
    const saved=cachedSteamDetails(native);
    if(saved?.description&&!metadata.has(id))metadata.set(id,infoFromLink(linked(id),saved));
    const cached=metadata.get(id);
    if(cached)applyMetadata(id,cached);
    if(saved)return true;
    if(metadataInflight.has(id))return metadataInflight.get(id);
    const store=window.appDetailsStore;
    const app=store?.GetAppData?.(id)||store?.GetAppData?.(id|0);
    if(app?.descriptionsData?.strSnippet||app?.descriptionsData?.strFullDescription||
        Date.now()<(metadataRetry.get(id)||0))return true;
    metadataRetry.set(id,Date.now()+300000);
    const task=loadSteamDetails(native).then(data=>{
      if(stopped||metadataInflight.get(id)!==task||data?.error||!data?.description||officialApp(id)!==native)return;
      const info=infoFromLink(linked(id),data);
      metadata.set(id,info);
      applyMetadata(id,info);
    }).catch(error=>log('Steam game details',error)).finally(()=>{
      if(metadataInflight.get(id)===task)metadataInflight.delete(id);
    });
    metadataInflight.set(id,task);
    return task;
  }
  async function refreshViewedMetadata(){
    if(stopped)return;clearTimeout(linkTimer);
    maintainFrontendCaches();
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
        const term=o.name||link.name;
        const search=cacheRead(igdbPrefix+'search.popularity.v1.'+encodeURIComponent(matchName(term)));
        const saved=itemsOf(search?.value).find(item=>String(item.id)===String(link.igdb_id));
        if(saved&&Date.now()-search.at<7*cacheDay){
          const info=infoFromLink(link,saved);
          metadata.set(id,info);
          applyMetadata(id,info);
          metadataRetry.set(id,Date.now()+300000);
          return;
        }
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
  function accountInfo(description,connected,instructions){
    const style={...formStyles.status,lineHeight:1.4};
    return window.SP_REACT.createElement('div',{style:{display:'grid',gap:'10px',minWidth:0}},
      this.status('Status: '+(connected?'Connected':'Not Connected'),{style:{...style,color:connected?'#65c466':'#e06c75'}}),
      this.status(description,{style}),
      this.status(instructions,{style}));
  }
  function createSettingsUI(React,controls={}){
    const h=React.createElement;
    const heading=(label,tag='h3')=>h(controls.heading||tag,controls.heading?null:{className:'DialogControlsSectionHeader'},label);
    return {
      heading,
      accountInfo,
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
  function useStableSettingsWidth(){
    const React=window.SP_REACT;
    const panel=React.useRef(null);
    React.useEffect(()=>{
      const view=panel.current?.ownerDocument?.defaultView;
      if(!view)return;
      for(let node=panel.current;node;node=node.parentElement){
        if(!['auto','scroll'].includes(view.getComputedStyle(node).overflowY))continue;
        const previous=node.style.scrollbarGutter;
        node.style.scrollbarGutter='stable';
        return ()=>{node.style.scrollbarGutter=previous;};
      }
    },[]);
    return panel;
  }
  function settingsSection(label,open,children,onToggle){
    const React=window.SP_REACT,h=React.createElement;
    const expanded=window.SteamUIStore?.MainInstanceUIMode===4;
    const props={className:'DialogSettingsSection DialogControlsSection',style:{...formStyles.section,padding:0,width:'100%',boxSizing:'border-box',gridTemplateColumns:'minmax(0,1fr)'}};
    const header={className:'DialogControlsSectionHeader',style:{fontWeight:600,margin:0}};
    const content=Array.isArray(children)?children:[children];
    if(expanded)return h('section',props,h('div',header,label),...content);
    return h(CollapsibleSettingsSection,{label,open,onToggle,props,header},...content);
  }
  function CollapsibleSettingsSection({label,open,onToggle,props,header,children}){
    const React=window.SP_REACT,h=React.createElement;
    const [visible,setVisible]=React.useState(open);
    const toggle=event=>{
      setVisible(event.currentTarget.open);
      onToggle?.(event);
    };
    return h('details',{...props,open:visible,onToggle:toggle},
      h('summary',{...header,style:{...header.style,display:'flex',alignItems:'center',justifyContent:'space-between',
        gap:'12px',padding:'8px 0',cursor:'pointer',userSelect:'none',listStyle:'none'}},
        label,h('span',{'aria-hidden':true,style:{width:'8px',height:'8px',marginRight:'4px',
          borderRight:'2px solid currentColor',borderBottom:'2px solid currentColor',opacity:0.8,
          transform:visible?'rotate(225deg)':'rotate(45deg)'}})),
      children);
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
        try{details=await loadSteamDetails(item.appid);}
        catch(error){log('Game link details',error);details={};}
      }
      const year=releaseYear(details);
      const developer=developerNames(details).join(', ').trim();
      return {source,item,subtitle:[year,developer].filter(Boolean).join(' \u00b7 ')};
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
        result.subtitle=[result.subtitle,id].filter(Boolean).join(' \u00b7 ');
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
    const [linkStatus,setLinkStatus]=React.useState(()=>{
      const id=Number(appid)>>>0,name=String(game?.display_name||'').trim();
      if(!entry.steam_appid&&!entry.dont_link&&qolSettings.autoLink&&ambiguousLinks.get(id)===name)return ambiguousLinkStatus;
      const failure=autoLinkErrors.get(id);
      return !entry.steam_appid&&!entry.igdb_id&&failure?.name===name?failure.message:'';
    });
    const [musicStatus,setMusicStatus]=React.useState('');
    const [track,setTrack]=React.useState(null);
    const [playing,setPlaying]=React.useState(false);
    const [dontPlayMusic,setDontPlayMusic]=React.useState(entry.dont_play_music===true);
    const [dontLink,setDontLink]=React.useState(entry.dont_link===true);
    const [playtime,setPlaytime]=React.useState({minutes:'',recent:'',lastPlayed:''});
    const [playtimeStatus,setPlaytimeStatus]=React.useState('Loading playtime override...');
    const [playtimeBusy,setPlaytimeBusy]=React.useState(false);
    const playtimeAccount=window.appStore?.m_cm?.steamid?.GetAccountID?.()||window.friendStore?.currentUserSteamID?.GetAccountID?.();

    const [gameTime,setGameTime]=React.useState(undefined);
    const [gameTimeStatus,setGameTimeStatus]=React.useState('');
    const [gameTimeBusy,setGameTimeBusy]=React.useState(false);
    function localGameDate(time){
      if(!time)return '';
      const date=new Date(time*1000);
      return new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,10);
    }
    function gameTimeFields(value){
      return {...value,added:localGameDate(value.added),first:localGameDate(value.first)};
    }
    React.useEffect(()=>{
      let active=true;
      const cached=shortcut&&playtimeAccount?readFrontendCache('activity','dates.'+appid):null;
      setGameTime(cached?gameTimeFields(cached):null);
      setGameTimeStatus('');
      if(!shortcut||!playtimeAccount)return;
      const state=loadGameTime(appid);
      if(!state)return;
      state.ready.then(value=>{if(active)setGameTime(gameTimeFields(state.value||value));})
        .catch(error=>{if(active)setGameTimeStatus(error.message);});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    async function saveGameDates(){
      const state=focusedGameTime;
      if(!gameTime||state?.id!==appid||!gameTimeCurrent(state))return;
      const stamp=date=>date?Math.floor(new Date(date+'T12:00:00').getTime()/1000):undefined;
      const original=state.value;
      const added=gameTime.added===localGameDate(original.added)?original.added:stamp(gameTime.added);
      const first=gameTime.first===localGameDate(original.first)?original.first:stamp(gameTime.first);
      if(!gameTimeStamp(added)||(gameTime.first&&!gameTimeStamp(first))){
        setGameTimeStatus('Enter valid dates.');return;
      }
      setGameTimeBusy(true);
      try{
        const value=await saveGameTime(state,{...gameTime,added,first});
        setGameTime(gameTimeFields(value));
        setGameTimeStatus('Activity dates saved.');
      }catch(error){setGameTimeStatus(error.message);}
      finally{setGameTimeBusy(false);}
    }
    const previewOwner=React.useRef({});
    const trackRefresh=React.useRef(null);
    const trackingDownload=React.useRef(false);
    React.useEffect(()=>{
      let active=true,timer;
      const api=window.PhalkGameMusic;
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
        if(!data||data.error)throw Error(data?.error||'Could not read Steam playtime.');
        const date=Number(data?.last_played)>0?new Date(Number(data.last_played)*1000):null;
        setPlaytime({minutes:String(data?.minutes||0),recent:String(data?.recent||0),lastPlayed:date?date.toLocaleString():'Never'});
        setPlaytimeStatus('');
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
    const lastEnabledSource=React.useRef(initialSourceCache.lastEnabled||
      (initialSourceCache.selected&&initialSourceCache.selected!=='none'?initialSourceCache.selected:''));
    const [sourceBusy,setSourceBusy]=React.useState(false);
    const [sourceStatus,setSourceStatus]=React.useState('');
    const [sourceLoaded,setSourceLoaded]=React.useState(()=>initialSourceCache.known===true||initialSources.length>0);
    const [manualCandidate,setManualCandidate]=React.useState(null);
    const [manualEnabled,setManualEnabled]=React.useState(false);
    const [manualBusy,setManualBusy]=React.useState(false);
    const [manualStatus,setManualStatus]=React.useState('');
    React.useEffect(()=>{
      let active=true;
      setManualCandidate(null);setManualEnabled(false);setManualStatus('');
      if(!playtimeAccount)return()=>{active=false;};
      const current=rows.get(Number(appid)>>>0);
      if(current&&!isManualRow(current))return()=>{active=false;};
      manualTemplate(Number(appid)>>>0,true).then(result=>{
        if(!active)return;
        const row=isManualRow(rows.get(Number(appid)>>>0))?rows.get(Number(appid)>>>0):result?.row;
        if(isManualRow(row)){
          setManualCandidate(row);setManualEnabled(row.manualOptIn===true);
        }
      }).catch(error=>{if(active)setManualStatus(error.message||'Could not check manual achievements.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut,retroSettingsGeneration]);
    React.useEffect(()=>{
      let active=true;
      if(!shortcut||!playtimeAccount)return()=>{active=false;};
      rpc('GetCachedAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})}).then(async data=>{
        if(!active||data?.error)return;
        const cached=cacheRead(sourceCacheKey)||{};
        const sourceRows={...(cached.sourceRows||{})},current=rows.get(appid)||cacheRead(rowKey(String(playtimeAccount),Number(appid)>>>0))?.row;
        const sourceLabels={'phalk-local':'Local',gog:'GOG',epic:'Epic Games',retroachievements:'RetroAchievements (legit)'};
        if(current?.source&&sourceLabels[current.source])sourceRows[current.source]={id:current.source,label:sourceLabels[current.source],row:current};
        const sources=(Array.isArray(data.sources)?data.sources:[]).map(item=>({...item,...(sourceRows[item.id]?.row?{row:sourceRows[item.id].row}:{})}));
        if(current?.achievements?.length&&sourceLabels[current.source]&&!sources.some(item=>item.id===current.source))
          sources.push(sourceRows[current.source]);
        const currentSource=sources.some(item=>item.id===current?.source)?current.source:'';
        const selected=data.selected||currentSource||'';
        if(selected&&selected!=='none')lastEnabledSource.current=selected;
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);
        setSourceChoice(selected);
        setSourceLoaded(data.known===true||sources.length>0||cached.known===true);
        cacheWrite(sourceCacheKey,{...cached,known:data.known===true||cached.known===true,sources,sourceRows,selected,lastEnabled:lastEnabledSource.current});
        const selectedMissing=selected&&selected!=='none'&&!sources.some(item=>item.id===selected);
        if(!data.known||selectedMissing){
          const discovered=await rpc('DiscoverAchievementSources',{payload:JSON.stringify({account:String(playtimeAccount),appid})});
          if(!active||discovered?.error)return;
          const found=Array.isArray(discovered?.sources)?discovered.sources:[];
          const foundRows=Object.fromEntries(found.map(item=>[item.id,item]));
          const activeSource=discovered?.selected||'';
          if(activeSource&&activeSource!=='none')lastEnabledSource.current=activeSource;
          setAchievementSources(found);setAchievementSourceRows(foundRows);
          setSourceChoice(activeSource);setSourceLoaded(true);
          cacheWrite(sourceCacheKey,{known:true,sources:found,sourceRows:foundRows,selected:activeSource,lastEnabled:lastEnabledSource.current});
        }
      }).catch(error=>{if(active)setSourceStatus(error.message||'Could not load saved achievement sources.');});
      return()=>{active=false;};
    },[appid,playtimeAccount,shortcut]);
    function clearAutomaticAchievementRow(){
      if(stopped||currentSteamAccount()!==String(playtimeAccount)||
          String(account)!==String(playtimeAccount))return;
      unpublishManualRow(appid,true,false,true);runningSessions.delete(appid);restoredRows.add(appid);
      removeFrontendCache('achievements',rowKey(playtimeAccount,appid));
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
    }
    async function publishAchievementSource(source,sourceRows=achievementSourceRows){
      if(stopped||String(account)!==String(playtimeAccount))return false;
      if(source==='none'){clearAutomaticAchievementRow();return true;}
      const row=sourceRows[source]?.row;
      if(!row?.achievements?.length)return false;
      const next={...row,appid:String(appid),unlocks:row.unlocks||{}};
      unpublishManualRow(appid,true,false,true);
      await observeLocalAchievementSource(appid,next);
      if(stopped||String(account)!==String(playtimeAccount))return false;
      rows.set(appid,next);runningSessions.delete(appid);
      persistRow(String(playtimeAccount),appid,next);
      clearTimeout(nativeTimer);updateNative();publishLibraryData();
      return true;
    }
    async function selectAchievementSource(source){
      if(sourceBusy)return;
      const previous=sourceChoice;
      const previousLast=lastEnabledSource.current;
      if(source!=='none')lastEnabledSource.current=source;
      const previousRow=rows.get(appid);
      setSourceChoice(source);setSourceBusy(true);setSourceStatus('');
      try{
        if(!await publishAchievementSource(source))clearAutomaticAchievementRow();
        cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:source,lastEnabled:lastEnabledSource.current});
        while(busy&&!stopped)await new Promise(resolve=>setTimeout(resolve,50));
        if(stopped||String(account)!==String(playtimeAccount)){setSourceChoice(previous);return;}
        const response=await rpc('SetAchievementSourceSelection',{payload:JSON.stringify({account:String(playtimeAccount),appid,source})});
        if(response?.error)throw Error(response.error);
        await scan(true,appid);
        setSourceStatus('Achievement source updated.');
      }catch(error){
        if(stopped||currentSteamAccount()!==String(playtimeAccount)||
            String(account)!==String(playtimeAccount))return;
        setSourceChoice(previous);
        lastEnabledSource.current=previousLast;
        cacheWrite(sourceCacheKey,{known:true,sources:achievementSources,sourceRows:achievementSourceRows,selected:previous,lastEnabled:lastEnabledSource.current});
        const currentRow=rows.get(appid);
        if(previousRow&&currentRow!==previousRow){
          unpublishManualRow(appid,true,false,true);
          runningSessions.delete(appid);
          rows.set(appid,previousRow);
          if(!isManualRow(previousRow))
            persistRow(String(playtimeAccount),appid,previousRow);
          clearTimeout(nativeTimer);updateNative();publishLibraryData();
        }else if(!previousRow)clearAutomaticAchievementRow();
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
        const selected=data?.selected||'';
        if(selected&&selected!=='none')lastEnabledSource.current=selected;
        setAchievementSources(sources);setAchievementSourceRows(sourceRows);setSourceChoice(selected);setSourceLoaded(true);
        cacheWrite(sourceCacheKey,{known:true,sources,sourceRows,selected,lastEnabled:lastEnabledSource.current});
        if(selected)await publishAchievementSource(selected,sourceRows);
        setSourceStatus(sources.length?'Achievement sources rescanned.':'No achievement sources found.');
      }catch(error){setSourceStatus(error.message||'Could not rescan achievement sources.');}
      finally{setSourceBusy(false);}
    }
    const accordion=(label,open,...children)=>settingsSection(label,open,
      h('div',{style:{display:'grid',gap:'12px'}},...children));
    async function savePreference(key,value){
      if(key==='dont_play_music'){
        const response=await window.PhalkGameMusic?.setGameOptions?.(String(appid),value);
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
        const api=window.PhalkGameMusic;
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
    async function editPlaytime(){
      if(playtimeBusy)return;
      setPlaytimeBusy(true);setPlaytimeStatus('');
      try{
        const name=window.appStore?.GetAppOverviewByAppID?.(appid)?.display_name;
        const response=await rpc('OpenPlaytimeEditor',{payload:JSON.stringify({account:String(playtimeAccount),appid,name})});
        if(!response?.ok)throw Error(response?.error||'Could not open the editor.');
      }catch(error){setPlaytimeStatus(error.message||'Could not open the editor.');}
      finally{setPlaytimeBusy(false);}
    }
    function listen() {
      const api=window.PhalkGameMusic;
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
    async function setManualAchievementOption(enabled){
      if(manualBusy)return;
      const id=Number(appid)>>>0;
      const current=rows.get(id),saved=savedManualRow(id);
      const base=isManualRow(current)?current:
        saved?.source===manualCandidate?.source&&saved?.key===manualCandidate?.key?saved:manualCandidate;
      if(!isManualRow(base))return;
      setManualBusy(true);setManualStatus('');
      try{
        if(!await saveManualRow(id,{...base,manualOptIn:enabled}))throw Error('Could not save manual achievements.');
        const updated=rows.get(id)||{...base,manualOptIn:false};
        setManualCandidate(updated);setManualEnabled(enabled);
        try{extendGameProperties();}catch(error){log('Manual achievements property tab',error);}
      }catch(error){setManualStatus(error.message||String(error));}
      finally{setManualBusy(false);}
    }
    const sourceSection=shortcut||manualCandidate?accordion('Achievement source',false,
      shortcut?ui.button(sourceBusy?'Rescanning...':'Rescan Achievement Sources',{disabled:sourceBusy,onClick:rescanAchievementSources}):null,
      shortcut&&sourceLoaded?h('div',{style:{display:'grid',gap:'8px'}},
        ...achievementSources.map(item=>ui.toggle(item.label,sourceChoice===item.id,checked=>{if(checked)selectAchievementSource(item.id);},{key:item.id,disabled:sourceBusy})),
        ui.toggle('Disable achievements for this game',sourceChoice==='none',checked=>{
          if(checked){selectAchievementSource('none');return;}
          const restore=achievementSources.some(item=>item.id===lastEnabledSource.current)?lastEnabledSource.current:achievementSources[0]?.id;
          if(restore)selectAchievementSource(restore);else rescanAchievementSources();
        },{disabled:sourceBusy})):null,
      manualCandidate?ui.toggle('Enable manual achievements',manualEnabled,setManualAchievementOption,{disabled:manualBusy||sourceBusy}):null,
      manualStatus?ui.status(manualStatus,{role:'status'}):null,
      shortcut&&sourceChoice==='phalk-local'&&localFiles?Object.entries(localFiles).map(([kind,path])=>
        h('div',{key:kind,style:field},
          ui.status((kind==='progress'?'Progress file':'Achievement definitions')+': '+path,{style:{...formStyles.status,overflowWrap:'anywhere'}}),
          ui.button(kind==='progress'?'Open progress file':'Open definitions file',{onClick:()=>openAchievementFile(kind)}))):null,
      sourceStatus?ui.status(sourceStatus,{role:'status'}):null):null;
    return h('div',{ref:useStableSettingsWidth(),style:page},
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
      shortcut&&accordion('Game Time',false,
        gameTime&&ui.text('Added to library',gameTime.added,value=>setGameTime({...gameTime,added:value}),{type:'date',disabled:gameTimeBusy}),
        gameTime&&ui.toggle('Hide added to library in activity',gameTime.hideAdded,value=>setGameTime({...gameTime,hideAdded:value}),{useToggleRail:false,disabled:gameTimeBusy}),
        gameTime&&ui.text('First played',gameTime.first,value=>setGameTime({...gameTime,first:value,firstEdited:true}),{type:'date',disabled:gameTimeBusy}),
        gameTime&&ui.toggle('Hide first played in activity',gameTime.hideFirst,value=>setGameTime({...gameTime,hideFirst:value}),{useToggleRail:false,disabled:gameTimeBusy}),
        gameTime&&ui.button('Save activity dates',{disabled:gameTimeBusy||!gameTime.added,onClick:saveGameDates}),
        ui.status(gameTimeStatus,{role:'status'}),
        ui.status('Total minutes: '+playtime.minutes),
        ui.status('Minutes in the last two weeks: '+playtime.recent),
        ui.status('Last played: '+playtime.lastPlayed),
        ui.button('Edit Play Times',{disabled:playtimeBusy||!playtimeAccount,onClick:editPlaytime}),
        ui.status('Requires Python (python.org). Saving closes Steam and opens it again.'),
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
    shortcutWindowTimer=setTimeout(observeShortcutWindows,350);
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
      const badge=doc.createElement('small');
      badge.textContent='Phalk NSL';
      badge.style.cssText='font-size:9px;opacity:0.75;white-space:nowrap;margin-left:8px';
      label.appendChild(badge);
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
  let preferenceState;
  function loadPreferences(user=currentSteamAccount()){
    if(stopped||!user||user!==currentSteamAccount())
      return Promise.reject(Error('Steam account unavailable.'));
    if(preferenceState?.user===user)return preferenceState.ready;
    const state={user,entries:{},loaded:false};
    preferenceState=state;
    state.ready=rpc('GetUserDocument',{
      payload:JSON.stringify({account:user,category:'preferences'})
    }).then(result=>{
      if(stopped||preferenceState!==state||user!==currentSteamAccount())
        throw Error('Steam account changed.');
      if(!result?.ok)throw Error(result?.error||'Could not load preferences.');
      state.entries={...(result.entries||{})};
      state.loaded=true;
      return state;
    }).catch(error=>{
      if(preferenceState===state)preferenceState=undefined;
      throw error;
    });
    return state.ready;
  }
  function preferenceValue(user,key,fallback){
    if(!user||user!==currentSteamAccount()
        ||preferenceState?.user!==user||!preferenceState.loaded)
      return undefined;
    const value=preferenceState.entries[key];
    return typeof value==='boolean'?value:fallback;
  }
  async function savePreference(user,key,value){
    if(typeof value!=='boolean')throw Error('Invalid preference.');
    const state=await loadPreferences(user);
    if(stopped||preferenceState!==state||user!==currentSteamAccount())
      throw Error('Steam account changed.');
    const result=await rpc('SetUserDocumentEntry',{
      payload:JSON.stringify({
        account:user,category:'preferences',action:'set',key,value
      })
    });
    if(!result?.ok||result.value!==value)
      throw Error(result?.error||'Could not save preference.');
    if(stopped||preferenceState!==state||user!==currentSteamAccount())
      throw Error('Steam account changed.');
    state.entries[key]=value;
    if(key.startsWith('invisible.'))notifyShortcutPrivacy(user,key);
    return value;
  }
  function invisibleKey(appid){
    return 'invisible.'+(Number(appid)>>>0);
  }
  function duplicateName(title){
    return String(title||'').replace(/[™®©]/g,'').normalize('NFKD').replace(/\p{M}/gu,'')
      .toLowerCase().replace(/[^\p{L}\p{N}]+/gu,'');
  }
  let groupMemo;
  function duplicateTitle(app){
    if(app&&(isShortcutApp(app)||app.app_type===1))return app.display_name;
  }
  function trackDuplicateChange(change){
    if(!groupMemo)return;
    const app=change.newValue;
    const id=Number(app?.appid??change.name)>>>0;
    if(groupMemo.titles.get(id)!==duplicateTitle(app))groupMemo.dirty=true;
  }
  function duplicateGroups(rescan){
    const apps=window.appStore?.m_mapApps;
    if(!apps?.values)return [];
    const user=currentSteamAccount();
    if(!rescan&&groupMemo?.user===user&&groupMemo.apps===apps&&groupMemo.size===apps.size&&!groupMemo.dirty)
      return groupMemo.groups;
    const groups=new Map(),titles=new Map();
    for(const app of apps.values()){
      // app_type 1 is a Steam game; tools, DLC and soundtracks are left alone.
      const title=duplicateTitle(app);
      if(!title)continue;
      const id=Number(app.appid)>>>0;
      titles.set(id,title);
      const name=duplicateName(title);
      if(!name)continue;
      if(!groups.has(name))groups.set(name,[]);
      groups.get(name).push(id);
    }
    const found=[...groups.values()].filter(ids=>ids.length>1&&ids.some(id=>id>=0x80000000));
    groupMemo={user,apps,size:apps.size,titles,groups:found};
    return found;
  }
  function storeState(id){
    return window.PhalkEpicGames?.installState?.(id)??window.PhalkGOG?.installState?.(id);
  }
  function versionInstalled(id){
    if(id<0x80000000){
      const app=window.appStore?.GetAppOverviewByAppID?.(id);
      return !!(app?.local_per_client_data?.installed??app?.installed);
    }
    // Manual shortcuts have no store state and count as installed.
    return storeState(id)??!storeIconProviders.has(id);
  }
  // Preference order: Manual > Steam > GOG > Epic.
  function versionRank(id){
    if(id<0x80000000)return 1;
    const provider=storeIconProviders.get(id);
    return provider==='gog'?2:provider==='epic'?3:0;
  }
  function activeVersion(user,ids){
    const chosen=ids.find(id=>preferenceValue(user,'primary.'+id,false));
    if(chosen!==undefined)return chosen;
    return [...ids].sort((a,b)=>Number(versionInstalled(b))-Number(versionInstalled(a))
      ||versionRank(a)-versionRank(b)||a-b)[0];
  }
  async function setActiveVersion(appid){
    const id=Number(appid)>>>0,user=currentSteamAccount();
    const ids=duplicateGroups().find(group=>group.includes(id));
    if(!ids)return false;
    await loadPreferences(user);
    for(const other of ids){
      if(other!==id&&preferenceValue(user,'primary.'+other,false))
        await savePreference(user,'primary.'+other,false);
    }
    await savePreference(user,'primary.'+id,true);
    // An explicit choice is shown even if it was hidden before.
    await setVersionsHidden([id],false);
    if(preferenceValue(user,'grouped.'+id,false))await savePreference(user,'grouped.'+id,false);
    await syncDuplicateGroups();
    openGamePage(id);
    return true;
  }
  // Active version of each group, with its last known install state.
  const activeVersions=new Map();
  let groupingPending=false;
  function checkActiveVersions(selectedId){
    const apps=window.appStore?.m_mapApps;
    if(selectedId>=0x80000000)trackDuplicateChange({name:selectedId,newValue:libraryOverview(selectedId)});
    if(groupMemo&&apps&&!groupingPending&&(groupMemo.dirty||groupMemo.apps!==apps||groupMemo.size!==apps.size)){
      groupingPending=true;
      syncDuplicateGroups(undefined,true).finally(()=>{groupingPending=false;});
    }
    for(const [id,installed] of activeVersions){
      if(versionInstalled(id)===installed)continue;
      if(!libraryOverview(id))continue;
      activeVersions.set(id,!installed);
      // Keep the previous state so the sync can tell an uninstall happened.
      syncDuplicateGroups(installed?id:undefined);
    }
  }
  function versionLabel(id){
    if(id<0x80000000)return 'Steam';
    const provider=storeIconProviders.get(id);
    return provider==='gog'?'GOG':provider==='epic'?'Epic':'Manual';
  }
  function switchVersion(id){
    return setActiveVersion(id)
      .then(changed=>{if(changed)showGlobalToast('game-version','Now showing the '+versionLabel(id)+' version.',{duration:5000});})
      .catch(error=>showGlobalToast('game-version',error.message,{duration:5000}));
  }
  function versionTargets(appid){
    const ids=duplicateGroups().find(group=>group.includes(appid));
    if(!ids)return [];
    // A hidden version only offers to become the active one.
    const app=libraryOverview(appid);
    if(app&&window.collectionStore?.BIsHidden?.(app.appid))return [appid];
    return ids.filter(id=>id!==appid);
  }
  function versionAction(id,appid){
    return id===appid?'Set as active version':'Switch to '+versionLabel(id)+' version';
  }
  function openVersionMenu(appid,target){
    const ids=duplicateGroups().find(group=>group.includes(appid));
    if(!ids?.length)return;
    const api=window.MILLENNIUM_API,h=window.SP_REACT.createElement;
    if(!api?.showContextMenu||!api.Menu||!api.MenuItem)return switchVersion(ids[0]);
    api.showContextMenu(h(api.Menu,{label:'Versions'},...ids.map(id=>{
      const overviewId=libraryOverview(id)?.appid??id;
      const isVisible=!window.collectionStore?.BIsHidden?.(overviewId);
      return h(api.MenuItem,{key:id,onSelected:()=>switchVersion(id)},
        versionLabel(id)+(isVisible?' (active)':''));
    })),target);
  }
  function VersionButton({appid,count}){
    const React=window.SP_REACT,h=React.createElement;
    const ref=React.useRef(null),gearRef=React.useRef(null);
    // Steam's own button takes part in controller navigation; a plain one does not.
    const [controls,setControls]=React.useState(nativeSettingsControls);
    const [look,setLook]=React.useState(null);
    const Native=controls?.button;
    React.useEffect(()=>{
      let active=true;
      if(!controls)loadSettingsControls().then(found=>{if(active&&found)setControls(found);});
      return()=>{active=false;};
    },[controls]);
    // Borrow the look of the neighbouring settings button, whose class names change between Steam builds.
    React.useLayoutEffect(()=>{
      const node=ref.current;
      let gear;
      for(let parent=node?.parentElement,depth=0;parent&&!gear&&depth<3;parent=parent.parentElement,depth++)
        gear=[...parent.querySelectorAll('button,[role="button"],.DialogButton')].find(item=>item!==node&&!item.hasAttribute('data-phalk-versions'));
      if(!gear)return;
      gearRef.current=gear;
      const colors=node.ownerDocument.defaultView.getComputedStyle(gear);
      setLook({
        className:String(gear.className).split(/\s+/).filter(name=>!/^gpfocus/.test(name)).join(' '),
        width:gear.offsetWidth,height:gear.offsetHeight,
        icon:gear.querySelector('svg')?.getBoundingClientRect().width,
        background:colors.backgroundColor,color:colors.color
      });
    },[appid,Native]);
    // Put both buttons in one line without moving the settings button from its place.
    React.useLayoutEffect(()=>{
      const node=ref.current,row=node?.parentElement,gear=gearRef.current;
      if(!look||!row||!gear)return;
      const previous=row.getAttribute('style'),display=node.style.display;
      row.style.top='';
      node.style.display='none';
      const top=gear.getBoundingClientRect().top;
      node.style.display=display;
      Object.assign(row.style,{display:'flex',flexDirection:'row',alignItems:'center',position:'relative',height:gear.offsetHeight+'px'});
      const delta=Math.round(top-gear.getBoundingClientRect().top);
      row.style.top=delta?delta+'px':'';
      return ()=>previous===null?row.removeAttribute('style'):row.setAttribute('style',previous);
    },[look]);
    const title=count+' other version'+(count>1?'s':'');
    const size=look?.icon||18;
    const style={display:'flex',alignItems:'center',justifyContent:'center',flex:'none',padding:0,border:0,margin:0,cursor:'pointer',marginInlineEnd:'12px',
      ...(look?{width:look.width+'px',minWidth:look.width+'px',height:look.height+'px'}:{})};
    return h(Native||'button',{ref,type:'button','data-phalk-versions':'',title,'aria-label':title,className:look?.className,style,
      onClick:event=>openVersionMenu(appid,event.currentTarget)},
      // Steam marks controller focus with gpfocus and turns the button white.
      h('style',null,(window.SteamUIStore?.MainInstanceUIMode===4
        ?'[data-phalk-versions]:hover,[data-phalk-versions].gpfocus{background:#fff!important;color:#0e141b!important}'
          +'[data-phalk-versions]:hover>svg,[data-phalk-versions].gpfocus>svg{color:#0e141b!important;fill:#0e141b!important}'
        :'')
        +(look?'[data-phalk-versions]:not(:hover):not(.gpfocus){background:'+look.background+'!important;color:'+look.color+'!important}':'')),
      h('svg',{className:'phalk-versions-icon',viewBox:'0 0 24 24',width:size,height:size,fill:'currentColor','aria-hidden':true},
        h('path',{d:'M12 2 1 8l11 6 11-6ZM3.6 11.4 1 12.8l11 6 11-6-2.6-1.4-8.4 4.6ZM3.6 16.2 1 17.6l11 6 11-6-2.6-1.4-8.4 4.6Z'})));
  }

  function libraryOverview(id){
    const store=window.appStore;
    return store?.GetAppOverviewByAppID?.(id)||store?.m_mapApps?.get(id)||store?.m_mapApps?.get(id|0);
  }
  async function setVersionsHidden(ids,hidden){
    const appIds=ids.map(id=>libraryOverview(id)?.appid).filter(id=>id!==undefined);
    if(appIds.length)await window.collectionStore.SetAppsAsHidden(appIds,hidden);
  }
  function syncDuplicateGroups(uninstalled,rescan){
    groupQueue=groupQueue.then(()=>applyDuplicateGroups(uninstalled,rescan)).catch(error=>log('Duplicate games',error));
    return groupQueue;
  }
  async function applyDuplicateGroups(uninstalled,rescan){
    const user=currentSteamAccount(),collections=window.collectionStore;
    if(stopped||!user||providersOwner!==user||window.appStore?.m_bIsInitialized===false
      ||typeof collections?.BIsHidden!=='function'||typeof collections?.SetAppsAsHidden!=='function')return;
    const [state]=await Promise.all([loadPreferences(user),loadFrontendCache('library')]);
    const hiddenByUs=id=>preferenceValue(user,'grouped.'+id,false);
    const isHidden=id=>{
      const app=libraryOverview(id);
      return !!app&&!!collections.BIsHidden(app.appid);
    };
    const hide=[],show=[],grouped=new Set(),counts=new Map(),actives=new Map();
    let follow;
    for(const ids of duplicateGroups(rescan)){
      // Every version shows the button, including hidden ones.
      for(const id of ids)counts.set(id,ids.length-1);
      // Versions the user hid manually are left out of the choice.
      const candidates=ids.filter(id=>hiddenByUs(id)||!isHidden(id));
      if(!candidates.length)continue;
      // Until the stores report their state, keep what is already shown.
      if(candidates.some(id=>storeIconProviders.has(id)&&storeState(id)===undefined)){
        for(const id of candidates)grouped.add(id);
        continue;
      }
      const lost=candidates.find(id=>(id===uninstalled||activeVersions.get(id)===true)&&!versionInstalled(id));
      const installed=candidates.filter(versionInstalled);
      let active=activeVersion(user,candidates);
      if(lost!==undefined&&installed.length){
        if(preferenceValue(user,'primary.'+lost,false))await savePreference(user,'primary.'+lost,false);
        active=follow=activeVersion(user,installed);
      }else if(!installed.length&&!preferenceValue(user,'primary.'+active,false)){
        // Nothing to switch to: keep the version already being shown.
        active=lost??candidates.find(id=>activeVersions.has(id))??active;
      }
      actives.set(active,versionInstalled(active));
      for(const id of candidates){
        grouped.add(id);
        if(id===active){if(hiddenByUs(id))show.push(id);}
        else if(!isHidden(id))hide.push(id);
      }
    }
    // Restore versions that no longer have a duplicate.
    for(const [key,value] of Object.entries(state.entries)){
      const id=Number(key.match(/^grouped\.(\d+)$/)?.[1]);
      if(id&&value===true&&!grouped.has(id)&&libraryOverview(id))show.push(id);
    }
    // Record ownership before hiding, so an interrupted run can still be undone.
    for(const id of hide)if(!hiddenByUs(id))await savePreference(user,'grouped.'+id,true);
    await setVersionsHidden(hide,true);
    await setVersionsHidden(show,false);
    for(const id of show)await savePreference(user,'grouped.'+id,false);
    versionCounts.clear();
    for(const [id,count] of counts)versionCounts.set(id,count);
    activeVersions.clear();
    for(const [id,installed] of actives)activeVersions.set(id,installed);
    if(follow!==undefined)openGamePage(follow);
    notifyShortcutPrivacy(user);
  }
  const privacyListeners=new Set();
  function notifyShortcutPrivacy(user,key){
    for(const listener of privacyListeners)listener(user,key);
  }
  const privacyTypes=new WeakMap();
  let privacyIcon,privacyIconLoading;
  function loadPrivacyIcon(){
    if(privacyIcon||privacyIconLoading)return;
    const url=steamModules().urls.find(item=>item.includes('chunk~6780060d19.js'));
    if(!url)return;
    privacyIconLoading=import(url).then(module=>{
      privacyIcon=module.an;
      notifyShortcutPrivacy(currentSteamAccount());
    }).catch(error=>log('Private icon',error)).finally(()=>{privacyIconLoading=undefined;});
  }
  function useShortcutPrivacy(id){
    const React=window.SP_REACT;
    const account=currentSteamAccount(),key=invisibleKey(id);
    const [,refresh]=React.useState(0);
    React.useEffect(()=>{
      let active=true;
      const update=(user,changed)=>{
        if(active&&user===account&&(!changed||key===changed))refresh(n=>n+1);
      };
      privacyListeners.add(update);
      if(account)loadPreferences(account).then(()=>update(account,key)).catch(error=>log('Privacy',error));
      return()=>{active=false;privacyListeners.delete(update);};
    },[account,key]);
    return preferenceValue(account,key,false);
  }
  function shortcutPrivacyType(type,props){
    if(typeof type!=='function'||!window.SP_REACT?.useEffect)return type;
    const menu=props?.rgApps?.length===1;
    const id=Number(menu?props.rgApps[0]?.appid:props?.overview?.appid)>>>0;
    // Menus of Steam games are also patched, to offer their other versions.
    if(!id)return type;
    if(privacyTypes.has(type))return privacyTypes.get(type);
    const source=String(type);
    let replacement=type;
    if(menu&&source.includes('MarkAsPrivate_NoShortcuts')&&source.includes('UnmarkAsPrivate')){
      replacement=function ShortcutPrivateAction(args){
        const native=type(args);
        const appid=Number(args.rgApps[0].appid)>>>0;
        const enabled=useShortcutPrivacy(appid);
        if(stopped)return native;
        if(appid<0x80000000||!native)return native;
        const label=enabled?barText('#GameAction_UnmarkAsPrivate','Unmark as Private'):
          barText('#GameAction_MarkAsPrivate','Mark as Private');
        const onSelected=async()=>{
          const user=currentSteamAccount(),key=invisibleKey(appid);
          try{
            await loadPreferences(user);
            const current=preferenceValue(user,key,false);
            if(current===undefined)throw Error('Steam account changed.');
            await savePreference(user,key,!current);
          }catch(error){showGlobalToast('privacy-error',error.message,{duration:5000});}
        };
        return window.SP_REACT.cloneElement(native,{disabled:enabled===undefined||!stopInvisibleLaunch,onSelected},label);
      };
    }else if(!menu&&source.includes('GameAction_ThisAppIsPrivate')&&source.includes('D94126')){
      replacement=function ShortcutPrivateBadge(args){
        const appid=Number(args.overview.appid)>>>0;
        const enabled=useShortcutPrivacy(appid);
        const React=window.SP_REACT,h=React.createElement;
        React.useEffect(()=>{if(enabled&&appid>=0x80000000)loadPrivacyIcon();},[enabled,appid]);
        // Rendered as an element so the native hooks stay in their own component.
        const badge=appid<0x80000000?h(type,args):privacyBadge(enabled);
        const count=!stopped&&versionCounts.get(appid);
        if(!count)return badge;
        return h(React.Fragment,null,h(VersionButton,{appid,count}),badge);
      };
      function privacyBadge(enabled){
        const h=window.SP_REACT.createElement;
        if(!enabled||stopped)return null;
        const title=barText('#GameAction_ThisAppIsPrivate','This game is private');
        return h('div',{className:'vVf8-FxYAQQ-',title,'aria-label':title},
          h('svg',{viewBox:'0 0 16 16',fill:'none'},h('circle',{cx:8,cy:8,r:8,fill:'#D94126'})),
          privacyIcon?h(privacyIcon,{className:'qozH2zjxVj0-'}):
            h('svg',{viewBox:'0 0 16 16',className:'qozH2zjxVj0-',fill:'none',stroke:'currentColor',strokeWidth:1.6},
              h('path',{d:'M1 8Q8 -1 15 8Q8 17 1 8M2 14L14 2'}),h('circle',{cx:8,cy:8,r:2})));
      }
    }
    privacyTypes.set(type,replacement);
    return replacement;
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
      if([...runningShortcuts()].some(id=>preferenceValue(current.account,invisibleKey(id),false)!==false))return;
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
      if(!/^\d{1,20}$|^-\d{1,10}$/.test(gameId))return original.apply(this,args);
      const number=BigInt(gameId);
      const id=Number(number>0xffffffffn?number>>32n:number)>>>0;
      if(id<0x80000000)return original.apply(this,args);
      if(!account){
        notify('Launch cancelled. Steam account is unavailable.');
        return;
      }
      const invisible=preferenceValue(account,invisibleKey(id),false);
      if(invisible===undefined){
        const target=this;
        return loadPreferences(account).then(()=>{
          if(stopped||account!==currentSteamAccount())return;
          return runGame.apply(target,args);
        },()=>{
          if(!stopped&&account===currentSteamAccount())
            notify('Launch cancelled. Could not load privacy settings.');
        });
      }
      if(!invisible)return original.apply(this,args);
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
      if(!session.readyAt||Date.now()<session.readyAt)notify('Waiting for Invisible status before launching\u2026');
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
    const account=currentSteamAccount(),key=invisibleKey(appid);
    const invisible=useShortcutPrivacy(appid)===true;
    const [privacyReady,setPrivacyReady]=React.useState(false);
    const privacySaving=React.useRef(false);
    React.useEffect(()=>{
      let active=true;
      setPrivacyReady(false);
      loadPreferences(account).then(()=>{
        if(!active)return;
        setPrivacyReady(true);
      }).catch(error=>{
        if(active)setError(error.message||'Could not load privacy settings.');
      });
      return()=>{active=false;};
    },[account,key]);
    async function changeInvisible(value){
      if(!privacyReady||privacySaving.current)return;
      privacySaving.current=true;
      setError('');
      try{
        await savePreference(account,key,value);
      }catch(error){
        setError(error.message||'Could not save the Invisible setting.');
      }finally{
        privacySaving.current=false;
      }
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
      ui.status('Hidden games are available under View \u2192 Hidden Games. Friends can still see when you play.'),
      !available?ui.status('Steam library controls are unavailable.',{role:'alert'}):null),
      ui.section('Friends',
        ui.toggle(phalkMenuLabel('Appear invisible while playing this game'),invisible,changeInvisible,{disabled:!account||!stopInvisibleLaunch||!privacyReady}),
        ui.status('Launch from the Steam library. Your whole account appears offline to friends. The plugin waits 2 seconds after Steam confirms Invisible before launching, then 2 seconds after you quit before restoring your status.'),
        !stopInvisibleLaunch?ui.status('Steam launch controls are unavailable.',{role:'alert'}):null,
        error?ui.status(error,{role:'alert'}):null));
  }
  const privacyRoute='/app/:appid/properties/privacy';
  const cloudRoute='/app/:appid/properties/phalklibrary-cloud-saves';
  const manualRoute='/app/:appid/properties/phalklibrary-manual-achievements';
  function addPropertyPages(tabs,appid,nativePage){
    const React=window.SP_REACT;
    const base=nativePage.match(gamePropertiesPath)[0].replace(/\/$/,'');
    const route='/app/:appid/properties/phalklibrary';
    const link=base+'/phalklibrary';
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
    const manualRow=rows.get(Number(appid)>>>0);
    const showManualTab=isManualRow(manualRow)&&manualRow.manualOptIn===true;
    if(appid>0&&showManualTab&&!tabs.some(tab=>tab?.route===manualRoute)){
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
  function refreshPropertyTabNavigation(tabs,nativePage,navigate){
    const alternate=tabs.find(tab=>tab?.link&&tab.link!==nativePage&&tab.route!==privacyRoute&&
      tab.route!==manualRoute&&tab.route!==cloudRoute&&!String(tab.route||'').includes('/phalklibrary'));
    if(!alternate){navigate(nativePage);return;}
    navigate(alternate.link);
    setTimeout(()=>{if(!stopped)navigate(nativePage);},0);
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
        let tabsChanged=false;
        const manualTab=record.tabs.find(tab=>tab.route===manualRoute);
        const currentManualRow=rows.get(Number(appid)>>>0);
        if(manualTab&&!(isManualRow(currentManualRow)&&currentManualRow.manualOptIn===true)){
          const index=tabs.indexOf(manualTab);
          if(index>=0)tabs.splice(index,1);
          record.tabs=record.tabs.filter(tab=>tab!==manualTab);
          tabsChanged=true;
        }
        const cloudTab=record.tabs.find(tab=>tab.route===cloudRoute);
        if(cloudTab&&tabs.includes(cloudTab)&&!supportsCloudSavesApp(appid)){
          tabs.splice(tabs.indexOf(cloudTab),1);
          record.tabs=record.tabs.filter(tab=>tab!==cloudTab);
          if(nativePage===cloudTab.link)navigate(tabs.find(tab=>tab?.link)?.link);
          continue;
        }
        const added=addPropertyPages(tabs,appid,nativePage);
        if(added.length){record.tabs.push(...added);tabsChanged=true;}
        if(tabsChanged)refreshPropertyTabNavigation(tabs,nativePage,navigate);
        continue;
      }
      const added=addPropertyPages(tabs,appid,nativePage);
      if(!added.length)continue;
      propertyPageLists.set(tabs,{tabs:added,navigate,page:nativePage});
      refreshPropertyTabNavigation(tabs,nativePage,navigate);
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
      if(metaEl)metaEl.textContent='Executable: '+pathLeaf(executable)+' \u00b7 Folder: '+folder;
      const listEl=doc.getElementById('list');
      const inputEl=doc.getElementById('q');
      const customEl=doc.getElementById('customName');
      const renderItems=items=>{
        listEl.innerHTML='';
        const all=[...(Array.isArray(items)?items.filter(isIgdbMainGame).sort(rankIgdbPopularity).slice(0,10):[]),localOption];
        for(const game of all){
          const btn=doc.createElement('button');
          btn.type='button';
          btn.textContent=game.name+(game.release_date?' \u00b7 '+String(game.release_date).slice(0,4):'');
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
      const description=doc.createElement('div');description.textContent='Executable: '+pathLeaf(executable)+' \u00b7 Folder: '+folder;description.style.cssText='color:#b8bcbf';
      const list=doc.createElement('div');list.style.cssText='display:grid;gap:6px;overflow:auto;min-height:0';
      const buttons=[];let closed=false;
      const close=()=>{if(closed)return;closed=true;host.remove();};
      const cancel=doc.createElement('button');cancel.textContent='Cancel';cancel.style.cssText='align-self:flex-end;padding:9px 18px;border:0;border-radius:3px;background:#465565;color:white;cursor:pointer';cancel.onclick=close;
      const selected=new Promise(resolve=>{
        const localOption={id:null,name:'Add as local game: '+(base||pathLeaf(executable)),_isLocal:true};
        const options=[...results,localOption];
        for(const item of options){
          const option=doc.createElement('button');option.type='button';option.textContent=item.name+(item.release_date?' \u00b7 '+String(item.release_date).slice(0,4):'');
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
    if(!system?.OpenFileDialog||!apps?.GetShortcutDataForPath)throw Error('Steam\u2019s executable picker is unavailable.');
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
  async function removeGameMusic(id){
    const api=window.PhalkGameMusic;
    if(typeof api?.removeTrack!=='function')throw Error('Game music is not ready yet.');
    const response=await api.removeTrack(String(id));
    if(!response?.ok)throw Error(response?.error||'Could not remove the saved track.');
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
      const item=React.cloneElement(anchor,{key:'phalk-import-games-item',onSelected:launchImportGame},phalkMenuLabel('Import Game'));
      const index=children.indexOf(anchor);
      const next=children.slice();next.splice(index+1,0,item);
      return React.cloneElement(rendered,null,...next);
    }
    wrappedAddGameMenus.set(original,AddGameSubmenu);
    return AddGameSubmenu;
  }
  function pickRandomGame(){
    const games=window.collectionStore?.GetCollectionForAppType?.(1)?.visibleApps;
    if(!games?.length){
      showGlobalToast('random-game','No visible games in your library.');
      return;
    }
    const game=games[Math.floor(Math.random()*games.length)];
    if(!openGamePage(game.appid,true))showGlobalToast('random-game','Could not open the game page.');
  }
  // Steam's library list selects the game of the current route.
  function openGamePage(gameId,keepHistory){
    const ui=window.SteamUIStore;
    const history=ui?.WindowStore?.MainWindowInstance?.History||ui?.ActiveWindowInstance?.History||window.tempNavStore?.m_history;
    const appid=Number(gameId)>>>0;
    const navigator=ui?.ActiveWindowInstance?.Navigator||ui?.WindowStore?.MainWindowInstance?.Navigator;
    if(ui?.MainInstanceUIMode===4&&typeof navigator?.App==='function'){navigator.App(appid);return true;}
    // Replacing avoids going back to a version that is now hidden.
    const go=keepHistory?history?.push||history?.replace:history?.replace||history?.push;
    if(!go)return false;
    go.call(history,'/library/app/'+appid);
    return true;
  }
  function randomGameMenuProps(props){
    const children=props?.children;
    if(window.SteamUIStore?.MainInstanceUIMode!==4||!props?.label||!Array.isArray(children))return props;
    // The root menu has two action groups for the same game. Manage has only one.
    const groups=children.filter(child=>child?.props?.rgApps?.length===1);
    if(groups.length<2||groups[0].props.rgApps[0].appid!==groups[1].props.rgApps[0].appid)return props;
    const key='phalk-random-game';
    if(children.some(child=>child?.key===key))return props;
    const index=children[0]?1:0;
    const item=children.find(child=>typeof child?.props?.onSelected==='function');
    if(!item)return props;
    const action=window.SP_REACT.createElement(item.type,{key,onSelected:pickRandomGame},phalkMenuLabel('Pick Random Game'));
    const next=children.slice();
    next.splice(index,0,action);
    return {...props,children:next};
  }
  function phalkMenuLabel(label){
    const React=window.SP_REACT;
    return React.createElement('span',{style:{display:'flex',alignItems:'center',justifyContent:'space-between',gap:'16px',width:'100%'}},
      label,React.createElement('small',{style:{fontSize:'9px',opacity:0.75,whiteSpace:'nowrap'}},'Phalk NSL'));
  }
  function gamesMenuProps(props){
    const items=props?.menuItems;
    if(!Array.isArray(items)||!items.some(item=>item?.name==='#Menu_AddNonSteam')||items.some(item=>item?.phalkImportGame))return props;
    const next=items.slice();
    const library=next.findIndex(item=>item?.name==='#Menu_ViewLibrary');
    next.splice(library+1,0,
      {name:'Pick Random Game',children:phalkMenuLabel('Pick Random Game'),onClick:pickRandomGame});
    const addGame=next.findIndex(item=>item?.name==='#Menu_AddNonSteam');
    next.splice(addGame+1,0,
      {name:'Import Game',children:phalkMenuLabel('Import Game'),phalkImportGame:true,onClick:launchImportGame});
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
      if(!stopped&&(props?.rgApps||props?.overview))type=shortcutPrivacyType(type,props);
      if(!stopped&&props?.item&&typeof props.strName==='string')type=downloadListType(type,props);
      if(!stopped&&isAddGameSubmenu(type))type=wrapAddGameSubmenu(type);
      if(!stopped&&props?.details)type=cloudStatusRow(type,props.details);
      if(!stopped&&type==='span'&&window.SteamUIStore?.MainInstanceUIMode===4)props=bigPictureCloudLabel(props);
      if(!stopped&&props?.pages)props=propertyRouterProps(props);
      if(!stopped)props=gamesMenuProps(props);
      if(!stopped&&props?.label)props=randomGameMenuProps(props);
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
      if(window.SteamUIStore?.MainInstanceUIMode!==4&&shortcutWindowTimer===undefined)observeShortcutWindows();
      extendGameProperties();
    }catch(error){log('Game properties',error);}
    propertyTimer=setTimeout(watchGameProperties,350);
  }
  // Adapt only shortcut controller metadata; restore the original values on unload.
  let controllerMap,controllerMapUndo;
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
  function publishOverview(app,update){
    const apps=window.appStore?.m_mapApps;
    const id=Number(app.appid)>>>0;
    const key=apps?.get(id)===app?id:id|0;
    if(!apps?.set||apps.get(key)!==app)return app;
    const next=app.BHasObservables?.()?Object.assign(new app.constructor(),app):
      Object.create(Object.getPrototypeOf(app),Object.getOwnPropertyDescriptors(app));
    const play=playOriginal.get(id|0),metadata=metadataOriginal.get(id);
    if(play?.app===app)play.app=next;
    if(metadata?.overview===app)metadata.overview=next;
    if(controllerSaved.has(app))controllerSaved.set(next,controllerSaved.get(app));
    update?.(next);
    apps.set(key,next);
    controllerSaved.delete(app);
    return next;
  }
  function publishController(apps,key,app,target){
    if(!target)return;
    if(!controllerChanged(target)){writeController(app,target);return;}
    publishOverview(app,next=>writeController(next,target));
  }
  const storeOverviewHandlers=new Set();
  function observeStoreOverviews(handler){
    storeOverviewHandlers.add(handler);
    watchControllerMap(window.appStore?.m_mapApps);
    return ()=>storeOverviewHandlers.delete(handler);
  }
  function watchControllerMap(apps){
    if(apps===controllerMap)return;
    controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=apps;
    if(typeof apps?.intercept_==='function')controllerMapUndo=apps.intercept_(change=>{
      // Steam replaces the entire overview during startup and partial updates.
      if(!stopped&&change.newValue&&(Number(change.newValue.appid)>>>0)>=0x80000000){
        for(const handler of storeOverviewHandlers){
          try{handler(change.newValue);}catch(error){log('Incoming store overview',error);}
        }
      }
      try{if(change.newValue&&!stopped&&linksReady&&(Number(change.newValue.appid)>>>0)===viewedApp()){const target=controllerTarget(change.newValue);if(target)writeController(change.newValue,target);}}
      catch(e){log('Incoming controller metadata',e);}
      return change;
    });
  }
  function stopControllers(){
    restoreControllerPanel();controllerPanelStoreUndo?.();controllerPanelStoreUndo=undefined;controllerPanelStore=undefined;controllerMapUndo?.();controllerMapUndo=undefined;controllerMap=undefined;
    const apps=window.appStore?.m_mapApps;if(!apps)return;
    for(const [key,app] of [...apps])if(controllerSaved.has(app)){
      const target=controllerTarget(app);if(target)publishController(apps,key,app,target);
    }
  }
  // Controller categories are cached in memory only.
  function syncSelectedController(id){
    const key=Number(id)>>>0,apps=window.appStore?.m_mapApps;
    if(key<0x80000000||!apps||!linksReady)return;
    watchControllerMap(apps);
    const mapKey=apps.has(key)?key:key|0,app=apps.get(mapKey);
    if(!app)return;
    const target=controllerTarget(app);
    if(target&&controllerChanged(target))publishController(apps,mapKey,app,target);
  }
  function cachedControllerDetails(native){
    return controllerCache.get(native);
  }
  function controllerDetails(native){
    if(controllerPending.has(native)||Date.now()<(controllerRetry.get(native)||0))return;
    controllerPending.add(native);controllerRetry.set(native,Date.now()+300000);
    Promise.resolve().then(()=>loadSteamDetails(native)).then(data=>{
      if(stopped||data?.error||!Array.isArray(data?.categories))return;
      const categories=data.categories.map(x=>Number(x.id)).filter(Number.isInteger),at=Date.now();
      controllerCache.set(native,{at,categories:new Set(categories)});
      // Compatibility uses the same cached details as the game page.
      syncSelectedController(viewedApp());
    }).catch(e=>log('Controller metadata',e)).finally(()=>controllerPending.delete(native));
  }
  const qolSettings={
    get autoLink(){
      return preferenceValue(currentSteamAccount(),'autoLink',true)===true;
    },
    get achievementToasts(){
      return preferenceValue(currentSteamAccount(),'achievementToasts',true)===true;
    }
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
      const preferenceSaving=React.useRef(false);
      const user=currentSteamAccount();
      const [preferencesReady,setPreferencesReady]=React.useState(false);
      React.useEffect(()=>{
        let active=true;
        setPreferencesReady(false);
        loadPreferences(user).then(()=>{
          if(!active)return;
          setSettings({...qolSettings});
          setPreferencesReady(true);
        }).catch(error=>{
          if(active)setStatus(error.message||'Could not load settings.');
        });
        return()=>{active=false;};
      },[user]);
      async function change(key,value) {
        if(!preferencesReady||preferenceSaving.current)return;
        preferenceSaving.current=true;
        setStatus('');
        try{
          await savePreference(user,key,value);
          setSettings({...qolSettings});
          if(key==='autoLink'&&value&&linksReady)autoLinkViewed();
        }catch(error){
          setStatus(error.message||'Could not save the setting.');
        }finally{
          preferenceSaving.current=false;
        }
      }
      async function cleanUp() {
        if(cleaning)return;
        setCleaning(true);setCleanupStatus('');
        try {
          const user=currentSteamAccount();
          if(!user)throw Error('Steam account is unavailable.');
          if(frontendCacheCleaning)return;
          frontendCacheCleaning=true;
          frontendCaches.clear();
          try{
            for(const [namespace,policy] of Object.entries(frontendCachePolicies)){
              if(stopped||currentSteamAccount()!==user)
                throw Error('Steam account changed during cleanup.');
              const result=await rpc('ClearFrontendCache',{
                payload:JSON.stringify({
                  account:policy.account?user:'global',namespace
                })
              });
              if(!result?.ok)throw Error(result?.error||'Could not clear '+namespace+' cache.');
            }
            achievementSourceMemory.clear();
            logoPositions.clear();
            pendingLogoPositions.clear();
            controllerCache.clear();
            gallery.clear();
            restoredRows.clear();
            scanDue.clear();
            setCleanupStatus('Plugin cache cleared. Restart Steam to rebuild all in-memory caches.');
          }finally{
            frontendCacheCleaning=false;
          }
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
      const checkbox=(key,label)=>ui.toggle(label,settings[key],value=>change(key,value),{disabled:!preferencesReady});
      const accordion=(label,description,...children)=>settingsSection(label,label==='Library preferences',
        description?[ui.status(description),...children]:children);
      const Music=window.PhalkGameMusic?.SettingsPanel;
      return h('div',{ref:useStableSettingsWidth(),style:formStyles.page},
        ui.heading('Phalk Non-Steam Library','h2'),
        ui.section('Library preferences',
          checkbox('autoLink','Automatically link shortcuts to Steam games')),
        accordion('Achievement notifications','',
          checkbox('achievementToasts','Show achievement notifications during gameplay'),
          ui.button(testing?'Finding an achievement...':'Test popup',{primary:true,disabled:testing,onClick:test}),
          ui.status(status,{role:'status','aria-live':'polite'})),
        accordion('External accounts','',
          h(EpicAchievementsSettings),h(GOGAchievementsSettings),h(RetroAchievementsSettings)),
        window.PhalkEpicGames?.settingsSection?.(),
        window.PhalkGOG?.settingsSection?.(),
        accordion('Game music','',
          Music?h(Music):ui.status('Game music is unavailable.')),
        accordion('Maintenance','',
          ui.status('Clear disposable plugin frontend caches for the current account and shared IGDB lookups. Steam playtime, shortcuts, artwork, manual achievements, posts, settings, connected accounts, game links, and music are preserved.'),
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
  window.PhalkNonSteamLibrary={refresh:()=>scan(true),syncDuplicateGroups,phalkMenuLabel,callBackend,writeLaunch,refreshPlayBar,publishOverview,observeStoreOverviews,createLibraryCache,setStoreShortcutIcon,restoreCloudPreferences,linkAndDownloadStoreArt,cancelLinkAndDownloadStoreArt:cancelStoreArtworkBatch,showToast:showGlobalToast,clearToast:id=>showGlobalToast(id,''),formStyles,settingsSection,useSettingsUI,createSettingsUI,settingsControlExports,onDismount(){stopped=true;restoreDownloadDetails();achievementLifetimeRegistration?.unregister?.();achievementLifetimes.clear();stopInvisibleLaunch?.();stopFriendIcons();stopBarPanels();restorePowerMenu?.();syncInstallSize(0);for(const item of globalToastState.items.values())clearTimeout(item.timer);globalToastState.items.clear();globalToastState.node?.remove();globalToastState.node=null;for(const restore of achievementIconObservers.values())restore();for(const id of [...rows.keys()])unpublishManualRow(id,true,true);restoreAllNativeQueries();restoreNativeProgress();removeLibrarySettings();stopControllers();restoreShortcutClassification();window.PhalkGameMusic?.onDismount?.();removeGameProperties();clearTimeout(runningTimer);runningSessions.clear();for(const id of cloudWatches.keys())clearCloudWatch(id);clearTimeout(panelTimer);clearTimeout(scanTimer);clearTimeout(nativeTimer);clearTimeout(linkTimer);friendsGameplayInfoDispose?.();activityDispose?.();restoreActivityLinks?.();restoreLibraryUrls?.();restoreIconUrlResolver();for(const undo of communityLoaders.values())undo();communityLoaders.clear();for(const timer of communityLayoutTimers)clearTimeout(timer);communityLayoutTimers.clear();for(const gallery of communityLayoutElements){const original=communityLayoutOriginals.get(gallery);if(original){gallery.style.width=original.width;gallery.style.maxWidth=original.maxWidth;gallery.style.boxSizing=original.boxSizing;gallery.style.flexWrap=original.flexWrap;}}communityLayoutElements.clear();stopHomePlaytime();for(const id of metadataOriginal.keys())restoreMetadata(id);for(const off of subscriptions.values())try{off?.()}catch{};}};
  // Queue local reads before scans and store requests can occupy the backend.
  loadFrontendCache('library');
  const initialGame=viewedApp();
  if(initialGame>=0x80000000){
    loadFrontendCache('achievements');
    loadFrontendCache('definitions');
    loadActivityCache();
  }
  installPowerMenu().catch(error=>log('Power menu',error));
  installLibraryUrls();
  classifyLibraryShortcuts(window.appStore?.m_mapApps);
  try{watchControllerPanelDetails();}catch(e){log('Controller panel initialization',e);}
  loadBarLabels().catch(error=>log('Details bar captions',error));
  try{watchBarPanels();}catch(e){log('Details bar',e);}
  log('Standalone frontend started');
  observeStoreOverviews(newValue=>trackDuplicateChange({newValue}));
  panelTimer=setTimeout(watchSelectedShortcut,0);
  nativeTimer=setTimeout(updateNative,0); scanTimer=setTimeout(scan,0);
  let achievementLifetimeRegistration;
  try{
    achievementLifetimeRegistration=window.SteamClient?.GameSessions?.RegisterForAppLifetimeNotifications?.(trackAchievementLifetime);
  }catch(error){log('Achievement lifetime tracking',error);}
  runningTimer=setTimeout(scanRunning,0);
  playTimer=setTimeout(refreshPlaytime,0);
  loadLinks().then(()=>{if(!stopped){linksReady=true;syncShortcutLibraryLinks();syncSelectedController(viewedApp());publishLibraryData();refreshViewedMetadata();autoLinkViewed();}}).catch(e=>console.warn('[PhalkLocalAchievements] links',e));
  linkTimer=setTimeout(refreshViewedMetadata,0);
  propertyTimer=setTimeout(watchGameProperties,0);
  const waitingStores=new Set(['epic','gog']);
  let releaseMusic;
  const musicReady=new Promise(resolve=>{releaseMusic=resolve;});
  const musicTimer=setTimeout(releaseMusic,2000);
  window.PhalkNonSteamLibrary.storeReady=source=>{
    waitingStores.delete(source);
    if(!waitingStores.size){
      clearTimeout(musicTimer);
      releaseMusic();
    }
  };
  startGameMusic(window.appStore?.allApps?.length?musicReady:undefined);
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
  let shortcutOwner='',shortcutDiscovery,verifiedOwner='';

  const api=window.MILLENNIUM_API;
  const appIds=new Map();
  let games=[], defaultInstallPath='', configuredInstallPath='', autoAddNewGamesEnabled=false, stopped=false, patchUndo=[], statusTimer, menuTimer, settingsTimer, startTimer, autoAddLoadTimer, autoAddTimer, lastJob, settingsSection, addAllRunning=false, autoAddRunning=false,artCancelRequested=false,storeArtRunning=false,storeArtStatusMessage='';
  const storeArtStatusListeners=new Set();
  function publishStoreArtStatus(message,running=storeArtRunning){
    storeArtStatusMessage=String(message||'');
    storeArtRunning=running===true;
    for(const listener of storeArtStatusListeners)try{listener(storeArtStatusMessage,storeArtRunning);}catch{}
  }
  // Shortcut identity is reconstructed from Steam.
  const accountId=()=>String((window.friendStore?.currentUserSteamID||window.appStore?.m_cm?.steamid)?.GetAccountID?.()||'');
  function decodeResult(value){
    if(value&&typeof value==='object'&&'returnValue'in value)value=value.returnValue;
    if(typeof value==='string'){try{value=JSON.parse(value);if(typeof value==='string')value=JSON.parse(value);}catch{}}
    return value;
  }
  function rpc(action,extra={}) {
    const client=typeof Millennium!=='undefined'?Millennium:(window.Millennium||api?.Millennium);
    if(!client?.callServerMethod) throw Error('Millennium backend RPC is unavailable.');
    const args={payload:JSON.stringify({account:accountId(),action,...extra})};
    const shared=window.PhalkNonSteamLibrary?.callBackend;
    const task=shared?shared(client,rpcName,args):client.callServerMethod('PhalkNonSteamLibrary',rpcName,args);
    return Promise.resolve(task).then(decodeResult);
  }
  function launchArguments(launch, name){
    const executable=String((isGog?launch.executable:launch.powershell)||'').replace(/\//g,'\\');
    const script=isGog?launch.script:String(launch.script||'').replace(/\//g,'\\');
    return '--headless "'+executable+'" -NoProfile -ExecutionPolicy Bypass -File "'+script+'" launch "'+name+'"';
  }
  async function requireShortcutDiscovery(){
    const user=accountId();
    if(!user||!await discoverShortcuts(true)||
        stopped||accountId()!==user)
      throw Error('Steam shortcut discovery is incomplete. Please try again when the library is ready.');
  }
  function savedInstallPath(){return String(configuredInstallPath||defaultInstallPath||'').trim();}
  const libraryCache=window.PhalkNonSteamLibrary.createLibraryCache(source,accountId,()=>{
    if(stopped)return;
    if(libraryCache.ready&&appIds.size){
      patchUndo.push(libraryCache.hydrateSteam(appIds,refreshSteam));
      loadInstalledState();
    }
  });
  const installedPaths=libraryCache.paths;
  const jobListeners = new Set();
  function byId(id){
    if(libraryCache.restore()){
      games=[];
      cachedNames.clear();
      clearTimeout(startTimer);
      startTimer=setTimeout(loadInstalledState,0);
    }
    const cached=cachedNames.get(Number(id)>>>0);
    const name=cached!==undefined&&appIds.get(cached)===Number(id)>>>0?cached:shortcutName(id);
    if(name===undefined)return;
    const game=games.find(row=>row.app_name===name);
    if(game)return game;
    const path=installedPaths.get(name);
    return {app_name:name,title:libraryCache.titles.get(name)||name,
      installed:path?true:libraryCache.ready?false:undefined,install_path:path||''};
  }
  function installState(id){return byId(id)?.installed;}
  function isStoreShortcut(id){
    const key=Number(id)>>>0;
    return accountId()===shortcutOwner&&(cachedNames.has(key)||shortcutName(key)!==undefined);
  }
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
    await requireShortcutDiscovery();
    let id=appIds.get(name);
    if(!id||!overviewFor(id)){
      id=await createStoreShortcut(updated,launch);
      if(!id)throw Error('Steam did not create the '+storeName+' shortcut.');
    }
    else await updateShortcut(id,updated,launch);
    await addToCollection([id]);refreshSteam();return id;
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
    const user=accountId();
    if(stopped||!user)return false;
    if(shortcutOwner!==user){
      appIds.clear();
      cachedNames.clear();
      shortcutOwner=user;
      verifiedOwner='';
      shortcutDiscovery=undefined;
    }
    if(window.appStore?.m_bIsInitialized!==true||!window.appStore?.allApps)return false;
    if(shortcutDiscovery)return shortcutDiscovery;
    if(!force&&appIds.size)return true;

    const task=(async()=>{
      const candidates=(window.appStore?.allApps||[])
        .map(app=>Number(app.appid)>>>0)
        .filter(id=>id>=0x80000000);
      const discovered=new Map();
      let incomplete=false;
      for(let start=0;start<candidates.length;start+=20){
        const batch=candidates.slice(start,start+20);
        const details=await Promise.all(batch.map(readShortcut));
        if(stopped||accountId()!==user||shortcutOwner!==user)return false;
        batch.forEach((id,index)=>{
          const item=details[index];
          if(!item){incomplete=true;return;}
          const exe=String(item.strShortcutExe||'').replace(/"/g,'').toLowerCase();
          const args=String(item.strShortcutLaunchOptions||item.strLaunchOptions||'');
          if(!/(^|[\\/])conhost\.exe$/i.test(exe)||!args.includes('--headless'))return;
          const script=args.match(/(?:^|\s)-File\s+"([^"]+)"/i);
          if(!script||script[1].split(/[\\/]/).pop().toLowerCase()!==source+'-launch.ps1')return;
          const match=args.match(/(?:^|\s)launch\s+"([^"]+)"(?:\s|$)/i);
          if(match&&!discovered.has(match[1]))discovered.set(match[1],id);
        });
        const added=new Map();
        for(const [name,id] of discovered){
          if(appIds.get(name)!==id){
            appIds.set(name,id);
            added.set(name,id);
          }
        }
        if(added.size&&libraryCache.ready)refreshSteam(undefined,added);
      }
      if(stopped||accountId()!==user||shortcutOwner!==user)return false;
      if(!incomplete){
        verifiedOwner=user;
        appIds.clear();
      }
      for(const [name,id] of discovered)appIds.set(name,id);
      if(!incomplete&&libraryCache.ready)refreshSteam();
      return !incomplete;
    })();
    shortcutDiscovery=task;
    try{return await task;}
    finally{if(shortcutDiscovery===task)shortcutDiscovery=undefined;}
  }
  const overviewStatus=new WeakMap();
  const cachedNames=new Map();
  function applyStoreOverview(app){
    if(stopped||!libraryCache?.ready||accountId()!==shortcutOwner)return;
    const id=Number(app?.appid)>>>0;
    if(id<0x80000000)return;
    const name=cachedNames.get(id);
    if(name!==undefined)syncOverview(app,name);
  }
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
  function syncOverview(overview,cachedName){
    const game=byId(overview?.appid)??(cachedName===undefined?undefined:{
      app_name:cachedName,installed:installedPaths.has(cachedName)
    });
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
  function refreshSteam(activeId,subset){
    const collection=window.collectionStore;
    if(collection&&typeof collection.OnAppOverviewChange==='function'&&api?.beforePatch&&!collection[patchKey]){
      const undo=api.beforePatch(collection,'OnAppOverviewChange',args=>{
        const apps=args?.[0];
        if(Array.isArray(apps))for(const app of apps)applyStoreOverview(app);
      });
      collection[patchKey]=true;patchUndo.push(()=>{undo?.();delete collection[patchKey];});
    }
    publishDownloadItem();
    const changed=[];
    const ids=subset||appIds;
    if(!subset)cachedNames.clear();
    for(const [name,id] of ids)cachedNames.set(Number(id)>>>0,name);
    for(const [name,id] of ids){
      const overview=overviewFor(id);
      const data=localDownloadData(overview);
      const before=data&&[data.display_status,data.status_percentage,data.installed].join(':');
      syncOverview(overview,name);
      if(data&&before!==[data.display_status,data.status_percentage,data.installed].join(':')){
        const publish=window.PhalkNonSteamLibrary?.publishOverview;
        changed.push(publish?.(overview)??overview);
      }
    }
    if(changed.length)collection?.OnAppOverviewChange?.(changed,[]);
    if(activeId!==undefined)window.PhalkNonSteamLibrary?.refreshPlayBar?.(activeId,syncOverview);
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
      if(child?.key==='Uninstall')return React.cloneElement(child,undefined,window.PhalkNonSteamLibrary.phalkMenuLabel('Uninstall'));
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
              if(game.installed)children.push(React.createElement(Item,{key:'PhalkUpdate',onSelected:()=>startOperation('update',game).catch(reportError)},window.PhalkNonSteamLibrary.phalkMenuLabel(game.update_available?'Update available':'Check for updates')));
              if(game.installed)children.push(React.createElement(Item,{key:'PhalkRepair',onSelected:()=>startOperation('repair',game).catch(reportError)},window.PhalkNonSteamLibrary.phalkMenuLabel('Repair')));
              if(hasUninstall(children))return React.cloneElement(group,undefined,...labelUninstall(children,React));
              // Steam confirms the action before calling OpenUninstallWizard.
              const onSelected=this.GetOnSelectFunctionForAppActions('Uninstall',apps,client);
              const item=React.createElement(Item,{key:'Uninstall',onSelected},window.PhalkNonSteamLibrary.phalkMenuLabel('Uninstall'));
              return React.cloneElement(group,undefined,...children,item);
            }
            if(hasImportExisting(children))return group;
            const onSelected=()=>{
              askInstallFolder(game,doc).then(path=>{if(path)startOperation('import',game,path).catch(reportError);}).catch(reportError);
            };
            const item=React.createElement(Item,{key:'ImportExistingInstall',onSelected},window.PhalkNonSteamLibrary.phalkMenuLabel('Import Installed Game'));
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
    refreshSteam();window.PhalkNonSteamLibrary.syncDuplicateGroups?.(undefined,true);return games;
  }
  async function linkAndDownloadArt(onProgress){
    artCancelRequested=false;
    publishStoreArtStatus('Preparing '+storeName+' shortcuts...',true);
    try{
      const rows=await reload();
      if(artCancelRequested)return {total:0,completed:0,linked:0,errors:0,cancelled:true};
      await requireShortcutDiscovery();
      if(artCancelRequested)return {total:0,completed:0,linked:0,errors:0,cancelled:true};
      const items=rows.map(game=>({appid:appIds.get(game.app_name)})).filter(item=>item.appid);
      const run=window.PhalkNonSteamLibrary?.linkAndDownloadStoreArt;
      if(typeof run!=='function')throw Error('Bulk artwork processing is unavailable.');
      return await run(items,onProgress,()=>artCancelRequested);
    }finally{publishStoreArtStatus(storeArtStatusMessage,false);}
  }
  function cancelLinkAndDownloadArt(){
    artCancelRequested=true;
    publishStoreArtStatus('Cancellation requested. Stopping the current game...',true);
    window.PhalkNonSteamLibrary?.cancelLinkAndDownloadStoreArt?.();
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
    window.PhalkNonSteamLibrary.setStoreShortcutIcon(id,source,game.store_url);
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
      await requireShortcutDiscovery();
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
    await requireShortcutDiscovery();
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
    appIds.clear();refreshSteam();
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
      window.PhalkNonSteamLibrary.syncDuplicateGroups?.();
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

    refreshSteam(changed?appIds.get(name):undefined);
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
      const [busy,setBusy]=React.useState(()=>storeArtRunning);
      const [artRunning,setArtRunning]=React.useState(()=>storeArtRunning);
      const [message,setMessage]=React.useState(()=>storeArtStatusMessage);
      const [confirmRemove,setConfirmRemove]=React.useState(false);
      const ui=window.PhalkNonSteamLibrary?.useSettingsUI?.(React)||window.PhalkNonSteamLibrary?.createSettingsUI?.(React)||{};
      React.useEffect(()=>{
        const update=message=>setMessage(message);
        jobListeners.add(update);
        if(lastJob?.state==='running')update(lastJob.app_name+' ? '+lastJob.progress+'%');
        return ()=>jobListeners.delete(update);
      },[]);
      React.useEffect(()=>{
        const update=(value,running)=>{setMessage(value);setBusy(running);setArtRunning(running);};
        storeArtStatusListeners.add(update);
        update(storeArtStatusMessage,storeArtRunning);
        return()=>storeArtStatusListeners.delete(update);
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
          if(!storeArtStatusMessage)setMessage(value?.connected?storeName+' account connected.':'Connect '+storeName+' in External accounts first.');
        }).catch(report);
        reload().catch(report);
        return()=>{active=false;};
      },[]);
      async function refresh(){setBusy(true);setMessage('Loading the '+storeName+' library and installed games...');try{const data=await reload();setMessage(`${data.length} game(s) found.`);}catch(error){setMessage(error.message||String(error));}finally{setBusy(false);}}
      async function linkAndDownloadArt(){
        setBusy(true);setArtRunning(true);publishStoreArtStatus('Preparing '+storeName+' shortcuts...',true);
        try{
          const result=await window[globalName]?.linkAndDownloadArt?.(progress=>{
            const eta=progress.etaSeconds==null?'calculating...':progress.etaSeconds<60?'<1 min':
              progress.etaSeconds<3600?`${Math.ceil(progress.etaSeconds/60)} min`:
                `${Math.floor(progress.etaSeconds/3600)} h ${Math.ceil((progress.etaSeconds%3600)/60)} min`;
            publishStoreArtStatus(`Estimated progress: ${progress.percent}% · ETA ${eta} · ${progress.title} (${progress.index}/${progress.total})`,true);
          });
          if(result?.cancelled)publishStoreArtStatus(result.completed?`Cancelled after ${result.completed}/${result.total} ${storeName} games.`:'Cancelled before any games were processed.',false);
          else if(!result?.total)publishStoreArtStatus('No '+storeName+' shortcuts are currently in Steam. Add the games first, then run this again.',false);
          else publishStoreArtStatus(`Finished ${result.completed}/${result.total} ${storeName} games. ${result.linked} new link(s), ${result.errors} error(s).`,false);
        }catch(error){publishStoreArtStatus(error.message||String(error),false);}
        finally{setBusy(false);setArtRunning(false);}
      }
      function cancelLinkAndDownloadArt(){
        publishStoreArtStatus('Cancellation requested. Stopping the current game...',true);
        window[globalName]?.cancelLinkAndDownloadArt?.();
      }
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
          ui.button?.(artRunning?'Cancel operation':busy?'Processing...':'Download art',{
            disabled:artRunning?false:busy||!connected,onClick:artRunning?cancelLinkAndDownloadArt:linkAndDownloadArt
          }),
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
          ui.status?.(tools+' downloads automatically when first needed. Use Import Installed Game from an uninstalled '+storeName+' game context menu to register files already on disk.')));
    }
    function StoreSettings(){
      const [open,setOpen]=React.useState(false);
      const expanded=window.SteamUIStore?.MainInstanceUIMode===4;
      return window.PhalkNonSteamLibrary.settingsSection(collectionName+' Library',open,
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
    window.PhalkNonSteamLibrary.syncDuplicateGroups?.();
    startTimer=setTimeout(loadInstalledState,5*60*1000);
  }
  async function start(){
    if(stopped)return;
    const unobserve=window.PhalkNonSteamLibrary.observeStoreOverviews?.(applyStoreOverview);
    if(unobserve)patchUndo.push(unobserve);
    ensureSettingsSection();
    patchInstallActions();
    watchContextMenus();
    discoverShortcuts(true).then(complete=>{
      if(stopped||!complete||!appIds.size)return;
      if(libraryCache.ready)patchUndo.push(libraryCache.hydrateSteam(appIds,refreshSteam));
      return loadInstalledState();
    }).finally(()=>{if(!stopped)window.PhalkNonSteamLibrary?.storeReady?.(source);});
    if(stopped)return;
    loadAutoAddPreference();
  }
  window[globalName]={refresh:reload,addAll,removeAll,installState,isStoreShortcut,isPreparingDownload,...cloudControls,detectExistingInstall,importDetectedGame,linkAndDownloadArt,cancelLinkAndDownloadArt,shortcutId:name=>appIds.get(name),gameAddedDate:id=>byId(id)?.added,readShortcut,installSizeSource:id=>libraryCache.sizeSource(byId(id)),settingsSection:()=>{ensureSettingsSection();return settingsSection?.()||null;},onDismount(){stopped=true;const downloads=window.downloadsStore?.m_DownloadItems;if(downloads?.set)downloads.set('0',(downloads.get('0')||[]).filter(item=>!appIds.has(item.phalkDownloadName)));clearTimeout(statusTimer);clearTimeout(menuTimer);clearTimeout(settingsTimer);clearTimeout(startTimer);clearTimeout(autoAddLoadTimer);clearTimeout(autoAddTimer);for(const [menu,record] of menuPatches)restoreMenu(menu,record);menuPatches.clear();settingsSection=undefined;for(const undo of patchUndo.reverse())try{undo?.();}catch{};}};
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
