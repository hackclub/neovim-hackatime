local helpers = require("helpers")
local eq = helpers.eq
local uv = vim.uv
local win = vim.fn.has("win32") == 1
local ext = win and ".exe" or ""
local T = {}

local fake = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)) .. "/fake_cli.lua"

local function fresh()
  for _, name in ipairs({ "cli", "ai_logs", "config" }) do
    package.loaded["hackatime." .. name] = nil
  end
  uv.os_setenv("PATH", helpers.tmpdir())
  local cli = require("hackatime.cli")
  eq(5, cli.check_seconds)
  cli.check_seconds = 60
  helpers.write(
    uv.os_getenv("WAKATIME_HOME") .. "/wakatime-internal.cfg",
    "[internal]\nai_logs_last_parsed_at = 2026-01-02T03:04:05Z\n"
  )
  return cli, require("hackatime.config")
end

local function program(path)
  helpers.write(path, "")
  assert(uv.fs_chmod(path, 493))
  return path
end

local function same_file(expected, actual)
  eq(vim.fs.normalize(expected):lower(), vim.fs.normalize(actual):lower())
end

local function heartbeat(fields)
  return vim.tbl_extend("force", {
    entity = "/tmp/a.lua",
    time = 1766750000.5,
    lineno = 3,
    cursorpos = 7,
    lines = 40,
    is_write = false,
    is_unsaved = false,
    human_line_changes = 0,
    ai_line_changes = 0,
  }, fields or {})
end

local function value(args, flag)
  for i, arg in ipairs(args) do
    if arg == flag then
      return args[i + 1]
    end
  end
end

local hackatime = { cmd = { "x" }, flavor = "hackatime", managed = false }
local wakatime = { cmd = { "x" }, flavor = "wakatime", managed = false }

T["puts one heartbeat in the flags"] = function()
  local cli = fresh()
  local args, stdin = cli.args(hackatime, {
    heartbeat({
      language = "lua",
      alternate_project = "my project",
      category = "building",
      human_line_changes = -5,
      ai_line_changes = 2,
      is_write = true,
      is_unsaved = true,
    }),
  })
  local v = vim.version()
  eq({
    "--entity", "/tmp/a.lua",
    "--time", "1766750000.500",
    "--plugin", ("neovim/%d.%d.%d neovim-hackatime/1.1.3"):format(v.major, v.minor, v.patch),
    "--lineno", "3",
    "--cursorpos", "7",
    "--lines-in-file", "40",
    "--alternate-language", "lua",
    "--alternate-project", "my project",
    "--category", "building",
    "--human-line-changes", "-5",
    "--ai-line-changes", "2",
    "--write",
    "--is-unsaved-entity",
  }, args)
  eq(nil, stdin)
end

T["leaves out what is empty, zero or false"] = function()
  local cli = fresh()
  local args = cli.args(hackatime, { heartbeat() })
  eq({
    "--entity", "/tmp/a.lua",
    "--time", "1766750000.500",
    "--plugin", cli.plugin(),
    "--lineno", "3",
    "--cursorpos", "7",
    "--lines-in-file", "40",
  }, args)
end

local function helped(cli, help)
  local dir = helpers.tmpdir()
  uv.os_setenv("FAKE_CLI_HELP", help)
  uv.os_setenv("FAKE_CLI_LOG", dir .. "/log")
  local found = { cmd = { vim.v.progpath, "-l", fake }, flavor = "hackatime", managed = false }
  local done = false
  cli.check(found, function()
    done = true
  end)
  assert(vim.wait(20000, function()
    return done
  end, 5))
  return found
end

T["sends lines added and deleted only to an uploader that has the flags"] = function()
  local cli = fresh()
  local beat = heartbeat({ line_additions = 3, line_deletions = 0 })
  local args = cli.args(hackatime, { beat })
  eq({ nil, nil }, { value(args, "--line-additions"), value(args, "--line-deletions") })
  args = cli.args(helped(cli, "--line-additions int\n--line-deletions int\n"), { beat })
  eq({ "3", "0" }, { value(args, "--line-additions"), value(args, "--line-deletions") })
  cli = fresh()
  args = cli.args(helped(cli, "--line-additions-other\n--entity\n"), { beat })
  eq({ nil, nil }, { value(args, "--line-additions"), value(args, "--line-deletions") })
end

T["lines added and deleted are always in stdin"] = function()
  local cli = fresh()
  local _, stdin = cli.args(hackatime, { heartbeat(), heartbeat({ line_additions = 0, line_deletions = 4 }) })
  local extra = vim.json.decode(stdin)[1]
  eq({ 0, 4 }, { extra.line_additions, extra.line_deletions })
end

