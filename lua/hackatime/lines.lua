local M = {}

local MAX_RANGES = 1000

local L = {}
L.__index = L

function M.new()
  return setmetatable({ added = 0, removed = 0, new_added = 0, new_removed = 0, ranges = {} }, L)
end

local function first_near(ranges, row)
  local low, high = 1, #ranges + 1
  while low < high do
    local middle = math.floor((low + high) / 2)
    if ranges[middle][2] < row then
      low = middle + 1
    else
      high = middle
    end
  end
  return low
end

local function without(ranges, from, to, range)
  local rest = {}
  for i = 1, from - 1 do
    rest[i] = ranges[i]
  end
  rest[#rest + 1] = range
  for i = to, #ranges do
    rest[#rest + 1] = ranges[i]
  end
  return rest
end

function L:mark(row, old, new)
  local ranges, moved = self.ranges, new - old
  local from = first_near(ranges, row)
  local to, first, last, known = from, row, row + new, 0
  while ranges[to] and ranges[to][1] <= row + old do
    local range = ranges[to]
    first = math.min(first, range[1])
    last = math.max(last, range[2] > row + old and range[2] + moved or 0)
    known = known + math.max(0, math.min(range[2], row + math.min(old, new)) - math.max(range[1], row))
    to = to + 1
  end
  if moved ~= 0 then
    for i = to, #ranges do
      ranges[i][1], ranges[i][2] = ranges[i][1] + moved, ranges[i][2] + moved
    end
  end
  local range = last > first and { first, last } or nil
  if range and to == from + 1 then
    ranges[from] = range
  elseif range and from > #ranges then
    ranges[from] = range
  elseif range or to > from then
    self.ranges = without(ranges, from, to, range)
  end
  if #self.ranges > MAX_RANGES then
    self.ranges = { { self.ranges[1][1], self.ranges[#self.ranges][2] } }
  end
  return known
end

function L:replace(row, old, new)
  local changed = math.min(old, new) - self:mark(row, old, new)
  self.new_added = self.new_added + changed + math.max(new - old, 0)
  self.new_removed = self.new_removed + changed + math.max(old - new, 0)
end

function L:keep()
  self.added, self.removed = self.added + self.new_added, self.removed + self.new_removed
  self.new_added, self.new_removed = 0, 0
end

function L:drop()
  if self.new_added > 0 or self.new_removed > 0 then
    self.ranges = {}
  end
  self.new_added, self.new_removed = 0, 0
end

function L:forget()
  self:drop()
  self.ranges = {}
end

function L:take()
  local added, removed = self.added, self.removed
  self.added, self.removed, self.ranges = 0, 0, {}
  return added, removed
end

return M
