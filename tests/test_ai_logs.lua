local helpers = require("helpers")
local eq = helpers.eq
local uv = vim.uv
local T = {}

local tests = vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(tests)
local fake = { vim.v.progpath, "-l", tests .. "/fake_cli.lua" }
local flag = "--sync-ai-disabled"
local dated = "[internal]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n"

-- s has the modules, and log: where the fake uploader writes down its runs
local function fresh()
  local old = package.loaded["hackatime.cli"]
  if old then
    -- a timer left by the last test must find nothing to run
    old.find = function() end
  end
  local s = {}
  for _, name in ipairs({ "sender", "cli", "ai_logs", "config" }) do
    package.loaded["hackatime." .. name] = nil
  end
  for _, name in ipairs({ "sender", "cli", "ai_logs", "config" }) do
    s[name] = require("hackatime." .. name)
  end
  vim.fn.delete(s.config.internal_file(), "rf")
  -- the uploader installed on this computer must not be found
  uv.os_setenv("PATH", helpers.tmpdir())
  s.log = helpers.tmpdir() .. "/log"
  uv.os_setenv("FAKE_CLI_LOG", s.log)
  uv.os_setenv("FAKE_CLI_HELP", "  " .. flag .. "  x")
  s.cli.override = fake
  s.sender.batch_seconds = 0.02
  -- a busy computer can be slow to start a NeoVim
  eq(5, s.ai_logs.write_seconds)
  eq(30, s.ai_logs.hung_seconds)
  eq(600, s.ai_logs.retry_seconds)
  s.ai_logs.write_seconds = 60
  s.cli.check_seconds = 60
  return s
end

local function push(s, entity)
  s.sender.push({
    entity = entity,
    time = 1766750000.5,
    lineno = 1,
    cursorpos = 1,
    lines = 1,
    is_write = false,
    is_unsaved = false,
    human_line_changes = 0,
    ai_line_changes = 0,
  })
end

