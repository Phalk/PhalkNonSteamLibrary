package.preload['bgm_process'] = function()
-- Run a fixed executable with separately quoted arguments; never invoke a shell.
local ffi = require('ffi')
local bit = require('bit')
ffi.cdef[[
typedef struct { unsigned long length; void *descriptor; int inherit; } BGM_SECURITY;
typedef struct { unsigned long cb; void *reserved; void *desktop; void *title; unsigned long x,y,xsize,ysize,xcount,ycount,fill,flags; unsigned short show,reserved2; void *reserved3; void *stdin_handle; void *stdout_handle; void *stderr_handle; } BGM_STARTUP;
typedef struct { void *process; void *thread; unsigned long pid,tid; } BGM_PROCESS;
int MultiByteToWideChar(unsigned int, unsigned long, const char*, int, unsigned short*, int);
void* CreateFileW(const unsigned short*, unsigned long, unsigned long, BGM_SECURITY*, unsigned long, unsigned long, void*);
int CreateProcessW(const unsigned short*, unsigned short*, void*, void*, int, unsigned long, void*, const unsigned short*, BGM_STARTUP*, BGM_PROCESS*);
int GetExitCodeProcess(void*, unsigned long*);
int TerminateProcess(void*, unsigned int);
unsigned long WaitForSingleObject(void*, unsigned long);
typedef struct {
  unsigned long attributes, creation[2], access[2], write[2], sizeHigh, sizeLow, reserved0, reserved1;
  unsigned short filename[260], alternate[14];
} BGM_FIND_DATA;
void* FindFirstFileW(const unsigned short*, BGM_FIND_DATA*);
int FindNextFileW(void*, BGM_FIND_DATA*);
int FindClose(void*);
int DeleteFileW(const unsigned short*);
unsigned long GetLastError(void);
int CloseHandle(void*);
int MoveFileExW(const unsigned short*, const unsigned short*, unsigned long);
unsigned long SearchPathW(const unsigned short*, const unsigned short*, const unsigned short*, unsigned long, unsigned short*, unsigned short**);
]]
local k = ffi.load('kernel32')
local M = {}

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

