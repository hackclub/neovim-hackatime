local clock = require("hackatime.clock")
local snapshot = require("hackatime.snapshot")
local api = vim.api
local M = {}

local READ_LIMIT = 4096
local MAX_CHANGES = 100
local MAX_DELAY = 120

local rules, guard, allowed, is_current
local buffers = {}

function M.start(opts)
  rules, guard = opts.rules, opts.guard
  allowed, is_current = opts.allowed, opts.is_current
end

function M.in_macro()
  return vim.fn.reg_executing() ~= ""
end

local function measure(buf, row, col, rows, cols, bytes)
  local size = { chars = bytes, breaks = rows }
  if bytes == 0 or bytes > READ_LIMIT then
    return size
  end
  local last, stop, ending = row + rows, rows == 0 and col + cols or cols, 0
  if last == api.nvim_buf_line_count(buf) then
    last, ending = last - 1, 1
    stop = #api.nvim_buf_get_lines(buf, last, last + 1, true)[1]
  end
  local ok, lines = pcall(api.nvim_buf_get_text, buf, row, col, last, stop, {})
  local text = ok and table.concat(lines, "\n") or ""
  if #text + ending == bytes then
    text = vim.trim(text)
    size.chars = #text:gsub("[\128-\191]", "")
    size.breaks = select(2, text:gsub("\n", ""))
  end
  return size
end

local function ends_at(buf, row, col)
  local ok, length = pcall(function()
    return api.nvim_buf_get_offset(buf, row + 1) - api.nvim_buf_get_offset(buf, row) - 1
  end)
  return ok and length == col
end

local function whole_lines(buf, row, col, old_rows, old_cols, old_bytes, rows, cols, bytes)
  if old_rows == 0 and rows == 0 then
    return row, 1, 1
  elseif col == 0 and old_cols == 0 and cols == 0 then
    return row, old_rows, rows
  end
  local only_added = old_bytes == 0 and ends_at(buf, row + rows, cols)
  local only_deleted = bytes == 0 and old_bytes == old_rows + old_cols
  if (only_added or only_deleted) and ends_at(buf, row, col) then
    return row + 1, old_rows, rows
  end
  return row, old_rows + 1, rows + 1
end

local function on_bytes(_, buf, _, row, col, _, old_rows, old_cols, old_bytes, rows, cols, bytes)
  local buffer = buffers[buf]
  if not buffer then
    return
  end
  if not is_current(buf) then
    buffer.stale = true
    return
  end
  local edit = buffer.edit or { changes = 0, chars = 0, breaks = 0 }
  local function count_lines()
    if buffer.path then
      rules:edited(buffer.path, whole_lines(buf, row, col, old_rows, old_cols, old_bytes, rows, cols, bytes))
    end
  end
  if edit.changes >= MAX_CHANGES then
    return count_lines()
  end
  if M.in_macro() then
    buffer.stale = true
    return
  end
  if not allowed() then
    return
  end
  count_lines()
  local size = measure(buf, row, col, rows, cols, bytes)
  local changes = edit.changes + 1
  local timed = changes < MAX_CHANGES and api.nvim_get_mode().mode ~= "c"
  buffer.edit = {
    changes = changes,
    chars = math.max(edit.chars, size.chars),
    breaks = math.max(edit.breaks, size.breaks),
    at = timed and clock.now() or nil,
  }
end

function M.untyped_key(buf)
  local buffer = buffers[buf]
  local edit = buffer and not buffer.stale and buffer.edit
  if edit and edit.changes >= MAX_CHANGES and M.in_macro() then
    buffer.stale = true
  end
end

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

local function time_of(edit, now)
  local at = edit.at
  if at and at >= (rules.last_input or at) and at <= now and now - at <= MAX_DELAY then
    return at
  end
  return now
end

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

function M.is_waiting(buf)
  local buffer = buffers[buf]
  return buffer ~= nil and buffer.edit ~= nil
end

function M.renamed(buf)
  if buffers[buf] then
    buffers[buf].path = nil
  end
end

function M.start_again()
  for _, buffer in pairs(buffers) do
    buffer.stale = true
  end
end

return M
