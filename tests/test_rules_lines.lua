local h = require("helpers")
local rules = require("hackatime.rules")
local eq = h.eq

local TYPED = { chars = 1, breaks = 0 }
local DELETED = { chars = 0, breaks = 0 }
local LARGE = { chars = 51, breaks = 0 }

local function new(has_ai)
  return rules.new({
    has_ai = function()
      return has_ai ~= false
    end,
  })
end

local function opened(r, t, file, lines)
  r:note("enter", t, file, lines)
end

local function typed(r, t, file, lines, change)
  r:input(t)
  r:change(t, file, change or TYPED)
  r:note("text", t, file, lines)
end

local function decide(r, t, file, is_save, over)
  local snap = { entity = file, lineno = 1, cursorpos = 1, lines = 10 }
  return r:decide(t, vim.tbl_extend("force", snap, over or {}), is_save)
end

local function sent(r, t, file, is_save)
  local beat = decide(r, t, file, is_save)
  if not beat then
    error("expected a heartbeat, got none", 2)
  end
  return { beat.human_line_changes, beat.ai_line_changes, beat.category }
end

local function turn_ai_on(r, t, file)
  for i = 4, 0, -1 do
    r:change(t - i / 8, file or "a.lua", LARGE)
  end
  if not r:is_ai() then
    error("AI should be on", 2)
  end
end

local T = {}

T["typed lines are sent once"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 13)
  eq({ 3, 0 }, sent(r, 101, "a.lua"))
  typed(r, 222, "a.lua", 13)
  eq({ 0, 0 }, sent(r, 222, "a.lua"))
end

local function counted(r, t, file, is_save)
  local beat = assert(decide(r, t, file, is_save))
  return { beat.line_additions, beat.line_deletions }
end

