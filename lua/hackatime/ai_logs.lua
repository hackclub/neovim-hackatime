local config = require("hackatime.config")
local uv = vim.uv
local M = {
  write_seconds = 5, -- how long an upload waits for a write
  hung_seconds = 30, -- after how long a write may be stopped
  retry_seconds = 600,
  problem = nil, -- why AI logs are left out, for :HackatimeInfo
}

local key = "ai_logs_last_parsed_at"
local released = 1796083200 -- 2026-12-01; an earlier time means the clock is wrong
local writing = {} -- the writes that have not ended yet, and when each began
local tried -- the last write that did not work: { target, time }

function M.enabled()
  return config.options.ai_transcripts and not config.flag("sync_ai_disabled", false)
end

-- without a start date the uploader would go back to before the plugin was installed
function M.ready()
  return M.enabled() and config.internal(key) ~= nil
end

-- true when a date can be written: the file has none, and can be read
local function missing()
  local date, unreadable = config.internal(key)
  M.problem = unreadable and "could not read the start date" or nil
  if date then
    tried = nil
  end
  return not date and not unreadable
end

local function seconds()
  return uv.hrtime() / 1e9
end

-- Stops only a write that hung. Any other is left to finish, also after NeoVim:
-- the uploader empties the file before it fills it again, which can be slow.
function M.stop()
  for process, began in pairs(writing) do
    if seconds() - began >= M.hung_seconds then
      process:kill("sigkill")
      writing[process] = nil
    end
  end
end

local function target(found)
  return config.internal_file() .. "\0" .. table.concat(found.cmd, "\0")
end

-- the uploader does the writing, as it has a lock on the file
local function write(found, now, done)
  M.stop()
  tried = { target = target(found), time = seconds() }
  local timer, process, finished = uv.new_timer(), nil, false
  local function finish()
    if finished then
      return
    end
    finished = true
    timer:close()
    vim.schedule(function()
      if missing() then
        M.problem = "could not record a start date"
      end
      done()
    end)
  end
  local date = os.date("!%Y-%m-%dT%H:%M:%SZ", now)
  process = uv.spawn(found.cmd[1], {
    args = vim.list_extend(vim.list_slice(found.cmd, 2), {
      "--config", config.internal_file(),
      "--config-section", "internal",
      "--config-write", key .. "=" .. date,
    }),
    hide = true,
    detached = true, -- on Windows it would end with NeoVim; it starts no programs of its own
  }, function()
    process:close()
    writing[process] = nil
    finish()
  end)
  if process then
    writing[process] = seconds()
    timer:start(M.write_seconds * 1000, 0, finish)
  else
    finish()
  end
end

-- makes sure there is a start date, in the background if it has to be written, then calls done
function M.prepare(found, done)
  if not M.enabled() then
    M.problem = nil
    return done()
  end
  if not missing() then
    return done()
  end
  if tried and tried.target == target(found) and seconds() - tried.time < M.retry_seconds then
    M.problem = "could not record a start date"
    return done()
  end
  -- a file that is just being saved looks empty for a moment
  vim.defer_fn(function()
    if vim.v.exiting ~= vim.NIL or not missing() then
      return done()
    end
    local now = os.time()
    if now < released then
      M.problem = "the clock of this computer is wrong"
      return done()
    end
    write(found, now, done)
  end, 50)
end

return M
