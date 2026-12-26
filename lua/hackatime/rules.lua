local M = {}

local HEARTBEAT_GAP = 120
local SAME_SAVE = 600
local PRESENT = 120
local PRESENT_BY_KIND = { move = 2, text = 2 }

local R = {}
R.__index = R

function M.new(opts)
  return setmetatable({
    has_ai = opts.has_ai,
    debugging = false,
    building = false,
    state_changed = false,
    saves = {},
  }, R)
end

-- a time later than now means the clock went back, so it counts as long ago
local function since(time, now)
  if not time or time > now then
    return math.huge
  end
  return now - time
end

function R:input(now)
  self.last_input = now
end

function R:note(kind, now, file, lines)
  return since(self.last_input, now) <= (PRESENT_BY_KIND[kind] or PRESENT)
end

function R:set_state(name, on)
  if self[name] ~= on then
    self[name] = on
    self.state_changed = true
  end
end

function R:set_debugging(on, now)
  self:set_state("debugging", on)
end

function R:set_building(on, now)
  self:set_state("building", on)
end

function R:category()
  if self.debugging then
    return "debugging"
  elseif self.building then
    return "building"
  end
end

-- remembers this save and tells whether it repeats the one before it
function R:repeats_save(now, snap)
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
  beat.human_line_changes = 0
  beat.ai_line_changes = 0
  return beat
end

-- does not check that a person is there: call it only after note() said so
function R:decide(now, snap, is_save)
  is_save = is_save == true
  if not is_save and not self:is_due(now, snap.entity) then
    return nil
  end
  local dropped = is_save and self:repeats_save(now, snap)
  self.last_time = now
  self.last_file = snap.entity
  if dropped then
    return nil
  end
  self.state_changed = false
  return self:heartbeat(now, snap, is_save)
end

return M
