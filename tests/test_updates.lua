local helpers = require("helpers")
local eq, uv = helpers.eq, vim.uv
local root = vim.fs.dirname(vim.fs.dirname(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")))
local T = {}

local hour, day = 3600, 24 * 3600

local function release(version)
  return ('local M = {\n  version = "%s",\n  server = "https://example.com",\n}\n'):format(version)
end

local function forget()
  for _, name in ipairs({ "clock", "config", "cli", "install", "memory", "messages", "updates" }) do
    package.loaded["hackatime." .. name] = nil
  end
end

local function setup(opts)
  opts = opts or {}
  forget()
  vim.env.XDG_STATE_HOME = uv.os_getenv("XDG_STATE_HOME")
  local s = { now = 1766750000, shown = {}, asked = 0 }
  require("hackatime.clock").now = function()
    return s.now
  end
  s.config = require("hackatime.config")
  s.config.apply(opts.options)
  s.cli = require("hackatime.cli")
  s.cli.version = "1.0.0"
  s.memory = require("hackatime.memory")
  s.file = vim.fn.stdpath("state") .. "/hackatime-updates.json"
  local state = vim.fs.normalize(uv.os_getenv("XDG_STATE_HOME"), { expand_env = false })
  eq(state:lower(), vim.fs.normalize(s.file, { expand_env = false }):sub(1, #state):lower())
  vim.fn.delete(s.file)
  s.answer = release("1.1.0")
  require("hackatime.install").fetch = function(url, done)
    s.asked, s.url = s.asked + 1, url
    if s.hold then
      s.done = done
      return { kill = function() s.killed = true end }
    end
    done(s.answer)
  end
  require("hackatime.messages").once = function(id, text, level, shown)
    s.shown[#s.shown + 1] = { id = id, text = text, level = level }
    if not opts.never_seen then
      shown()
    end
  end
  s.updates = require("hackatime.updates")
  function s.saved()
    return vim.json.decode(table.concat(vim.fn.readfile(s.file), "\n"))
  end
  return s
end

T["reads its own version the way older copies will"] = function()
  local s = setup()
  package.loaded["hackatime.cli"] = nil
  local text = table.concat(vim.fn.readfile(root .. "/lua/hackatime/cli.lua"), "\n")
  eq(require("hackatime.cli").version, s.updates.version_in(text))
  assert(s.updates.url:match("^https://.*/lua/hackatime/cli%.lua$"), s.updates.url)
end

T["tells about a newer version once"] = function()
  local s = setup()
  s.updates.check()
  eq(1, #s.shown)
  eq("Hackatime 1.1.0 is out, you have 1.0.0. See " .. s.updates.page, s.shown[1].text)
  eq(vim.log.levels.INFO, s.shown[1].level)
  s.now = s.now + 2 * day
  s.updates.check()
  eq({ 1, 2 }, { #s.shown, s.asked })
  s.answer = release("1.10.0")
  s.now = s.now + 2 * day
  s.updates.check()
  eq(2, #s.shown)
  eq("1.10.0", s.updates.available())
end

T["tells again until the message was really on screen"] = function()
  local s = setup({ never_seen = true })
  s.updates.check()
  eq(1, #s.shown)
  s.updates.check()
  eq({ 2, 1 }, { #s.shown, s.asked })
end

T["says nothing when the version is the same or older"] = function()
  for _, version in ipairs({ "1.0.0", "0.9.9" }) do
    local s = setup()
    s.answer = release(version)
    s.updates.check()
    eq({ 0, 1 }, { #s.shown, s.asked })
    eq(nil, s.updates.available())
  end
end

T["stops saying it after the update"] = function()
  local s = setup({ never_seen = true })
  s.updates.check()
  eq("1.1.0", s.updates.available())
  s.cli.version = "1.1.0"
  s.updates.check()
  eq(nil, s.updates.available())
  eq(1, #s.shown)
end

T["asks once a day"] = function()
  local s = setup()
  s.updates.check()
  s.now = s.now + day - 1
  s.updates.check()
  eq(1, s.asked)
  s.now = s.now + 1
  s.updates.check()
  eq(2, s.asked)
end

T["asks again after an hour when it failed, and stays quiet"] = function()
  local s = setup()
  for _, answer in ipairs({ false, "", "<html>no version</html>", 'version = "1.1.0; rm"', 'version = "9.9"' }) do
    s.answer = answer
    s.asked = 0
    s.updates.check()
    s.now = s.now + hour - 1
    s.updates.check()
    eq(1, s.asked)
    s.now = s.now + 1
  end
  eq({}, s.shown)
end

T["asks again when the clock was set back"] = function()
  local s = setup()
  s.updates.check()
  s.now = s.now - 30 * day
  s.updates.check()
  eq(2, s.asked)
end

T["two open at once ask only once"] = function()
  local s = setup()
  s.hold = true
  s.updates.check()
  s.updates.check()
  eq(1, s.asked)
  package.loaded["hackatime.updates"] = nil
  require("hackatime.updates").check()
  eq(1, s.asked)
  s.done(s.answer)
  eq(1, #s.shown)
end

T["does nothing when turned off"] = function()
  local s = setup({ options = { check_updates = false } })
  s.memory.write("hackatime-updates.json", { latest = "1.1.0" })
  s.updates.check()
  eq({ 0, 0 }, { #s.shown, s.asked })
  eq(false, s.updates.available() and true or false)
end

T["does nothing while recording is off"] = function()
  local s = setup()
  helpers.write(uv.os_getenv("WAKATIME_HOME") .. "/.wakatime.cfg", "[settings]\ndisabled = true\n")
  s.updates.check()
  eq({ 0, 0 }, { #s.shown, s.asked })
end

T["does nothing when it cannot remember"] = function()
  local s = setup()
  s.memory.write = function()
    return false
  end
  s.updates.check()
  eq({ 0, 0 }, { #s.shown, s.asked })
end

T["survives a broken memory file"] = function()
  for _, text in ipairs({ "", "{", "[1]", "null", '{"latest":5,"told":{},"next_check":"x"}', '{"latest":"zzz"}' }) do
    local s = setup()
    helpers.write(s.file, text)
    eq(nil, s.updates.available())
    s.updates.check()
    eq({ 1, 1 }, { #s.shown, s.asked })
    eq("1.1.0", s.saved().told)
  end
end

T["stops at quit"] = function()
  local s = setup()
  s.hold = true
  s.updates.check()
  s.updates.stop()
  eq(true, s.killed)
  s.done(s.answer)
  s.now = s.now + 2 * day
  s.updates.check()
  eq({ 0, 1 }, { #s.shown, s.asked })
end

local function with_lazy(plugins, fn)
  local old = package.loaded["lazy.core.config"]
  package.loaded["lazy.core.config"] = { plugins = plugins }
  local ok, err = pcall(fn)
  package.loaded["lazy.core.config"] = old
  assert(ok, err)
end

T["names the command for lazy.nvim"] = function()
  local s = setup()
  local other = { name = "other", dir = helpers.tmpdir() }
  local mine = { name = "my-hackatime", dir = root }
  with_lazy({ other = other, mine = mine, gone = { name = "gone", dir = "/no/such/folder" } }, function()
    eq("Run :Lazy update my-hackatime, then restart NeoVim.", s.updates.how())
    for _, key in ipairs({ "pin", "commit", "tag", "dev" }) do
      mine[key] = key == "commit" and "abc" or key == "tag" and "v1.0.0" or true
      eq("See " .. s.updates.page, s.updates.how())
      mine[key] = nil
    end
    mine.version = "1.0.0"
    eq("See " .. s.updates.page, s.updates.how())
    mine.version, mine._ = nil, { is_local = true }
    eq("See " .. s.updates.page, s.updates.how())
    mine._ = {}
    eq("Run :Lazy update my-hackatime, then restart NeoVim.", s.updates.how())
  end)
  with_lazy({ other = other }, function()
    eq("See " .. s.updates.page, s.updates.how())
  end)
  with_lazy(nil, function()
    eq("See " .. s.updates.page, s.updates.how())
  end)
end

T["names the command for vim.pack"] = function()
  local s = setup()
  local old = vim.pack
  vim.pack = {}
  s.updates.root = "/home/me/.local/share/nvim/site/pack/core/opt/neovim-hackatime"
  local how = s.updates.how()
  s.updates.root = "/home/me/.local/share/nvim/site/pack/mine/opt/neovim-hackatime"
  local other = s.updates.how()
  vim.pack = old
  eq('Run :lua vim.pack.update({ "neovim-hackatime" }), confirm with :w, then restart NeoVim.', how)
  eq("See " .. s.updates.page, other)
end

T["sends people back to the setup that installed it"] = function()
  local s = setup()
  local site = vim.fn.stdpath("data") .. "/site"
  vim.fn.mkdir(site .. "/lua/hackatime", "p")
  s.updates.root = vim.fs.normalize(site)
  eq("Go through https://hackatime.hackclub.com/setup again, then restart NeoVim.", s.updates.how())
  s.updates.root = s.updates.root .. "/lua"
  eq("See " .. s.updates.page, s.updates.how())
end

T["really downloads"] = function()
  setup()
  package.loaded["hackatime.install"] = nil
  local install = require("hackatime.install")
  local path = helpers.tmpdir() .. "/cli.lua"
  helpers.write(path, release("1.2.3"))
  local text, answered
  local function done(result)
    text, answered = result, true
  end
  assert(install.fetch(vim.uri_from_fname(path), done), "nothing to download with")
  assert(vim.wait(20000, function() return answered end, 5))
  eq(release("1.2.3"), text)
  answered = false
  assert(install.fetch(vim.uri_from_fname(path .. ".missing"), done))
  assert(vim.wait(20000, function() return answered end, 5))
  eq(nil, text)
end

T["shows the message and the status line in a real NeoVim"] = function()
  local path = helpers.tmpdir() .. "/cli.lua"
  helpers.write(path, release("99.0.0"))
  local c = helpers.child({ setup = false })
  c.lua([[
    shown = {}
    vim.notify = function(text)
      shown[#shown + 1] = (text:gsub("\n", " "))
    end
    require("hackatime.messages").message_seconds = 0.01
    local updates = require("hackatime.updates")
    updates.url = ...
    updates.start = child.start_updates
    child.setup()
  ]], vim.uri_from_fname(path))
  assert(helpers.wait(20, function()
    return c.lua("return #shown > 0")
  end), "no message")
  local version = require("hackatime.cli").version
  eq(("Hackatime 99.0.0 is out, you have %s. See %s"):format(version, "https://github.com/hackclub/neovim-hackatime#updating"),
    c.lua("return shown[1]"))
  local info = table.concat(c.lua([[return require("hackatime.ui").info()]]), "\n")
  assert(info:find("Update:        99.0.0 is out. See https://", 1, true), info)
  c.settle()
  eq({ "", "" }, c.errors())
  eq(1, c.lua("return #shown"))
  c.quit()
end

for name, test in pairs(T) do
  T[name] = function()
    local ok, err = xpcall(test, debug.traceback)
    forget()
    assert(ok, err)
  end
end

return T
