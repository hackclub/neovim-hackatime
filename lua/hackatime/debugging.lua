local M = {}

local guard, changed
local sessions = {} -- the ones that are running
local listening = false
local broken = false -- nvim-dap is not what is expected, so it is left alone

-- changed() is called when a session starts or ends
function M.start(opts)
  guard, changed = opts.guard, opts.changed
end

local function session_listener(running)
  return guard(function(session)
    sessions[session] = running
    changed()
  end)
end

-- nvim-dap may be loaded at any time
local function watch_dap()
  local dap = package.loaded.dap
  if listening or type(dap) ~= "table" or not dap.listeners then
    return
  end
  local after = dap.listeners.after
  after.event_initialized.hackatime = session_listener(true)
  after.event_terminated.hackatime = session_listener(nil)
  after.event_exited.hackatime = session_listener(nil)
  after.disconnect.hackatime = session_listener(nil)
  for _, session in pairs(dap.sessions and dap.sessions() or {}) do
    sessions[session] = true
  end
  listening = true
end

local function any_running()
  watch_dap()
  for session in pairs(sessions) do
    if not session.closed then
      return true
    end
    sessions[session] = nil
  end
  return false
end

function M.is_running()
  if broken then
    return false
  end
  local ok, running = pcall(any_running)
  broken = not ok
  return ok and running
end

return M
