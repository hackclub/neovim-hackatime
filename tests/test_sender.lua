local helpers = require("helpers")
local eq = helpers.eq
local uv = vim.uv
local win = vim.fn.has("win32") == 1
local T = {}

local tests = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(tests)
local fake = { vim.v.progpath, "-l", tests .. "/fake_cli.lua" }

local function fresh()
  local old = package.loaded["hackatime.cli"]
  if old then
    -- a timer left by the last test must find nothing to run
    old.find = function() end
  end
  for _, name in ipairs({ "sender", "cli", "ai_logs", "config" }) do
    package.loaded["hackatime." .. name] = nil
  end
  -- the uploader installed on this computer must not be found
  uv.os_setenv("PATH", helpers.tmpdir())
  local log = helpers.tmpdir() .. "/log"
  uv.os_setenv("FAKE_CLI_LOG", log)
  local cli = require("hackatime.cli")
  cli.override = fake
  cli.check_seconds = 60
  -- a computer where AI logs already have a start date; test_ai_logs.lua has the others
  helpers.write(
    uv.os_getenv("WAKATIME_HOME") .. "/wakatime-internal.cfg",
    "[internal]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n"
  )
  return require("hackatime.sender"), cli, log
end

local function heartbeat(entity, fields)
  return vim.tbl_extend("force", {
    entity = entity,
    time = 1766750000.5,
    lineno = 1,
    cursorpos = 1,
    lines = 1,
    is_write = false,
    is_unsaved = false,
    human_line_changes = 0,
    ai_line_changes = 0,
  }, fields or {})
end

