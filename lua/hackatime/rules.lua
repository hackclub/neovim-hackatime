local line_counts = require("hackatime.lines")
local M = {}

local HEARTBEAT_GAP = 120
local SAME_SAVE = 600
local PRESENT = 120
local PRESENT_BY_KIND = { move = 2, text = 2 }
local TYPING = 1
local LARGE_CHARS = 50
local LARGE_BREAKS = 2
local MAX_GROWTH = 50
local GROWTH_WINDOW = 60
local AI_WINDOW = 0.5
local AI_INSERTS = 5
local AI_TYPING = 2
local AI_PAUSE = 1

local R = {}
R.__index = R

function M.new(opts)
  return setmetatable({
    has_ai = opts.has_ai,
    debugging = false,
    building = false,
    ai = false,
    state_changed = false,
    large_inserts = {},
    typing_count = 0,
    files = {},
    saves = {},
  }, R)
end

local function since(time, now)
  if not time or time > now then
    return math.huge
  end
  return now - time
end

function R:input(now)
  self.last_input = now
end

function R:set_state(name, on)
  if self[name] ~= on then
    self[name] = on
    self.state_changed = true
  end
end

function R:update_ai(now)
  if self.typing_count >= AI_TYPING and since(self.last_typing, now) >= AI_PAUSE then
    self:set_state("ai", false)
  end
end

function R:is_ai()
  return self.ai
end

function R:file_record(name)
  local file = self.files[name]
  if not file then
    file = { human = 0, ai = 0, touched = false, edited = line_counts.new() }
    self.files[name] = file
  end
  return file
end

function R:large_insert(now)
  local recent = { now }
  for _, time in ipairs(self.large_inserts) do
    if since(time, now) <= AI_WINDOW then
      recent[#recent + 1] = time
    end
  end
  self.large_inserts = recent
  self.typing_count = 0
  if #recent >= AI_INSERTS and self.has_ai() then
    self:set_state("ai", true)
  end
end

function R:typing(now, file)
  self:file_record(file).touched = true
  self.large_inserts = {}
  self.typing_count = self.typing_count + 1
  self.last_typing = now
end

function R:change(now, file, change)
  self:update_ai(now)
  if change.chars > LARGE_CHARS or change.breaks > LARGE_BREAKS then
    self:large_insert(now)
  elseif since(self.last_input, now) <= TYPING then
    self:typing(now, file)
  end
end

local function lines_added(file, now, lines)
  local added = lines - (file.lines or lines)
  if added > MAX_GROWTH and since(file.looked, now) <= GROWTH_WINDOW then
    return 0
  end
  return added
end

function R:edited(file, row, old, new)
  self:file_record(file).edited:replace(row, old, new)
end

function R:rebase(file, lines, now)
  local seen = self:file_record(file)
  seen.lines, seen.looked = lines, now
  seen.edited:forget()
end

function R:note(kind, now, file, lines)
  self:update_ai(now)
  local present = since(self.last_input, now) <= (PRESENT_BY_KIND[kind] or PRESENT)
  local seen = self:file_record(file)
  local added = lines_added(seen, now, lines)
  seen.lines, seen.looked = lines, now
  if self.ai or present then
    seen.edited:keep()
  else
    seen.edited:drop()
  end
  if self.ai then
    seen.ai = seen.ai + added
  elseif present then
    seen.human = seen.human + added
  end
  if kind == "save" and present then
    seen.touched = true
  end
  present = present or (self.ai and kind == "text")

  local switched = self.noted_file ~= nil and self.noted_file ~= file
  self.noted_file = file
  if kind == "save" or switched then
    self:set_state("ai", false)
  end
  return present
end

function R:set_activity(name, on, now)
  self:update_ai(now)
  on = not not on
  if on and not self[name] then
    self:set_state("ai", false)
  end
  self:set_state(name, on)
end

function R:set_debugging(on, now)
  self:set_activity("debugging", on, now)
end

function R:set_building(on, now)
  self:set_activity("building", on, now)
end

function R:category()
  if self.debugging then
    return "debugging"
  elseif self.building then
    return "building"
  elseif self.ai then
    return "ai coding"
  end
end

function R:record_save(now, snap)
  local before = self.saves[snap.entity]
  self.saves[snap.entity] = { time = now, lineno = snap.lineno, cursorpos = snap.cursorpos }
  return before ~= nil
    and before.lineno == snap.lineno
    and before.cursorpos == snap.cursorpos
    and since(before.time, now) < SAME_SAVE
end

function R:is_due(now, file)
  return self.state_changed
    or file ~= self.last_file
    or since(self.last_time, now) > HEARTBEAT_GAP
end

function R:heartbeat(now, snap, is_save)
  local beat = {}
  for field, value in pairs(snap) do
    beat[field] = value
  end
  beat.time = now
  beat.is_write = is_save
  beat.category = self:category()
  local file = self:file_record(snap.entity)
  beat.human_line_changes = file.touched and file.human or 0
  beat.ai_line_changes = file.ai
  beat.line_additions, beat.line_deletions = file.edited:take()
  file.human, file.ai, file.touched = 0, 0, false
  return beat
end

function R:decide(now, snap, is_save)
  self:update_ai(now)
  is_save = is_save == true
  if not is_save and not self:is_due(now, snap.entity) then
    return nil
  end
  local dropped = is_save and self:record_save(now, snap)
  self.last_time = now
  self.last_file = snap.entity
  if dropped then
    return nil
  end
  self.state_changed = false
  return self:heartbeat(now, snap, is_save)
end

return M
