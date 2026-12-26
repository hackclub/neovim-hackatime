local clock = require("hackatime.clock")
local debugging = require("hackatime.debugging")
local edits = require("hackatime.edits")
local sender = require("hackatime.sender")
local snapshot = require("hackatime.snapshot")
local api = vim.api

local M = {
  wait_ms = 50,
  last_error = nil, -- the last problem inside the plugin
  blocked = function() end, -- a reason to record nothing, or nil
}

local rules
local current -- the buffer the person is in
local was_blocked = false
local saves = {} -- snapshots of saved files, waiting for a decision
local looking = false -- whether the current file waits for a decision
local pasting = false -- whether more pieces of a paste are to come
local timer, on_time

-- Every way into this module goes through here. Nothing is returned, because
-- NeoVim would take it as a wish to stop listening.
local function guard(fn)
  return function(...)
    local ok, err = pcall(fn, ...)
    if not ok then
      M.last_error = tostring(err):match("[^\n]*")
    end
  end
end

local function allowed()
  if M.blocked() then
    was_blocked = true
    return false
  end
  if was_blocked then
    was_blocked = false
    edits.start_again()
  end
  return true
end

-- tells the rules what happened in the current buffer; true if a person did it
local function note(kind)
  if not allowed() then
    return false
  end
  local now = clock.now()
  rules:set_debugging(debugging.is_running(), now)
  local path, at = edits.report(current, now)
  return path ~= nil and rules:note(kind, at, path, api.nvim_buf_line_count(current))
end

local function wait()
  timer:start(M.wait_ms, 0, on_time)
end

-- For everything that can lead to a heartbeat: tells the rules about it, and
-- decides a moment later whether to make one.
local function happened(kind)
  -- An edit no event has told about yet comes first, by the rules for text.
  -- Otherwise a script's edit would look like the person's.
  if kind ~= "text" and edits.is_waiting(current) then
    happened("text")
  end
  if note(kind) then
    looking = true
    wait()
  end
end

-- Reports an edit that no event has told about yet, as happened() does by itself.
-- Call this first for anything else that changes how an edit is judged, such as a
-- key, a paste or a save.
local function settle()
  if edits.is_waiting(current) then
    happened("text")
  end
end

-- Reports such an edit too, but leads to no heartbeat: only its lines are counted.
-- Call this when the person goes to another file or a build starts, as that makes
-- a heartbeat of its own.
local function settle_lines()
  if edits.is_waiting(current) then
    note("text")
  end
end

local function go_to(buf)
  if buf ~= current then
    settle_lines()
    current = buf
  end
end

local function decide(snap, is_save)
  local heartbeat = snap and rules:decide(clock.now(), snap, is_save)
  if heartbeat then
    sender.push(heartbeat)
  end
end

local function decide_waiting()
  local waiting = saves
  saves = {}
  if not allowed() then
    looking = false
    return
  end
  for _, snap in ipairs(waiting) do
    decide(snap, true)
  end
  -- while another plugin works in some other buffer, this waits for the next event
  if looking and api.nvim_get_current_buf() == current then
    looking = false
    decide(snapshot.take(), false)
  end
end

on_time = vim.schedule_wrap(guard(decide_waiting))

-- BufEnter also comes for a buffer that another plugin only visits, and nothing
-- tells when it goes back. The next typed key does.
local function on(kind)
  return function()
    go_to(api.nvim_get_current_buf())
    if not pasting then
      happened(kind)
    end
  end
end

-- A paste from the terminal is a person, but sends no keys. A long one comes in
-- pieces, which count as one edit once the last piece is in. Any piece can be
-- empty, but a paste without any text is not a person.
local function pasted(lines, phase)
  if edits.in_macro() then
    return
  end
  if phase ~= 2 and phase ~= 3 then
    -- a new paste; one before it may have been given up
    pasting = false
  end
  local empty = #lines == 0 or (#lines == 1 and lines[1] == "")
  if empty and not pasting then
    return
  end
  if not pasting then
    go_to(api.nvim_get_current_buf())
    settle()
  end
  rules:input(clock.now())
  pasting = phase == 1 or phase == 2
  if phase == 3 then
    -- the last piece may be empty, and then no event follows
    vim.schedule(guard(settle))
  end
end

local function listen_for_pastes()
  local paste, notice = vim.paste, guard(pasted)
  vim.paste = function(...)
    -- only whether there is any text matters, not what it says
    notice(...)
    return paste(...)
  end
end

local function saved(event)
  -- :wa visits other buffers without entering them
  if event.buf ~= current then
    return
  end
  settle()
  if not note("save") then
    return
  end
  local snap, before = snapshot.take(), saves[#saves]
  if snap then
    local again = before and before.entity == snap.entity
    saves[again and #saves or #saves + 1] = snap
    wait()
  end
end

local function renamed(event)
  edits.renamed(event.buf)
  if event.event == "BufFilePost" and event.buf == current then
    happened("enter")
  elseif event.event == "BufWipeout" then
    -- also comes when a buffer without a name gets one from :w
    snapshot.forget(event.buf)
  end
end

local function build_is_over()
  rules:set_building(false, clock.now())
end

local function build_started()
  if allowed() and not edits.in_macro() then
    settle_lines()
    decide_waiting()
    rules:set_building(true, clock.now())
    -- another plugin can stop the build here, and then no end is reported
    vim.schedule(guard(build_is_over))
    looking = note("build") or looking
    -- NeoVim may do nothing else until the build ends
    decide_waiting()
  end
end

local function build_ended()
  build_is_over()
  happened("build")
end

local function person_arrived()
  settle()
  rules:input(clock.now())
  on("enter")()
end

local function leaving()
  -- keys typed very fast can quit before NeoVim reports the change
  settle()
  decide_waiting()
end

function M.start(R)
  rules = R
  timer = assert(vim.uv.new_timer())
  current = api.nvim_get_current_buf()
  edits.start({
    rules = R,
    guard = guard,
    allowed = allowed,
    is_current = function(buf)
      return buf == current
    end,
  })
  debugging.start({
    guard = guard,
    changed = function()
      happened("debug")
    end,
  })

  -- the key itself is never looked at
  vim.on_key(guard(function(_, typed)
    if typed ~= "" then
      -- a paste that was given up has no last piece
      pasting = false
      go_to(api.nvim_get_current_buf())
      settle()
      rules:input(clock.now())
    else
      edits.untyped_key(current)
    end
  end), api.nvim_create_namespace("hackatime"))
  listen_for_pastes()

  local group = api.nvim_create_augroup("hackatime", { clear = true })
  local function listen(events, fn, pattern)
    api.nvim_create_autocmd(events, { group = group, pattern = pattern, callback = guard(fn) })
  end
  listen("UIEnter", person_arrived)
  listen("WinEnter", function()
    go_to(api.nvim_get_current_buf())
  end)
  listen("BufEnter", on("enter"))
  listen({ "CursorMoved", "CursorMovedI" }, on("move"))
  listen({ "TextChanged", "TextChangedI", "TextChangedP" }, on("text"))
  listen("BufWritePost", saved)
  listen({ "BufFilePost", "BufWipeout" }, renamed)
  listen("QuickFixCmdPre", build_started, { "make", "lmake" })
  listen("QuickFixCmdPost", build_ended, { "make", "lmake" })
  listen("VimLeavePre", leaving)
  -- later than VimLeavePre, where other plugins may still save files
  listen("VimLeave", decide_waiting)
  listen("VimLeave", sender.flush_on_exit)

  local someone = #api.nvim_list_uis() > 0
  guard(someone and person_arrived or on("enter"))()
end

return M
