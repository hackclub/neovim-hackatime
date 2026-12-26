local h = require("helpers")
local rules = require("hackatime.rules")
local eq = h.eq

local KINDS = { "move", "text", "enter", "save", "debug", "build" }

local function new()
  return rules.new({
    has_ai = function()
      return false
    end,
  })
end

local function snap(over)
  local s = {
    entity = "a.lua",
    lineno = 3,
    cursorpos = 7,
    lines = 10,
    is_unsaved = false,
    language = "lua",
    alternate_project = "proj",
  }
  for name, value in pairs(over or {}) do
    s[name] = value
  end
  return s
end

-- a person does something at t, and the plugin looks at the file
local function beater(r)
  return function(kind, t, over)
    local s = snap(over)
    r:input(t)
    if not r:note(kind, t, s.entity, s.lines) then
      error("expected a person to be there", 2)
    end
    return r:decide(t, s, kind == "save")
  end
end

local function made(beat)
  if not beat then
    error("expected a heartbeat, got none", 2)
  end
  return beat
end

local T = {}

T["the first event makes a heartbeat"] = function()
  local beat = beater(new())
  made(beat("move", 100))
end

T["the same file waits more than 120 s"] = function()
  local beat = beater(new())
  made(beat("move", 100))
  eq(nil, beat("move", 100.5))
  eq(nil, beat("text", 220))
  made(beat("move", 220.1))
end

T["only a heartbeat restarts the 120 s, not every look"] = function()
  local beat = beater(new())
  made(beat("move", 100))
  for t = 101, 220 do
    eq(nil, beat("text", t))
  end
  made(beat("text", 221))
  eq(nil, beat("text", 341))
  made(beat("text", 341.5))
end

T["a different file makes a heartbeat at once"] = function()
  local beat = beater(new())
  made(beat("move", 100))
  eq("b.lua", made(beat("enter", 100.1, { entity = "b.lua" })).entity)
  eq(nil, beat("move", 100.2, { entity = "b.lua" }))
  eq("a.lua", made(beat("enter", 100.3)).entity)
end

T["a heartbeat carries every field"] = function()
  local s = snap({ is_unsaved = true })
  local expected = snap({ is_unsaved = true })
  local r = new()
  r:input(100.25)
  local beat = made(r:decide(100.25, s, false))
  expected.time = 100.25
  expected.is_write = false
  expected.human_line_changes = 0
  expected.ai_line_changes = 0
  eq(expected, beat)
end

T["the snapshot is left alone"] = function()
  local s = snap()
  local beat = made(new():decide(100, s, true))
  eq(false, beat == s)
  eq(snap(), s)
end

T["is_write is false when is_save is left out"] = function()
  eq(false, made(new():decide(100, snap())).is_write)
end

T["debugging starting and stopping each make one heartbeat"] = function()
  local r = new()
  local beat = beater(r)
  eq(nil, made(beat("move", 100)).category)
  r:set_debugging(true, 101)
  eq("debugging", made(beat("debug", 101)).category)
  eq(nil, beat("move", 102))
  r:set_debugging(false, 103)
  eq(nil, made(beat("debug", 103)).category)
  eq(nil, beat("move", 104))
end

T["building starting and stopping each make one heartbeat"] = function()
  local r = new()
  local beat = beater(r)
  made(beat("move", 100))
  r:set_building(true, 101)
  eq("building", made(beat("build", 101)).category)
  eq(nil, beat("move", 102))
  r:set_building(false, 103)
  eq(nil, made(beat("build", 103)).category)
  eq(nil, beat("move", 104))
end

T["the category is on every heartbeat, debugging first"] = function()
  local r = new()
  local beat = beater(r)
  r:set_building(true, 100)
  eq("building", made(beat("build", 100)).category)
  eq("building", made(beat("move", 300)).category)
  r:set_debugging(true, 301)
  eq("debugging", made(beat("debug", 301)).category)
  r:set_debugging(false, 302)
  eq("building", made(beat("debug", 302)).category)
end

T["setting the state it already has changes nothing"] = function()
  local r = new()
  local beat = beater(r)
  r:set_debugging(true, 99)
  r:set_building(true, 99)
  made(beat("move", 100))
  r:set_debugging(true, 101)
  r:set_building(true, 101)
  eq(nil, beat("move", 101))
  r:set_debugging(false, 102)
  r:set_building(false, 102)
  made(beat("move", 102))
  r:set_debugging(false, 103)
  r:set_building(false, 103)
  eq(nil, beat("move", 103))
end