local function lines(path)
  local list = {}
  if uv.fs_stat(path) then
    for line in io.lines(path) do
      list[#list + 1] = vim.json.decode(line)
    end
  end
  return list
end

local function writes(s)
  return s.writes or lines(s.log .. ".config")
end

-- the files in the uploads, and whether each upload could read AI logs
local function uploads(s)
  if s.names then
    return s.names, s.ai
  end
  local names, ai = {}, {}
  for _, run in ipairs(lines(s.log)) do
    names[#names + 1] = run.args[2]
    for _, extra in ipairs(run.stdin ~= "" and vim.json.decode(run.stdin) or {}) do
      names[#names + 1] = extra.entity
    end
    ai[#ai + 1] = not vim.tbl_contains(run.args, flag)
  end
  return names, ai
end

local function wait_uploads(s, count, seconds)
  vim.wait((seconds or 20) * 1000, function() return #select(2, uploads(s)) >= count end, 5)
  local names, ai = uploads(s)
  eq(count, #ai)
  return names, ai
end

-- sends one heartbeat; returns whether its upload could read AI logs
local function upload(s, seconds)
  local before = #select(2, uploads(s))
  push(s, "/a")
  local _, ai = wait_uploads(s, before + 1, seconds)
  return ai[#ai]
end

local function file()
  return require("hackatime.config").internal_file()
end

local function read(path)
  local handle = assert(io.open(path, "rb"))
  local text = handle:read("*a")
  handle:close()
  return text
end

local function start_date()
  return require("hackatime.config").internal("ai_logs_last_parsed_at")
end

local function is_now(date)
  -- in this form, later is greater
  local form = "!%Y-%m-%dT%H:%M:%SZ"
  assert(date and date >= os.date(form, os.time() - 60) and date <= os.date(form, os.time() + 1), "not now: " .. tostring(date))
end

-- Runs fn with uploads and writes that start no program, as starting one is
-- slow on Windows. s.write is what a write does: it gets the file and the date,
-- and returns the exit code, or nil if it never ends.
local function without_programs(fn)
  local spawn, time = uv.spawn, os.time
  local function run()
    local s = fresh()
    s.names, s.ai, s.writes, s.checks, s.killed = {}, {}, {}, 0, 0
    function s.write(path, date)
      helpers.write(path, ("[internal]\nai_logs_last_parsed_at = %s\n"):format(date))
      return 0
    end
    local args = s.cli.args
    function s.cli.args(found, batch)
      vim.list_extend(s.names, vim.tbl_map(function(h) return h.entity end, batch))
      local list = args(found, { batch[1] })
      s.ai[#s.ai + 1] = not vim.tbl_contains(list, flag)
      return list
    end
    function s.cli.check(_, done)
      s.checks = s.checks + 1
      vim.schedule(done)
    end
    uv.spawn = function(_, options, on_exit)
      if s.cannot_start then
        return nil
      end
      local list, code = vim.list_slice(options.args, 3), 0
      if list[5] == "--config-write" then
        s.writes[#s.writes + 1] = list
        code = s.write(list[2], list[6]:match("=(.*)"))
      end
      local process = { is_closing = function() end, close = function() end }
      function process.kill()
        s.killed = s.killed + 1
      end
      if code then
        vim.defer_fn(function() on_exit(code, 0) end, 1)
      end
      return process
    end
    return s
  end
  local ok, err = pcall(fn, run)
  uv.spawn, os.time = spawn, time
  assert(ok, err)
end

T["leaves a date that is there alone and starts nothing for it"] = function()
  without_programs(function(new)
    for _, text in ipairs({
      dated,
      "[internal]\nai_logs_last_parsed_at = 2025-02-24T00:00:00Z\n",
      "[internal]\nai_logs_last_parsed_at = 2099-01-01T00:00:00.123456789+05:30\n",
      "[internal]\nai_logs_last_parsed_at: 2026-01-02T03:04:05Z\n",
      "[internal]\nai_logs_last_parsed_at = not a date\n",
      "\239\187\191; note\r\n[other]\r\nx = 1\r\n[internal]\r\nbackoff_retries=2\r\nai_logs_last_parsed_at=2026-01-02T03:04:05Z ; note\r\n",
    }) do
      local s = new()
      helpers.write(file(), text)
      eq({ text, true }, { text, upload(s) })
      eq({ {}, 0 }, { s.writes, s.checks })
      eq(nil, s.ai_logs.problem)
      eq(text, read(file()))
    end
  end)
end

T["records the current time when there is no date the uploader can see"] = function()
  without_programs(function(new)
    for _, text in ipairs({
      false,
      "",
      "[internal]\nbackoff_retries = 2\n",
      "[internal]\nai_logs_last_parsed_at =\n",
      "[internal]\n; ai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[settings]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[Internal]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[ internal ]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[internal]\nbackoff_retries = 2\n  ai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[internal]\nbackoff_retries = 2 \\\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "[internal]\n[other] ; note\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n",
      "\239\187\191; note\r\n[other]\r\nx = 1\r\n[ Internal ]\r\nbackoff_retries=2\r\n  AI_Logs_Last_Parsed_At=2026-01-02T03:04:05Z ; note\r\n",
    }) do
      local s = new()
      if text then
        helpers.write(file(), text)
      end
      eq({ text, true }, { text, upload(s) })
      is_now(start_date())
      eq(1, #s.writes)
      eq(nil, s.ai_logs.problem)
      eq(true, upload(s))
      eq({ 1, 0 }, { #s.writes, s.checks })
    end
  end)
end

T["has the uploader write the date and keeps its other values"] = function()
  local s = fresh()
  helpers.write(file(), "[internal]\nbackoff_retries = 2\n")
  eq(true, upload(s))
  is_now(start_date())
  eq("2", s.config.internal("backoff_retries"))
  local list = writes(s)
  eq(1, #list)
  eq({ "--config", file(), "--config-section", "internal", "--config-write" }, vim.list_slice(list[1], 1, 5))
  eq("ai_logs_last_parsed_at=" .. start_date(), list[1][6])
  eq(6, #list[1])
end

T["finds the file with and without WAKATIME_HOME, whatever the folder is called"] = function()
  local home = helpers.tmpdir() .. "/Zoë 日本's home"
  vim.fn.mkdir(home)
  uv.os_setenv("HOME", home)
  uv.os_setenv("USERPROFILE", home)
  for expected, waka in pairs({
    [home .. "/.wakatime/wakatime-internal.cfg"] = false,
    [home .. "/my wäka/wakatime-internal.cfg"] = home .. "/my wäka",
  }) do
    if waka then
      uv.os_setenv("WAKATIME_HOME", waka)
    else
      uv.os_unsetenv("WAKATIME_HOME")
    end
    local s = fresh()
    eq(true, upload(s))
    eq(expected, writes(s)[1][2])
    eq("file", uv.fs_stat(expected).type)
    is_now(start_date())
  end
end

T["writes nothing over a file it cannot read"] = function()
  without_programs(function(new)
    local s = new()
    vim.fn.mkdir(file())
    eq(false, upload(s))
    eq({}, s.writes)
    eq("could not read the start date", s.ai_logs.problem)
    -- it works again as soon as the file does
    vim.fn.delete(file(), "d")
    eq(true, upload(s))
    eq(nil, s.ai_logs.problem)
  end)
end

T["trusts only the file after a write, and waits before the next one"] = function()
  without_programs(function(new)
    for code = 0, 1 do
      local s = new()
      local works = s.write
      s.write = function() return code end
      eq(false, upload(s))
      eq("could not record a start date", s.ai_logs.problem)
      s.write = works
      eq(false, upload(s))
      eq(1, #s.writes)
      s.ai_logs.retry_seconds = 0
      eq(true, upload(s))
      eq(2, #s.writes)
      is_now(start_date())
      eq(nil, s.ai_logs.problem)
      eq({ "/a", "/a", "/a" }, s.names)
    end
  end)
end

T["does not mind an uploader that crashes or prints something else"] = function()
  local s = fresh()
  uv.os_setenv("FAKE_CLI_WRITE_EXIT", "3")
  uv.os_setenv("FAKE_CLI_WRITE_PRINTS", "2026-01-02T03:04:05Z secret\n")
  -- an old one, too: it gets no option it does not know
  uv.os_setenv("FAKE_CLI_HELP", "  --other  x")
  -- three programs start one after another, which can take long on a busy computer
  eq(true, upload(s, 60))
  eq("could not record a start date", s.ai_logs.problem)
end

T["waits only for the same file and uploader, and not after a write that worked"] = function()
  without_programs(function(new)
    local s = new()
    local works = s.write
    s.write = function() return 1 end
    eq(false, upload(s))
    s.cli.override = { "other", "x", "y" }
    eq(false, upload(s))
    eq(2, #s.writes)
    uv.os_setenv("WAKATIME_HOME", helpers.tmpdir())
    s.write = works
    eq(true, upload(s))
    eq(3, #s.writes)
    vim.fn.delete(file())
    eq(true, upload(s))
    eq(4, #s.writes)
  end)
end

T["writes no date while the clock is wrong"] = function()
  without_programs(function(new)
    local s, time = new(), os.time
    os.time = function(...) return ... and time(...) or 1796083199 end
    eq(false, upload(s))
    eq({}, s.writes)
    eq(nil, (uv.fs_stat(file())))
    eq("the clock of this computer is wrong", s.ai_logs.problem)
    os.time = time
    eq(true, upload(s))
    is_now(start_date())
    eq(nil, s.ai_logs.problem)
  end)
end

T["does not lose heartbeats when the uploader cannot start"] = function()
  without_programs(function(new)
    local s = new()
    s.cannot_start = true
    push(s, "/a")
    vim.wait(20000, function() return s.ai_logs.problem end, 5)
    eq("could not record a start date", s.ai_logs.problem)
    push(s, "/b")
    vim.wait(100, function() end)
    local tried = #s.names
    s.cannot_start = false
    vim.wait(20000, function() return #s.names > tried end, 5)
    eq({ "/a", "/b" }, vim.list_slice(s.names, #s.names - 1))
    eq(false, s.ai[#s.ai])
  end)
end

T["sends without AI logs when the write takes too long, and accepts it later"] = function()
  without_programs(function(new)
    local s = new()
    local works = s.write
    s.ai_logs.write_seconds = 0.05
    s.write = function() end
    eq(false, upload(s))
    eq("could not record a start date", s.ai_logs.problem)
    works(file(), "2026-12-26T00:00:00Z")
    eq(true, upload(s))
    eq(1, #s.writes)
    eq(nil, s.ai_logs.problem)
  end)
end

T["stops a write that hung before trying again"] = function()
  local s = fresh()
  s.ai_logs.write_seconds, s.ai_logs.hung_seconds = 0.05, 0.05
  s.ai_logs.retry_seconds = 0
  uv.os_setenv("FAKE_CLI_WRITE_SLEEP", "60000")
  local spawn, pids = uv.spawn, {}
  uv.spawn = function(...)
    local process, pid = spawn(...)
    pids[#pids + 1] = pid
    return process, pid
  end
  local function prepare()
    local done
    s.ai_logs.prepare(s.cli.find(), function() done = true end)
    assert(vim.wait(20000, function() return done end, 5), "the write was not given up")
    return s.ai_logs.ready()
  end
  local ok, err = pcall(function()
    eq(false, prepare())
    uv.os_unsetenv("FAKE_CLI_WRITE_SLEEP")
    s.ai_logs.write_seconds = 60
    eq(true, prepare())
    eq(2, #pids)
    assert(vim.wait(5000, function() return uv.kill(pids[1], 0) ~= 0 end, 5), "the first one still runs")
  end)
  uv.spawn = spawn
  if pids[1] then
    uv.kill(pids[1], "sigkill")
  end
  assert(ok, err)
end

T["keeps heartbeats made during the write in order, in one upload"] = function()
  without_programs(function(new)
    local s = new()
    for i = 1, 5 do
      push(s, "/" .. i)
      s.sender.flush()
    end
    eq({}, s.names)
    wait_uploads(s, 1)
    eq({ { "/1", "/2", "/3", "/4", "/5" }, { true } }, { s.names, s.ai })
    eq(1, #s.writes)
  end)
end

T["does nothing while AI logs are off, and checks once they are on"] = function()
  local settings = uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg"
  without_programs(function(new)
    for _, switch in ipairs({
      function(s, on) s.config.options.ai_transcripts = on end,
      function(_, on) helpers.write(settings, on and "" or "[settings]\nsync_ai_disabled = true\n") end,
    }) do
      local s = new()
      switch(s, false)
      eq(false, upload(s))
      eq({}, s.writes)
      eq(nil, (uv.fs_stat(file())))
      eq(nil, s.ai_logs.problem)
      switch(s, true)
      eq(true, upload(s))
      eq(1, #s.writes)
      is_now(start_date())
    end
  end)
end

T["does not change a date while another program is saving the file"] = function()
  without_programs(function(new)
    local s = new()
    helpers.write(file(), "")
    push(s, "/a")
    helpers.write(file(), dated)
    wait_uploads(s, 1)
    eq({ { "/a" }, { true } }, { s.names, s.ai })
    eq({}, s.writes)
    eq(dated, read(file()))
  end)
end

T["quitting leaves AI logs off without a date, and on with one"] = function()
  without_programs(function(new)
    for _, there in ipairs({ false, true }) do
      local s = new()
      s.cli.override = nil
      push(s, "/a")
      s.cli.override = fake
      if there then
        helpers.write(file(), dated)
      end
      s.sender.flush_on_exit()
      eq({ { "/a" }, { there } }, { s.names, s.ai })
      eq({}, s.writes)
    end
  end)
end

-- A second NeoVim that makes one heartbeat and quits when `ready` is true.
-- Returns a function that waits for its end and gives the time quitting took
-- and what was started, also after the plugin had its last turn.
local function session(name, ready, setup)
  local dir = helpers.tmpdir()
  helpers.write(dir .. "/session.lua", ([[
local tests, name, dir = %q, %q, %q
package.path = %q .. "/lua/?.lua;" .. package.path
local uv, starts = vim.uv, 0
local function note(file, text)
  local handle = io.open(dir .. file, "a")
  handle:write(text, "\n")
  handle:close()
end
local spawn = uv.spawn
uv.spawn = function(cmd, options, ...)
  local process, pid = spawn(cmd, options, ...)
  local kind = vim.tbl_contains(options.args, "--config-write") and "write" or options.args[3]
  note("/starts", kind .. " " .. pid)
  starts = starts + 1
  return process, pid
end
local sender, ai_logs = require("hackatime.sender"), require("hackatime.ai_logs")
%s
require("hackatime.cli").override = { vim.v.progpath, "-l", tests .. "/fake_cli.lua" }
sender.push({ entity = name, time = 1, lineno = 1, cursorpos = 1, lines = 1,
  is_write = true, is_unsaved = false, human_line_changes = 0, ai_line_changes = 0 })
vim.wait(20000, function()
  return %s
end, 1)
vim.api.nvim_create_autocmd("VimLeave", { callback = function()
  local start = uv.hrtime()
  sender.flush_on_exit()
  note("/took", ("%%d"):format((uv.hrtime() - start) / 1e6))
  -- lets anything left over try to start something
  vim.wait(150, function() end)
end })
vim.cmd("qall!")
]]):format(tests, name, dir, root, setup or "", ready))
  local process = vim.system(
    { vim.v.progpath, "--headless", "--clean", "-S", dir .. "/session.lua" },
    { stdout = false, stderr = false }
  )
  return function()
    eq(0, process:wait(30000).code)
    local kinds, pids = {}, {}
    for kind, pid in read(dir .. "/starts"):gmatch("(%S+) (%d+)") do
      kinds[#kinds + 1] = kind
      pids[#pids + 1] = tonumber(pid)
    end
    return tonumber(read(dir .. "/took")), kinds, pids
  end
end

-- quits a few times, as a busy computer can be slow once; fn checks one quit
local function assert_quick(fn)
  local best = math.huge
  for _ = 1, 4 do
    best = math.min(best, fn())
    if best < 500 then
      return
    end
  end
  error(("quitting took %d ms at best"):format(best), 2)
end

T["a normal write goes on after quitting, which starts one upload and does not wait"] = function()
  assert_quick(function()
    local s = fresh()
    uv.os_setenv("FAKE_CLI_WRITE_SLEEP", "1000")
    local took, kinds = session("/a", "starts == 1")()
    eq({ "write", "--entity" }, kinds)
    wait_uploads(s, 1)
    eq({ { "/a" }, { false } }, { uploads(s) })
    vim.wait(20000, start_date, 5)
    is_now(start_date())
    return took
  end)
end

T["a slow write that uploads no longer wait for still goes on after quitting"] = function()
  local s = fresh()
  helpers.write(file(), "[internal]\nbackoff_retries = 2\n")
  uv.os_setenv("FAKE_CLI_WRITE_SLEEP", "2000")
  local _, kinds = session("/a", "ai_logs.problem", "ai_logs.write_seconds = 0.05")()
  eq("write", kinds[1])
  vim.wait(20000, start_date, 5)
  is_now(start_date())
  eq("2", s.config.internal("backoff_retries"))
end

T["a write that hung is stopped by quitting"] = function()
  assert_quick(function()
    local s = fresh()
    uv.os_setenv("FAKE_CLI_WRITE_SLEEP", "60000")
    -- 0, as the other time can be over a little early when a program starts slowly
    local took, kinds, pids = session("/a", "ai_logs.problem", "ai_logs.write_seconds, ai_logs.hung_seconds = 0.05, 0")()
    local stopped = vim.wait(2000, function() return uv.kill(pids[1], 0) ~= 0 end, 5)
    if not stopped then
      uv.kill(pids[1], "sigkill")
    end
    assert(stopped, "the write is still running")
    eq({ "write", "--help", "--entity" }, kinds)
    wait_uploads(s, 1)
    eq({ { "/a" }, { false } }, { uploads(s) })
    return took
  end)
end

T["quitting before the write starts one upload and nothing else"] = function()
  local s = fresh()
  local _, kinds = session("/a", "true")()
  eq({ "--entity" }, kinds)
  wait_uploads(s, 1)
  eq({ { "/a" }, { false } }, { uploads(s) })
  eq({}, writes(s))
end

T["two NeoVims at once both send and leave one good date"] = function()
  local s = fresh()
  local finish = { session("/a", "sender.last"), session("/b", "sender.last") }
  finish[1]()
  finish[2]()
  local names, ai = uploads(s)
  table.sort(names)
  eq({ "/a", "/b" }, names)
  eq({ true, true }, ai)
  is_now(start_date())
end

return T