T["lines added and deleted are sent once"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:edited("a.lua", 4, 2, 0)
  typed(r, 101, "a.lua", 8, DELETED)
  r:edited("a.lua", 4, 0, 3)
  typed(r, 102, "a.lua", 11)
  eq({ 3, 2 }, counted(r, 102, "a.lua"))
  eq({ 0, 0 }, counted(r, 223, "a.lua"))
end

T["a large paste is counted in full"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(101)
  r:edited("a.lua", 4, 0, 300)
  r:change(101, "a.lua", LARGE)
  r:note("text", 101, "a.lua", 310)
  eq({ 300, 0 }, counted(r, 101, "a.lua"))
end

T["lines changed while nobody is there are not counted"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:edited("a.lua", 4, 1, 3)
  r:note("text", 101, "a.lua", 12)
  r:edited("a.lua", 4, 1, 1)
  typed(r, 102, "a.lua", 12)
  eq({ 1, 1 }, counted(r, 102, "a.lua"))
end

T["lines from AI are counted"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  turn_ai_on(r, 101)
  r:edited("a.lua", 4, 0, 6)
  r:note("text", 101, "a.lua", 16)
  eq({ 6, 0 }, counted(r, 101, "a.lua"))
end

T["lines of each file are counted apart"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:edited("a.lua", 4, 0, 2)
  typed(r, 101, "a.lua", 12)
  opened(r, 102, "b.lua", 10)
  r:edited("b.lua", 4, 1, 0)
  typed(r, 103, "b.lua", 9, DELETED)
  eq({ 0, 1 }, counted(r, 103, "b.lua"))
  eq({ 2, 0 }, counted(r, 104, "a.lua"))
end

T["a file read again forgets lines nobody claimed"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:edited("a.lua", 4, 0, 2)
  typed(r, 101, "a.lua", 12)
  r:edited("a.lua", 0, 12, 30)
  r:rebase("a.lua", 30, 101)
  typed(r, 102, "a.lua", 30)
  eq({ 2, 0 }, counted(r, 102, "a.lua"))
end

T["lines add up between heartbeats"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 12)
  typed(r, 102, "a.lua", 15)
  typed(r, 103, "a.lua", 14)
  eq({ 4, 0 }, sent(r, 103, "a.lua"))
end

T["removed lines count as negative"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 7, DELETED)
  eq({ -3, 0 }, sent(r, 101, "a.lua"))
end

T["the first look at a file only stores the count"] = function()
  local r = new()
  typed(r, 100, "a.lua", 40)
  eq({ 0, 0 }, sent(r, 100, "a.lua"))
end

T["growth over 50 lines within 60 s counts as 0"] = function()
  for _, case in ipairs({
    { lines = 60, after = 10, human = 50 },
    { lines = 61, after = 10, human = 0 },
    { lines = 61, after = 60, human = 0 },
    { lines = 61, after = 61, human = 51 },
  }) do
    local r = new()
    opened(r, 100, "a.lua", 10)
    typed(r, 100 + case.after, "a.lua", case.lines)
    eq({ case.human, 0 }, sent(r, 100 + case.after, "a.lua"))
  end
end

T["the next line after a capped growth counts"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 90)
  typed(r, 102, "a.lua", 91)
  eq({ 1, 0 }, sent(r, 102, "a.lua"))
end

T["any look restarts the 60 s"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  opened(r, 150, "a.lua", 10)
  typed(r, 170, "a.lua", 61)
  eq({ 0, 0 }, sent(r, 170, "a.lua"))
end

T["removing many lines is not capped"] = function()
  local r = new()
  opened(r, 100, "a.lua", 200)
  typed(r, 101, "a.lua", 100, DELETED)
  eq({ -100, 0 }, sent(r, 101, "a.lua"))
end

T["a look from before the clock went back has expired"] = function()
  local r = new()
  opened(r, 10000, "a.lua", 10)
  typed(r, 6400, "a.lua", 61)
  eq({ 51, 0 }, sent(r, 6400, "a.lua"))
end

T["lines without typing or a save are not sent"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(101)
  eq(true, r:note("text", 101, "a.lua", 15))
  eq({ 0, 0 }, sent(r, 101, "a.lua"))
  typed(r, 222, "a.lua", 16)
  eq({ 1, 0 }, sent(r, 222, "a.lua"))
end

T["a save sends lines without typing"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(101)
  r:note("text", 101, "a.lua", 15)
  r:note("save", 102, "a.lua", 15)
  eq({ 5, 0 }, sent(r, 102, "a.lua", true))
end

T["a save with nobody there does not count as a save"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(101)
  r:note("text", 101, "a.lua", 15)
  eq(false, r:note("save", 300, "a.lua", 15))
  r:input(301)
  r:note("move", 301, "a.lua", 15)
  eq({ 0, 0 }, sent(r, 301, "a.lua"))
end

T["typing is only needed since the file's last heartbeat"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 11)
  eq({ 1, 0 }, sent(r, 101, "a.lua"))
  r:input(222)
  r:note("text", 222, "a.lua", 14)
  eq({ 0, 0 }, sent(r, 222, "a.lua"))
end

T["typing counts within 1 s of input"] = function()
  for _, case in ipairs({ { after = 1, human = 2 }, { after = 1.1, human = 0 } }) do
    local r = new()
    opened(r, 100, "a.lua", 10)
    r:input(101)
    r:change(101 + case.after, "a.lua", TYPED)
    r:note("text", 101 + case.after, "a.lua", 12)
    eq({ case.human, 0 }, sent(r, 101 + case.after, "a.lua"))
  end
end

T["input from before the clock went back is not typing"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(10000)
  r:change(6400, "a.lua", TYPED)
  r:input(6401)
  r:note("text", 6401, "a.lua", 12)
  eq({ 0, 0 }, sent(r, 6401, "a.lua"))
end

T["a large insert is not typing, even right after a key"] = function()
  for _, case in ipairs({
    { change = { chars = 50, breaks = 2 }, human = 2 },
    { change = { chars = 51, breaks = 0 }, human = 0 },
    { change = { chars = 3, breaks = 3 }, human = 0 },
  }) do
    local r = new()
    opened(r, 100, "a.lua", 10)
    r:input(101)
    r:change(101.1, "a.lua", case.change)
    r:note("text", 101.1, "a.lua", 12)
    eq({ case.human, 0 }, sent(r, 101.1, "a.lua"))
  end
end

T["each file keeps its own lines"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  opened(r, 100, "b.lua", 50)
  opened(r, 100, "a.lua", 10)
  eq({ 0, 0 }, sent(r, 100, "a.lua"))
  typed(r, 101, "a.lua", 12)
  eq(nil, decide(r, 101, "a.lua"))
  typed(r, 102, "b.lua", 53)
  eq({ 3, 0 }, sent(r, 102, "b.lua"))
  r:note("enter", 103, "a.lua", 12)
  eq({ 2, 0 }, sent(r, 103, "a.lua"))
end

T["typing in one file does not count for another"] = function()
  local r = new()
  opened(r, 100, "b.lua", 50)
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 11)
  r:note("text", 101, "b.lua", 55)
  eq({ 0, 0 }, sent(r, 101, "b.lua"))
  eq({ 1, 0 }, sent(r, 102, "a.lua"))
end

T["lines changed with nobody there are nobody's"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 10)
  eq(false, r:note("text", 111, "a.lua", 15))
  typed(r, 112, "a.lua", 16)
  eq({ 1, 0 }, sent(r, 112, "a.lua"))
end

T["a new line count can be accepted with no credit"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:rebase("a.lua", 40, 101)
  typed(r, 102, "a.lua", 41)
  eq({ 1, 0 }, sent(r, 102, "a.lua"))
end

T["accepting a count keeps the lines already typed"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  typed(r, 101, "a.lua", 12)
  r:rebase("a.lua", 40, 102)
  typed(r, 103, "a.lua", 41)
  eq({ 3, 0 }, sent(r, 103, "a.lua"))
end

T["accepting a count works for a file not seen before"] = function()
  local r = new()
  r:rebase("a.lua", 40, 101)
  typed(r, 102, "a.lua", 41)
  eq({ 1, 0 }, sent(r, 102, "a.lua"))
end

T["growth over 50 lines within 60 s of accepting a count counts as 0"] = function()
  for _, case in ipairs({ { after = 10, human = 0 }, { after = 60, human = 0 }, { after = 61, human = 51 } }) do
    local r = new()
    opened(r, 100, "a.lua", 10)
    r:rebase("a.lua", 40, 190)
    typed(r, 190 + case.after, "a.lua", 91)
    eq({ case.human, 0 }, sent(r, 190 + case.after, "a.lua"))
  end
end

T["a dropped save keeps the lines and the typing"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(100)
  r:note("save", 100, "a.lua", 10)
  sent(r, 100, "a.lua", true)
  typed(r, 101, "a.lua", 12)
  r:note("save", 102, "a.lua", 12)
  eq(nil, decide(r, 102, "a.lua", true))
  r:input(223)
  r:note("move", 223, "a.lua", 12)
  eq({ 2, 0 }, sent(r, 223, "a.lua"))
end

T["a dropped save counts as a save"] = function()
  local r = new()
  opened(r, 100, "a.lua", 10)
  r:input(100)
  r:note("save", 100, "a.lua", 10)
  sent(r, 100, "a.lua", true)
  r:note("text", 101, "a.lua", 15)
  r:note("save", 102, "a.lua", 15)
  eq(nil, decide(r, 102, "a.lua", true))
  r:input(223)
  r:note("move", 223, "a.lua", 15)
  eq({ 5, 0 }, sent(r, 223, "a.lua"))
end

T["AI turns on at the fifth large insert in 0.5 s"] = function()
  local r = new()
  for _, t in ipairs({ 100, 100.125, 100.25, 100.375 }) do
    r:change(t, "a.lua", LARGE)
    eq(false, r:is_ai())
  end
  r:change(100.5, "a.lua", LARGE)
  eq(true, r:is_ai())
end

T["AI stays off without an AI plugin"] = function()
  local r = new(false)
  for i = 0, 9 do
    r:change(100 + i / 100, "a.lua", LARGE)
  end
  eq(false, r:is_ai())
end

T["AI stays off when the large inserts are spread out"] = function()
  local r = new()
  for i = 0, 20 do
    r:change(100 + i * 0.15, "a.lua", LARGE)
    eq(false, r:is_ai())
  end
end

T["large inserts from before the clock went back have expired"] = function()
  local r = new()
  for i = 0, 3 do
    r:change(10000 + i / 10, "a.lua", LARGE)
  end
  r:change(9999, "a.lua", LARGE)
  eq(false, r:is_ai())
end

T["typing starts the large inserts over"] = function()
  local r = new()
  for i = 0, 3 do
    r:change(100 + i / 100, "a.lua", LARGE)
  end
  r:input(100.1)
  r:change(100.1, "a.lua", TYPED)
  for i = 0, 3 do
    r:change(100.2 + i / 100, "a.lua", LARGE)
    eq(false, r:is_ai())
  end
  r:change(100.25, "a.lua", LARGE)
  eq(true, r:is_ai())
end

T["a small change by a script does not start them over"] = function()
  local r = new()
  for i = 0, 3 do
    r:change(100 + i / 100, "a.lua", LARGE)
  end
  r:change(100.1, "a.lua", TYPED)
  r:change(100.2, "a.lua", LARGE)
  eq(true, r:is_ai())
end

T["one typing change does not turn AI off"] = function()
  local r = new()
  turn_ai_on(r, 100)
  r:input(101)
  r:change(101, "a.lua", TYPED)
  r:note("move", 103, "a.lua", 10)
  eq(true, r:is_ai())
end

T["two typing changes and a 1 s pause turn AI off"] = function()
  local r = new()
  turn_ai_on(r, 100)
  typed(r, 101, "a.lua", 10)
  typed(r, 102, "a.lua", 10)
  r:note("move", 102.9, "a.lua", 10)
  eq(true, r:is_ai())
  r:note("move", 103, "a.lua", 10)
  eq(false, r:is_ai())
end

T["typing on without a pause keeps AI on"] = function()
  local r = new()
  turn_ai_on(r, 100)
  for i = 1, 20 do
    typed(r, 100 + i * 0.75, "a.lua", 10)
    eq(true, r:is_ai())
  end
end

T["small changes by a script do not turn AI off"] = function()
  local r = new()
  turn_ai_on(r, 100)
  for i = 1, 5 do
    r:change(101 + i, "a.lua", TYPED)
  end
  eq(true, r:is_ai())
end

T["a large insert starts the typing count over"] = function()
  local r = new()
  turn_ai_on(r, 100)
  typed(r, 101, "a.lua", 10)
  typed(r, 101.5, "a.lua", 10)
  r:change(102, "a.lua", LARGE)
  typed(r, 102.5, "a.lua", 10)
  r:note("move", 105, "a.lua", 10)
  eq(true, r:is_ai())
  typed(r, 106, "a.lua", 10)
  r:note("move", 107, "a.lua", 10)
  eq(false, r:is_ai())
end

T["every call but is_ai() notices the pause"] = function()
  for name, call in pairs({
    change = function(r)
      r:change(102, "a.lua", LARGE)
    end,
    note = function(r)
      r:note("move", 102, "a.lua", 10)
    end,
    decide = function(r)
      decide(r, 102, "a.lua")
    end,
    set_debugging = function(r)
      r:set_debugging(false, 102)
    end,
    set_building = function(r)
      r:set_building(false, 102)
    end,
  }) do
    local r = new()
    turn_ai_on(r, 100)
    typed(r, 100.5, "a.lua", 10)
    typed(r, 101, "a.lua", 10)
    eq({ name, true }, { name, r:is_ai() })
    call(r)
    eq({ name, false }, { name, r:is_ai() })
  end
end

T["typing from before the clock went back has expired"] = function()
  local r = new()
  turn_ai_on(r, 10000)
  typed(r, 10001, "a.lua", 10)
  typed(r, 10001.1, "a.lua", 10)
  r:note("move", 6400, "a.lua", 10)
  eq(false, r:is_ai())
end

T["lines added while AI is on are AI lines"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  eq(true, r:note("text", 100, "a.lua", 18))
  eq({ 0, 8, "ai coding" }, sent(r, 100, "a.lua"))
  r:note("text", 221, "a.lua", 18)
  eq({ 0, 0, "ai coding" }, sent(r, 221, "a.lua"))
end

T["AI and typed lines are counted apart"] = function()
  local r = new()
  opened(r, 98, "a.lua", 10)
  typed(r, 99, "a.lua", 12)
  turn_ai_on(r, 100)
  r:note("text", 100, "a.lua", 20)
  eq({ 2, 8, "ai coding" }, sent(r, 100, "a.lua"))
end

T["the growth cap is for AI lines too"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  r:note("text", 100, "a.lua", 61)
  eq({ 0, 0, "ai coding" }, sent(r, 100, "a.lua"))
end

T["while AI is on only text changes need nobody there"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  eq(true, r:note("text", 100, "a.lua", 10))
  for _, kind in ipairs({ "move", "enter", "debug", "build", "save" }) do
    eq(false, r:note(kind, 100, "a.lua", 10))
  end
end

T["lines seen on another event while AI is on are AI lines"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  eq(false, r:note("move", 100, "a.lua", 14))
  r:note("text", 100, "a.lua", 14)
  eq({ 0, 4, "ai coding" }, sent(r, 100, "a.lua"))
end

T["a save turns AI off after its lines are counted"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  r:input(99)
  turn_ai_on(r, 100)
  eq(true, r:note("save", 100, "a.lua", 18))
  eq(false, r:is_ai())
  eq({ 0, 8 }, sent(r, 100, "a.lua", true))
end

T["a save soon after typing still finds AI on"] = function()
  local r = new()
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  r:note("text", 100, "a.lua", 18)
  eq({ 0, 8, "ai coding" }, sent(r, 100, "a.lua"))
  typed(r, 101, "a.lua", 19)
  typed(r, 101.25, "a.lua", 20)
  r:note("move", 101.75, "a.lua", 20)
  eq(true, r:is_ai())
  eq(true, r:note("save", 101.75, "a.lua", 20))
  eq(false, r:is_ai())
  eq({ 0, 2 }, sent(r, 101.75, "a.lua", true))
  eq(nil, decide(r, 101.8, "a.lua"))
  eq(nil, decide(r, 103, "a.lua"))
  eq(false, r:is_ai())
end

T["a file switch turns AI off after its lines are counted"] = function()
  local r = new()
  opened(r, 98, "b.lua", 50)
  opened(r, 99, "a.lua", 10)
  turn_ai_on(r, 100)
  eq(true, r:note("text", 100, "b.lua", 54))
  eq(false, r:is_ai())
  eq({ 0, 4 }, sent(r, 100, "b.lua"))
end

T["the first look at any file is not a switch"] = function()
  local r = new()
  turn_ai_on(r, 100)
  r:note("text", 100, "a.lua", 10)
  eq(true, r:is_ai())
end

T["debugging or a build starting turns AI off"] = function()
  for name, category in pairs({ set_debugging = "debugging", set_building = "building" }) do
    local r = new()
    turn_ai_on(r, 100)
    r[name](r, true, 100)
    eq(false, r:is_ai())
    eq({ 0, 0, category }, sent(r, 100, "a.lua"))
  end
end

T["debugging or a build stopping leaves AI on"] = function()
  for _, name in ipairs({ "set_debugging", "set_building" }) do
    local r = new()
    r[name](r, true, 99)
    turn_ai_on(r, 100)
    r[name](r, false, 100)
    eq(true, r:is_ai())
    eq({ 0, 0, "ai coding" }, sent(r, 100, "a.lua"))
  end
end

T["setting the state it already has leaves AI on"] = function()
  for _, name in ipairs({ "set_debugging", "set_building" }) do
    for _, on in ipairs({ true, false }) do
      local r = new()
      r[name](r, on, 99)
      turn_ai_on(r, 100)
      r[name](r, on, 100)
      eq({ name, on, true }, { name, on, r:is_ai() })
    end
  end
end

T["debugging and building come before AI"] = function()
  local r = new()
  r:set_debugging(true, 98)
  r:set_building(true, 98)
  turn_ai_on(r, 100)
  eq({ 0, 0, "debugging" }, sent(r, 100, "a.lua"))
  r:set_debugging(false, 101)
  eq({ 0, 0, "building" }, sent(r, 101, "a.lua"))
  r:set_building(false, 102)
  eq({ 0, 0, "ai coding" }, sent(r, 102, "a.lua"))
end

T["AI starting and stopping each make one heartbeat"] = function()
  local r = new()
  sent(r, 99, "a.lua")
  eq(nil, decide(r, 99.5, "a.lua"))
  turn_ai_on(r, 100)
  eq({ 0, 0, "ai coding" }, sent(r, 100, "a.lua"))
  eq(nil, decide(r, 100.1, "a.lua"))
  typed(r, 101, "a.lua", 10)
  typed(r, 101.5, "a.lua", 10)
  eq(nil, decide(r, 101.5, "a.lua"))
  eq({ 0, 0 }, sent(r, 102.5, "a.lua"))
  eq(nil, decide(r, 102.6, "a.lua"))
end

T["a dropped save does not lose AI starting or stopping"] = function()
  local r = new()
  sent(r, 99, "a.lua", true)
  turn_ai_on(r, 100)
  eq(nil, decide(r, 100.1, "a.lua", true))
  eq({ 0, 0, "ai coding" }, sent(r, 100.2, "a.lua"))
  r:note("save", 101, "a.lua", 10)
  eq(nil, decide(r, 101, "a.lua", true))
  eq({ 0, 0 }, sent(r, 101.1, "a.lua"))
  eq(nil, decide(r, 101.2, "a.lua"))
end

return T
