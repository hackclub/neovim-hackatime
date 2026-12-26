local config = require("hackatime.config")
local uv = vim.uv
local M = {
  write_seconds = 5,
  retry_seconds = 600,
  problem = nil, -- why AI logs are left out, for :HackatimeInfo
}

local key = "ai_logs_last_parsed_at"
local released = 1796083200 -- 2026-12-01; an earlier time means the clock is wrong
local hung -- a write that went over its time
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

-- Stops only a write that hung. A normal one is left to finish, also after
-- NeoVim: the uploader empties the file before it fills it again.
function M.stop()
  if hung then
    hung:kill("sigkill")
    hung = nil
  end
end

local function target(found)
  return config.internal_file() .. "\0" .. table.concat(found.cmd, "\0")
end

-- the uploader does the writing, as it has a lock on the file
local function write(found, now, done)
  M.stop()
  tried = { target = target(found), time = uv.hrtime() / 1e9 }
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
    if hung == process then
      hung = nil
    end
    finish()
  end)
  if process then
    timer:start(M.write_seconds * 1000, 0, function()
      hung = process
      finish()
    end)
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
  if tried and tried.target == target(found) and uv.hrtime() / 1e9 - tried.time < M.retry_seconds then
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
