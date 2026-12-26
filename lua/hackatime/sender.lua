local ai_logs = require("hackatime.ai_logs")
local cli = require("hackatime.cli")
local clock = require("hackatime.clock")
local uv = vim.uv

local M = {
  batch_seconds = 30,
  last = nil, -- { code, time } of the last upload that ended
  on_result = function(code) end,
  problem = nil, -- why the uploader could not be started last time, for :HackatimeInfo
  on_problem = function() end,
}

local windows = vim.fn.has("win32") == 1
local limit = 500
local queue = {}
local sending = {} -- batches that would be lost if NeoVim ended now, oldest first
local start_ms = 0 -- how long starting the last uploader took
local tried, waiting, checking

local function ms_since(time)
  return (uv.hrtime() - time) / 1e6
end

local function close(handle)
  if handle and not handle:is_closing() then
    handle:close()
  end
end

local function forget(batch)
  for i, other in ipairs(sending) do
    if other == batch then
      return table.remove(sending, i)
    end
  end
end

-- NeoVim empties its own temporary folder on quit, so the file goes elsewhere
local function quit_folder()
  local dir = vim.fn.stdpath("cache") .. "/hackatime"
  vim.fn.mkdir(dir, "p", tonumber("700", 8))
  for name in vim.fs.dir(dir) do
    local path = dir .. "/" .. name
    local stat = name:match("^quit%-") and uv.fs_stat(path)
    if stat and os.time() - stat.mtime.sec > 60 then
      uv.fs_unlink(path)
    end
  end
  return dir
end

-- a file can hold any amount before the uploader starts reading; a pipe cannot
local function store(text)
  local ok, dir = pcall(quit_folder)
  if not ok then
    return nil
  end
  local path = ("%s/quit-%d-%.0f.json"):format(dir, uv.os_getpid(), uv.hrtime())
  local fd = uv.fs_open(path, "wx", tonumber("600", 8))
  if not fd then
    return nil
  end
  local written = uv.fs_write(fd, text)
  uv.fs_close(fd)
  fd = written == #text and uv.fs_open(path, "r", 0) or nil
  if not fd then
    uv.fs_unlink(path)
    return nil
  end
  return fd, path
end

local function quit_environment()
  if not windows then
    return nil
  end
  -- the uploader would open a visible window to look for WSL
  local list = { "WAKATIME_WSL=off" }
  for name, value in pairs(uv.os_environ()) do
    if name:upper() ~= "WAKATIME_WSL" then
      table.insert(list, name .. "=" .. value)
    end
  end
  return list
end

local function start(found, batch, quitting)
  local began = uv.hrtime()
  local args, text = cli.args(found, batch)
  local fd, path
  if quitting and text then
    fd, path = store(text)
  end
  local stdin = not fd and uv.new_pipe() or nil
  -- on Windows, programs started by a detached uploader open visible windows
  local detached = quitting or not windows
  local process, problem
  process, problem = uv.spawn(found.cmd[1], {
    args = vim.list_extend(vim.list_slice(found.cmd, 2), args),
    stdio = { fd or stdin },
    env = quitting and quit_environment() or nil,
    hide = true,
    detached = detached,
  }, function(code, signal)
    code = signal ~= 0 and code == 0 and 128 + signal or code
    close(process)
    close(stdin)
    forget(batch)
    vim.schedule(function()
      M.last = { code = code, time = clock.now() }
      M.on_result(code)
    end)
  end)
  start_ms = ms_since(began)
  if fd then
    uv.fs_close(fd)
    uv.fs_unlink(path)
  end
  if not process then
    close(stdin)
    M.problem = ("The uploader could not be started: %s."):format(tostring(problem))
    M.on_problem()
    return false
  end
  M.problem = nil
  if not detached or (stdin and text) then
    table.insert(sending, batch)
  end
  local function written()
    close(stdin)
    if detached then
      forget(batch)
    end
  end
  if not (stdin and text and stdin:write(text, written)) then
    written()
  end
  return true
end

local function trim()
  while #queue > limit do
    table.remove(queue, 1)
  end
end

local function seconds_left()
  return tried and tried + M.batch_seconds - uv.hrtime() / 1e9 or 0
end

local function tick()
  if #queue == 0 then
    return
  end
  local left = seconds_left()
  if left <= 0 then
    M.flush()
  elseif not waiting then
    waiting = true
    vim.defer_fn(function()
      waiting = false
      tick()
    end, math.ceil(left * 1000))
  end
end

-- while quitting, flush_on_exit takes everything
local function is_quitting()
  return vim.v.exiting ~= vim.NIL
end

local function send(found)
  if #queue == 0 or is_quitting() then
    return
  end
  local batch = queue
  queue = {}
  local started = start(found, batch, false)
  tried = uv.hrtime() / 1e9
  if not started then
    queue = vim.list_extend(batch, queue)
    trim()
    tick()
  end
end

function M.flush()
  if checking or #queue == 0 or is_quitting() then
    return
  end
  local found = cli.find()
  if not found then
    tried = uv.hrtime() / 1e9
    return tick()
  end
  checking = true
  local function finish()
    checking = false
    send(found)
  end
  ai_logs.prepare(found, function()
    if is_quitting() or ai_logs.ready() then
      finish()
    else
      cli.check(found, finish)
    end
  end)
end

function M.push(heartbeat)
  table.insert(queue, heartbeat)
  trim()
  tick()
end

-- hands over what is left to an uploader that keeps running after NeoVim
function M.flush_on_exit()
  local began = uv.hrtime()
  -- waits until this many milliseconds after the start, or until nothing can be lost
  local function wait(limit_ms)
    vim.wait(math.max(0, math.floor(limit_ms - ms_since(began))), function()
      return #sending == 0
    end, 5, true)
  end
  -- an upload that ends now needs no second one; where starting is slow, less time is left for this
  wait(math.min(250, 400 - 2 * start_ms))
  local left = {}
  for _, batch in ipairs(sending) do
    vim.list_extend(left, batch)
  end
  vim.list_extend(left, queue)
  sending, queue = {}, {}
  local found = #left > 0 and cli.find()
  if found and start(found, left, true) then
    wait(450)
  end
  ai_logs.stop()
end

return M