T["puts the other heartbeats in stdin, each with its own details"] = function()
  local cli = fresh()
  local args, stdin = cli.args(hackatime, {
    heartbeat({ entity = "/one", category = "debugging", human_line_changes = 1 }),
    heartbeat({
      entity = "/two",
      time = 1766750001,
      lineno = 9,
      cursorpos = 2,
      lines = 50,
      language = "lua",
      alternate_project = "p",
      category = "ai coding",
      human_line_changes = -2,
      ai_line_changes = 4,
      is_write = true,
      is_unsaved = true,
    }),
    heartbeat({ entity = "/three", time = 1766750002.25 }),
  })
  eq("/one", value(args, "--entity"))
  eq("debugging", value(args, "--category"))
  eq("1", value(args, "--human-line-changes"))
  eq("--extra-heartbeats", args[#args])
  eq(1, select(2, stdin:gsub("\n", "")))
  eq({
    {
      entity = "/two",
      time = "1766750001.000",
      lineno = 9,
      cursorpos = 2,
      lines = 50,
      alternate_language = "lua",
      alternate_project = "p",
      category = "ai coding",
      human_line_changes = -2,
      ai_line_changes = 4,
      is_write = true,
      is_unsaved_entity = true,
    },
    {
      entity = "/three",
      time = "1766750002.250",
      lineno = 3,
      cursorpos = 7,
      lines = 40,
      is_write = false,
      is_unsaved_entity = false,
    },
  }, vim.json.decode(stdin))
end

T["gives wakatime-cli the server address unless the config has one"] = function()
  local cli = fresh()
  local url = "https://hackatime.hackclub.com/api/hackatime/v1"
  eq(url, cli.server)
  eq(url, value(cli.args(wakatime, { heartbeat() }), "--api-url"))
  eq(nil, value(cli.args(hackatime, { heartbeat() }), "--api-url"))
  helpers.write(uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg", "[settings]\napi_url = https://example.test/api\n")
  eq(nil, value(cli.args(wakatime, { heartbeat() }), "--api-url"))
end

T["server_flags has the address only for wakatime-cli without one"] = function()
  local cli = fresh()
  eq({ "--api-url", cli.server }, cli.server_flags(wakatime))
  eq({}, cli.server_flags(hackatime))
  helpers.write(uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg", "[settings]\napi_url = https://example.test/api\n")
  eq({}, cli.server_flags(wakatime))
end

T["never passes the API key"] = function()
  local cli = fresh()
  helpers.write(uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg", "[settings]\napi_key = not-a-real-key\n")
  for _, found in ipairs({ hackatime, wakatime }) do
    local args, stdin = cli.args(found, { heartbeat(), heartbeat() })
    eq(false, vim.tbl_contains(args, "--key"))
    eq(nil, (table.concat(args, " ") .. stdin):find("not-a-real-key", 1, true))
  end
end

T["asks for AI logs to be skipped only when they are off and the uploader can"] = function()
  local cli, config = fresh()
  local flag = "--sync-ai-disabled"
  local found = { cmd = { vim.v.progpath, "-l", fake }, flavor = "hackatime", managed = false }
  local function passed()
    return vim.tbl_contains(cli.args(found, { heartbeat() }), flag)
  end
  eq(false, passed())
  config.options.ai_transcripts = false
  eq(true, passed())

  local done
  uv.os_setenv("FAKE_CLI_HELP", "      --sync-ai-disabled-later   something else\n")
  cli.check(found, function() done = true end)
  eq(nil, done)
  assert(vim.wait(50000, function() return done end, 5), "the check never finished")
  eq(false, cli.supports(found, flag))
  eq(false, passed())
end

T["asks for AI logs to be skipped until they have a start date"] = function()
  local cli = fresh()
  local function passed()
    return vim.tbl_contains(cli.args(hackatime, { heartbeat() }), "--sync-ai-disabled")
  end
  eq(false, passed())
  helpers.write(uv.os_getenv("WAKATIME_HOME") .. "/wakatime-internal.cfg", "[internal]\n")
  eq(true, passed())
end

T["remembers a clean answer"] = function()
  local cli = fresh()
  local found = { cmd = { vim.v.progpath, "-l", fake }, flavor = "hackatime", managed = false }
  local done = 0
  local function finish() done = done + 1 end
  uv.os_setenv("FAKE_CLI_HELP", "Flags:\n      --sync-ai-disabled   Disable\n")
  cli.check(found, finish)
  assert(vim.wait(50000, function() return done == 1 end, 5), "the check never finished")
  eq(true, cli.supports(found, "--sync-ai-disabled"))
  eq(false, cli.supports(found, "--sync-ai"))
  uv.os_setenv("FAKE_CLI_HELP", "Flags:\n")
  cli.check(found, finish)
  eq(2, done)
  eq(true, cli.supports(found, "--sync-ai-disabled"))
end

T["reads a long help text to the end"] = function()
  local cli = fresh()
  local long = helpers.tmpdir() .. "/long.lua"
  helpers.write(long, 'io.stdout:write(("x"):rep(60000), "\\n  --sync-ai-disabled\\n")')
  for i = 1, 8 do
    local found = { cmd = { vim.v.progpath, "-l", long, tostring(i) }, flavor = "hackatime", managed = false }
    local done
    cli.check(found, function() done = true end)
    assert(vim.wait(50000, function() return done end, 5), "the check never finished")
    eq(true, cli.supports(found, "--sync-ai-disabled"))
    eq(false, cli.supports(found, "--no-such-flag"))
  end
end

T["asks again after the uploader is replaced"] = function()
  local cli = fresh()
  local exe = helpers.tmpdir() .. "/uploader"
  helpers.write(exe, "old")
  local found = { cmd = { exe }, flavor = "hackatime", managed = true }
  local spawn = uv.spawn
  uv.spawn = function(_, options, on_exit)
    options.args = { "-l", fake, "--help" }
    return spawn(vim.v.progpath, options, on_exit)
  end
  local function check(help)
    local done
    uv.os_setenv("FAKE_CLI_HELP", help)
    cli.check(found, function() done = true end)
    assert(vim.wait(50000, function() return done end, 5), "the check never finished")
  end
  local ok, err = pcall(function()
    check("Flags:\n")
    eq(false, cli.supports(found, "--sync-ai-disabled"))
    helpers.write(exe, "newer")
    eq(true, cli.supports(found, "--sync-ai-disabled"))
    check("Flags:\n --sync-ai-disabled\n")
    eq(true, cli.supports(found, "--sync-ai-disabled"))
    eq(false, cli.supports(found, "--no-such-flag"))
  end)
  uv.spawn = spawn
  assert(ok, err)
end

T["a failed check means yes and is not remembered"] = function()
  local cli = fresh()
  local missing = { cmd = { helpers.tmpdir() .. "/nothing" }, flavor = "hackatime", managed = false }
  local done = 0
  local function finish() done = done + 1 end
  cli.check(missing, finish)
  assert(vim.wait(1000, function() return done == 1 end, 5))
  eq(true, cli.supports(missing, "--sync-ai-disabled"))

  local quits = helpers.tmpdir() .. "/quits.lua"
  helpers.write(quits, 'io.stdout:write("broken") os.exit(3)')
  local broken = { cmd = { vim.v.progpath, "-l", quits }, flavor = "hackatime", managed = false }
  cli.check(broken, finish)
  assert(vim.wait(50000, function() return done == 2 end, 5))
  eq(true, cli.supports(broken, "--sync-ai-disabled"))
end

T["gives up on a check that hangs"] = function()
  local cli = fresh()
  cli.check_seconds = 0.2
  local hangs = helpers.tmpdir() .. "/hangs.lua"
  helpers.write(hangs, "vim.uv.sleep(3000)")
  local found = { cmd = { vim.v.progpath, "-l", hangs }, flavor = "hackatime", managed = false }
  local done = 0
  local start = uv.hrtime()
  cli.check(found, function() done = done + 1 end)
  assert(vim.wait(2500, function() return done > 0 end, 5), "still waiting")
  assert((uv.hrtime() - start) / 1e9 < 2.5, "took too long")
  eq(true, cli.supports(found, "--sync-ai-disabled"))
  vim.wait(200, function() return done > 1 end, 5)
  eq(1, done)
end

T["looks in the right order"] = function()
  local cli, config = fresh()
  local system, arch = cli.platform()
  local function managed(flavor)
    return ("%s/%s-cli-%s-%s%s"):format(config.resources(), flavor, system, arch, ext)
  end
  local path = uv.os_getenv("PATH", 65536)
  eq(nil, cli.find())

  local function check(file, flavor, is_managed)
    package.loaded["hackatime.cli"] = nil
    local found = assert(require("hackatime.cli").find())
    eq(1, #found.cmd)
    same_file(file, found.cmd[1])
    eq(flavor, found.flavor)
    eq(is_managed, found.managed)
  end

  check(program(managed("wakatime")), "wakatime", true)
  check(program(path .. "/wakatime-cli" .. ext), "wakatime", false)
  check(program(managed("hackatime")), "hackatime", true)
  check(program(path .. "/hackatime-cli" .. ext), "hackatime", false)
  config.options.cli = "wakatime"
  check(path .. "/wakatime-cli" .. ext, "wakatime", false)
  local own = program(helpers.tmpdir() .. "/my hackatime-cli" .. ext)
  config.options.cli_path = own
  check(own, "hackatime", false)
  config.options.cli_path = own .. ".missing"
  check(path .. "/wakatime-cli" .. ext, "wakatime", false)
end

T["notices a downloaded uploader straight away"] = function()
  local cli, config = fresh()
  eq(nil, cli.find())
  local system, arch = cli.platform()
  program(("%s/hackatime-cli-%s-%s%s"):format(config.resources(), system, arch, ext))
  eq(true, cli.find().managed)
end

T["does not run a program from the working folder"] = function()
  local cli = fresh()
  local before = uv.cwd()
  local dir = helpers.tmpdir()
  program(dir .. "/hackatime-cli" .. ext)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  local found = cli.find()
  vim.cmd.cd(vim.fn.fnameescape(before))
  eq(nil, found)
end

local function long_path()
  local dirs = {}
  for i = 1, 40 do
    dirs[i] = helpers.tmpdir()
  end
  uv.os_setenv("PATH", table.concat(dirs, win and ";" or ":"))
end

local function time_find(cli)
  local start = uv.hrtime()
  eq(nil, cli.find())
  return (uv.hrtime() - start) / 1e6
end

T["the first look through 40 PATH folders is not slow"] = function()
  local cli = fresh()
  long_path()
  local took = time_find(cli)
  assert(took < 1000, ("%.1f ms"):format(took))
end

T["looking again soon after, when nothing was found, takes under 2 ms"] = function()
  local cli = fresh()
  long_path()
  cli.find()
  local best = math.huge
  for _ = 1, 100 do
    best = math.min(best, time_find(cli))
  end
  assert(best < 2, ("%.2f ms at best"):format(best))
end

local function in_project(fn)
  local before, dir = uv.cwd(), helpers.tmpdir()
  program(dir .. "/hackatime-cli" .. ext)
  program(dir .. "/bin/hackatime-cli" .. ext)
  vim.cmd.cd(vim.fn.fnameescape(dir))
  local ok, err = pcall(fn, dir)
  vim.cmd.cd(vim.fn.fnameescape(before))
  assert(ok, err)
end

T["skips PATH entries that depend on the working folder"] = function()
  in_project(function(dir)
    local sep = win and ";" or ":"
    local empty = helpers.tmpdir()
    local entries = { ".", "bin", "./bin", empty .. sep .. sep .. empty, sep, sep .. empty, empty .. sep }
    if win then
      vim.list_extend(entries, { ".\\bin", '"bin"', dir:match("^%a:") .. ".", dir:match("^%a:") .. "bin" })
      table.insert(entries, (dir:gsub("^%a:", "")))
    end
    for _, entry in ipairs(entries) do
      local cli = fresh()
      uv.os_setenv("PATH", entry)
      assert(cli.find() == nil, "used the PATH entry " .. entry)
    end
    local cli = fresh()
    uv.os_setenv("PATH", "." .. sep .. sep .. dir .. "/bin")
    same_file(dir .. "/bin/hackatime-cli" .. ext, cli.find().cmd[1])
  end)
end

T["ignores a cli_path that depends on the working folder"] = function()
  in_project(function(dir)
    for _, path in ipairs({ "hackatime-cli", "./hackatime-cli", "bin/hackatime-cli" }) do
      local cli, config = fresh()
      config.options.cli_path = path .. ext
      assert(cli.find() == nil, "used the cli_path " .. path)
    end
    local cli, config = fresh()
    config.options.cli_path = dir .. "/bin/hackatime-cli" .. ext
    same_file(dir .. "/bin/hackatime-cli" .. ext, cli.find().cmd[1])
  end)
end

T["accepts a cli_path in the home folder written with ~"] = function()
  local cli, config = fresh()
  local home = helpers.tmpdir()
  program(home .. "/up/hackatime-cli" .. ext)
  uv.os_setenv("HOME", home)
  uv.os_setenv("USERPROFILE", home)
  config.options.cli_path = "~/up/hackatime-cli" .. ext
  same_file(home .. "/up/hackatime-cli" .. ext, cli.find().cmd[1])
end

T["names this computer the way the downloads do"] = function()
  local cli = fresh()
  local uname = uv.os_uname
  local ok, err = pcall(function()
    for _, case in ipairs({
      { "Windows_NT", "x86_64", "windows", "amd64" },
      { "Darwin", "arm64", "darwin", "arm64" },
      { "Linux", "aarch64", "linux", "arm64" },
      { "Linux", "armv7l", "linux", "arm" },
      { "Linux", "armv8l", "linux", "arm" },
      { "Linux", "i686", "linux", "386" },
      { "Linux", "riscv64", "linux", "riscv64" },
      { "FreeBSD", "amd64", "freebsd", "amd64" },
      { "NetBSD", "i386", "netbsd", "386" },
      { "OpenBSD", "amd64", "openbsd", "amd64" },
    }) do
      uv.os_uname = function()
        return { sysname = case[1], machine = case[2] }
      end
      eq({ case[3], case[4] }, { cli.platform() })
    end
  end)
  uv.os_uname = uname
  assert(ok, err)
end

return T