function M.spawn(executable, args, log)
  local security = ffi.new('BGM_SECURITY'); security.length = ffi.sizeof(security); security.inherit = 1
  local output = k.CreateFileW(wide(log), 0x40000000, 3, security, 2, 0x80, nil)
  if output == ffi.cast('void*', -1) then return nil, 'Cannot create process log' end
  local startup = ffi.new('BGM_STARTUP'); startup.cb = ffi.sizeof(startup); startup.flags = 0x100
  startup.stdout_handle = output; startup.stderr_handle = output
  local info = ffi.new('BGM_PROCESS')
  local parts = {quote(executable)}
  for _, value in ipairs(args) do parts[#parts + 1] = quote(value) end
  local command = wide(table.concat(parts, ' '))
  local ok = k.CreateProcessW(wide(executable), command, nil, nil, 1, 0x08000000, nil, nil, startup, info)
  k.CloseHandle(output)
  if ok == 0 then return nil, 'Could not start executable' end
  k.CloseHandle(info.thread)
  return info.process
end

function M.poll(handle)
  local code = ffi.new('unsigned long[1]')
  if k.GetExitCodeProcess(handle, code) == 0 then k.CloseHandle(handle); return false, 'Cannot read process status' end
  if tonumber(code[0]) == 259 then return nil end
  k.CloseHandle(handle)
  return tonumber(code[0]) == 0, tonumber(code[0])
end

function M.terminate(handle)
  k.TerminateProcess(handle, 1)
  k.WaitForSingleObject(handle, 3000)
  k.CloseHandle(handle)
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
    local data = ffi.new('BGM_FIND_DATA')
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
package.preload['audio_reader'] = function()
local fs = require('fs')
local utils = require('utils')
local json = require('json')

local M = {}
local CHUNK = 512 * 1024
local types = {mp3='audio/mpeg', m4a='audio/mp4', webm='audio/webm', opus='audio/ogg', ogg='audio/ogg', aac='audio/aac'}

function M.track(music, id)
  if type(id) ~= 'string' or not id:match('^%d+$') or #id > 10 then return nil end
  local index = fs.join(music, id .. '.track.json')
  if fs.exists(index) then
    local text = utils.read_file(index)
    if not text then return nil end
    local ok, item = pcall(json.decode, text)
    local name = ok and type(item) == 'table' and item.file
    if type(name) ~= 'string' or not name:match('^' .. id .. '%.[%w_%-]+%.[%w]+$') then return nil end
    local file = fs.join(music, name)
    if not fs.exists(file) then return nil end
    return file, type(item.title)=='string' and item.title or nil
  end
  local file = fs.join(music, id .. '.mp3')
  return fs.exists(file) and file or nil
end

function M.removeTrack(music, id)
  if type(id) ~= 'string' or not id:match('^%d+$') or #id > 10 then return {error='Invalid game ID'} end
  local file = M.track(music, id)
  if file then
    local removed, err = os.remove(file)
    if not removed then return {error='Could not remove saved audio: '..tostring(err)} end
  end
  local index = fs.join(music, id .. '.track.json')
  if fs.exists(index) then
    local removed, err = os.remove(index)
    if not removed then return {error='Could not remove saved track details: '..tostring(err)} end
  end
  return {ok=true}
end

function M.chunk(music, id, offset)
  local file = M.track(music, id)
  if not file then return {error='Audio not found'} end
  local handle = io.open(file, 'rb')
  if not handle then return {error='Cannot open audio'} end
  local start = math.max(0, math.floor(tonumber(offset) or 0))
  local size = handle:seek('end')
  handle:seek('set', start)
  local data = handle:read(CHUNK) or ''
  handle:close()
  local extension = file:match('%.([%w]+)$') or ''
  return {base64=utils.base64_encode(data), bytes=#data, size=size, done=start + #data >= size, mime=types[extension] or 'application/octet-stream'}
end

return M

end
package.preload['music_jobs'] = function()
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local process = require('bgm_process')
local audio = require('audio_reader')

local M = {}
local jobs, order = {}, {}
local root, music
local extensions = {'m4a','webm','opus','mp3','ogg','aac'}
local maxDuration = 300

function M.init(pluginRoot)
  root = pluginRoot
  music = fs.join(root, 'music')
  fs.create_directories(music)
end

local function parse(text)
  if type(text) ~= 'string' then return nil end
  local ok, value = pcall(json.decode, text)
  return ok and value or nil
end

local missingYtDlp = 'yt-dlp is missing or the configured path is invalid. Open Millennium Settings > PhalkLibrary > Game music > Download tools to download yt-dlp or set its executable path.'

local function tool(field, name)
  local config = parse(utils.read_file(fs.join(root, 'settings.json'))) or {}
  local configured = config[field]
  if type(configured) == 'string' and configured ~= '' then
    if fs.exists(configured) or (not configured:find('[\\/:]') and process.onPath(configured)) then
      return configured
    end
    return nil
  end
  for _, candidate in ipairs({fs.join(root, name .. '.exe'), fs.join(root, 'bin', name .. '.exe')}) do
    if fs.exists(candidate) then return candidate end
  end
  if process.onPath(name .. '.exe') then return name .. '.exe' end
end

local function tmp(job, ext) return fs.join(music, '_pending_' .. job.id .. '.' .. ext) end
local function converted(job) return fs.join(music, '_converted_' .. job.id .. '.mp3') end
local function cleanup(job)
  return process.cleanTemporary(music, job.id)
end

local function nonempty(path)
  local handle = io.open(path, 'rb')
  if not handle then return false end
  local size = handle:seek('end')
  handle:close()
  return size and size > 0
end

local function fail(job, message)
  cleanup(job)
  job.state = 'error'; job.stage = 'error'; job.error = tostring(message); job.finished = os.time(); job.progress = nil
end
local function start(job, exe, args)
  job.log = fs.join(music, '_job_' .. job.id .. '.log')
  local handle, err = process.spawn(exe, args, job.log)
  if not handle then
    if exe == job.ytdlp and not tool('ytDlpPath', 'yt-dlp') then err = missingYtDlp end
    fail(job, err); return false
  end
  job.process = handle; job.started = os.time()
  return true
end

local function startSearch(job)
  job.ytdlp = tool('ytDlpPath', 'yt-dlp')
  if not job.ytdlp then return fail(job, missingYtDlp) end
  job.ffmpeg = tool('ffmpegPath', 'ffmpeg')
  local query = job.query
  if not query:match('^https?://[%w%.%-]*youtube%.com/') and not query:match('^https?://[%w%.%-]*youtu%.be/') then query = 'ytsearch20:' .. query end
  job.search = query; job.stage = 'searching'
  start(job, job.ytdlp, {'--ignore-config','--force-ipv4','--socket-timeout','10','--retries','1','--extractor-retries','1','--no-playlist','--flat-playlist','--print','BGMRESULT:%(id)s %(view_count)s %(duration)s %(title)j','--encoding','utf-8',query})
end

local function nextCandidate(job, reason)
  if not cleanup(job) then return fail(job, 'Could not remove temporary audio files') end
  job.candidateIndex = (job.candidateIndex or 0) + 1
  local candidate = job.candidates[job.candidateIndex]
  if not candidate then
    return fail(job, 'No valid audio found: ' .. tostring(reason or 'No eligible search results'))
  end
  job.video = candidate.id; job.title = candidate.title; job.stage = 'downloading'; job.progress = nil
  start(job, job.ytdlp, {'--ignore-config','--force-ipv4','--socket-timeout','15','--retries','2','--extractor-retries','1','--no-playlist','--no-continue','--abort-on-unavailable-fragments','--match-filters','duration > 0 & duration <= ' .. maxDuration .. ' & !is_live','--newline','--progress','--progress-template','download:BGMPROGRESS:%(progress._percent_str)s','-f','bestaudio[ext=m4a]/bestaudio[ext=webm]/bestaudio[ext=opus]/bestaudio[ext=mp3]/bestaudio','-o',fs.join(music, '_pending_' .. job.id .. '.%(ext)s'),'https://www.youtube.com/watch?v=' .. candidate.id})
end

local function searchComplete(job, text)
  local candidates, seen = {}, {}
  for line in (text .. '\n'):gmatch('(.-)\r?\n') do
    local id, count, duration, rawTitle = line:match('^BGMRESULT:([%w_%-]+)%s+(%S+)%s+(%S+)%s*(.*)')
    local title = parse(rawTitle)
    duration = tonumber(duration)
    if id and #id == 11 and id ~= job.previousVideo and not seen[id] then
      seen[id] = true
      if not duration or (duration > 0 and duration <= maxDuration) then
        candidates[#candidates + 1] = {id=id, views=tonumber(count) or 0, order=#candidates + 1, title=type(title)=='string' and title or nil}
      end
    end
  end
  if job.search:sub(1, 11) == 'ytsearch20:' then
    table.sort(candidates, function(a,b)
      if a.views == b.views then return a.order < b.order end
      return a.views > b.views
    end)
  else
    -- An explicit URL must never select unrelated videos.
    for i = #candidates, 2, -1 do candidates[i] = nil end
  end
  job.candidates = candidates
  nextCandidate(job, job.previousVideo and 'No different eligible track found (maximum 5 minutes)' or 'No eligible search results (maximum 5 minutes)')
end

local function saveResult(job, source, extension)
  job.stage = 'saving'; job.progress = nil
  local name = job.id .. '.' .. job.video .. '.' .. extension
  if not process.move(source, fs.join(music, name)) then return fail(job, 'Could not save audio') end
  local index = fs.join(music, job.id .. '.track.tmp')
  local ok, err = utils.write_file(index, json.encode({file=name,title=job.title}))
  if not ok or not process.move(index, fs.join(music, job.id .. '.track.json')) then return fail(job, err or 'Could not save track index') end
  job.state = 'ready'; job.stage = 'done'; job.progress = 100; job.finished = os.time()
  cleanup(job)
end

local function downloadComplete(job)
  local source, extension
  for _, ext in ipairs(extensions) do
    local candidate = tmp(job, ext)
    if fs.exists(candidate) then
      if source then return nextCandidate(job, 'Multiple temporary audio files found') end
      source, extension = candidate, ext
    end
  end
  if not source or not nonempty(source) then return nextCandidate(job, 'Downloaded audio file missing or empty') end
  if not job.ffmpeg then return saveResult(job, source, extension) end
  job.stage = 'processing'; job.progress = 0
  local filter = 'aresample=48000,silenceremove=start_periods=1:start_duration=0.5:start_threshold=-50dB,dynaudnorm=f=500:g=15:p=0.84:m=4:r=0.15'
  start(job, job.ffmpeg, {'-hide_banner','-nostdin','-y','-i',source,'-vn','-af',filter,'-c:a','libmp3lame','-b:a','192k','-ar','48000','-t',tostring(maxDuration),'-progress','pipe:1','-nostats',converted(job)})
end

local function progress(job, text)
  if job.stage == 'downloading' then
    local last; for n in text:gmatch('BGMPROGRESS:%s*([%d%.]+)%%') do last = tonumber(n) end
    if last then job.progress = last end
  elseif job.stage == 'processing' then
    local h,m,s = text:match('Duration:%s*(%d+):(%d+):([%d%.]+)')
    local duration = h and (tonumber(h)*3600 + tonumber(m)*60 + tonumber(s))
    local last; for n in text:gmatch('out_time_us=(%d+)') do last = tonumber(n) end
    if duration and duration > 0 and last then
      job.progress = math.min(99, last / 1000000 / math.min(duration, maxDuration) * 100)
    end
  end
end

local function readLog(path)
  local handle = io.open(path, 'rb')
  if not handle then return nil end
  local text = handle:read('*a')
  handle:close()
  return text
end

local function pumpJobs()
  local active = 0
  for _, id in ipairs(order) do
    local job = jobs[id]
    if job and job.state == 'working' and job.process then
      local stage = job.stage
      if os.time() - (job.started or os.time()) > (stage == 'searching' and 120 or 180) then
        process.terminate(job.process); job.process = nil
        if stage == 'searching' then fail(job, 'Search timed out')
        else nextCandidate(job, 'Operation timed out') end
      else
        local text = readLog(job.log) or ''
        progress(job, text)
        local ok, exitCode = process.poll(job.process)
        if ok ~= nil then
          job.process = nil
          text = readLog(job.log) or text
          if not ok then
            local reason = text ~= '' and text:sub(-700) or ('Process failed: ' .. tostring(exitCode))
            if stage == 'searching' then fail(job, reason)
            else nextCandidate(job, reason) end
          elseif stage == 'searching' then searchComplete(job, text)
          elseif stage == 'downloading' then downloadComplete(job)
          elseif stage == 'processing' then
            local elapsed = 0
            for n in text:gmatch('out_time_us=(%d+)') do elapsed = math.max(elapsed, tonumber(n)) end
            if not nonempty(converted(job)) or elapsed <= 0 then
              nextCandidate(job, 'Converted audio missing or empty')
            else saveResult(job, converted(job), 'mp3') end
          end
        end
      end
      if job.process then active = active + 1 end
    end
  end
  for _, id in ipairs(order) do
    if active >= 5 then break end
    local job = jobs[id]
    if job and job.state == 'working' and job.stage == 'queued' then
      startSearch(job)
      if job.process then active = active + 1 end
    end
  end
end

local pumping = false
function M.pump()
  if pumping then return end
  pumping = true
  local ok, err = pcall(pumpJobs)
  pumping = false
  if not ok then error(err) end
end

local function public(job)
  return {id=job.id, name=job.name, state=job.state, stage=job.stage, progress=job.progress, error=job.error, finished=job.finished}
end

function M.call(arg)
  M.pump()
  local action, id = arg.action, tostring(arg.id or '')
  if action == 'jobs' then
    local result = {}
    for _, key in ipairs(order) do
      local job = jobs[key]
      if job and (job.state == 'working' or os.time() - (job.finished or 0) < (job.state == 'error' and 10 or 3)) then result[#result + 1] = public(job) end
    end
    return {jobs=result}
  end
  if not id:match('^%d+$') or #id > 10 then return {error='Invalid game ID'} end
  if action == 'status' then
    local job = jobs[id]
    if job and job.state == 'working' then return public(job) end
    if audio.track(music, id) then return {state='ready'} end
    if job and job.state == 'error' and os.time() - (job.finished or 0) < 300 then return public(job) end
    return {}
  elseif action == 'track' then
    local file, title = audio.track(music, id)
    local job = jobs[id]
    return {
      available = file ~= nil,
      title = title,
      video = file and file:match('%.([%w_%-]+)%.[%w]+$') or nil,
      downloading = job and job.state == 'working' or false,
      stage = job and job.stage or nil,
      progress = job and job.progress or nil,
      downloadError = job and job.state == 'error' and job.error or nil
    }
  elseif action == 'remove-track' then
    if jobs[id] and jobs[id].state == 'working' then return {error='A download is in progress'} end
    return audio.removeTrack(music, id)
  elseif action == 'download' then
    local query = arg.query
    if type(query) ~= 'string' or query == '' or #query > 1000 then return {error='Invalid query'} end
    if jobs[id] and jobs[id].state == 'working' then return {error='Already downloading'} end
    local current = audio.track(music, id)
    if not arg.replace and current then return {state='ready'} end
    if not tool('ytDlpPath', 'yt-dlp') then return {error=missingYtDlp} end
    local previousVideo
    if arg.replace and arg.different == true and current then
      -- The cached filename embeds the YouTube video ID, including after a restart.
      local video = current:match('%.([%w_%-]+)%.[%w]+$')
      if video and #video == 11 then previousVideo = video end
    end
    if not jobs[id] then order[#order+1] = id end
    jobs[id] = {id=id, name=tostring(arg.name or id):sub(1,200), query=query, previousVideo=previousVideo, state='working', stage='queued'}
    if not cleanup(jobs[id]) then
      fail(jobs[id], 'Could not remove temporary audio files')
      return public(jobs[id])
    end
    M.pump()
    return {state='working'}
  elseif action == 'audio' then
    return audio.chunk(music, id, arg.offset)
  end
  return {error='Unknown action'}
end

function M.shutdown()
  for _, job in pairs(jobs) do
    if job.process then process.terminate(job.process); job.process = nil; cleanup(job) end
  end
end

return M

end
package.preload['tool_installer'] = function()
-- Background installs from fixed upstream HTTPS endpoints.
local fs = require('fs')
local utils = require('utils')
local json = require('json')
local process = require('bgm_process')
local M = {}
local root, bin, job
local sources = {
  ['yt-dlp'] = {
    field = 'ytDlpPath',
    url = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp.exe',
    checksum = 'https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS',
    limit = '100000000'
  },
  ffmpeg = {
    field = 'ffmpegPath',
    url = 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip',
    checksum = 'https://www.gyan.dev/ffmpeg/builds/ffmpeg-release-essentials.zip.sha256',
    limit = '500000000', archive = true
  }
}

function M.init(pluginRoot)
  root = pluginRoot
  bin = fs.join(root, 'bin')
end

local function read(path)
  local file = io.open(path, 'rb')
  if not file then return '' end
  local text = file:read('*a') or ''
  file:close()
  return text
end

local function system(name)
  return fs.join(os.getenv('SystemRoot') or 'C:\\Windows', 'System32', name .. '.exe')
end

local function cleanup(j)
  for _, path in ipairs({j.payload, j.checksum, j.extracted, j.log}) do
    pcall(os.remove, path)
  end
end

local function fail(j, message)
  j.state = 'error'
  j.error = tostring(message)
  cleanup(j)
end

local function launch(j, stage, exe, args)
  j.stage = stage
  local handle, err = process.spawn(exe, args, j.log)
  if not handle then return fail(j, err or 'Could not start installer process') end
  j.handle = handle
  j.started = os.time()
end

local function fetch(j, stage, url, destination, limit)
  launch(j, stage, system('curl'), {
    '--disable', '--fail', '--location', '--silent', '--show-error',
    '--proto', '=https', '--proto-redir', '=https', '--connect-timeout', '20',
    '--max-time', '900', '--max-filesize', limit, '--output', destination, url
  })
end

local function checksum(j)
  local text = read(j.checksum)
  if j.spec.archive then
    local value = text:match('^%s*(%x+)%s*$')
    if value and #value == 64 then return value:lower() end
  else
    for line in (text .. '\n'):gmatch('(.-)\r?\n') do
      local value = line:match('^(%x+)%s+%*?yt%-dlp%.exe%s*$')
      if value and #value == 64 then return value:lower() end
    end
  end
end

local function finish(j, source)
  local file = io.open(source, 'rb')
  if not file then return fail(j, 'Executable was not found') end
  local magic = file:read(2)
  file:close()
  if magic ~= 'MZ' then return fail(j, 'Invalid Windows executable') end
  local destination = fs.join(bin, j.name .. '.exe')
  if not process.move(source, destination) then
    return fail(j, 'Could not replace the executable. Wait for active music downloads to finish and retry.')
  end
  local settingsPath = fs.join(root, 'settings.json')
  local text = utils.read_file(settingsPath)
  local config = {}
  if text and text ~= '' then
    local ok, value = pcall(json.decode, text)
    if not ok or type(value) ~= 'table' then return fail(j, 'Installed, but existing settings could not be read') end
    config = value
  end
  config[j.spec.field] = destination
  local temp = fs.join(bin, '_settings.tmp')
  local ok, err = utils.write_file(temp, json.encode(config))
  if not ok or not process.move(temp, settingsPath) then
    pcall(os.remove, temp)
    return fail(j, err or 'Installed, but could not save settings')
  end
  j.state = 'done'
  j.stage = 'done'
  j.path = destination
  cleanup(j)
end

local function advance(j, output)
  if j.stage == 'checksum' then
    j.expected = checksum(j)
    if not j.expected then return fail(j, 'Upstream SHA-256 checksum not found') end
    fetch(j, 'downloading', j.spec.url, j.payload, j.spec.limit)
  elseif j.stage == 'downloading' then
    launch(j, 'verifying', system('certutil'), {'-hashfile', j.payload, 'SHA256'})
  elseif j.stage == 'verifying' then
    local found
    for line in (output .. '\n'):gmatch('(.-)\r?\n') do
      local value = line:gsub('%s', '')
      if #value == 64 and value:match('^%x+$') then found = value:lower() end
    end
    if found ~= j.expected then return fail(j, 'SHA-256 verification failed. Please retry.') end
    if j.spec.archive then
      launch(j, 'listing', system('tar'), {'-tf', j.payload})
    else
      finish(j, j.payload)
    end
  elseif j.stage == 'listing' then
    local member
    for line in (output .. '\n'):gmatch('(.-)\r?\n') do
      if line:match('^ffmpeg%-%d[%w%.%-_]*%-essentials_build/bin/ffmpeg%.exe$') then
        if member then return fail(j, 'Archive contains multiple FFmpeg executables') end
        member = line
      end
    end
    if not member then return fail(j, 'FFmpeg executable not found in release ZIP') end
    launch(j, 'extracting', system('tar'), {'-xf', j.payload, '-C', j.dir, '--strip-components=2', '--', member})
  elseif j.stage == 'extracting' then
    finish(j, j.extracted)
  end
end

function M.pump()
  local j = job
  if not j or j.state ~= 'working' or not j.handle then return end
  if os.time() - j.started > 960 then
    process.terminate(j.handle)
    j.handle = nil
    return fail(j, 'Installation timed out')
  end
  local ok, code = process.poll(j.handle)
  if ok == nil then return end
  j.handle = nil
  local output = read(j.log)
  if not ok then return fail(j, j.stage .. ': ' .. (output ~= '' and output:sub(-500) or tostring(code))) end
  local success, err = pcall(advance, j, output)
  if not success then fail(j, err) end
end

local function status()
  if not job then return {state='idle'} end
  return {name=job.name, state=job.state, stage=job.stage, error=job.error, path=job.path}
end

function M.call(arg)
  M.pump()
  if arg.action == 'status' then return status() end
  if arg.action ~= 'install' or not sources[arg.name] then return {error='Invalid tool request'} end
  if job and job.state == 'working' then return {error='Another tool installation is in progress'} end
  local spec = sources[arg.name]
  for _, name in ipairs(spec.archive and {'curl','certutil','tar'} or {'curl','certutil'}) do
    if not fs.exists(system(name)) then return {error='Required Windows tool not found: ' .. name .. '.exe'} end
  end
  local dir = fs.join(bin, '_install_' .. arg.name)
  fs.create_directories(dir)
  job = {
    name=arg.name, spec=spec, dir=dir, state='working',
    payload=fs.join(dir, spec.archive and 'release.zip' or 'download.exe'),
    checksum=fs.join(dir, 'checksum.txt'), extracted=fs.join(dir, 'ffmpeg.exe'),
    log=fs.join(dir, 'install.log')
  }
  cleanup(job)
  fetch(job, 'checksum', spec.checksum, job.checksum, '1000000')
  return status()
end

function M.ensureYtDlp()
  local settingsPath = fs.join(root, 'settings.json')
  local settings = {}
  local raw = utils.read_file(settingsPath)
  if type(raw) == 'string' and raw ~= '' then
    local ok, value = pcall(json.decode, raw)
    if ok and type(value) == 'table' then settings = value end
  end
  if type(settings.ytDlpPath) == 'string' and settings.ytDlpPath ~= '' and fs.is_file(settings.ytDlpPath) then
    return {name='yt-dlp', state='done', path=settings.ytDlpPath}
  end
  local defaultPath = fs.join(bin, 'yt-dlp.exe')
  if fs.is_file(defaultPath) then
    settings.ytDlpPath = defaultPath
    fs.create_directories(root)
    utils.write_file(settingsPath, json.encode(settings))
    return {name='yt-dlp', state='done', path=defaultPath}
  end
  return M.call({action='install', name='yt-dlp'})
end

function M.shutdown()
  if job and job.handle then
    process.terminate(job.handle)
    job.handle = nil
    cleanup(job)
  end
end

return M

end
local millennium = require("millennium")
local fs = require("fs")
local utils = require("utils")
local json = require("json")
local steam = millennium.steam_path()
local legacy = fs.join(steam, "millennium", "plugins", "BigPictureGameMusic")
local root = fs.is_directory(legacy) and legacy or fs.join(steam, "millennium", "config", "PhalkLibrary", "GameMusic")
local musicJobs, installer
local function initialize()
  if musicJobs then return end
  local jobs, tools = require("music_jobs"), require("tool_installer")
  jobs.init(root)
  tools.init(root)
  musicJobs, installer = jobs, tools
  pcall(tools.ensureYtDlp)
end
function MusicRPC(payload)
  if type(payload) ~= "string" or #payload > 8192 then return json.encode({error="Invalid request"}) end
  local ok, arg = pcall(json.decode, payload)
  if not ok or type(arg) ~= "table" then return json.encode({error="Invalid request"}) end
  local success, result = pcall(function()
    initialize()
    installer.pump()
    if arg.action == 'game-options' then
      local id=tonumber(arg.id)
      if not id or id~=math.floor(id) or id<=0 or id>4294967295 then return {error='Invalid AppID'} end
      local path=fs.join(root,'game-preferences.json')
      local saved={}
      if fs.is_file(path) then
        local raw=utils.read_file(path);local parsed, data=pcall(json.decode,raw or '')
        if not parsed or type(data)~='table' or type(data.games)~='table' then return {error='Game preferences file is invalid'} end
        saved=data.games
      end
      local entry=saved[string.format('%.0f',id)]
      local dontPlay
      if type(entry)=='table' and type(entry.dont_play_music)=='boolean' then dontPlay=entry.dont_play_music end
      if dontPlay==nil and id>=2147483648 then
        local links=require('links').get()
        local legacy=type(links.links)=='table' and links.links[string.format('%.0f',id)] or nil
        dontPlay=type(legacy)=='table' and legacy.dont_play_music==true or false
      end
      return {dont_play_music=dontPlay==true,no_track=type(entry)=='table' and entry.no_track==true}
    end
    if arg.action == 'set-game-options' then
      local id=tonumber(arg.id)
      if not id or id~=math.floor(id) or id<=0 or id>4294967295 or type(arg.dont_play_music)~='boolean' then return {error='Invalid game preference'} end
      local path=fs.join(root,'game-preferences.json')
      local saved={version=1,games={}}
      if fs.is_file(path) then
        local raw=utils.read_file(path);local parsed, data=pcall(json.decode,raw or '')
        if not parsed or type(data)~='table' or type(data.games)~='table' then return {error='Game preferences file is invalid'} end
        saved=data;saved.version=1
      end
      local key=string.format('%.0f',id)
      local entry=type(saved.games[key])=='table' and saved.games[key] or {}
      entry.dont_play_music=arg.dont_play_music;saved.games[key]=entry
      fs.create_directories(root)
      local ok,err=utils.write_file(path,json.encode(saved))
      if not ok then return {error='Could not save game preference: '..tostring(err)} end
      return {ok=true,dont_play_music=arg.dont_play_music}
    end
    local result=musicJobs.call(arg)
    if arg.action=='remove-track' and result.ok then
      local path=fs.join(root,'game-preferences.json')
      local saved={version=1,games={}}
      if fs.is_file(path) then
        local raw=utils.read_file(path);local parsed,data=pcall(json.decode,raw or '')
        if not parsed or type(data)~='table' or type(data.games)~='table' then return {error='Track removed, but game preferences file is invalid'} end
        saved=data;saved.version=1
      end
      local key=string.format('%.0f',tonumber(arg.id))
      local entry=type(saved.games[key])=='table' and saved.games[key] or {}
      entry.no_track=true;saved.games[key]=entry
      fs.create_directories(root)
      local written,err=utils.write_file(path,json.encode(saved))
      if not written then return {error='Track removed, but its no-track preference could not be saved: '..tostring(err)} end
    elseif arg.action=='download' and (result.state=='working' or result.state=='ready') then
      local path=fs.join(root,'game-preferences.json')
      if fs.is_file(path) then
        local raw=utils.read_file(path);local parsed,saved=pcall(json.decode,raw or '')
        if parsed and type(saved)=='table' and type(saved.games)=='table' then
          local key=string.format('%.0f',tonumber(arg.id) or 0);local entry=saved.games[key]
          if type(entry)=='table' and entry.no_track then
            entry.no_track=nil
            if utils.write_file(path,json.encode(saved)) then result.no_track=false end
          end
        end
      end
    end
    return result
  end)
  return json.encode(success and result or {error=tostring(result)})
end
function ToolRPC(payload)
  if type(payload) ~= "string" or #payload > 1024 then return json.encode({error="Invalid request"}) end
  local ok, arg = pcall(json.decode, payload)
  if not ok or type(arg) ~= "table" then return json.encode({error="Invalid request"}) end
  local success, result = pcall(function() initialize(); return installer.call(arg) end)
  return json.encode(success and result or {error=tostring(result)})
end
function IsSteamGameInstalled(appid)
  return require('platform').steam_installation(appid) and '1' or '0'
end
function GetSettings()
  return utils.read_file(fs.join(root, "settings.json")) or "{}"
end
function SaveSettings(settings)
  if type(settings) ~= "string" or #settings > 8192 then return "invalid settings" end
  local ok, value = pcall(json.decode, settings)
  if not ok or type(value) ~= "table" then return "invalid settings" end
  for _, k in ipairs({"ytDlpPath", "ffmpegPath"}) do
    if value[k] ~= nil and (type(value[k]) ~= "string" or #value[k] > 1024) then return "invalid path" end
  end
  for _, k in ipairs({"playInBigPicture", "playOnDesktop", "playInBackground", "allowUninstalledDownloads"}) do
    if value[k] ~= nil and type(value[k]) ~= "boolean" then return "invalid option" end
  end
  fs.create_directories(root)
  local saved, err = utils.write_file(fs.join(root, "settings.json"), json.encode({
    ytDlpPath=value.ytDlpPath or "", ffmpegPath=value.ffmpegPath or "",
    playInBigPicture=value.playInBigPicture ~= false,
    playOnDesktop=value.playOnDesktop == true, playInBackground=value.playInBackground == true,
    allowUninstalledDownloads=value.allowUninstalledDownloads == true
  }))
  if not saved then return tostring(err or "could not save settings") end
  return ""
end

-- BEGIN FRONTEND
local frontend = [==========[
function startGameMusic() {
  if (typeof setInterval !== 'function') return;
const PluginEntryPointMain = () => ({default: function start() {
  window.BigPictureGameMusic?.onDismount?.();
  let selected = null, audio = null, blob = null, generation = 0, delay, interval, connection, ui, closed = false, nextPoll = 0, jobsBusy = false, jobsTimer;
  const pending = new Set();
  const positions = window.__BigPictureGameMusicPositions ||= new Map();
  let options = {playInBigPicture:true, playOnDesktop:false, playInBackground:false, allowUninstalledDownloads:false}, playbackAllowed = false, settingsLoaded = false;
  let nextBackgroundJobs = 0, selectionLostAt = 0;
  const fades = new WeakMap(), streamFailures = new Set(), audioRetryUntil = new Map();
  function fade(element, target, done) {
    const version = (fades.get(element) || 0) + 1; fades.set(element, version);
    const started = performance.now(), from = element.volume;
    const timer = setInterval(() => {
      if (fades.get(element) !== version) { clearInterval(timer); return; }
      const n = Math.min(1, (performance.now() - started) / 1000);
      element.volume = Math.max(0, Math.min(1, from + (target - from) * n));
      if (n >= 1) { clearInterval(timer); done?.(); }
    }, 40);
  }
  function stop(immediate = false) {
    generation++;
    const old = audio, url = blob; audio = null; blob = null;
    if (old?._gameId && Number.isFinite(old.currentTime) && old.currentTime >= 0) {
      positions.set(old._gameId, old.currentTime);
    }
    const clean = () => { if (old) {old.pause(); old.removeAttribute('src'); old.load(); old.remove();} if (url) URL.revokeObjectURL(url); };
    if (old && !old.paused && !immediate) fade(old, 0, clean); else clean();
  }
  function validId(value) {
    const n = Number(value);
    return Number.isInteger(n) && n !== 0 && n >= -2147483648 && n <= 4294967295 ? String(n >>> 0) : null;
  }
  function appId(node) {
    for (let el = node, n = 0; el && n < 8; el = el.parentElement, n++) {
      const attrs = [el.getAttribute?.('data-appid'), el.getAttribute?.('data-app-id'), el.getAttribute?.('href'), el.getAttribute?.('src'), el.style?.backgroundImage];
      for (const v of attrs) {
        if (!v) continue;
        const m = String(v).match(/^(\d{1,10})$/) || String(v).match(/(?:\/app\/|\/apps\/|appid[=/])\s*(\d{1,10})/i);
        if (m && validId(m[1])) return validId(m[1]);
      }
      for (const key of Object.keys(el)) {
        if (!key.startsWith('__reactFiber$') && !key.startsWith('__reactProps$')) continue;
        let fiber = el[key];
        for (let depth = 0; fiber && depth < 8; depth++, fiber = fiber.return) {
          const props = fiber.memoizedProps || fiber;
          const candidate = props?.appid ?? props?.appId ?? props?.overview?.appid ?? props?.app?.appid ?? props?.game?.appid;
          if (validId(candidate)) return validId(candidate);
        }
      }
      for (const child of el.querySelectorAll?.('a[href],img[src],[style*="steam/apps/"]') || []) {
        const v = child.getAttribute('href') || child.getAttribute('src') || child.style?.backgroundImage || '';
        const m = v.match(/(?:\/app\/|\/apps\/)(\d{1,10})/i);
        if (m && validId(m[1])) return validId(m[1]);
      }
    }
    return null;
  }
  async function request(path, id, options) {
    const args = options?.body ? JSON.parse(options.body) : {};
    args.action = path; args.id = id;
    let result = await callBackend('MusicRPC', {payload:JSON.stringify(args)}, options?.stillRelevant);
    if (typeof result === 'string') result = JSON.parse(result);
    if (!result || typeof result !== 'object') throw Error('Invalid response from music backend');
    if (result.error) throw Error(result.error);
    return {json:async () => path === 'jobs' ? (Array.isArray(result.jobs) ? result.jobs : Object.values(result.jobs || {})) : result};
  }
  async function readAudioChunk(id, offset, stillRelevant) {
    const data = await (await request('audio', id, {body:JSON.stringify({offset}),stillRelevant})).json();
    const raw = atob(data.base64 || '');
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return {...data, data:bytes};
  }
  function audioChunk(id, offset, token) {
    return readAudioChunk(id,offset,()=>id===selected&&token===generation);
  }
  let preview;
  function stopPreview(owner) {
    if (!preview || (owner && preview.owner!==owner)) return;
    const item=preview;
    preview=undefined;
    item.player.pause();
    item.player.removeAttribute('src');
    item.player.load();
    if(item.url)URL.revokeObjectURL(item.url);
    item.onEnded?.();
    if(!closed)tick();
  }
  async function playPreview(id,owner,onEnded) {
    stopPreview();
    const player=new Audio(), item={owner,player,onEnded};
    preview=item;
    tick();
    try {
        const preference=await (await request('game-options',id)).json();
        if(preference.dont_play_music){stopPreview(owner);return false;}
      const chunks=[];
      let offset=0, chunk, mime;
      do {
        chunk=await readAudioChunk(id,offset,()=>preview===item&&!closed);
        if(preview!==item||closed)return false;
        if(!chunk.bytes&&!chunk.done)throw Error('Audio transfer stalled');
        mime=chunk.mime;chunks.push(chunk.data);offset+=chunk.bytes;
      } while(!chunk.done);
      item.url=URL.createObjectURL(new Blob(chunks,{type:mime}));
      player.src=item.url;
      player.volume=0.40;
      player.addEventListener('ended',()=>{if(preview===item)stopPreview(owner);},{once:true});
      player.addEventListener('error',()=>{if(preview===item)stopPreview(owner);},{once:true});
      await player.play();
      return preview===item;
    } catch(error) {
      if(preview!==item)return false;
      stopPreview(owner);
      throw error;
    }
  }
  async function trackInfo(id) {
    return (await request('track',id)).json();
  }
  async function prepareAudio(id, player, token) {
    let chunk = await audioChunk(id, 0, token);
    if (id !== selected || token !== generation || audio !== player) return false;
    const mime = chunk.mime;
    const mediaType = mime === 'audio/webm' ? 'audio/webm; codecs="opus"' : mime;
    const streamable = !streamFailures.has(id) && (mime === 'audio/mpeg' || mime === 'audio/webm') && typeof MediaSource !== 'undefined' && MediaSource.isTypeSupported(mediaType);
    if (streamable) {
      player._streaming = true;
      const media = new MediaSource();
      blob = URL.createObjectURL(media); player.src = blob;
      await new Promise((resolve, reject) => {
        let timer;
        const cleanup=()=>{clearTimeout(timer);media.removeEventListener('sourceopen',opened);media.removeEventListener('sourceclose',failed);media.removeEventListener('error',failed);};
        const opened=()=>{cleanup();resolve();},failed=()=>{cleanup();reject(Error('Audio source unavailable'));};
        media.addEventListener('sourceopen',opened,{once:true});media.addEventListener('sourceclose',failed,{once:true});media.addEventListener('error',failed,{once:true});
        timer=setTimeout(failed,10000);
      });
      if (id !== selected || token !== generation || audio !== player) return false;
      const buffer = media.addSourceBuffer(mediaType);
      const append = bytes => new Promise((resolve, reject) => {
        const failed = () => { buffer.removeEventListener('updateend', complete); reject(Error('Audio buffer error')); };
        const complete = () => { buffer.removeEventListener('error', failed); resolve(); };
        buffer.addEventListener('updateend', complete, {once:true});
        buffer.addEventListener('error', failed, {once:true});
        try { buffer.appendBuffer(bytes); } catch (error) { buffer.removeEventListener('updateend', complete); buffer.removeEventListener('error', failed); reject(error); }
      });
      await append(chunk.data);
      let offset = chunk.bytes, done = chunk.done;
      (async () => {
        while (!done && id === selected && token === generation && audio === player) {
          const next = await audioChunk(id, offset, token);
          if (id !== selected || token !== generation || audio !== player) return;
          if (!next.bytes && !next.done) throw Error('Audio transfer stalled');
          if (next.bytes) await append(next.data);
          offset += next.bytes; done = next.done;
        }
        if (id === selected && token === generation && media.readyState === 'open') media.endOfStream();
      })().catch(error => recoverAudio(id, player, token, error));
    } else {
      const chunks = [chunk.data]; let offset = chunk.bytes;
      while (!chunk.done) {
        chunk = await audioChunk(id, offset, token);
        if (id !== selected || token !== generation || audio !== player) return false;
        if (!chunk.bytes && !chunk.done) throw Error('Audio transfer stalled');
        chunks.push(chunk.data); offset += chunk.bytes;
      }
      blob = URL.createObjectURL(new Blob(chunks, {type:mime})); player.src = blob;
    }
    return true;
  }
  function recoverAudio(id, player, token, error) {
    if (id !== selected || token !== generation || audio !== player) return;
    if (player._streaming) streamFailures.add(id);
    console.warn('[BigPictureGameMusic] Audio playback:', error);
    audioRetryUntil.set(id, Date.now() + 5000);
    stop(true);
    nextPoll = Date.now() + 5000;
  }
  function gameName(id) {
    const store = window.appStore;
    const app = store?.GetAppOverviewByAppID?.(Number(id)) || store?.m_mapApps?.get(Number(id)) || store?.m_mapApps?.get(Number(id) | 0);
    return app?.display_name || app?.displayName || app?.name || app?.strDisplayName || '';
  }
  async function updateOverlay() {
    if (jobsBusy || closed) return;
    const mode = window.SteamUIStore?.MainInstanceUIMode;
    const name = mode === 4 ? 'SP BPM_uid0' : (mode === 7 && options.playOnDesktop ? 'SP Desktop_uid0' : null);
    const surface = name && window.g_PopupManager?.GetExistingPopup(name)?.window;
    if (!surface || surface.closed) { ui?.remove(); ui = null; return; }
    jobsBusy = true;
    try {
      const jobs = await (await request('jobs', '0')).json();
      if (closed || surface.closed || window.SteamUIStore?.MainInstanceUIMode !== mode || (mode === 7 && !options.playOnDesktop)) return;
      const job = jobs.find(item => item.id === selected);
      if (!job) { ui?.remove(); ui = null; return; }
      const doc = surface.document;
      if (!ui || ui.ownerDocument !== doc || !ui.isConnected) {
        ui?.remove(); ui = doc.createElement('div');
        ui.style.cssText = 'position:fixed;right:16px;bottom:16px;z-index:2147483647;background:#1b2838;color:white;padding:10px 14px;border-radius:8px;font:14px sans-serif;box-shadow:0 3px 10px #0008;pointer-events:none;white-space:pre-line;max-width:420px;max-height:40vh;overflow:hidden';
        doc.body.append(ui);
      }
      const labels = {queued:'Waiting to download', searching:'Searching YouTube', downloading:'Downloading', processing:'Trimming silence and normalizing', saving:'Saving audio', done:'Done', error:'Download failed'};
      const percent = (job.stage === 'downloading' || job.stage === 'processing') && Number.isFinite(job.progress) ? ' ' + Math.min(100,Math.max(0,job.progress)).toFixed(1) + '%' : '';
      ui.textContent = (labels[job.stage] || 'Preparing') + percent;
    } catch (e) { console.warn('[BigPictureGameMusic] Download status:', e); }
    finally { jobsBusy = false; }
  }
  const backendQueue = window.__BigPictureGameMusicBackendQueue ||= {tail:Promise.resolve()};
  function callBackend(method, args = {}, stillRelevant) {
    const task = backendQueue.tail.then(() => {if(stillRelevant&&!stillRelevant())throw Error('Superseded request');return invokeBackend(method, args);});
    backendQueue.tail = task.catch(() => {});
    return task;
  }
  async function invokeBackend(method, args = {}) {
    const client = window.Millennium || window.MILLENNIUM_API?.Millennium;
    if (!client?.callServerMethod) throw Error('Plugin backend is unavailable');
    let result = await client.callServerMethod(pluginName, method, args);
    if (result && typeof result === 'object' && 'returnValue' in result) result = result.returnValue;
    if (typeof result === 'string' && result.startsWith('\"')) {
      try { result = JSON.parse(result); } catch {}
    }
    return result;
  }
  async function readSettings() {
    let value = await callBackend('GetSettings');
    return typeof value === 'string' ? JSON.parse(value || '{}') : (value || {});
  }
  async function saveSettings(settings) {
    const result = await callBackend('SaveSettings', {settings:JSON.stringify(settings)});
    if (result) throw Error(String(result));
    options = {...options, ...settings, allowUninstalledDownloads:settings.allowUninstalledDownloads===true};
    tick();
  }
  async function toolRequest(action, name) {
    let result = await callBackend('ToolRPC', {payload:JSON.stringify({action,name})});
    if (typeof result === 'string') result = JSON.parse(result);
    if (!result || typeof result !== 'object') throw Error('Invalid installer response');
    if (result.error && result.state !== 'error') throw Error(result.error);
    return result;
  }
  function games() {
    const store = window.appStore, map = store?.m_mapApps;
    const list = Array.from(map?.values?.() || store?.allApps || []);
    return list.map(app => ({id: validId(app.appid), name: app.display_name || app.displayName || app.name || app.strDisplayName || ''}))
      .filter(app => app.id && app.name).sort((a,b) => a.name.localeCompare(b.name));
  }
  async function canDownload(id) {
    const valid = validId(id);
    if (!valid) return false;
    if (options.allowUninstalledDownloads === true) return true;
    const epicInstalled = window.PhalkEpicGames?.installState?.(valid);
    if (epicInstalled !== undefined) return epicInstalled === true;
    if (Number(valid) >= 2147483648) return true;
    const result = await callBackend('IsSteamGameInstalled', {appid:valid});
    return result === '1' || result === 1 || result === true;
  }
  async function replaceMusic(id, query, different = false) {
    if (!validId(id)) throw Error('Select a valid game.');
    const name=gameName(id);
    const search=query.trim()||(name?name+' OST':'');
    if (!search) throw Error('Enter a YouTube URL or search term.');
    different=different||!query.trim();
    if (!await canDownload(id)) throw Error('Enable "Allow music downloads for uninstalled Steam games" in the plugin settings to download music for this game.');
    await request('download', id, {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({id,query:search,replace:true,different,name:name || id})});
    if (id === selected) stop();
    updateOverlay();
  }
  async function redownload(id) {
    const name = gameName(id);
    if (!name) throw Error('Could not find the selected game name.');
    await replaceMusic(id, name + ' OST', true);
  }
  async function sync() {
    if (!selected || closed || pending.has(generation) || Date.now() < (audioRetryUntil.get(selected) || 0)) return;
    const id = selected, token = generation;
    pending.add(token);
    try {
      const preference = await (await request('game-options',id,{stillRelevant:()=>id===selected&&token===generation})).json();
      if (id !== selected || token !== generation) return;
      if (preference.dont_play_music || preference.no_track) { stop(true); return; }
      const data = await (await request('status', id, {stillRelevant:()=>id===selected&&token===generation})).json();
      if (id !== selected || token !== generation) return;
      if (data.state === 'ready' && !audio && playbackAllowed) {
        const player = document.createElement('audio');
        audio = player; player._gameId = id;
        player.addEventListener('error', () => recoverAudio(id, player, token, player.error || Error('Audio playback failed')), {once:true});
        player.loop = true; player.volume = 0; document.body.appendChild(player);
        if (!await prepareAudio(id, player, token)) return;
        const saved = positions.get(id);
        if (Number.isFinite(saved) && saved > 0) {
          if (player.readyState < 1) await new Promise((resolve, reject) => {
            player.addEventListener('loadedmetadata', resolve, {once:true});
            player.addEventListener('error', reject, {once:true});
          });
          if (id !== selected || token !== generation || audio !== player) return;
          const target = Number.isFinite(player.duration) && saved >= player.duration ? 0 : saved;
          try { player.currentTime = target; } catch (e) { console.warn('[BigPictureGameMusic] Could not resume:', e); }
        }
        if (!playbackAllowed || bigPictureIntroActive()) return;
        await player.play();
        if (id !== selected || token !== generation || audio !== player) return;
        if (!playbackAllowed) { player.pause(); return; }
        fade(player, 0.40);

      } else if (!data.state) {
        if (!await canDownload(id)) return;
        if (id !== selected || token !== generation) return;
        const name = gameName(id);
        if (!name) { console.warn('[BigPictureGameMusic] Game name not found for ' + id); return; }
        await request('download', id, {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify({id,query:name + ' OST',replace:false,name}),stillRelevant:()=>id===selected&&token===generation});
        updateOverlay();
      } else if (data.state === 'working') {
        updateOverlay();
      } else if (data.state === 'error') {

        console.warn('[BigPictureGameMusic]', data.error);
      }
    } catch (e) { if (id === selected && token === generation) { if (audio?._gameId === id) recoverAudio(id, audio, token, e); else {console.warn('[BigPictureGameMusic]', e);audioRetryUntil.set(id,Date.now()+5000);} } }
    finally { pending.delete(token); }
  }
  function startupMovieActive(doc) {
    // Steam keeps the spinner preload mounted for the startup overlay,
    // including when the movie is still loading or fading out.
    if (doc.querySelector?.('img[alt="Steam Spinner"], img[alt="Steam Spinner Preload"]')) return true;
    const visited = new Set();
    const roots = [doc.activeElement, ...doc.querySelectorAll('body > *, #root > *')];
    for (const root of roots) {
      if (!root) continue;
      const key = Object.keys(root).find(name => name.startsWith('__reactFiber$'));
      for (let fiber = key && root[key]; fiber && !visited.has(fiber); fiber = fiber.return) {
        visited.add(fiber);
        if (fiber.memoizedProps?.bPlayingStartupMovie === true) return true;
      }
    }
    return false;
  }
  function bigPictureIntroActive() {
    if (window.SteamUIStore?.MainInstanceUIMode !== 4) return false;
    const popup = window.g_PopupManager?.GetExistingPopup('SP BPM_uid0')?.window;
    return !!popup?.document && startupMovieActive(popup.document);
  }
  function tick() {
    if (closed || !settingsLoaded) return;
    try {
      const mode = window.SteamUIStore?.MainInstanceUIMode;
      const bpm = window.g_PopupManager?.GetExistingPopup('SP BPM_uid0')?.window;
      const desktop = window.g_PopupManager?.GetExistingPopup('SP Desktop_uid0')?.window;
      const surface = mode === 4 && options.playInBigPicture !== false ? bpm : (mode === 7 && options.playOnDesktop ? desktop : null);
      const active = surface && !surface.closed;
      const allowed = !preview && !!active && (options.playInBackground || surface.document.hasFocus()) &&
        (mode !== 4 || !startupMovieActive(surface.document));
      let id = null;
      if (active) {
        const doc = surface.document;
        if (mode === 4) {
          for (const el of [doc.activeElement, ...doc.querySelectorAll('.gpfocus, [data-focus="true"], [aria-selected="true"]')]) { id = appId(el); if (id) break; }
          if (!id) { const m = (surface.location?.pathname || '').match(/\/library\/app\/(\d+)/); if (m) id = validId(m[1]); }
        } else {
          const path = window.MainWindowBrowserManager?.m_lastLocation?.pathname || surface.location?.pathname || '';
          const match = path.match(/\/library\/app\/(\d+)/);
          if (match) id = validId(match[1]);
          if (!id) {
            const focused = doc.activeElement;
            if (focused && focused !== doc.body) id = appId(focused);
          }
        }
      } else { ui?.remove(); ui = null; }
      if (allowed !== playbackAllowed) {
        playbackAllowed = allowed;
        const player = audio;
        if (player && !allowed && !player.paused) {
          if (preview || (mode === 4 && surface?.document && startupMovieActive(surface.document))) {
            fade(player, 0);
            player.pause();
          } else {
            fade(player, 0, () => { if (!playbackAllowed && audio === player) player.pause(); });
          }
        } else if (player && allowed) {
          if (player.paused) player.play().then(() => { if (playbackAllowed && audio === player) fade(player, 0.40); }).catch(e => console.warn('[BigPictureGameMusic]', e));
          else fade(player, 0.40);
        }
      }
      // Big Picture briefly clears focus while moving between tiles. Avoid
      // cancelling a track only while focus is genuinely between tiles.
      if(mode===4&&active&&id===null&&selected){
        const focused=surface.document.activeElement;
        const focusCleared=!focused||focused===surface.document.body||focused===surface.document.documentElement;
        if(focusCleared){
          if(!selectionLostAt)selectionLostAt=Date.now();
          if(Date.now()-selectionLostAt<750)id=selected;
        }
      }else selectionLostAt=0;
      if (id !== selected) {
        selectionLostAt=0;selected = id; nextPoll = Date.now() + 2000; clearTimeout(delay); stop(mode === 4 && options.playInBigPicture === false); ui?.remove(); ui = null; updateOverlay();
        if (id) { console.log('[BigPictureGameMusic] selected ' + id + ' ' + gameName(id)); delay = setTimeout(sync, 750); }
      }
      if (selected && Date.now() >= nextPoll) { nextPoll = Date.now() + 2000; sync(); }
    } catch (e) { console.warn('[BigPictureGameMusic]', e); }
  }
  readSettings().then(value => { options = {...options, ...value}; }).catch(e => console.warn('[BigPictureGameMusic] Settings:', e)).finally(() => { settingsLoaded = true; tick(); });
  interval = setInterval(tick, 500); jobsTimer = setInterval(() => { updateOverlay(); if ((!window.SteamUIStore || (window.SteamUIStore.MainInstanceUIMode !== 4 && !(window.SteamUIStore.MainInstanceUIMode === 7 && options.playOnDesktop))) && Date.now() >= nextBackgroundJobs) { nextBackgroundJobs = Date.now() + 3000; request('jobs', '0').catch(() => {}); } }, 800); tick(); updateOverlay();
  window.BigPictureGameMusic = {SettingsPanel, readSettings, saveSettings, toolRequest, games, replaceMusic, redownload, trackInfo, playPreview, stopPreview,
    async removeTrack(id){stopPreview();if(selected===String(id))stop(true);return (await request('remove-track',id)).json();},
    async gameOptions(id){return (await request('game-options',id)).json();},
    async setGameOptions(id,dontPlayMusic){return (await request('set-game-options',id,{body:JSON.stringify({dont_play_music:!!dontPlayMusic})})).json();},
    getSelected: () => selected, onDismount() { closed = true; stopPreview(); clearInterval(interval); clearInterval(jobsTimer); clearTimeout(delay); stop(true); ui?.remove(); }};
  return window.BigPictureGameMusic;
}});
function SettingsPanel() {
  const React = window.SP_REACT, h = React.createElement;
  const [yt, setYt] = React.useState(''), [ff, setFf] = React.useState('');
  const [bigPicture, setBigPicture] = React.useState(true);
  const [desktop, setDesktop] = React.useState(false), [background, setBackground] = React.useState(false);
  const [allowUninstalled, setAllowUninstalled] = React.useState(false);
  const [message, setMessage] = React.useState('');
  const [installing, setInstalling] = React.useState('');
  const [toolMessage, setToolMessage] = React.useState('');
  const installBusy = React.useRef(false);
  const mounted = React.useRef(false);
  const api = window.BigPictureGameMusic;
  const [ready, setReady] = React.useState(false);
  React.useEffect(() => {
    mounted.current = true;
    (async () => {
      try {
        const s = await api.readSettings();
        if (!mounted.current) return;
        setYt(s.ytDlpPath || ''); setFf(s.ffmpegPath || '');
        setBigPicture(s.playInBigPicture !== false);
        setDesktop(s.playOnDesktop === true); setBackground(s.playInBackground === true);
        setAllowUninstalled(s.allowUninstalledDownloads === true);
        const current = await api.toolRequest('status');
        if (!mounted.current) return;
        if (current.state === 'working') {
          installBusy.current = true;
          await monitorInstall(current);
        } else if (current.state === 'done' && current.path) {
          // Re-read persisted settings in case a custom path was saved after installation.
          const latest = await api.readSettings();
          if (mounted.current) { setYt(latest.ytDlpPath || ''); setFf(latest.ffmpegPath || ''); }
        }
      } catch (e) { if (mounted.current) setToolMessage(String(e)); }
      finally { if (mounted.current) setReady(true); }
    })();
    return () => { mounted.current = false; };
  }, []);
  const styles=window.PhalkNonSteamLibrary.formStyles;
  const ui=window.PhalkNonSteamLibrary.useSettingsUI();
  async function monitorInstall(result) {
    const stages = {checksum:'Fetching checksum', downloading:'Downloading', verifying:'Verifying SHA-256', listing:'Inspecting archive', extracting:'Extracting'};
    try {
      while (mounted.current && result.state === 'working') {
        setInstalling(result.name);
        setToolMessage(result.name + ': ' + (stages[result.stage] || 'Installing') + '...');
        await new Promise(resolve => setTimeout(resolve, 800));
        if (!mounted.current) return;
        result = await api.toolRequest('status');
      }
      if (!mounted.current) return;
      if (result.state !== 'done' || !result.path) throw Error(result.error || 'Installation did not complete');
      (result.name === 'yt-dlp' ? setYt : setFf)(result.path);
      setToolMessage(result.name + ' installed and configured.');
    } finally {
      installBusy.current = false;
      if (mounted.current) setInstalling('');
    }
  }
  async function install(name) {
    if (installBusy.current) return;
    installBusy.current = true;
    setInstalling(name);
    setToolMessage('Preparing ' + name + '...');
    try { await monitorInstall(await api.toolRequest('install', name)); }
    catch (e) { if (mounted.current) setToolMessage('Could not install ' + name + ': ' + e.message); }
    finally { installBusy.current = false; if (mounted.current) setInstalling(''); }
  }
  const locked = !ready || !!installing;
  function toolField(label, name, value, setter) {
    return h('div',{style:styles.field},
      ui.text(label,value,setter,{id:'bgm-path-'+name,placeholder:'Auto-detect',disabled:locked}),
      ui.button(installing===name?'Installing...':'Download latest version',{disabled:locked,onClick:()=>install(name)}));
  }
  async function save() { if (installBusy.current) return; try { await api.saveSettings({ytDlpPath:yt.trim(),ffmpegPath:ff.trim(),playInBigPicture:bigPicture,playOnDesktop:desktop,playInBackground:background,allowUninstalledDownloads:allowUninstalled}); setMessage('Music settings saved.'); } catch (e) { setMessage('Could not save music settings: ' + e.message); } }
  return h('div',{style:{display:'grid',gap:'12px',minWidth:0}},
    ui.toggle(' Play music in Big Picture',bigPicture,setBigPicture,{disabled:!ready}),
    ui.toggle(' Also play in desktop mode',desktop,setDesktop,{disabled:!ready}),
    ui.toggle(' Play while Steam is in the background',background,setBackground,{disabled:!ready}),
    ui.toggle('Allow music downloads for uninstalled Steam games',allowUninstalled,setAllowUninstalled,{disabled:!ready}),
    ui.button('Save music settings',{primary:true,disabled:locked,onClick:save}),
    ui.status(message,{role:'status'}),
    h('section',{className:'DialogControlsSection',style:{display:'grid',gap:'12px',minWidth:0}},
      ui.heading('Download tools','h4'),
      ui.status('yt-dlp downloads automatically on first startup. FFmpeg is optional and processes the audio.'),
      toolField('yt-dlp path','yt-dlp',yt,setYt),
      toolField('FFmpeg path (optional)','ffmpeg',ff,setFf),
      ui.status(toolMessage,{role:'status'})));
}
const musicModule=PluginEntryPointMain();
musicModule.default();
}
]==========]
-- END FRONTEND

return {
  shutdown = function()
    if installer then installer.shutdown() end
    if musicJobs then musicJobs.shutdown() end
  end
}
