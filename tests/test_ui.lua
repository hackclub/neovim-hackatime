local helpers = require("helpers")
local eq, uv = helpers.eq, vim.uv
local windows = vim.fn.has("win32") == 1
local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))

local old_plugin =
  'Hackatime: not recording. Remove "wakatime/vim-wakatime" from your plugins and restart NeoVim.'
local no_key = "Hackatime: API key missing or wrong. See https://hackatime.hackclub.com/setup"
local with_key = "[settings]\napi_key = waka_1234secret\napi_url = http://127.0.0.1:9\n"

local function config_file()
  return uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg"
end

-- A second NeoVim that keeps its messages in a list. Options, next to those of
-- helpers.child: config (the settings file, false for none, or one with a key), before (code
-- run before the plugin starts), start (false to not start it).
local function open(opts)
  opts = opts or {}
  if opts.config ~= false then
    helpers.write(config_file(), opts.config or with_key)
  end
  local c = helpers.child({ setup = false, ui = opts.ui, options = opts.options, files = opts.files })
  c.lua([[
    shown = {}
    vim.notify = function(text)
      shown[#shown + 1] = text
    end
    local messages = require("hackatime.messages")
    messages.message_seconds, messages.reread_seconds = 0.01, 0
    vim.uv.os_setenv("FAKE_CLI_TODAY", "1 hr 23 mins")
  ]])
  c.lua(opts.before or "")

  function c.shown()
    c.settle()
    c.settle()
    return c.lua("return shown")
  end

  function c.wait(code)
    assert(helpers.wait(30, function()
      return c.lua("return (" .. code .. ") and true or false")
    end), "waited too long for: " .. code)
  end

  -- how often the uploader was asked for today's time, and the last arguments
  function c.today_runs()
    local ok, lines = pcall(vim.fn.readfile, c.log .. ".today")
    lines = ok and lines or {}
    return #lines, lines[1] and vim.json.decode(lines[#lines])
  end

  function c.info()
    return table.concat(c.lua([[return require("hackatime.ui").info()]]), "\n")
  end

  if opts.start ~= false then
    c.lua("child.setup()")
    c.lua("dofile(...)", root .. "/plugin/hackatime.lua")
    c.settle()
  end
  return c
end

local function has(text, part)
  if not text:find(part, 1, true) then
    error(("expected %q in:\n%s"):format(part, text), 2)
  end
end

local function has_not(text, part)
  if text:find(part, 1, true) then
    error(("did not expect %q in:\n%s"):format(part, text), 2)
  end
end

local function read(path)
  return table.concat(vim.fn.readfile(path), "\n")
end

-- a NeoVim whose one upload ends with this code
local function upload_ending_with(code, config)
  local c = open({ config = config, before = ('vim.uv.os_setenv("FAKE_CLI_EXIT", "%d")'):format(code) })
  c.wait([[require("hackatime.sender").last]])
  return c
end

local T = {}

T["stops when vim-wakatime loads later, and says so once"] = function()
  local c = open()
  eq({}, c.shown())
  local before = #c.beats()
  eq(1, before)
  c.lua("vim.g.loaded_wakatime = 1")
  for _, name in ipairs({ "b.txt", "c.txt", "a.txt", "b.txt", "c.txt" }) do
    c.keys(":e " .. name .. "<CR>")
  end
  eq(before, #c.beats())
  eq({ old_plugin }, c.shown())
  has(c.info(), "no, because vim-wakatime is also installed")
end

T["notices vim-wakatime as a Lua module too"] = function()
  local c = open({ before = "package.loaded.wakatime = true" })
  eq({ old_plugin }, c.shown())
  eq({}, c.beats())
end

T["does not install anything next to vim-wakatime"] = function()
  local c = open({
    before = [[
      vim.g.loaded_wakatime = 1
      installs = 0
      require("hackatime.install").ensure = function() installs = installs + 1 end
    ]],
  })
  c.keys(":e b.txt<CR>")
  eq(0, c.lua("return installs"))
end

T["records, says and installs nothing inside VS Code or a browser"] = function()
  local counting = [[
    installs = 0
    require("hackatime.install").ensure = function() installs = installs + 1 end
  ]]
  for name, why in pairs({
    vscode = "no, because this is VS Code, use its Hackatime extension",
    started_by_firenvim = "no, because this is a text box in a browser",
  }) do
    -- the old plugin does not matter there
    local c = open({ before = counting .. "vim.g.loaded_wakatime = 1; vim.g." .. name .. " = true" })
    c.keys(":e b.txt<CR>")
    eq({ {}, {}, 0 }, { c.beats(), c.shown(), c.lua("return installs") })
    has(c.info(), "Recording:     " .. why .. "\n")
    assert(#("Recording:     " .. why) <= 76, "too long for one line")
    -- set only after the plugin has started
    c = open()
    eq(1, #c.beats())
    c.lua("vim.g[...] = 1", name)
    c.keys(":e b.txt<CR>")
    eq({ 1, {} }, { #c.beats(), c.shown() })
    has(c.info(), why)
    c.lua("vim.g[...] = 0", name)
    c.keys(":e c.txt<CR>")
    eq(2, #c.beats())
  end
end

T["disabled = true: no heartbeats and no message"] = function()
  local c = open({ config = "[settings]\ndisabled = true\n", before = "vim.g.loaded_wakatime = 1" })
  c.keys(":e b.txt<CR>")
  eq({}, c.beats())
  eq({}, c.shown())
  has(c.info(), "no, because disabled = true is set in")
end

T["starts after all once disabled is taken out"] = function()
  local c = open({
    config = "[settings]\ndisabled = true\n",
    before = [[
      installs = 0
      require("hackatime.install").ensure = function(done) installs = installs + 1; done(true) end
    ]],
  })
  c.keys(":e b.txt<CR>")
  eq(0, c.lua("return installs"))
  helpers.write(config_file(), with_key)
  c.keys(":e c.txt<CR>")
  c.keys(":e a.txt<CR>")
  eq(2, #c.beats())
  eq(1, c.lua("return installs"))
end

T["the settings file is looked at once a second, the old plugin always"] = function()
  local c = open({ before = [[require("hackatime.messages").reread_seconds = 100]] })
  helpers.write(config_file(), "[settings]\ndisabled = true\n")
  eq(vim.NIL, c.lua([[return require("hackatime.ui").blocked()]]))
  c.lua("vim.g.loaded_wakatime = 1")
  eq("vim-wakatime is also installed", c.lua([[return require("hackatime.ui").blocked()]]))
end

T["no key: one message, and heartbeats still go to the uploader"] = function()
  local c = open({ config = "[settings]\n", before = [[vim.uv.os_setenv("FAKE_CLI_EXIT", "104")]] })
  c.keys(":e b.txt<CR>")
  eq(2, #c.beats())
  c.wait([[require("hackatime.sender").last]])
  eq({ no_key }, c.shown())
  has(c.info(), "API key found: no")
end

T["a key may be in the file import_cfg names"] = function()
  eq({}, open({ config = "[settings]\nimport_cfg = ~/other.cfg\n" }).shown())
end

T["exit code 104: the key message"] = function()
  eq({ no_key }, upload_ending_with(104).shown())
end

T["a settings file that cannot be read: one message, not about the key"] = function()
  -- a folder in its place cannot be read on any system
  vim.fn.mkdir(config_file(), "p")
  local c = open({ config = false, before = [[vim.uv.os_setenv("FAKE_CLI_EXIT", "104")]] })
  c.wait([[require("hackatime.sender").last]])
  local message = "Hackatime: could not read " .. config_file() .. "."
  eq({ message }, c.shown())
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 1")
  eq({ message, message }, c.shown())
end

T["exit code 103: names the config file"] = function()
  local c = upload_ending_with(103)
  c.keys(":e b.txt<CR>")
  c.beats()
  eq({ "Hackatime: could not read " .. config_file() .. "." }, c.shown())
end

T["other exit codes are silent, and explained in the info"] = function()
  for code, text in pairs({
    [102] = "saved for later, could not reach Hackatime (code 102)",
    [112] = "saved for later, Hackatime asked to wait a bit (code 112)",
    [1] = "failed (code 1)",
  }) do
    local c = upload_ending_with(code)
    eq({}, c.shown())
    has(c.info(), text)
  end
end

T["a failed install names the step, and the info has the rest"] = function()
  local c = open({
    before = [[
      local empty = vim.fn.tempname()
      require("hackatime.cli").find = function() end
      require("hackatime.install").base_url = "file:///" .. empty:gsub("^/", ""):gsub("\\", "/")
    ]],
  })
  c.wait("#shown > 0")
  eq({ "Hackatime: could not install its uploader (download). Run :HackatimeInfo for details." }, c.shown())
  has(c.info(), "Could not install hackatime-cli, the download step failed")
  has(c.info(), "Uploader:      not found")
  has(c.info(), "nothing can be sent without the uploader")
end

T["an install problem without a step is told as it is"] = function()
  local c = open({ options = { cli = "wakatime" }, before = [[require("hackatime.cli").find = function() end]] })
  c.wait("#shown > 0")
  eq({
    "Hackatime: wakatime-cli was not found. It is not downloaded for you, please install it by hand.",
  }, c.shown())
end

T["sends what is waiting once the install is done"] = function()
  local c = open({
    before = [[
      local cli, find = require("hackatime.cli"), nil
      find, cli.find = cli.find, function() end
      require("hackatime.sender").batch_seconds = 100
      require("hackatime.install").ensure = function(done)
        finish = function() cli.find = find; done(true) end
      end
    ]],
  })
  c.wait("finish")
  c.lua("finish()")
  eq(1, #c.beats())
end

T["waits for a window before it says or installs anything"] = function()
  local c = open({
    ui = false,
    config = "[settings]\n",
    before = [[
      installs = 0
      require("hackatime.install").ensure = function() installs = installs + 1 end
    ]],
  })
  eq({}, c.shown())
  eq(0, c.lua("return installs"))
  c.attach()
  eq({ no_key }, c.shown())
  eq(1, c.lua("return installs"))
end

-- keeps every message on the screen until c.time_is_up()
local function hold_messages(c)
  c.lua([[
    require("hackatime.messages").message_seconds = 100
    waiting = {}
    local defer = vim.defer_fn
    vim.defer_fn = function(fn, ms)
      if ms == 100 * 1000 then
        waiting[#waiting + 1] = fn
      else
        return defer(fn, ms)
      end
    end
  ]])
  function c.time_is_up()
    c.lua([[
      local now = waiting
      waiting = {}
      for _, fn in ipairs(now) do
        fn()
      end
    ]])
  end
end

T["messages come one after another, each once"] = function()
  local c = open({ start = false })
  hold_messages(c)
  c.lua([[
    local ui = require("hackatime.ui")
    ui.once("a", "first")
    ui.once("b", "second")
    ui.once("a", "third")
  ]])
  eq({ "first" }, c.shown())
  c.time_is_up()
  eq({ "first", "second" }, c.shown())
  c.time_is_up()
  eq({ "first", "second" }, c.shown())
  c.lua([[require("hackatime.ui").once("c", "fourth")]])
  eq({ "first", "second", "fourth" }, c.shown())
end

T["a long message needs no key press, and gives the space back"] = function()
  -- with NeoVim's own way to show messages
  local c = helpers.child({ setup = false })
  hold_messages(c)
  c.lua([[require("hackatime.ui").once("old", ..., vim.log.levels.WARN)]], old_plugin)
  c.settle()
  local function state()
    return c.lua("return { vim.fn.mode(), vim.o.cmdheight }")
  end
  eq({ "n", 2 }, state())
  has(c.lua([[return vim.fn.execute("messages")]]), old_plugin)
  c.time_is_up()
  eq({ "n", 1 }, state())
end

-- a NeoVim with one line for messages, where a function that looks like NeoVim's
-- own shows them; the message c.say() shows needs two lines
local function with_room()
  local c = open({ start = false })
  hold_messages(c)
  c.lua([[vim.notify = loadstring("shown[#shown + 1] = ...", "@vim/test.lua")]])
  function c.say(more)
    c.lua([[require("hackatime.messages").show(...)]], old_plugin .. (more or ""))
  end
  function c.height()
    return c.lua("return vim.o.cmdheight")
  end
  return c
end

T["tabs opened while a message has room get the old height back"] = function()
  local c = with_room()
  c.lua("vim.cmd.tabnew(); vim.cmd.tabfirst()")
  c.say()
  eq(2, c.height())
  -- a tab from this one, and one from that
  c.lua("vim.cmd.tabnew(); vim.cmd.tabnew()")
  eq(2, c.height())
  c.time_is_up()
  eq(1, c.height())
  for tab = 1, 4 do
    c.lua("vim.cmd.tabnext(...)", tab)
    eq(1, c.height())
  end
  c.lua("vim.cmd.tabnew()")
  eq(1, c.height())
end

T["another tab with the same height keeps it"] = function()
  local c = with_room()
  c.lua("vim.cmd.tabnew(); vim.o.cmdheight = 2; vim.cmd.tabfirst()")
  eq(1, c.height())
  c.say()
  eq(2, c.height())
  c.lua("vim.cmd.tablast(); vim.cmd.tabnew()")
  c.time_is_up()
  eq(2, c.height())
  c.lua("vim.cmd.tabnext(2)")
  eq(2, c.height())
  c.lua("vim.cmd.tabfirst()")
  eq(1, c.height())
end

T["the space is not taken away while a command is typed"] = function()
  local c = with_room()
  c.say()
  c.input(":echo 1")
  c.time_is_up()
  eq({ "c", 2 }, c.lua("return { vim.fn.mode(), vim.o.cmdheight }"))
  c.input("<Esc>")
  c.wait("vim.o.cmdheight == 1")
end

T["a height the person sets meanwhile stays"] = function()
  local c = with_room()
  c.say()
  c.lua("vim.o.cmdheight = 4")
  c.time_is_up()
  eq(4, c.height())
  -- also when a second message comes that needs even more
  c.lua("vim.o.cmdheight = 1")
  c.say()
  c.lua("vim.o.cmdheight = 3")
  c.say(("x"):rep(200))
  eq(4, c.height())
  c.time_is_up()
  eq(3, c.height())
end

T["two messages share the space, and the last one gives it back"] = function()
  local c = with_room()
  c.say()
  c.say(("x"):rep(80))
  eq(3, c.height())
  c.lua("table.remove(waiting, 1)()")
  eq(3, c.height())
  c.time_is_up()
  eq(1, c.height())
end

T["space given back late is not taken from the next message"] = function()
  local c = with_room()
  c.say()
  c.input(":echo 1")
  c.time_is_up()
  c.input("<Esc>")
  c.lua([[
    require("hackatime.messages").show(...)
    vim.wait(500, function() return vim.o.cmdheight ~= 2 end)
  ]], old_plugin)
  eq(2, c.height())
  c.time_is_up()
  eq(1, c.height())
end

T["a message never takes more than half the screen"] = function()
  local c = with_room()
  c.lua("vim.o.columns, vim.o.lines = 24, 8")
  c.say()
  eq(1, #c.shown())
  eq(1, c.height())
end

T["the setup address stays on one line at 80 columns"] = function()
  helpers.write(config_file(), "[settings]\n")
  local c = helpers.child()
  local rows = c.lua([[
    vim.cmd.redraw()
    local rows = {}
    for row = 1, vim.o.lines do
      local cells = {}
      for column = 1, vim.o.columns do
        cells[column] = vim.fn.screenstring(row, column)
      end
      rows[row] = table.concat(cells)
    end
    return { vim.o.columns, table.concat(rows, "\n"), vim.fn.mode() }
  ]])
  eq({ 80, "n" }, { rows[1], rows[3] })
  has(rows[2], "https://hackatime.hackclub.com/setup")
end

T["leaves the command line alone when another plugin shows messages"] = function()
  local c = open({ start = false })
  c.lua([[require("hackatime.ui").once("old", ...)]], old_plugin)
  eq({ old_plugin }, c.shown())
  eq(1, c.lua("return vim.o.cmdheight"))
end

T["a message waits until the person is done with the command line"] = function()
  local c = open({ start = false })
  c.input(":echo 1")
  c.lua([[require("hackatime.ui").once("a", "hello")]])
  eq({}, c.shown())
  c.input("<Esc>")
  c.wait("#shown == 1")
end

T["never shows or logs the key or the proxy"] = function()
  local secrets = { "1234secret", "hunter2", "0a1b2c3d" }
  local c = open({
    config = table.concat({
      "[settings]",
      "debug = true",
      "api_key = waka_1234secret",
      "proxy = https://me:hunter2@example.com:8080",
      "",
    }, "\n"),
    before = [[vim.uv.os_setenv("FAKE_CLI_EXIT", "103")]],
  })
  c.wait([[require("hackatime.sender").last]])
  c.lua([[
    local text = "bad waka_1234secret, https://me:hunter2@example.com:8080, 0a1b2c3d-1111-2222-3333-444455556666"
    require("hackatime.events").last_error = text
    require("hackatime.install").last_error = text
    require("hackatime.ui").once("bad", text)
  ]])
  c.keys(":e b.txt<CR>")
  c.beats()
  c.keys(":HackatimeInfo<CR>")
  local log = read(c.lua([[return vim.fn.stdpath("log")]]) .. "/hackatime.log")
  has(log, "could not read")
  local window = c.lua([[return table.concat(vim.fn.getline(1, "$"), "\n")]])
  local seen = { c.info(), log, table.concat(c.shown(), "\n"), window }
  has(seen[1], "bad ***")
  has(seen[3], "bad ***")
  for _, text in ipairs(seen) do
    for _, secret in ipairs(secrets) do
      has_not(text, secret)
    end
  end
end

T["hides the parts of a proxy and the key from the environment too"] = function()
  local c = open({
    config = "[settings]\nproxy = https://me:hunt/er2@example.com:8080\n",
    before = [[
      vim.uv.os_setenv("WAKATIME_API_KEY", "plainkey99")
      vim.uv.os_setenv("https_proxy", "first.example:1111")
      vim.uv.os_setenv("ALL_PROXY", "second.example:2222")
      vim.uv.os_setenv("http_proxy", "third.example:3333")
    ]],
  })
  local function cleaned(text)
    return c.lua([[return require("hackatime.messages").clean(...)]], text)
  end
  eq("key *** here", cleaned("key plainkey99 here"))
  eq("a *** b *** c ***", cleaned("a first.example:1111 b second.example:2222 c third.example:3333"))
  eq("login ***, password ***", cleaned("login me:hunt/er2, password hunt/er2"))
  eq("get http://***@other.example/x failed", cleaned("get http://you:p@ss@other.example/x failed"))
  eq("see https://hackatime.hackclub.com/setup", cleaned("see https://hackatime.hackclub.com/setup"))
end

T["hides the password of a Windows login used as proxy"] = function()
  local c = open({ config = with_key .. "proxy = school\\me:hunter2\n" })
  eq("no *** or ***", c.lua([[return require("hackatime.messages").clean("no school\\me:hunter2 or hunter2")]]))
end

T["logs only with debug = true"] = function()
  local c = open()
  c.beats()
  eq(vim.NIL, c.lua([[return vim.uv.fs_stat(vim.fn.stdpath("log") .. "/hackatime.log")]]))
end

T["starts the log over above 1 MB"] = function()
  local c = open({
    config = with_key .. "debug = true\n",
    before = [[
      vim.fn.mkdir(vim.fn.stdpath("log"), "p")
      vim.fn.writefile({ ("x"):rep(1024 * 1024 + 1) }, vim.fn.stdpath("log") .. "/hackatime.log")
    ]],
  })
  c.beats()
  local size = c.lua([[return vim.uv.fs_stat(vim.fn.stdpath("log") .. "/hackatime.log").size]])
  assert(size > 0 and size < 5000, size)
end

T["the info lists what help requests need"] = function()
  local c = open({ before = [[vim.uv.os_setenv("FAKE_CLI_SLEEP", "500")]] })
  has(c.info(), "Last upload:   nothing yet")
  c.wait([[require("hackatime.sender").last]])
  local info = c.info()
  has(info, "Recording:     yes")
  assert(info:find("Last upload:   %d%d%d%d%-%d%d%-%d%d %d%d:%d%d, ok"), info)
  has(info, "Plugin:        1.0.0")
  has(info, ("NeoVim:        %d.%d.%d"):format(vim.version().major, vim.version().minor, vim.version().patch))
  has(info, "Uploader:      hackatime-cli")
  has(info, "Config file:   ")
  has(info, "API key found: yes")
  has(info, "AI chat logs:  on")
  has_not(info, "problem")
end

T["the info shows problems inside the plugin"] = function()
  local c = open()
  c.lua([[
    require("hackatime.events").last_error = "events.lua:1: one\ntwo"
    require("hackatime.install").last_error = "install.lua:2: three"
  ]])
  has(c.info(), "events.lua:1: one two")
  has(c.info(), "install.lua:2: three")
end

T["the info keeps why today's time is missing, until it comes"] = function()
  local c = open({ before = [[vim.uv.os_setenv("FAKE_CLI_EXIT", "1")]] })
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 0")
  has(c.info(), "Could not get today's time (code 1).")
  c.lua([[vim.uv.os_setenv("FAKE_CLI_EXIT", "0")]])
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 1")
  has_not(c.info(), "Could not get today's time")
end

T["an uploader that cannot be started: one message, and the info says why"] = function()
  local c = open({ before = [[
    local cli = require("hackatime.cli")
    works = cli.override
    cli.override = { "no-such-program" }
    -- a computer where AI logs already have a start date
    vim.fn.writefile(
      { "[internal]", "ai_logs_last_parsed_at = 2026-01-02T03:04:05Z" },
      require("hackatime.config").internal_file()
    )
  ]] })
  c.wait("#shown > 0")
  c.keys(":e b.txt<CR>")
  c.lua([[require("hackatime.sender").flush()]])
  eq({ "Hackatime: could not start its uploader. Run :HackatimeInfo for details." }, c.shown())
  has(c.info(), "Problem:       The uploader could not be started: ENOENT")
  has(c.info(), "Last upload:   nothing yet")
  has_not(c.info(), "1234secret")
  c.lua([[require("hackatime.cli").override = works; require("hackatime.sender").flush()]])
  eq(2, #c.beats())
  c.wait([[require("hackatime.sender").last]])
  has_not(c.info(), "Problem")
end

T["the info and today's time say that the uploader is being downloaded"] = function()
  local c = open({ before = [[
    local cli = require("hackatime.cli")
    find, cli.find = cli.find, function() end
    local install = require("hackatime.install")
    install.ensure = function() install.downloading = true end
  ]] })
  c.wait([[require("hackatime.install").downloading]])
  has(c.info(), "Uploader:      still being downloaded")
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 0")
  eq({ "Hackatime: its uploader is still being downloaded. Try again in a minute." }, c.shown())
  -- an update does not matter to anyone
  c.lua([[require("hackatime.cli").find = find]])
  has(c.info(), "Uploader:      hackatime-cli")
end

T["the info leaves out why there is no uploader once there is one"] = function()
  local c = open({ before = [[
    local cli = require("hackatime.cli")
    find, cli.find = cli.find, function() end
    require("hackatime.install").ensure = function(done) done(false, "nobody made it", 100) end
  ]] })
  c.wait("#shown > 0")
  eq({ "Hackatime: nobody made it" }, c.shown())
  has(c.info(), "nobody made it")
  c.lua([[require("hackatime.cli").find = find]])
  has_not(c.info(), "nobody made it")
end

T["the info says when the uploader cannot be started"] = function()
  local c = open({ before = [[
    require("hackatime.sender").flush = function() end
    require("hackatime.cli").find = function()
      return { cmd = { "no-such-program" }, flavor = "hackatime", managed = false }
    end
  ]] })
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 0")
  eq({ "Hackatime: could not run its uploader. Run :HackatimeInfo for details." }, c.shown())
  has(c.info(), "The uploader could not be started.")
end

T["AI chat logs can be off in two places"] = function()
  local line = "AI chat logs:  off, time marked as AI coding is not sent"
  has(open({ options = { ai_transcripts = false } }).info(), line)
  assert(#line <= 76, "too long for one line")
  has(open({ config = with_key .. "sync_ai_disabled = true\n" }).info(), "AI chat logs:  off")
end

T["AI chat logs are off for now when there is a problem with them"] = function()
  local problem = [[require("hackatime.ai_logs").problem = "could not record a start date"]]
  local c = open()
  c.lua(problem)
  has(c.info(), "AI chat logs:  off for now, could not record a start date")
  c = open({ options = { ai_transcripts = false } })
  c.lua(problem)
  has_not(c.info(), "for now")
end

T[":HackatimeInfo opens a small window that q closes"] = function()
  local c = open()
  c.keys(":HackatimeInfo<CR>")
  c.wait([[table.concat(vim.fn.getline(1, "$"), "\n"):find("hackatime-cli 9.8.7", 1, true)]])
  local window = c.lua([[
    local config = vim.api.nvim_win_get_config(0)
    return {
      floating = config.relative ~= "",
      fits = config.width <= 78 and config.height <= 20,
      all_visible = vim.api.nvim_win_text_height(0, {}).all <= config.height,
      modifiable = vim.bo.modifiable,
      kind = vim.bo.buftype,
      listed = vim.bo.buflisted,
    }
  ]])
  eq({ floating = true, fits = true, all_visible = true, modifiable = false, kind = "nofile", listed = false }, window)
  -- a second one takes its place
  c.keys(":HackatimeInfo<CR>")
  eq(2, c.lua("return #vim.api.nvim_list_wins()"))
  c.keys("q")
  eq(1, c.lua("return #vim.api.nvim_list_wins()"))
  eq({ "a.txt" }, c.brief())
  eq({ "", "" }, c.errors())
end

T[":HackatimeInfo in the command-line window says one line"] = function()
  local c = open()
  c.keys("q:")
  eq(":", c.lua("return vim.fn.getcmdwintype()"))
  local before = c.lua("return #vim.api.nvim_list_bufs()")
  c.lua("vim.cmd.HackatimeInfo()")
  eq({ "Hackatime: close this window first, then run :HackatimeInfo again." }, c.shown())
  eq(before, c.lua("return #vim.api.nvim_list_bufs()"))
  eq({ "", "" }, c.errors())
end

T[":HackatimeInfo fits a narrow screen"] = function()
  local c = open()
  c.lua("vim.o.columns, vim.o.lines = 30, 10")
  c.keys(":HackatimeInfo<CR>")
  eq({ "", "" }, c.errors())
  eq(2, c.lua("return #vim.api.nvim_list_wins()"))
end

T["status() is empty first, then today's time, from one run"] = function()
  local c = open()
  eq("", c.lua([[return require("hackatime").status()]]))
  c.wait([[require("hackatime").status() ~= ""]])
  c.lua([[require("hackatime.today").look_seconds = 0]])
  for _ = 1, 10 do
    eq("1 hr 23 mins", c.lua([[return require("hackatime").status()]]))
    c.settle()
  end
  local runs, args = c.today_runs()
  eq(1, runs)
  eq("--today", args[1])
  has(table.concat(args, " "), "neovim-hackatime/1.0.0")
  has_not(table.concat(args, " "), "secret")
end

T["a new answer shows up in the status line by itself"] = function()
  local c = open({ before = [[
    drawn = {}
    function draw()
      drawn[#drawn + 1] = require("hackatime").status()
      return drawn[#drawn]
    end
    vim.o.laststatus, vim.o.statusline = 2, "%{v:lua.draw()}"
  ]] })
  assert(helpers.wait(10, function()
    uv.sleep(50)
    return c.lua("return drawn[#drawn]") == "1 hr 23 mins"
  end), "the status line was not drawn again")
end

T["status() asks again after a while, and keeps the last answer when that fails"] = function()
  local c = open({
    before = [[
      local today = require("hackatime.today")
      today.today_seconds, today.look_seconds = 0.05, 0
    ]],
  })
  c.wait([[require("hackatime.ui").status() == "1 hr 23 mins"]])
  c.lua([[vim.uv.os_setenv("FAKE_CLI_TODAY", "2 hrs")]])
  c.wait([[require("hackatime.ui").status() == "2 hrs"]])
  c.lua([[vim.uv.os_setenv("FAKE_CLI_TODAY", "no"); vim.uv.os_setenv("FAKE_CLI_EXIT", "102")]])
  local runs = c.today_runs()
  assert(helpers.wait(10, function()
    c.lua([[return require("hackatime.ui").status()]])
    return c.today_runs() > runs + 2
  end))
  eq("2 hrs", c.lua([[return require("hackatime.ui").status()]]))
end

T["status() runs nothing while blocked, turned off or without an uploader"] = function()
  for _, opts in ipairs({
    { config = with_key .. "disabled = true\n" },
    { config = with_key .. "status_bar_enabled = false\n" },
    { before = "vim.g.loaded_wakatime = 1" },
    { before = [[require("hackatime.cli").find = function() end]], options = { cli = "wakatime" } },
  }) do
    local c = open(opts)
    c.lua([[require("hackatime.today").look_seconds = 0]])
    for _ = 1, 3 do
      eq("", c.lua([[return require("hackatime.ui").status()]]))
      c.settle()
    end
    eq(0, (c.today_runs()))
  end
end

T["status() never throws"] = function()
  local c = open()
  c.lua([[require("hackatime.config").flag = function() error("broken") end]])
  eq("", c.lua([[return require("hackatime.ui").status()]]))
end

T["today's time is safe to put in a status line"] = function()
  local c = open({ before = [[vim.uv.os_setenv("FAKE_CLI_TODAY", "a log line\n1 hr %{execute('qa!')}\27[0m")]] })
  c.wait([[require("hackatime.ui").status() ~= ""]])
  eq("1 hr {execute('qa!')}[0m", c.lua([[return require("hackatime.ui").status()]]))
end

T["with wakatime-cli, today's time comes from Hackatime"] = function()
  local c = open({ options = { cli = "wakatime" }, config = "[settings]\napi_key = test\n" })
  c.wait([[require("hackatime.ui").status() ~= ""]])
  local _, args = c.today_runs()
  has(table.concat(args, " "), "--api-url https://hackatime.hackclub.com/api/hackatime/v1")
end

T[":HackatimeToday shows one short message"] = function()
  local c = open()
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 0")
  eq({ "Hackatime today: 1 hr 23 mins" }, c.shown())
  -- the answer is still fresh
  c.keys(":HackatimeToday<CR>")
  eq(2, #c.shown())
  eq(1, (c.today_runs()))
end

T["a second :HackatimeToday waits for the same answer"] = function()
  local c = open({ before = [[
    runs = 0
    require("hackatime.cli").run = function(_, _, _, done)
      runs, answer = runs + 1, done
      return true
    end
  ]] })
  c.keys(":HackatimeToday<CR>")
  c.keys(":HackatimeToday<CR>")
  eq({}, c.shown())
  c.lua([[answer(0, "5 mins\n")]])
  eq({ "Hackatime today: 5 mins", "Hackatime today: 5 mins" }, c.shown())
  eq(1, c.lua("return runs"))
end

T["waits for output that comes after the uploader has ended"] = function()
  local dir = helpers.tmpdir()
  helpers.write(dir .. "/late.lua", [[vim.uv.sleep(300) io.stdout:write("3 hrs\n")]])
  helpers.write(dir .. "/ends.lua", ([[
    vim.uv.spawn(vim.v.progpath, { args = { "-l", %q }, stdio = { nil, 1 }, detached = true })
    os.exit(0)
  ]]):format(dir .. "/late.lua"))
  local answer
  require("hackatime.today").ask({ cmd = { vim.v.progpath, "-l", dir .. "/ends.lua" } }, {}, function(...)
    answer = { ... }
  end)
  assert(vim.wait(10000, function() return answer end, 5), "no answer")
  eq({ 0, "3 hrs" }, answer)
end

T[":HackatimeToday says why there is no time"] = function()
  local function answer(opts)
    local c = open(opts)
    c.lua("shown = {}")
    c.keys(":HackatimeToday<CR>")
    c.wait("#shown > 0")
    return c.shown()[1]
  end
  local function code(n)
    return { before = ('vim.uv.os_setenv("FAKE_CLI_EXIT", "%d")'):format(n) }
  end
  eq("Hackatime: could not get today's time, because Hackatime cannot be reached right now.", answer(code(102)))
  eq("Hackatime: could not get today's time (code 1). Run :HackatimeInfo for details.", answer(code(1)))
  eq("Hackatime: not recording, because disabled = true is set in " .. vim.fn.fnamemodify(config_file(), ":~") .. ".",
    answer({ config = "[settings]\ndisabled = true\n" }))
  eq("Hackatime: could not run its uploader. Run :HackatimeInfo for details.",
    answer({ before = [[
      require("hackatime.cli").find = function() end
      require("hackatime.install").ensure = function() end
    ]] }))
  eq("Hackatime: no time recorded today yet.", answer({ before = [[vim.uv.os_setenv("FAKE_CLI_TODAY", "")]] }))
end

T["an uploader that hangs is stopped"] = function()
  local cmd = { "/bin/sh", "-c", "exec sleep 20" }
  if windows then
    local script = helpers.tmpdir() .. "/sleep.lua"
    helpers.write(script, "vim.uv.sleep(20000)")
    cmd = { vim.v.progpath, "-l", script }
  end
  local c = open({
    before = ([[
      require("hackatime.today").limit_seconds = 0.2
      require("hackatime.sender").flush = function() end
      require("hackatime.cli").find = function()
        return { cmd = %s, flavor = "hackatime", managed = false }
      end
    ]]):format(vim.inspect(cmd)),
  })
  c.keys(":HackatimeToday<CR>")
  c.wait("#shown > 0")
  eq({ "Hackatime: could not get today's time (code 124). Run :HackatimeInfo for details." }, c.shown())
end

-- plugin/hackatime.lua, run in a NeoVim that has not loaded anything yet
local function autostart(before)
  local c = helpers.child({ setup = false })
  c.lua([[
    shown = {}
    vim.notify = function(text) shown[#shown + 1] = text end
    -- helpers.child loads some of it to fake the uploader
    package.loaded["hackatime"] = nil
  ]])
  c.lua(before or "")
  c.lua("dofile(...)", root .. "/plugin/hackatime.lua")
  c.settle()
  return c
end

T["old NeoVim: one message and nothing else"] = function()
  local c = autostart([[
    local real = vim.fn.has
    vim.fn.has = function(name) return name == "nvim-0.10" and 0 or real(name) end
  ]])
  c.lua("dofile(...)", root .. "/plugin/hackatime.lua")
  c.settle()
  eq({ "Hackatime needs NeoVim 0.10 or newer." }, c.lua("return shown"))
  eq(false, c.lua([[return package.loaded["hackatime"] ~= nil]]))
end

T["old NeoVim: setup() and status() in a config do nothing"] = function()
  local c = helpers.child({ setup = false })
  eq({ true, true, "", {} }, c.lua([[
    for name in pairs(package.loaded) do
      if name:find("^hackatime") then
        package.loaded[name] = nil
      end
    end
    local uv, has = vim.uv, vim.fn.has
    vim.uv = nil
    vim.fn.has = function(name) return name == "nvim-0.10" and 0 or has(name) end
    local set_up = pcall(function() require("hackatime").setup({ cli = "wakatime" }) end)
    local fine, status = pcall(function() return require("hackatime").status() end)
    vim.uv, vim.fn.has = uv, has
    local loaded = {}
    for name in pairs(package.loaded) do
      if name:find("^hackatime%.") then
        loaded[#loaded + 1] = name
      end
    end
    return { set_up, fine, status, loaded }
  ]]))
end

T["the commands are there before anything is loaded"] = function()
  local c = helpers.child({ setup = false })
  eq({ 2, 2, false }, c.lua([[
    for name in pairs(package.loaded) do
      if name:find("^hackatime") then
        package.loaded[name] = nil
      end
    end
    dofile(...)
    return {
      vim.fn.exists(":HackatimeInfo"),
      vim.fn.exists(":HackatimeToday"),
      package.loaded["hackatime.ui"] ~= nil,
    }
  ]], root .. "/plugin/hackatime.lua"))
end

T["starts by itself, and a later setup() only changes options"] = function()
  helpers.write(config_file(), with_key)
  local c = autostart([[
    starts = 0
    local events = require("hackatime.events")
    local start = events.start
    events.start = function(...) starts = starts + 1; start(...) end
  ]])
  eq(1, c.lua("return starts"))
  local count = [[return #vim.api.nvim_get_autocmds({ group = "hackatime" })]]
  local listeners = c.lua(count)
  c.lua([[require("hackatime").setup({ ai_transcripts = false })]])
  eq(1, c.lua("return starts"))
  eq(listeners, c.lua(count))
  has(table.concat(c.lua([[return require("hackatime.ui").info()]]), "\n"), "AI chat logs:  off")
end

T["does not start when loaded_hackatime is set"] = function()
  local c = autostart("vim.g.loaded_hackatime = 1")
  eq(false, c.lua([[return package.loaded["hackatime"] ~= nil]]))
end

-- a NeoVim that finds the plugin by itself, as with a plugin manager
T["loads during startup without starting before the first screen"] = function()
  helpers.write(config_file(), "[settings]\n")
  local dir = helpers.tmpdir()
  local out = dir .. "/out"
  local init = dir .. "/init.lua"
  helpers.write(init, ([[
    vim.opt.runtimepath:prepend(%q)
    require("hackatime.cli").override = { "no-such-program" }
    vim.notify = function(text) table.insert(messages, text) end
    messages, runs = {}, 0
    require("hackatime.messages").when_ready(function() runs = runs + 1 end)
    vim.api.nvim_create_autocmd("VimEnter", { callback = function()
      early = package.loaded["hackatime"] ~= nil
    end })
  ]]):format(root))
  local cmd = { vim.v.progpath, "--embed", "-n", "-i", "NONE", "-u", init, "+HackatimeInfo" }
  local job = vim.fn.jobstart(cmd, { rpc = true, cwd = dir })
  local ok, err = pcall(function()
    vim.rpcrequest(job, "nvim_ui_attach", 80, 24, { rgb = true })
    local function lua(code)
      assert(not vim.rpcrequest(job, "nvim_get_mode").blocking, "NeoVim waits for a key")
      return vim.rpcrequest(job, "nvim_exec_lua", code, {})
    end
    assert(helpers.wait(10, function()
      return lua("return #messages > 0")
    end), "no message came")
    eq({ no_key }, lua("return messages"))
    -- on Windows the same folder can come with other slashes
    eq(vim.fs.normalize(lua("return vim.fn.getcwd()")), vim.fs.normalize(lua("return vim.g.hackatime_started_in")))
    eq(false, lua("return early"))
    eq(1, lua("return runs"))
    -- opened by "nvim +HackatimeInfo", before the plugin started
    eq({ 2, "" }, lua("return { #vim.api.nvim_list_wins(), vim.v.errmsg }"))
  end)
  vim.fn.jobstop(job)
  vim.fn.jobwait({ job }, 5000)
  assert(ok, err)
end

return T