T["any value but false and nil means on"] = function()
  for _, name in ipairs({ "set_debugging", "set_building" }) do
    local r = new()
    local beat = beater(r)
    r[name](r, nil, 99)
    made(beat("move", 100))
    r[name](r, nil, 101)
    eq(nil, beat("move", 101))
    r[name](r, 1, 102)
    made(beat("move", 102))
    r[name](r, true, 103)
    eq(nil, beat("move", 103))
  end
end

T["a save makes a heartbeat at any time"] = function()
  local beat = beater(new())
  eq(false, made(beat("move", 100)).is_write)
  eq(true, made(beat("save", 100.1)).is_write)
end

T["a save restarts the 120 s"] = function()
  local beat = beater(new())
  made(beat("move", 100))
  made(beat("save", 200))
  eq(nil, beat("move", 320))
  made(beat("move", 320.1))
end

T["repeated saves in place are dropped, and each try counts"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  eq(nil, beat("save", 1599))
  eq(nil, beat("save", 2198))
  made(beat("save", 2798))
end

T["a save in place 600 s later makes a heartbeat"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("save", 1600))
end

T["a save after the cursor moved makes a heartbeat"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("save", 1001, { cursorpos = 8 }))
  made(beat("save", 1002, { cursorpos = 8, lineno = 4 }))
  eq(nil, beat("save", 1003, { cursorpos = 8, lineno = 4 }))
end

T["only the latest save position counts"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("save", 1001, { lineno = 4 }))
  made(beat("save", 1002))
end

T["other events do not touch the save position"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("move", 1200, { lineno = 9 }))
  eq(nil, beat("save", 1201))
end

T["each file has its own save position"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("save", 1001, { entity = "b.lua" }))
  eq(nil, beat("save", 1002))
  eq(nil, beat("save", 1003, { entity = "b.lua" }))
end

T["a dropped save restarts the 120 s"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  eq(nil, beat("save", 1100))
  eq(nil, beat("move", 1200))
  eq(nil, beat("move", 1220))
  made(beat("move", 1220.1))
end

T["a dropped save sets the last file"] = function()
  local beat = beater(new())
  made(beat("save", 1000))
  made(beat("enter", 1001, { entity = "b.lua" }))
  eq(nil, beat("save", 1002))
  eq(nil, beat("move", 1003))
  made(beat("enter", 1004, { entity = "b.lua" }))
end

T["a dropped save does not lose a state change"] = function()
  for name, category in pairs({ set_debugging = "debugging", set_building = "building" }) do
    local r = new()
    local beat = beater(r)
    made(beat("save", 1000))
    r[name](r, true, 1001)
    eq(nil, beat("save", 1002))
    eq(category, made(beat("move", 1003)).category)
    eq(nil, beat("move", 1004))
  end
end

T["moves and edits need a person within 2 s"] = function()
  for _, kind in ipairs({ "move", "text" }) do
    local r = new()
    r:input(100)
    eq(true, r:note(kind, 100, "a.lua", 10))
    eq(false, r:note(kind, 102.1, "a.lua", 10))
    eq(true, r:note(kind, 102.0, "a.lua", 10))
  end
end

T["everything else needs a person within 120 s"] = function()
  for _, kind in ipairs({ "enter", "save", "debug", "build" }) do
    local r = new()
    r:input(100)
    eq(true, r:note(kind, 220.0, "a.lua", 10))
    eq(false, r:note(kind, 220.1, "a.lua", 10))
  end
end

T["nobody is there before the first input"] = function()
  local r = new()
  for _, kind in ipairs(KINDS) do
    eq(false, r:note(kind, 100, "a.lua", 10))
  end
end

T["an event is not a person"] = function()
  local r = new()
  r:input(100)
  eq(true, r:note("move", 101.5, "a.lua", 10))
  eq(false, r:note("move", 103, "a.lua", 10))
end

T["recording goes on after the clock goes back"] = function()
  local beat = beater(new())
  made(beat("move", 10000))
  made(beat("move", 6400))
  eq(nil, beat("move", 6500))
  made(beat("move", 6520.1))
end

T["input from before the clock went back has expired"] = function()
  local r = new()
  r:input(10000)
  for _, kind in ipairs(KINDS) do
    eq(false, r:note(kind, 9999.9, "a.lua", 10))
  end
  r:input(6400)
  eq(true, r:note("move", 6400, "a.lua", 10))
end

T["a save from before the clock went back has expired"] = function()
  local beat = beater(new())
  made(beat("save", 10000))
  made(beat("save", 6400))
  eq(nil, beat("save", 6401))
end

return T
