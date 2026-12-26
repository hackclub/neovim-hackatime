local uv = vim.uv
local script = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")
local tests = vim.fs.dirname(vim.fs.normalize(script, { expand_env = false }))
local root = vim.fs.dirname(tests)

package.path = table.concat({
  root .. "/lua/?.lua",
  root .. "/lua/?/init.lua",
  tests .. "/?.lua",
  package.path,
}, ";")

local helpers = require("helpers")
local failed, total = 0, 0

local function out(line)
  io.stdout:write(line, "\n")
end

local function traceback(err)
  return debug.traceback(tostring(err), 2)
end

local function restore(env)
  for name in pairs(vim.fn.environ()) do
    if env[name] == nil then
      uv.os_unsetenv(name)
    end
  end
  local now = vim.fn.environ()
  for name, value in pairs(env) do
    if now[name] ~= value then
      uv.os_setenv(name, value)
    end
  end
end

-- runs fn with its own empty folders, so nothing of the user's is touched
local function isolated(fn)
  local env = vim.fn.environ()
  local ok, result = xpcall(function()
    local dir = helpers.tmpdir()
    for name, sub in pairs({
      WAKATIME_HOME = "wakatime",
      XDG_STATE_HOME = "state",
      XDG_DATA_HOME = "data",
      XDG_CACHE_HOME = "cache",
      XDG_CONFIG_HOME = "config",
    }) do
      vim.fn.mkdir(dir .. "/" .. sub, "p")
      uv.os_setenv(name, dir .. "/" .. sub)
    end
    uv.os_unsetenv("WAKATIME_API_KEY")
    return fn()
  end, traceback)
  restore(env)
  helpers.cleanup()
  return ok, result
end

local function fail(label, message)
  failed = failed + 1
  out("FAIL " .. label)
  out(message)
end

local function run_file(name)
  local ok, cases = isolated(function()
    local cases = dofile(tests .. "/test_" .. name .. ".lua")
    assert(type(cases) == "table", "test file must return a table of tests")
    return cases
  end)
  if not ok then
    total = total + 1
    return fail(name .. " (loading)", cases)
  end

  local names = vim.tbl_keys(cases)
  table.sort(names)
  for _, case in ipairs(names) do
    total = total + 1
    local label = name .. ": " .. case
    local passed, message = isolated(cases[case])
    if passed then
      out("ok   " .. label)
    else
      fail(label, message)
    end
  end
end

local found, all = {}, {}
for file, kind in vim.fs.dir(tests) do
  local name = kind ~= "directory" and file:match("^test_(.+)%.lua$")
  if name then
    found[name] = true
    all[#all + 1] = name
  end
end
table.sort(all)

local wanted = #arg > 0 and arg or all
for _, name in ipairs(wanted) do
  if found[name] then
    run_file(name)
  else
    total = total + 1
    fail(name, ("unknown test '%s': there is no tests/test_%s.lua"):format(name, name))
  end
end

if total == 0 then
  failed = 1
  out("no tests found in " .. tests)
end
out(("%d run, %d failed"):format(total, failed))
os.exit(failed == 0 and 0 or 1)
