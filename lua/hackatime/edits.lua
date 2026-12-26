local clock = require("hackatime.clock")
local snapshot = require("hackatime.snapshot")
local api = vim.api
local M = {}

local READ_LIMIT = 4096
local MAX_CHANGES = 100
local MAX_DELAY = 120

local rules, guard, allowed, is_current
local buffers = {} -- by number: { path, stale, edit }

-- guard wraps every callback, allowed() says whether to record at all, and
-- is_current(buf) whether the person is in that buffer
function M.start(opts)
  rules, guard = opts.rules, opts.guard
  allowed, is_current = opts.allowed, opts.is_current
end

function M.in_macro()
  return vim.fn.reg_executing() ~= ""
end

-- how much was put in, without the white space around it
local function measure(buf, row, col, rows, cols, bytes)
  local size = { chars = bytes, breaks = rows }
  if bytes == 0 or bytes > READ_LIMIT then
    return size
  end
  local last, stop, ending = row + rows, rows == 0 and col + cols or cols, 0
  if last == api.nvim_buf_line_count(buf) then
    -- the line break after the last line cannot be read
    last, ending = last - 1, 1
    stop = #api.nvim_buf_get_lines(buf, last, last + 1, true)[1]
  end
  local ok, lines = pcall(api.nvim_buf_get_text, buf, row, col, last, stop, {})
  local text = ok and table.concat(lines, "\n") or ""
  -- in 0.10 some commands report a change before making it
  if #text + ending == bytes then
    text = vim.trim(text)
    size.chars = #text:gsub("[\128-\191]", "")
    size.breaks = select(2, text:gsub("\n", ""))
  end
  return size
end

local function on_bytes(_, buf, _, row, col, _, _, _, _, rows, cols, bytes)
  local buffer = buffers[buf]
  if not buffer then
    return
  end
  if not is_current(buf) then
    buffer.stale = true
    return
  end
  -- All changes until the next event are one edit, as large as the largest.
  -- One command can make very many, and the first ones tell enough.
  local edit = buffer.edit or { changes = 0, chars = 0, breaks = 0 }
  if edit.changes >= MAX_CHANGES then
    return
  end
  if M.in_macro() then
    buffer.stale = true
    return
  end
  if not allowed() then
    return
  end
  local size = measure(buf, row, col, rows, cols, bytes)
  local changes = edit.changes + 1
  -- Not known for a full edit, as later changes are not looked at. Changes while
  -- a command is being typed are not the person's, so those get no time either.
  local timed = changes < MAX_CHANGES and api.nvim_get_mode().mode ~= "c"
  buffer.edit = {
    changes = changes,
    chars = math.max(edit.chars, size.chars),
    breaks = math.max(edit.breaks, size.breaks),
    at = timed and clock.now() or nil,
  }
end

-- Once an edit is full, changes are not looked at any more, so a macro that comes
-- after it in the same command is noticed by its keys.
function M.untyped_key(buf)
  local buffer = buffers[buf]
  local edit = buffer and not buffer.stale and buffer.edit
  if edit and edit.changes >= MAX_CHANGES and M.in_macro() then
    buffer.stale = true
  end
end

-- counting starts again from the lines there are now, so nobody gets the difference
local function rebase(buf, buffer)
  rules:rebase(buffer.path, api.nvim_buf_line_count(buf), clock.now())
  buffer.stale = false
  buffer.edit = nil
end

local function on_reload(_, buf)
  local buffer = buffers[buf]
  if buffer and buffer.path and allowed() then
    rebase(buf, buffer)
  end
end

-- what is known about a buffer, or nil if it is not a file
local function track(buf)
  local buffer = buffers[buf]
  if buffer and buffer.path then
    return buffer
  end
  local path = snapshot.path(buf)
  if not path then
    return nil
  end
  if not buffer then
    buffer = {}
    local attached = api.nvim_buf_attach(buf, false, {
      on_bytes = guard(on_bytes),
      on_reload = guard(on_reload),
      on_detach = function()
        buffers[buf] = nil
      end,
    })
    if not attached then
      return nil
    end
    buffers[buf] = buffer
  end
  buffer.path, buffer.stale = path, true
  return buffer
end

-- NeoVim can be busy for seconds between an edit and the next event, so the edit's
-- own time says better if a person was there. It is of no use if there was input
-- after it, as in a paste in pieces, or if it is too long ago.
local function time_of(edit, now)
  local at = edit.at
  if at and at >= (rules.last_input or at) and at <= now and now - at <= MAX_DELAY then
    return at
  end
  return now
end

-- Tells the rules about the edit since the last event. Returns the file's path and
-- the time to judge the event by, or nil if this event does not count: not a file,
-- or a macro is running.
function M.report(buf, now)
  local buffer = track(buf)
  if not buffer then
    return nil
  end
  if buffer.stale then
    rebase(buf, buffer)
  end
  if M.in_macro() then
    return nil
  end
  local at = now
  if buffer.edit then
    at = time_of(buffer.edit, now)
    rules:change(at, buffer.path, buffer.edit)
    buffer.edit = nil
  end
  return buffer.path, at
end

-- whether there is an edit that no event has reported yet
function M.is_waiting(buf)
  local buffer = buffers[buf]
  return buffer ~= nil and buffer.edit ~= nil
end

-- the next event asks for the path again
function M.renamed(buf)
  if buffers[buf] then
    buffers[buf].path = nil
  end
end

-- nobody gets the lines changed until now
function M.start_again()
  for _, buffer in pairs(buffers) do
    buffer.stale = true
  end
end

return M
