local uv = vim.uv
local M = {}
local made = {}

function M.eq(expected, actual)
  if not vim.deep_equal(expected, actual) then
    error(("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

function M.tmpdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  made[#made + 1] = dir
  return dir
end

function M.write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd = assert(uv.fs_open(path, "w", 420))
  assert(uv.fs_write(fd, text, 0))
  assert(uv.fs_close(fd))
end

-- removes every folder handed out by tmpdir
function M.cleanup()
  for _, dir in ipairs(made) do
    vim.fn.delete(dir, "rf")
  end
  made = {}
end

local tests = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local children = {} -- process ids by job

-- Waits until ready() is true, or gives up after this many seconds. vim.wait
-- can go past its limit in 0.10 when events arrive less than 1 ms apart.
function M.wait(seconds, ready)
  local stop = uv.hrtime() + seconds * 1e9
  while not ready() do
    if uv.hrtime() > stop then
      return false
    end
    uv.sleep(5)
  end
  return true
end

local function kill(job)
  uv.kill(children[job], "sigkill")
end

-- Runs fn, which waits for a second NeoVim. If that takes too long the second
-- NeoVim is stopped, which ends the wait, and the test fails.
local function limited(job, seconds, fn, ...)
  local late = false
  local timer = assert(uv.new_timer())
  timer:start(seconds * 1000, 0, function()
    late = true
    kill(job)
  end)
  local ok, result = pcall(fn, ...)
  timer:close()
  if late then
    error(("the second NeoVim did not answer within %s seconds"):format(seconds), 0)
  end
  if not ok then
    error(result, 0)
  end
  return result
end

-- run by the second NeoVim before it opens its files
local boot = [[
local tests, options = %s, %s
local root = vim.fs.dirname(tests)
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
local rules, sender = require("hackatime.rules"), require("hackatime.sender")
local now = %d
child = { pushed = 0 }
function child.tick(seconds)
  now = now + seconds
end
require("hackatime.clock").now = function()
  return now
end
require("hackatime.cli").override = { vim.v.progpath, "-l", tests .. "/fake_cli.lua" }
sender.batch_seconds = 0.05
local push, flush_on_exit, new = sender.push, sender.flush_on_exit, rules.new
function sender.push(heartbeat)
  child.pushed = child.pushed + 1
  push(heartbeat)
  -- no two heartbeats have the same time, so their order is known
  now = now + 0.001
end
function sender.flush_on_exit()
  vim.fn.writefile({ child.pushed }, vim.uv.os_getenv("FAKE_CLI_LOG") .. ".count")
  flush_on_exit()
end
function rules.new(...)
  child.rules = new(...)
  return child.rules
end
function child.setup()
  child.events = require("hackatime.events")
  child.events.wait_ms = 5
  require("hackatime").setup(options)
end
-- a timer started now ends after any the plugin has already started
function child.settle()
  local done = false
  vim.defer_fn(function()
    done = true
  end, 15)
  assert(vim.wait(20000, function()
    return done
  end, 1))
end
]]

local fields = {
  ["--entity"] = "entity",
  ["--time"] = "time",
  ["--lineno"] = "lineno",
  ["--cursorpos"] = "cursorpos",
  ["--lines-in-file"] = "lines",
  ["--alternate-language"] = "language",
  ["--alternate-project"] = "project",
  ["--category"] = "category",
  ["--human-line-changes"] = "human",
  ["--ai-line-changes"] = "ai",
}

local function from_args(args)
  local beat = {}
  for i, arg in ipairs(args) do
    if fields[arg] then
      beat[fields[arg]] = tonumber(args[i + 1]) or args[i + 1]
    elseif arg == "--write" then
      beat.is_write = true
    elseif arg == "--is-unsaved-entity" then
      beat.is_unsaved = true
    end
  end
  return beat
end

local function from_extra(extra)
  return {
    entity = extra.entity,
    time = tonumber(extra.time),
    lineno = extra.lineno,
    cursorpos = extra.cursorpos,
    lines = extra.lines,
    language = extra.alternate_language,
    project = extra.alternate_project,
    category = extra.category,
    human = extra.human_line_changes,
    ai = extra.ai_line_changes,
    is_write = extra.is_write or nil,
    is_unsaved = extra.is_unsaved_entity or nil,
  }
end

-- every heartbeat in the fake uploader's log, with a short name and time added
local function read_beats(log, start)
  local beats = {}
  local fd = uv.fs_open(log, "r", 0)
  if fd then
    local text = uv.fs_read(fd, uv.fs_fstat(fd).size, 0)
    uv.fs_close(fd)
    for line in text:gmatch("([^\n]*)\n") do
      local run = vim.json.decode(line)
      beats[#beats + 1] = from_args(run.args)
      if run.stdin ~= "" then
        vim.list_extend(beats, vim.tbl_map(from_extra, vim.json.decode(run.stdin)))
      end
    end
  end
  for _, beat in ipairs(beats) do
    beat.name = vim.fs.basename((beat.entity:gsub("\\", "/")))
    beat.at = beat.time - start
  end
  table.sort(beats, function(a, b)
    return a.time < b.time
  end)
  return beats
end

function M.numbered(count)
  local lines = {}
  for i = 1, count do
    lines[i] = "line " .. i
  end
  return table.concat(lines, "\n") .. "\n"
end

-- A second NeoVim with a window attached, running the plugin with the fake
-- uploader. Its clock only moves with tick(), and 1 ms per heartbeat. Its
-- folder c.dir holds a.txt, b.txt and c.txt with 10 lines each. Options:
--   files    names opened at the start, or a.txt
--   setup    false to not start the plugin; c.lua("child.setup()") does it later
--   options  given to setup()
--   ui       false to attach no window; c.attach() does it later
--   limit    how many seconds any one wait may take, or 20
function M.child(opts)
  opts = opts or {}
  local start, limit = 1766750000, opts.limit or 20
  local dir = vim.fs.normalize(assert(uv.fs_realpath(M.tmpdir())), { expand_env = false })
  local c = { dir = dir .. "/work", log = M.tmpdir() .. "/log" }
  vim.fn.mkdir(c.dir)
  for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do
    M.write(c.dir .. "/" .. name, M.numbered(10))
  end
  local settings = uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg"
  if not uv.fs_stat(settings) then
    -- without a key the plugin shows a message; the address is nobody's, in case
    -- a test ever starts a real uploader
    M.write(settings, "[settings]\napi_key = test\napi_url = http://127.0.0.1:9\n")
  end
  M.write(dir .. "/boot.lua", boot:format(vim.inspect(tests), vim.inspect(opts.options or {}), start)
    .. (opts.setup == false and "" or "local ok, err = pcall(child.setup)\nchild.failed = not ok and err or nil\n"))

  local cmd = { vim.v.progpath, "--embed", "--clean", "-n", "--cmd", "luafile " .. vim.fn.fnameescape(dir .. "/boot.lua") }
  if opts.ui == false then
    table.insert(cmd, 3, "--headless")
  end
  local job = vim.fn.jobstart(vim.list_extend(cmd, opts.files or { "a.txt" }), {
    rpc = true,
    cwd = c.dir,
    env = { FAKE_CLI_LOG = c.log },
  })
  assert(job > 0, "the second NeoVim did not start")
  children[job] = vim.fn.jobpid(job)

  local function request(...)
    return limited(job, limit, vim.rpcrequest, job, ...)
  end

  function c.attach()
    request("nvim_ui_attach", 80, 24, { rgb = true })
  end

  function c.input(keys)
    while #keys > 0 do
      keys = keys:sub(request("nvim_input", keys) + 1)
    end
  end

  -- runs code after everything typed so far has been handled
  function c.lua(code, ...)
    local ready = M.wait(limit, function()
      return not request("nvim_get_mode").blocking
    end)
    assert(ready, "the second NeoVim is waiting for a key")
    return request("nvim_exec_lua", code, { ... })
  end

  -- lets events from the last call arrive, and the plugin decide on them
  function c.settle()
    c.lua("return true")
    c.lua("child.settle()")
  end

  -- pastes the way a terminal does; phase is for a paste in pieces
  function c.paste(text, phase)
    c.lua("return true")
    request("nvim_paste", text, true, phase or -1)
    c.settle()
  end

  function c.keys(keys)
    c.input(keys)
    c.settle()
  end

  function c.tick(seconds)
    c.lua("child.tick(...)", seconds)
  end

  -- waits for every heartbeat made so far, also after quit()
  function c.beats()
    local count
    if children[job] then
      c.settle()
      count = c.lua("return child.pushed")
    else
      count = tonumber(vim.fn.readfile(c.log .. ".count")[1])
    end
    local beats
    M.wait(limit, function()
      beats = read_beats(c.log, start)
      return #beats >= count
    end)
    return beats
  end

  function c.last()
    local beats = c.beats()
    return beats[#beats]
  end

  -- what the heartbeats after the first `skip` were for, such as "a.txt save building"
  function c.brief(skip)
    local list = {}
    for i, beat in ipairs(c.beats()) do
      if i > (skip or 0) then
        list[#list + 1] = beat.name .. (beat.is_write and " save" or "") .. (beat.category and " " .. beat.category or "")
      end
    end
    return list
  end

  -- the last problem inside the plugin, and the last error NeoVim showed
  function c.errors()
    return c.lua("return { child.events and child.events.last_error or '', vim.v.errmsg }")
  end

  function c.quit(keys)
    vim.rpcnotify(job, "nvim_input", keys or ":qa!<CR>")
    limited(job, limit, vim.fn.jobwait, { job })
    children[job] = nil
  end

  if opts.ui ~= false then
    c.attach()
  end
  local failed = c.lua("return child.failed or ''")
  assert(failed == "", failed)
  c.settle()
  return c
end

local remove = M.cleanup

-- also stops any second NeoVim still running, which would keep its folder in use
function M.cleanup()
  for job in pairs(children) do
    kill(job)
    vim.fn.jobwait({ job }, 5000)
  end
  children = {}
  remove()
end

return M