local function runs(log)
  local list = {}
  if uv.fs_stat(log) then
    for line in io.lines(log) do
      list[#list + 1] = vim.json.decode(line)
    end
  end
  return list
end

local function wait_runs(log, count)
  vim.wait(20000, function() return #runs(log) >= count end, 20)
  local list = runs(log)
  eq(count, #list)
  return list
end

-- every file in the runs, in the order given
local function entities(list)
  local names = {}
  for _, run in ipairs(list) do
    names[#names + 1] = run.args[2]
    if run.stdin ~= "" then
      for _, extra in ipairs(vim.json.decode(run.stdin)) do
        names[#names + 1] = extra.entity
      end
    end
  end
  return names
end

T["waits 30 seconds between batches"] = function()
  eq(30, (fresh()).batch_seconds)
end

T["sends the first heartbeat at once and closes stdin"] = function()
  local sender, _, log = fresh()
  sender.push(heartbeat("/a"))
  local run = wait_runs(log, 1)[1]
  eq("/a", run.args[2])
  eq("", run.stdin)
end

T["keeps names with accents, spaces and emoji"] = function()
  local sender, _, log = fresh()
  local names = {
    "C:\\Users\\Zoë\\my file.lua",
    "/tmp/日本 🎉.lua",
    'C:\\end\\ "quoted" %PATH% & $HOME\\',
  }
  sender.batch_seconds = 1000
  for _, name in ipairs(names) do
    sender.push(heartbeat(name))
    for _, other in ipairs(names) do
      sender.push(heartbeat(other, { alternate_project = "Zoë 🎉" }))
    end
    sender.flush()
  end
  -- the first one alone, then one batch for each name
  local list = wait_runs(log, 4)
  local in_flags, in_stdin = {}, {}
  for _, run in ipairs(list) do
    in_flags[run.args[2]] = true
    if run.stdin ~= "" then
      for _, extra in ipairs(vim.json.decode(run.stdin)) do
        in_stdin[extra.entity] = true
        if extra.alternate_project then
          eq("Zoë 🎉", extra.alternate_project)
        end
      end
    end
  end
  for _, name in ipairs(names) do
    eq(true, in_flags[name])
    eq(true, in_stdin[name])
  end
end

-- runs fn with uploaders that only note when they were started
local function with_start_times(fn)
  local spawn, times = uv.spawn, {}
  uv.spawn = function()
    times[#times + 1] = uv.hrtime() / 1e9
    return { is_closing = function() end, close = function() end }
  end
  local ok, err = pcall(fn, times)
  uv.spawn = spawn
  assert(ok, err)
end

T["sends a later heartbeat when the wait is over, with no other event"] = function()
  local sender = fresh()
  sender.batch_seconds = 0.5
  with_start_times(function(times)
    sender.push(heartbeat("/a"))
    eq(1, #times)
    vim.wait(100, function() end)
    sender.push(heartbeat("/b"))
    eq(1, #times)
    vim.wait(10000, function() return #times == 2 end, 5)
    eq(2, #times)
    local gap = times[2] - times[1]
    -- a busy computer can be late, but not early
    assert(gap >= 0.49 and gap < 3, "gap was " .. gap)
  end)
end

T["a flush in between restarts the wait"] = function()
  local sender = fresh()
  sender.batch_seconds = 0.5
  with_start_times(function(times)
    sender.push(heartbeat("/a"))
    sender.push(heartbeat("/b"))
    vim.wait(200, function() end)
    sender.flush()
    eq(2, #times)
    sender.push(heartbeat("/c"))
    vim.wait(3000, function() return #times == 3 end, 5)
    eq(3, #times)
    assert(times[3] - times[2] >= 0.49, "sent too early")
  end)
end

T["keeps the newest 500 until there is an uploader"] = function()
  local sender, cli, log = fresh()
  cli.override = nil
  for i = 1, 510 do
    sender.push(heartbeat("/" .. i))
  end
  sender.flush()
  cli.override = fake
  sender.flush()
  local names = entities(wait_runs(log, 1))
  eq(500, #names)
  eq("/11", names[1])
  eq("/510", names[500])
end

T["tries again by itself while there is no uploader"] = function()
  local sender, cli, log = fresh()
  cli.override = nil
  sender.batch_seconds = 0.1
  sender.push(heartbeat("/a"))
  vim.wait(150, function() end)
  cli.override = fake
  eq({ "/a" }, entities(wait_runs(log, 1)))
end

T["keeps the order when the uploader cannot start"] = function()
  local sender, cli, log = fresh()
  sender.batch_seconds = 1000
  local results = {}
  sender.on_result = function(code) results[#results + 1] = code end
  cli.override = { helpers.tmpdir() .. "/nothing" }
  sender.push(heartbeat("/a"))
  sender.push(heartbeat("/b"))
  sender.flush()
  sender.push(heartbeat("/c"))
  cli.override = fake
  sender.flush()
  eq({ "/a", "/b", "/c" }, entities(wait_runs(log, 1)))
  vim.wait(20000, function() return #results > 0 end, 5)
  eq({ 0 }, results)
end

T["keeps why the uploader could not be started, until it starts"] = function()
  local sender, cli, log = fresh()
  sender.batch_seconds = 1000
  local told = 0
  sender.on_problem = function()
    assert(not vim.in_fast_event(), "messages are not allowed here")
    told = told + 1
  end
  cli.override = { helpers.tmpdir() .. "/nothing" }
  eq(nil, sender.problem)
  sender.push(heartbeat("/a"))
  assert(sender.problem:find("could not be started: ENOENT", 1, true), sender.problem)
  eq({ 1, nil }, { told, sender.last })
  cli.override = fake
  sender.flush()
  eq({ "/a" }, entities(wait_runs(log, 1)))
  eq({ 1, nil }, { told, sender.problem })
end

T["reports the exit code and does not send again"] = function()
  local sender, _, log = fresh()
  local clock = require("hackatime.clock")
  uv.os_setenv("FAKE_CLI_EXIT", "104")
  local result
  sender.on_result = function(code)
    assert(not vim.in_fast_event(), "messages are not allowed here")
    result = code
  end
  eq(nil, sender.last)
  sender.push(heartbeat("/a"))
  vim.wait(20000, function() return result end, 5)
  eq(104, result)
  eq(104, sender.last.code)
  assert(math.abs(clock.now() - sender.last.time) < 5)
  sender.flush()
  vim.wait(200, function() end)
  eq(1, #runs(log))
end

T["does not mind an uploader that never reads and prints a lot"] = function()
  local sender, cli = fresh()
  local noisy = helpers.tmpdir() .. "/noisy.lua"
  helpers.write(noisy, 'for _ = 1, 3000 do io.stdout:write(("x"):rep(100)) io.stderr:write(("y"):rep(100)) end os.exit(7)')
  cli.override = nil
  for i = 1, 500 do
    sender.push(heartbeat("/some/longer/path/to/a/file/number/" .. i))
  end
  cli.override = { vim.v.progpath, "-l", noisy }
  local result
  sender.on_result = function(code) result = code end
  sender.flush()
  vim.wait(20000, function() return result end, 5)
  eq(7, result)
end

T["starts nothing but the upload when AI logs have a start date"] = function()
  local sender, _, log = fresh()
  sender.push(heartbeat("/a"))
  local run = wait_runs(log, 1)[1]
  eq(false, vim.tbl_contains(run.args, "--sync-ai-disabled"))
  eq(nil, (uv.fs_stat(log .. ".config")))
end

T["checks for the AI log option in the background before sending"] = function()
  for help, expected in pairs({ ["  --sync-ai-disabled  x"] = true, ["  --other  x"] = false }) do
    local sender, _, log = fresh()
    require("hackatime.config").options.ai_transcripts = false
    uv.os_setenv("FAKE_CLI_HELP", help)
    sender.push(heartbeat("/a"))
    sender.push(heartbeat("/b"))
    sender.flush()
    local list = wait_runs(log, 1)
    eq({ "/a", "/b" }, entities(list))
    eq(expected, vim.tbl_contains(list[1].args, "--sync-ai-disabled"))
  end
end

-- a busy computer can be slow once or twice, so the best of a few tries counts
local function assert_quick(fn)
  local best = math.huge
  for _ = 1, 4 do
    best = math.min(best, fn())
    if best < 500 then
      return
    end
  end
  error(("flush_on_exit took %d ms at best"):format(best), 2)
end

T["quitting does not wait for a check or an upload"] = function()
  assert_quick(function()
    local sender, _, log = fresh()
    require("hackatime.config").options.ai_transcripts = false
    uv.os_setenv("FAKE_CLI_HELP", "  --other  x")
    uv.os_setenv("FAKE_CLI_SLEEP", "3000")
    sender.push(heartbeat("/a"))
    local start = uv.hrtime()
    sender.flush_on_exit()
    local took = (uv.hrtime() - start) / 1e6
    local list = wait_runs(log, 1)
    eq({ "/a" }, entities(list))
    eq(true, vim.tbl_contains(list[1].args, "--sync-ai-disabled"))
    return took
  end)
end

T["quitting with nothing to send starts nothing"] = function()
  local sender, _, log = fresh()
  sender.flush_on_exit()
  vim.wait(200, function() end)
  eq(0, #runs(log))
end

local function read(path)
  local file = assert(io.open(path))
  local text = file:read("*a")
  file:close()
  return text
end

-- runs code in a second NeoVim that quits at once; the uploader starts reading only after that NeoVim is gone
local function quit_after(code, log)
  local dir = helpers.tmpdir()
  local gate = dir .. "/gone"
  local slow = dir .. "/slow.lua"
  helpers.write(slow, ([[
for _ = 1, 3000 do
  if vim.uv.fs_stat(%q) then
    dofile(%q)
  end
  vim.uv.sleep(10)
end
]]):format(gate, fake[3]))
  local script = dir .. "/session.lua"
  helpers.write(script, ([[
local dir, root, slow = %q, %q, %q
package.path = root .. "/lua/?.lua;" .. package.path
local uv, starts = vim.uv, 0
local spawn = uv.spawn
uv.spawn = function(...)
  starts = starts + 1
  return spawn(...)
end
local sender = require("hackatime.sender")
require("hackatime.cli").override = { vim.v.progpath, "-l", slow }
local function push(name)
  sender.push({ entity = name, time = 1, lineno = 1, cursorpos = 1, lines = 1,
    is_write = true, is_unsaved = false, human_line_changes = 0, ai_line_changes = 0 })
end
]]):format(dir, root, slow) .. code .. [[

vim.api.nvim_create_autocmd("VimLeavePre", { callback = function()
  local start = uv.hrtime()
  sender.flush_on_exit()
  local took = (uv.hrtime() - start) / 1e6
  local file = io.open(dir .. "/result", "w")
  file:write(("%d %d"):format(took, starts))
  file:close()
end })
vim.cmd("qall!")
]])
  local result = vim.system(
    { vim.v.progpath, "--headless", "--clean", "-S", script },
    { stdout = false, stderr = false }
  ):wait(30000)
  eq(0, result.code)
  eq(0, result.signal)
  eq(0, #runs(log))
  helpers.write(gate, "")
  local took, starts = read(dir .. "/result"):match("(%d+) (%d+)")
  return tonumber(took), tonumber(starts)
end

local function quit_right_after(count, folder)
  folder = folder or "/Zoë 🎉/a/longer/path/to/a/file/"
  local _, _, log = fresh()
  local took, starts = quit_after(("for i = 1, %d do push(%q .. i) end"):format(count, folder), log)
  local seen = {}
  vim.wait(20000, function()
    seen = {}
    for _, name in ipairs(entities(runs(log))) do
      seen[name] = true
    end
    return vim.tbl_count(seen) == count
  end, 20)
  eq(count, vim.tbl_count(seen))
  eq(true, seen[folder .. count])
  -- one when the first heartbeat came, and at most one more on quit
  assert(starts <= 2, starts .. " uploaders were started")
  return took
end

T["a heartbeat being sent survives quitting"] = function()
  quit_right_after(1)
end

T["waiting heartbeats survive quitting"] = function()
  quit_right_after(3)
end

T["a full queue survives quitting"] = function()
  assert_quick(function()
    return quit_right_after(500)
  end)
end

T["a full queue of very long names survives quitting in time"] = function()
  assert_quick(function()
    return quit_right_after(500, "/" .. ("日本"):rep(120) .. "/")
  end)
end

T["a heartbeat made while quitting starts one uploader"] = function()
  local _, _, log = fresh()
  local _, starts = quit_after(
    [[vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() push("/late") sender.flush() end })]],
    log
  )
  eq({ "/late" }, entities(wait_runs(log, 1)))
  eq(1, starts)
end

-- uploaders that end after some time, or never; notes each batch given
local function with_uploaders(ends_after, fn)
  local cli = require("hackatime.cli")
  local spawn, args = uv.spawn, cli.args
  local batches = {}
  cli.args = function(found, batch)
    batches[#batches + 1] = vim.tbl_map(function(h) return h.entity end, batch)
    return args(found, { batch[1] })
  end
  uv.spawn = function(_, _, on_exit)
    if ends_after then
      local timer = uv.new_timer()
      timer:start(ends_after, 0, function()
        timer:close()
        on_exit(0, 0)
      end)
    end
    return { is_closing = function() end, close = function() end }
  end
  local ok, err = pcall(fn, batches)
  uv.spawn, cli.args = spawn, args
  assert(ok, err)
end

T["an upload that ends in time is not handed over again"] = function()
  local sender = fresh()
  with_uploaders(60, function(batches)
    sender.push(heartbeat("/a"))
    sender.flush_on_exit()
    eq({ { "/a" } }, batches)
  end)
end

T["uploads that do not end are handed over once, oldest first"] = function()
  assert_quick(function()
    local sender = fresh()
    local took
    with_uploaders(nil, function(batches)
      sender.batch_seconds = 1000
      for i = 1, 6 do
        sender.push(heartbeat("/" .. i))
        sender.flush()
      end
      sender.push(heartbeat("/7"))
      local start = uv.hrtime()
      sender.flush_on_exit()
      took = (uv.hrtime() - start) / 1e6
      eq(7, #batches)
      -- elsewhere the first uploaders outlive NeoVim
      eq(win and { "/1", "/2", "/3", "/4", "/5", "/6", "/7" } or { "/7" }, batches[7])
      sender.flush_on_exit()
      eq(7, #batches)
    end)
    return took
  end)
end

local function quit_folder()
  return vim.fn.stdpath("cache") .. "/hackatime"
end

local function files(dir)
  local list = {}
  for name in vim.fs.dir(dir) do
    list[#list + 1] = name
  end
  return list
end

-- queues heartbeats without starting anything
local function queued(count)
  local sender, cli, log = fresh()
  cli.override = nil
  for i = 1, count do
    sender.push(heartbeat("/" .. i))
  end
  cli.override = fake
  return sender, log
end

T["the file used for quitting is private and removed"] = function()
  local sender, log = queued(3)
  local open, modes = uv.fs_open, {}
  uv.fs_open = function(path, flags, mode)
    if flags ~= "r" then
      eq(vim.fs.normalize(quit_folder()), vim.fs.dirname(vim.fs.normalize(path)))
      modes[#modes + 1] = mode
    end
    return open(path, flags, mode)
  end
  local ok, err = pcall(sender.flush_on_exit)
  uv.fs_open = open
  assert(ok, err)
  eq({ tonumber("600", 8) }, modes)
  eq({ "/1", "/2", "/3" }, entities(wait_runs(log, 1)))
  assert(vim.wait(5000, function() return #files(quit_folder()) == 0 end, 20), "the file is still there")
end

T["a file left by an earlier quit is removed"] = function()
  local sender, log = queued(2)
  local old, new = quit_folder() .. "/quit-1-1.json", quit_folder() .. "/quit-2-2.json"
  helpers.write(old, "[]")
  helpers.write(new, "[]")
  local hour_ago = os.time() - 3600
  assert(uv.fs_utime(old, hour_ago, hour_ago))
  sender.flush_on_exit()
  wait_runs(log, 1)
  eq(nil, (uv.fs_stat(old)))
  eq("file", uv.fs_stat(new).type)
end

T["quitting works when no file can be written"] = function()
  local sender, log = queued(5)
  local blocked = helpers.tmpdir() .. "/file"
  helpers.write(blocked, "")
  uv.os_setenv("XDG_CACHE_HOME", blocked)
  sender.flush_on_exit()
  eq({ "/1", "/2", "/3", "/4", "/5" }, entities(wait_runs(log, 1)))
end

T["only the upload made while quitting on Windows skips WSL"] = function()
  local sender, cli, log = fresh()
  local seen = helpers.tmpdir() .. "/env"
  local script = helpers.tmpdir() .. "/env.lua"
  helpers.write(script, ([[
local file = io.open(%q, "a")
file:write(tostring(vim.uv.os_getenv("WAKATIME_WSL")), " ", tostring(vim.uv.os_getenv("ORDINARY")), "\n")
file:close()
dofile(%q)
]]):format(seen, fake[3]))
  cli.override = { vim.v.progpath, "-l", script }
  uv.os_setenv("ORDINARY", "Zoë 🎉=1")
  uv.os_setenv("WAKATIME_WSL", "on")
  sender.push(heartbeat("/a"))
  wait_runs(log, 1)
  vim.wait(20000, function() return sender.last end, 5)
  sender.push(heartbeat("/b"))
  sender.flush_on_exit()
  wait_runs(log, 2)
  local quit = win and "off" or "on"
  eq(("on Zoë 🎉=1\n%s Zoë 🎉=1\n"):format(quit), (read(seen):gsub("\r", "")))
end

return T
