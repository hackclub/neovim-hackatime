local h = require("helpers")
local lines = require("hackatime.lines")
local eq = h.eq
local T = {}

local function counted(...)
  local l = lines.new()
  for _, edit in ipairs({ ... }) do
    l:replace(unpack(edit))
    l:keep()
  end
  return { l:take() }
end

T["whole lines count every time"] = function()
  eq({ 3, 2 }, counted({ 4, 2, 0 }, { 4, 0, 3 }))
  eq({ 40, 40 }, counted({ 0, 0, 40 }, { 0, 40, 0 }))
end

T["a changed line counts once"] = function()
  eq({ 1, 1 }, counted({ 5, 1, 1 }, { 5, 1, 1 }, { 5, 1, 1 }))
  eq({ 3, 3 }, counted({ 5, 1, 1 }, { 7, 1, 1 }, { 6, 1, 1 }, { 5, 3, 3 }))
end

T["typing in a new line adds nothing more"] = function()
  eq({ 2, 0 }, counted({ 5, 0, 2 }, { 5, 1, 1 }, { 6, 1, 1 }))
end

T["a block replaced by another counts the lines it had and the rest"] = function()
  eq({ 3, 2 }, counted({ 5, 2, 3 }))
  eq({ 2, 3 }, counted({ 5, 3, 2 }))
end

T["counted lines are followed when lines move"] = function()
  eq({ 3, 1 }, counted({ 5, 1, 1 }, { 0, 0, 2 }, { 7, 1, 1 }))
  eq({ 4, 2 }, counted({ 5, 1, 1 }, { 0, 0, 2 }, { 5, 1, 1 }))
  eq({ 1, 3 }, counted({ 5, 1, 1 }, { 0, 2, 0 }, { 3, 1, 1 }))
  eq({ 2, 4 }, counted({ 5, 1, 1 }, { 0, 2, 0 }, { 5, 1, 1 }))
end

T["a line below a deleted one is not taken for it"] = function()
  eq({ 2, 3 }, counted({ 5, 1, 1 }, { 5, 1, 0 }, { 5, 1, 1 }))
end

T["every heartbeat starts again"] = function()
  local l = lines.new()
  for _ = 1, 2 do
    l:replace(5, 1, 1)
    l:keep()
    eq({ 1, 1 }, { l:take() })
  end
  eq({ 0, 0 }, { l:take() })
end

T["only kept lines are sent"] = function()
  local l = lines.new()
  l:replace(5, 1, 1)
  eq({ 0, 0 }, { l:take() })
  l:keep()
  eq({ 1, 1 }, { l:take() })
  l:replace(8, 1, 1)
  l:drop()
  l:keep()
  eq({ 0, 0 }, { l:take() })
  l:replace(8, 1, 1)
  l:keep()
  eq({ 1, 1 }, { l:take() })
end

T["matches a slow and simple count"] = function()
  local seed = 7
  local function random(limit)
    seed = (seed * 16807) % 2147483647
    return seed % limit
  end
  for _ = 1, 200 do
    local l, marks, added, removed = lines.new(), {}, 0, 0
    for i = 1, 60 do
      marks[i] = false
    end
    for _ = 1, 40 do
      local row = random(#marks + 1)
      local old, new = math.min(random(5), #marks - row), random(5)
      for i = 1, math.max(old, new) do
        if i > new or (i <= old and not marks[row + i]) then
          removed = removed + 1
        end
        if i > old or (i <= new and not marks[row + i]) then
          added = added + 1
        end
      end
      for _ = 1, old do
        table.remove(marks, row + 1)
      end
      for _ = 1, new do
        table.insert(marks, row + 1, true)
      end
      l:replace(row, old, new)
      l:keep()
    end
    eq({ added, removed }, { l:take() })
  end
end

T["very many separate changes stay quick"] = function()
  local l, began = lines.new(), vim.uv.hrtime()
  for row = 0, 199998, 2 do
    l:replace(row, 1, 1)
  end
  for row = 0, 199998, 2 do
    l:replace(row, 0, 1)
  end
  l:keep()
  eq({ 200000, 100000 }, { l:take() })
  local ms = (vim.uv.hrtime() - began) / 1e6
  assert(ms < 3000, ("took %d ms"):format(ms))
end

return T
