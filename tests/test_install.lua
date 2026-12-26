local bit = require("bit")
local helpers = require("helpers")
local eq = helpers.eq
local uv = vim.uv
local win = vim.fn.has("win32") == 1
local ext = win and ".exe" or ""
local root = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)))
local T = {}

local hour = 3600

-- an empty PATH, apart from the tools other systems need from it, so that an
-- uploader installed on this computer is not found
local function empty_path()
  local dir = helpers.tmpdir()
  if not win then
    for _, name in ipairs({ "curl", "unzip", "bsdtar", "sha256sum", "shasum", "perl" }) do
      local path = vim.fn.exepath(name)
      if path ~= "" then
        assert(uv.fs_symlink(path, dir .. "/" .. name))
      end
    end
  end
  uv.os_setenv("PATH", dir)
  return dir
end

local function crc32(text)
  local crc = -1
  for i = 1, #text do
    crc = bit.bxor(crc, text:byte(i))
    for _ = 1, 8 do
      crc = bit.bxor(bit.rshift(crc, 1), bit.band(0xEDB88320, -bit.band(crc, 1)))
    end
  end
  return bit.bnot(crc)
end

local function bytes(count, value)
  local out = {}
  for i = 0, count - 1 do
    out[#out + 1] = string.char(bit.band(bit.rshift(value, 8 * i), 255))
  end
  return table.concat(out)
end

-- files: a list of { name, text, mode }
local function zip(files)
  local body, index = "", ""
  for _, file in ipairs(files) do
    local name, text, mode = file[1], file[2], file[3] or 33261
    local sizes = bytes(4, crc32(text)) .. bytes(4, #text) .. bytes(4, #text) .. bytes(2, #name) .. bytes(2, 0)
    local common = bytes(2, 20) .. bytes(2, 0) .. bytes(2, 0) .. bytes(2, 0) .. bytes(2, 0x5C21) .. sizes
    index = index .. "PK\1\2" .. bytes(2, 0x0314) .. common
      .. bytes(2, 0) .. bytes(2, 0) .. bytes(2, 0) .. bytes(4, bit.lshift(mode, 16)) .. bytes(4, #body) .. name
    body = body .. "PK\3\4" .. common .. name .. text
  end
  return body .. index .. "PK\5\6" .. bytes(4, 0) .. bytes(2, #files) .. bytes(2, #files)
    .. bytes(4, #index) .. bytes(4, #body) .. bytes(2, 0)
end

local function read(path)
  local fd = uv.fs_open(path, "r", 438)
  if not fd then
    return nil
  end
  local text = uv.fs_read(fd, uv.fs_fstat(fd).size, 0)
  uv.fs_close(fd)
  return text
end

local system = vim.system

local function checksum_of(path)
  local cmd = win and { uv.os_getenv("SystemRoot") .. "/System32/certutil.exe", "-hashfile", path, "SHA256" }
    or vim.fn.executable("sha256sum") == 1 and { "sha256sum", path }
    or { "shasum", "-a", "256", path }
  local result = system(cmd):wait()
  return assert(("\n" .. result.stdout):match("\n(%x+)[%s]"), result.stderr)
end

local Release = {}
Release.__index = Release

-- a folder that stands in for the release page
local function release(s)
  local self = setmetatable({ dir = helpers.tmpdir(), name = s.name }, Release)
  s.install.base_url = vim.uri_from_fname(self.dir)
  return self
end

function Release:raw(text, checksum)
  local path = self.dir .. "/" .. self.name .. ".zip"
  helpers.write(path, text)
  self.checksum = checksum_of(path)
  eq(64, #self.checksum)
  self:list(("%s  other.zip\n%s  %s.zip\n"):format(("0"):rep(64), checksum or self.checksum, self.name))
end

function Release:list(text)
  helpers.write(self.dir .. "/checksums_sha256.txt", text)
end

function Release:put(text, checksum)
  self:raw(zip({ { self.name .. ext, text } }), checksum)
end

local function setup()
  for _, name in ipairs({ "clock", "config", "cli", "install" }) do
    package.loaded["hackatime." .. name] = nil
  end
  local s = { path = empty_path(), clock = require("hackatime.clock") }
  -- NeoVim 0.10 on Windows only notices a new value when it is set this way
  vim.env.XDG_STATE_HOME = uv.os_getenv("XDG_STATE_HOME")
  s.config = require("hackatime.config")
  s.cli = require("hackatime.cli")
  s.install = require("hackatime.install")
  s.name = ("hackatime-cli-%s-%s"):format(s.cli.platform())
  s.home = s.config.resources()
  s.target = s.home .. "/" .. s.name .. ext
  s.lock = s.home .. "/hackatime-nvim.lock"
  s.memory = vim.fn.stdpath("state") .. "/hackatime.json"
  local state = vim.fs.normalize(uv.os_getenv("XDG_STATE_HOME"), { expand_env = false })
  eq(state:lower(), vim.fs.normalize(s.memory, { expand_env = false }):sub(1, #state):lower())
  -- a test may start over, and an earlier failure must not count then
  vim.fn.delete(s.memory)
  -- moves the clock forward
  function s.later(seconds)
    local now = s.clock.now
    s.clock.now = function()
      return now() + seconds
    end
  end
  s.release = release(s)
  return s
end

-- runs ensure to its end; gives back its first two answers, the programs it ran
-- and its last answer.
-- instead(cmd) may return a result to use in place of running the program.
local function ensure(s, instead)
  local answers, ran = {}, {}
  vim.system = function(cmd, opts, on_exit)
    ran[#ran + 1] = { cmd = cmd, opts = opts }
    local result = instead and instead(cmd, opts)
    if result then
      return on_exit(result)
    end
    return system(cmd, opts, on_exit)
  end
  local ok, err = pcall(function()
    s.install.ensure(function(...)
      answers[#answers + 1] = { n = select("#", ...), fast = vim.in_fast_event(), ... }
    end)
    eq(0, #answers)
    vim.wait(60000, function()
      return #answers > 0
    end, 5)
    vim.wait(20)
  end)
  vim.system = system
  assert(ok, err)
  eq(1, #answers)
  eq(false, answers[1].fast)
  return answers[1][1], answers[1][2], ran, answers[1][3]
end

local function fetched(ran, name)
  local count = 0
  for _, run in ipairs(ran) do
    if vim.endswith(run.cmd[#run.cmd], "/" .. name) then
      count = count + 1
    end
  end
  return count
end

local function contents(dir)
  local names = {}
  for name in vim.fs.dir(dir) do
    names[#names + 1] = name
  end
  table.sort(names)
  return names
end

local function memory(s)
  return vim.json.decode(assert(read(s.memory)))
end

local function has(text, part)
  assert(type(text) == "string" and text:find(part, 1, true), ("no '%s' in %s"):format(part, vim.inspect(text)))
end

local function age(path, seconds)
  local time = os.time() - seconds
  assert(uv.fs_utime(path, time, time))
end

T["downloads from Hack Club's releases"] = function()
  local s = setup()
  package.loaded["hackatime.install"] = nil
  eq("https://github.com/hackclub/hackatime-cli/releases/latest/download", require("hackatime.install").base_url)
  eq(nil, uv.fs_stat(s.home))
end

T["installs into an empty folder"] = function()
  local s = setup()
  s.release:put("one")
  eq(nil, s.cli.find())
  local ok, message, ran = ensure(s)
  eq(nil, message)
  eq(true, ok)
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
  local found = s.cli.find()
  eq(true, found.managed)
  eq("hackatime", found.flavor)
  eq(s.release.checksum, memory(s).checksum)
  eq(3, memory(s).size)
  if not win then
    eq(493, bit.band(uv.fs_stat(s.target).mode, 511))
  end
  for _, run in ipairs(ran) do
    assert(type(run.cmd) == "table" and run.opts.timeout and run.opts.timeout <= 310000, "a program without a limit")
    if win then
      local folder = vim.fs.normalize(uv.os_getenv("SystemRoot") .. "/System32")
      eq(folder:lower(), vim.fs.dirname(vim.fs.normalize(run.cmd[1])):lower())
    end
  end
end

T["works in a folder with spaces and accents"] = function()
  uv.os_setenv("WAKATIME_HOME", helpers.tmpdir() .. "/une clé [é] 日本")
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
end

T["refuses a download with the wrong checksum"] = function()
  local s = setup()
  s.release:put("one", ("a"):rep(64))
  local ok, message, ran = ensure(s)
  eq(false, ok)
  has(message, "checksum")
  eq({}, contents(s.home))
  -- it was never unpacked
  for _, run in ipairs(ran) do
    assert(not table.concat(run.cmd, " "):find("%-x?tf") and not run.cmd[1]:find("unzip"), "unpacked too early")
  end
end

T["reads the checksum list strictly"] = function()
  local good = zip({ { "x", "y" } })
  for label, line in pairs({
    ["no such file"] = "%s  other.zip",
    ["name with more"] = "%s  %s.zip.sig",
    ["short checksum"] = "abc  %2$s.zip",
    ["a web page"] = "<html>%2$s.zip</html>",
  }) do
    local s = setup()
    s.release:raw(good)
    local text = line:gsub("%%2%$s", s.name):gsub("%%s", s.release.checksum, 1):gsub("%%s", s.name)
    s.release:list(text .. "\n")
    local ok, message, ran = ensure(s)
    eq({ label, false }, { label, ok })
    has(message, "checksum")
    eq(0, fetched(ran, s.name .. ".zip"))
    eq({}, contents(s.home))
  end
end

T["ignores letter case, extra spaces and Windows line ends in the list"] = function()
  local s = setup()
  s.release:put("one")
  s.release:list(("%s     %s.zip\r\n"):format(s.release.checksum:upper(), s.name))
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  s.release:list(("%s %s.zip"):format(s.release.checksum, s.name))
  s.later(4 * hour + 1)
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(0, fetched(ran, s.name .. ".zip"))
end

T["refuses a zip that holds anything else"] = function()
  local s = setup()
  local name = s.name .. ext
  for label, files in pairs({
    ["two files"] = { { name, "one" }, { "extra.txt", "x" } },
    ["the same file twice"] = { { name, "one" }, { name, "two" } },
    ["another name"] = { { "hackatime-cli", "one" } },
    ["a folder"] = { { "bin/" .. name, "one" } },
    ["a path that leads out"] = { { "../../" .. name, "one" } },
    ["a full path"] = { { "/" .. name, "one" } },
    ["a link"] = { { name, "somewhere", 41471 } },
    ["an empty file"] = { { name, "" } },
    ["nothing"] = {},
  }) do
    s.release:raw(zip(files))
    local ok, message = ensure(s)
    eq({ label, false }, { label, ok })
    has(message, "unpack")
    eq({ label, {} }, { label, contents(s.home) })
    s.later(601)
  end
end

T["reports a zip that cannot be unpacked"] = function()
  local s = setup()
  s.release:raw("this is not a zip")
  local ok, message = ensure(s)
  eq(false, ok)
  has(message, "unpack")
  eq({}, contents(s.home))
end

T["reports a failed download"] = function()
  local s = setup()
  local ok, message = ensure(s)
  eq(false, ok)
  has(message, "download")
  eq({}, contents(s.home))
end

T["reports a program that took too long or cannot start"] = function()
  for _, result in ipairs({ { code = 124, signal = 15 }, { code = 0, signal = 15, stdout = "" } }) do
    local s = setup()
    s.release:put("one")
    local ok, message = ensure(s, function()
      return result
    end)
    eq(false, ok)
    has(message, "download")
    eq({}, contents(s.home))
  end
  local s = setup()
  local ok, message = ensure(s, function()
    error("ENOENT")
  end)
  eq(false, ok)
  has(message, "the download step failed: curl")
  has(message, "could not be started")
  eq({}, contents(s.home))
end

T["reports a file that cannot be put in place"] = function()
  local s = setup()
  s.release:put("one")
  helpers.write(s.target .. "/keep.txt", "mine")
  local ok, message = ensure(s)
  eq(false, ok)
  has(message, "install")
  eq("mine", read(s.target .. "/keep.txt"))
  eq({ s.name .. ext }, contents(s.home))
end

T["checks again after 4 hours, and leaves an unchanged uploader alone"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  s.later(4 * hour - 60)
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(0, #ran)
  s.later(120)
  ok, _, ran = ensure(s)
  eq(true, ok)
  eq(1, #ran)
  eq(1, fetched(ran, "checksums_sha256.txt"))
  -- that check counts too
  s.later(hour)
  ok, _, ran = ensure(s)
  eq(true, ok)
  eq(0, #ran)
end

T["checks again when the clock was moved back"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  s.later(-24 * hour)
  local _, _, ran = ensure(s)
  eq(1, #ran)
end

T["installs again when the file is gone"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  assert(uv.fs_unlink(s.target))
  eq(true, (ensure(s)))
  eq("one", read(s.target))
end

T["checks again when its memory is missing or broken"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  for _, text in ipairs({ "", "{", "[]", "null", "7", '{"checksum":3,"checked":"x","failed":{},"message":1}' }) do
    helpers.write(s.memory, text)
    local ok, _, ran = ensure(s)
    eq({ text, true }, { text, ok })
    eq({ text, 1 }, { text, fetched(ran, "checksums_sha256.txt") })
  end
  assert(uv.fs_unlink(s.memory))
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(1, fetched(ran, s.name .. ".zip"))
  eq({ s.name .. ext }, contents(s.home))
end

T["checks again after a failure that left no message"] = function()
  local s = setup()
  s.release:put("one")
  helpers.write(s.memory, vim.json.encode({ failed = s.clock.now() }))
  eq(true, (ensure(s)))
  eq("one", read(s.target))
end

T["installs again when the file has another size"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  helpers.write(s.target, "half of it")
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  local saved = memory(s)
  saved.size = nil
  helpers.write(s.memory, vim.json.encode(saved))
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(1, fetched(ran, "checksums_sha256.txt"))
  eq(3, memory(s).size)
end

T["replaces the file when the checksum is new"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  s.release:put("two")
  s.later(5 * hour)
  eq(true, (ensure(s)))
  eq("two", read(s.target))
  eq(s.release.checksum, memory(s).checksum)
  eq({ s.name .. ext }, contents(s.home))
end

T["a failed update keeps the old file and says nothing"] = function()
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  local checksum = s.release.checksum
  local function fails()
    s.later(5 * hour)
    local ok, message = ensure(s)
    eq({ true }, { ok, message })
    eq("one", read(s.target))
    eq(checksum, memory(s).checksum)
    eq({ s.name .. ext }, contents(s.home))
  end
  s.release:put("two", ("b"):rep(64))
  fails()
  s.release:raw("not a zip")
  fails()
  s.release:put("two")
  assert(uv.fs_unlink(s.release.dir .. "/" .. s.name .. ".zip"))
  fails()
  assert(uv.fs_unlink(s.release.dir .. "/checksums_sha256.txt"))
  fails()
end

T["waits 10 minutes after a failure"] = function()
  local s = setup()
  local ok, first = ensure(s)
  eq(false, ok)
  s.release:put("one")
  s.later(590)
  local again, message, ran = ensure(s)
  eq({ false, first }, { again, message })
  eq(0, #ran)
  s.later(20)
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  -- the same with a working copy, but without the message
  assert(uv.fs_unlink(s.release.dir .. "/checksums_sha256.txt"))
  s.later(5 * hour)
  eq(true, (ensure(s)))
  ok, message, ran = ensure(s)
  eq({ true }, { ok, message })
  eq(0, #ran)
end

T["leaves it to another NeoVim that holds the lock"] = function()
  local s = setup()
  s.release:put("one")
  vim.fn.mkdir(s.lock, "p")
  local ok, message, ran, seconds = ensure(s)
  eq(false, ok)
  has(message, "another NeoVim seems to be installing the uploader")
  eq({ 0, 60 }, { #ran, seconds })
  eq({ "hackatime-nvim.lock" }, contents(s.home))
  eq(nil, uv.fs_stat(s.memory))
  -- the same session installs it once the lock is gone
  assert(uv.fs_rmdir(s.lock))
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  -- during an update by another NeoVim there is nothing to complain about
  vim.fn.mkdir(s.lock, "p")
  s.later(5 * hour)
  age(s.lock, -5 * hour)
  ok, message, ran = ensure(s)
  eq({ true }, { ok, message })
  eq(0, #ran)
end

T["installs in the same session once a lock left by nobody is old"] = function()
  local s = setup()
  s.release:put("one")
  vim.fn.mkdir(s.lock, "p")
  eq(false, (ensure(s)))
  s.later(11 * 60)
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
end

-- a computer that does not let the uploader run
local function not_runnable(s)
  s.cli.find = function() end
end

T["says so when the uploader cannot be run, and does not install it again"] = function()
  local s = setup()
  s.release:put("one")
  not_runnable(s)
  local ok, message, ran, seconds = ensure(s)
  eq(false, ok)
  has(message, "hackatime-cli was installed, but it cannot be run from ")
  eq({ 1, 605 }, { fetched(ran, s.name .. ".zip"), seconds })
  local function try(runs)
    local done, again, now = ensure(s)
    eq({ false, message, runs, 0 }, { done, again, #now, fetched(now, s.name .. ".zip") })
  end
  local function next_session()
    package.loaded["hackatime.install"] = nil
    s.install = require("hackatime.install")
    s.install.base_url = vim.uri_from_fname(s.release.dir)
  end
  next_session()
  try(0)
  -- later it looks for a newer release, but only at the list
  s.later(5 * hour)
  next_session()
  try(1)
  -- nothing in the same session, even if a virus scanner took the file away
  assert(uv.fs_unlink(s.target))
  s.later(5 * hour)
  try(0)
end

T["a file that lost its permission to run gets it back"] = function()
  if win then
    return
  end
  local s = setup()
  s.release:put("one")
  eq(true, (ensure(s)))
  assert(uv.fs_chmod(s.target, 420))
  eq(nil, s.cli.find())
  local ok, _, ran = ensure(s)
  eq({ true, 0 }, { ok, #ran })
  eq(true, s.cli.find() ~= nil)
end

-- calls stop() while the zip is being downloaded; more() runs just before it
local function stop_halfway(s, more)
  local answered, running, during = false, nil, nil
  vim.system = function(cmd, opts, on_exit)
    if not vim.endswith(cmd[#cmd], ".zip") then
      return system(cmd, opts, on_exit)
    end
    -- a program that would go on for a minute
    running = system({ vim.v.progpath, "--headless", "--clean", "-l", s.sleeper }, opts, on_exit)
    during = { s.install.downloading, contents(s.home) }
    return running
  end
  local ok, err = pcall(function()
    s.install.ensure(function() answered = true end)
    assert(vim.wait(20000, function() return running end, 5), "no download")
    eq(true, during[1])
    eq({ 2, "hackatime-nvim.lock" }, { #during[2], during[2][2] })
    if more then
      more()
    end
    s.install.stop()
    eq(false, s.install.downloading)
    assert(vim.wait(5000, function() return running:is_closing() end, 5), "the download goes on")
    -- neither the end of the download nor another call does anything now
    s.install.ensure(function() answered = true end)
    vim.wait(100, function() end)
    eq(false, answered)
  end)
  vim.system = system
  assert(ok, err)
end

T["quitting halfway leaves nothing in the way of the next NeoVim"] = function()
  local s = setup()
  s.sleeper = helpers.tmpdir() .. "/sleep.lua"
  helpers.write(s.sleeper, "vim.uv.sleep(60000)")
  s.release:put("one")
  stop_halfway(s)
  eq(nil, uv.fs_stat(s.lock))
  eq(nil, uv.fs_stat(s.memory))
  if not win then
    -- on Windows the folder can stay until the stopped program is really gone
    eq({}, contents(s.home))
  end
  package.loaded["hackatime.install"] = nil
  s.install = require("hackatime.install")
  s.install.base_url = vim.uri_from_fname(s.release.dir)
  eq(true, (ensure(s)))
  eq("one", read(s.target))
end

T["quitting halfway leaves the lock of another NeoVim alone"] = function()
  local s = setup()
  s.sleeper = helpers.tmpdir() .. "/sleep.lua"
  helpers.write(s.sleeper, "vim.uv.sleep(60000)")
  s.release:put("one")
  stop_halfway(s, function()
    assert(uv.fs_rmdir(s.lock))
    uv.sleep(20)
    assert(uv.fs_mkdir(s.lock, 448))
    assert(uv.fs_mkdir(s.home .. "/hackatime-nvim-tmp-aB3dE6", 448))
  end)
  eq("directory", uv.fs_stat(s.lock).type)
  eq("directory", uv.fs_stat(s.home .. "/hackatime-nvim-tmp-aB3dE6").type)
end

T["is downloading only while it installs"] = function()
  local s = setup()
  s.release:put("one")
  local seen = {}
  eq(false, s.install.downloading)
  eq(true, (ensure(s, function()
    seen[#seen + 1] = s.install.downloading
  end)))
  eq(false, vim.tbl_contains(seen, false))
  eq(false, s.install.downloading)
end

T["takes over a lock that is 11 minutes old"] = function()
  local s = setup()
  s.release:put("one")
  vim.fn.mkdir(s.lock, "p")
  age(s.lock, 11 * 60)
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
end

T["says so when an old lock cannot be removed"] = function()
  local s = setup()
  s.release:put("one")
  helpers.write(s.lock .. "/something", "x")
  age(s.lock, 11 * 60)
  local ok, message = ensure(s)
  eq(false, ok)
  has(message, "install")
  eq("x", read(s.lock .. "/something"))
end

T["does not remove a lock another NeoVim took over"] = function()
  local s = setup()
  s.release:put("one")
  local swapped
  eq(true, (ensure(s, function()
    if not swapped then
      swapped = true
      assert(uv.fs_rmdir(s.lock))
      uv.sleep(20)
      assert(uv.fs_mkdir(s.lock, 448))
    end
  end)))
  eq({ s.name .. ext, "hackatime-nvim.lock" }, contents(s.home))
end

T["cleans up only its own old folders"] = function()
  local s = setup()
  s.release:put("one")
  local function folder(name, seconds)
    helpers.write(s.home .. "/" .. name .. "/cli.zip", "half")
    age(s.home .. "/" .. name, seconds)
  end
  folder("hackatime-nvim-tmp-aB3dE6", 11 * 60)
  folder("hackatime-nvim-tmp-young1", 60)
  folder("hackatime-nvim-tmp-with-more", 11 * 60)
  folder("hackatime-nvim-backup", 11 * 60)
  folder("something", 11 * 60)
  helpers.write(s.home .. "/hackatime-nvim-tmp-aFile1", "mine")
  age(s.home .. "/hackatime-nvim-tmp-aFile1", 11 * 60)
  eq(true, (ensure(s)))
  local expected = {
    s.name .. ext,
    "hackatime-nvim-backup",
    "hackatime-nvim-tmp-aFile1",
    "hackatime-nvim-tmp-with-more",
    "hackatime-nvim-tmp-young1",
    "something",
  }
  table.sort(expected)
  eq(expected, contents(s.home))
end

T["replaces an uploader that is running"] = function()
  if not win then
    return
  end
  local s = setup()
  vim.fn.mkdir(s.home, "p")
  assert(uv.fs_copyfile(uv.os_getenv("SystemRoot") .. "/System32/ping.exe", s.target))
  local exited
  local process = assert(uv.spawn(s.target, { args = { "-n", "60", "127.0.0.1" }, hide = true }, function()
    exited = true
  end))
  local ok, err = pcall(function()
    s.release:put("two")
    eq(true, (ensure(s)))
    eq("two", read(s.target))
    eq(true, process:is_active())
    eq(2, #contents(s.home))
  end)
  process:kill("sigkill")
  vim.wait(5000, function()
    return exited
  end, 5)
  process:close()
  assert(ok, err)
  for name in vim.fs.dir(s.home) do
    if name ~= s.name .. ext then
      age(s.home .. "/" .. name, 11 * 60)
    end
  end
  s.later(5 * hour)
  eq(true, (ensure(s)))
  eq({ s.name .. ext }, contents(s.home))
end

T["puts the old file back when the new one cannot take its place"] = function()
  if not win then
    return
  end
  local s = setup()
  helpers.write(s.target, "one")
  s.release:put("two")
  local rename = uv.fs_rename
  uv.fs_rename = function(from, to)
    if to == s.target and read(from) == "two" then
      return nil, "EPERM", "EPERM"
    end
    return rename(from, to)
  end
  local ok = ensure(s)
  uv.fs_rename = rename
  eq(true, ok)
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
end

T["asks for a full path when WAKATIME_HOME is not one"] = function()
  local folder, before = helpers.tmpdir(), assert(uv.cwd())
  local relative = { "waka", "./waka", "../waka" }
  if win then
    vim.list_extend(relative, { "waka\\home", "C:waka" })
  end
  assert(uv.chdir(folder))
  local ok, err = pcall(function()
    for _, home in ipairs(relative) do
      uv.os_setenv("WAKATIME_HOME", home)
      local s = setup()
      s.release:put("one")
      -- twice, as at the next startup
      for _ = 1, 2 do
        local done, message, ran = ensure(s)
        eq({ home, false }, { home, done })
        has(message, "WAKATIME_HOME")
        has(message, "full path")
        eq(0, #ran)
        eq({}, contents(folder))
        eq(nil, uv.fs_stat(s.memory))
      end
    end
    -- wakatime-cli works without that folder, but nothing is downloaded there
    local other = setup()
    other.release:put("one")
    helpers.write(other.path .. "/wakatime-cli" .. ext, "")
    assert(uv.fs_chmod(other.path .. "/wakatime-cli" .. ext, 493))
    local done, message, ran = ensure(other)
    eq({ true }, { done, message })
    eq(0, #ran)
    eq({}, contents(folder))
    -- one found on the PATH does not need the folder
    local s = setup()
    helpers.write(s.path .. "/hackatime-cli" .. ext, "")
    assert(uv.fs_chmod(s.path .. "/hackatime-cli" .. ext, 493))
    eq(true, (ensure(s)))
  end)
  assert(uv.chdir(before))
  assert(ok, err)
end

-- refuses renames while refused(from, to) says so
local function with_renames(refused, fn)
  local rename = uv.fs_rename
  uv.fs_rename = function(from, to)
    if refused(from, to) then
      return nil, "EPERM: operation not permitted", "EPERM"
    end
    return rename(from, to)
  end
  local ok, err = pcall(fn)
  uv.fs_rename = rename
  assert(ok, err)
end

T["tries again while a virus scanner holds the new file"] = function()
  if not win then
    return
  end
  local s = setup()
  helpers.write(s.target, "one")
  s.release:put("two")
  local first, ticks, missing = nil, 0, false
  local timer = uv.new_timer()
  with_renames(function(from)
    if not vim.endswith(from, "/new/" .. s.name .. ext) then
      return false
    end
    if not first then
      first = uv.hrtime()
      timer:start(0, 10, function()
        ticks = ticks + 1
        missing = missing or uv.fs_stat(s.target) == nil
      end)
    end
    return uv.hrtime() - first < 4e8
  end, function()
    eq({ true }, { (ensure(s)) })
  end)
  timer:close()
  eq("two", read(s.target))
  assert(ticks > 5, "NeoVim was held up")
  eq(false, missing)
  eq({ s.name .. ext }, contents(s.home))
end

T["keeps the old uploader when it cannot be put back, and does that later"] = function()
  if not win then
    return
  end
  local s = setup()
  helpers.write(s.target, "one")
  s.release:put("two")
  with_renames(function(_, to)
    return to == s.target
  end, function()
    local ok, message = ensure(s)
    eq(false, ok)
    has(message, "install step")
  end)
  eq(nil, read(s.target))
  eq(1, #contents(s.home))
  local folder = s.home .. "/" .. contents(s.home)[1]
  eq("one", read(folder .. "/old" .. ext))
  -- still refused at the next check, which cannot download either
  assert(uv.fs_unlink(s.release.dir .. "/checksums_sha256.txt"))
  s.later(601)
  with_renames(function(_, to)
    return to == s.target
  end, function()
    eq(false, (ensure(s)))
  end)
  eq("one", read(folder .. "/old" .. ext))
  s.later(601)
  eq({ true }, { (ensure(s)) })
  eq("one", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
end

T["only uses tools from full paths on the PATH"] = function()
  local s = setup()
  local folder, good, before = helpers.tmpdir(), helpers.tmpdir(), assert(uv.cwd())
  local function program(path)
    helpers.write(path .. ext, "")
    assert(uv.fs_chmod(path .. ext, 493))
  end
  program(folder .. "/sha256sum")
  program(folder .. "/bin/sha256sum")
  program(good .. "/shasum")
  local separator = win and ";" or ":"
  assert(uv.chdir(folder))
  local ok, err = pcall(function()
    uv.os_setenv("PATH", table.concat({ ".", "", "bin", "./bin" }, separator))
    eq(nil, s.install.find_tool({ "sha256sum", "shasum" }))
    uv.os_setenv("PATH", table.concat({ ".", "bin", good }, separator))
    local path, name = s.install.find_tool({ "sha256sum", "shasum" })
    eq("shasum", name)
    eq(vim.fs.normalize(good .. "/shasum" .. ext):lower(), vim.fs.normalize(path):lower())
  end)
  assert(uv.chdir(before))
  assert(ok, err)
end

T["takes a lock that is let go at that moment"] = function()
  local s = setup()
  s.release:put("one")
  vim.fn.mkdir(s.lock, "p")
  local lstat, rmdir, removed = uv.fs_lstat, uv.fs_rmdir, 0
  local gone
  uv.fs_lstat = function(path)
    if path == s.lock and not gone then
      gone = true
      assert(rmdir(path))
    end
    return lstat(path)
  end
  uv.fs_rmdir = function(path)
    removed = removed + (path == s.lock and 1 or 0)
    return rmdir(path)
  end
  local ok, err = pcall(function()
    eq(true, (ensure(s)))
  end)
  uv.fs_lstat, uv.fs_rmdir = lstat, rmdir
  assert(ok, err)
  eq("one", read(s.target))
  -- only its own, at the end
  eq(1, removed)
  eq({ s.name .. ext }, contents(s.home))
end

local function with_mkdtemp(fn, run)
  local mkdtemp = uv.fs_mkdtemp
  uv.fs_mkdtemp = function(...)
    return fn(mkdtemp, ...)
  end
  local ok, err = pcall(run)
  uv.fs_mkdtemp = mkdtemp
  assert(ok, err)
end

-- what is kept of an unexpected error with this text
local function error_kept(s, text)
  with_mkdtemp(function()
    error(text)
  end, function()
    local ok, message = ensure(s)
    eq(false, ok)
    has(message, "hackatime-cli")
    assert(not message:find("step", 1, true) and not message:find("boom", 1, true), message)
    assert(not read(s.memory):find("boom", 1, true), "the text was saved")
    eq({}, contents(s.home))
  end)
  s.later(601)
  return s.install.last_error
end

local proxy_names = { "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY" }

local function without_proxies()
  for _, name in ipairs(proxy_names) do
    uv.os_unsetenv(name)
  end
end

T["keeps the text of an unexpected error"] = function()
  without_proxies()
  local s = setup()
  eq(nil, s.install.last_error)
  has(error_kept(s, "boom proxy.example:8080"), "boom proxy.example:8080")
  -- an ordinary failure is no unexpected error
  eq(false, (ensure(s)))
  eq(nil, s.install.last_error)
end

T["keeps only the place of an unexpected error when there is a proxy"] = function()
  without_proxies()
  local function only_place(text)
    local kept = error_kept(setup(), text)
    assert(kept:find("^test_install%.lua:%d+: "), kept)
    for _, part in ipairs({ "boom", "someone", "s3cret", "proxy.example", "8080", "/", "\\" }) do
      assert(not kept:find(part, 1, true), kept)
    end
  end
  local file = require("hackatime.config").file()
  for _, proxy in ipairs({ "http://someone:s3cret@proxy.example:8080", "http://proxy.example:8080" }) do
    helpers.write(file, "[settings]\nproxy = " .. proxy .. "\n")
    only_place("boom proxy.example:8080")
    only_place("boom user someone")
    only_place("boom " .. proxy)
  end
  assert(uv.fs_unlink(file))
  for _, name in ipairs(proxy_names) do
    uv.os_setenv(name, "http://someone:s3cret@proxy.example:8080")
    only_place("boom proxy.example:8080")
    uv.os_unsetenv(name)
  end
end

T["downloads the newest again after putting an old uploader back"] = function()
  local s = setup()
  s.release:put("two")
  local folder = s.home .. "/hackatime-nvim-tmp-aB3dE6"
  local function lose()
    assert(uv.fs_unlink(s.target))
    helpers.write(folder .. "/old" .. ext, "one")
    assert(uv.fs_chmod(folder .. "/old" .. ext, 493))
    age(folder, 11 * 60)
  end
  eq(true, (ensure(s)))
  lose()
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(1, fetched(ran, s.name .. ".zip"))
  eq("two", read(s.target))
  eq({ s.name .. ext }, contents(s.home))
  -- the same when the download only works at the check after that
  lose()
  local list = s.release.dir .. "/checksums_sha256.txt"
  assert(uv.fs_rename(list, list .. ".away"))
  eq(true, (ensure(s)))
  eq("one", read(s.target))
  assert(uv.fs_rename(list .. ".away", list))
  s.later(601)
  eq(true, (ensure(s)))
  eq("two", read(s.target))
end

T["answers and lets the lock go whatever breaks at the end"] = function()
  for _, name in ipairs({ "delete", "writefile", "stdpath", "find" }) do
    for _, works in ipairs({ true, false }) do
      local s = setup()
      s.release:put("one", not works and ("a"):rep(64) or nil)
      vim.fn.delete(s.target)
      local place, original
      with_mkdtemp(function(mkdtemp, ...)
        place = name == "find" and s.cli or vim.fn
        original = place[name]
        place[name] = function()
          error("boom")
        end
        return mkdtemp(...)
      end, function()
        local ok, answer, message = pcall(ensure, s)
        place[name] = original
        eq({ name, true }, { name, ok })
        -- without cli.find it cannot tell, so a failure is reported
        eq({ name, works, works }, { name, works, answer })
        eq(works, message == nil)
      end)
      eq(nil, uv.fs_stat(s.lock))
      for left in vim.fs.dir(s.home) do
        if left ~= s.name .. ext then
          vim.fn.delete(s.home .. "/" .. left, "rf")
        end
      end
    end
  end
end

T["leaves an uploader on the PATH alone"] = function()
  local s = setup()
  s.install.base_url = nil
  helpers.write(s.path .. "/hackatime-cli" .. ext, "")
  assert(uv.fs_chmod(s.path .. "/hackatime-cli" .. ext, 493))
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(0, #ran)
  eq(nil, uv.fs_stat(s.home))
end

T["does nothing when cli_path is set"] = function()
  local s = setup()
  s.install.base_url = nil
  s.config.apply({ cli_path = "/somewhere/cli" })
  local ok, _, ran = ensure(s)
  eq(true, ok)
  eq(0, #ran)
  eq(nil, uv.fs_stat(s.home))
end

T["never downloads wakatime-cli"] = function()
  local s = setup()
  s.release:put("one")
  s.config.apply({ cli = "wakatime" })
  local ok, message, ran = ensure(s)
  eq(false, ok)
  has(message, "by hand")
  eq(0, #ran)
  local copy = s.target:gsub("hackatime%-cli%-", "wakatime-cli-")
  helpers.write(copy, "old")
  assert(uv.fs_chmod(copy, 493))
  ok, message, ran = ensure(s)
  eq({ true }, { ok, message })
  eq(0, #ran)
end

T["prefers hackatime-cli, but gets by with wakatime-cli"] = function()
  local s = setup()
  helpers.write(s.path .. "/wakatime-cli" .. ext, "")
  assert(uv.fs_chmod(s.path .. "/wakatime-cli" .. ext, 493))
  local ok, message, ran = ensure(s)
  eq({ true }, { ok, message })
  eq(1, #ran)
  s.release:put("one")
  s.later(601)
  eq(true, (ensure(s)))
  eq("hackatime", s.cli.find().flavor)
end

T["only downloads over https"] = function()
  for _, url in ipairs({ "http://127.0.0.1:1/x", "ftp://127.0.0.1/x", "HTTP://127.0.0.1:1/x", "-K/etc/x" }) do
    local s = setup()
    s.install.base_url = url
    local ok, message, ran = ensure(s)
    eq(false, ok)
    has(message, "download")
    eq(0, #ran)
  end
end

local function joined(cmd)
  return " " .. table.concat(cmd, " ") .. " "
end

T["builds the curl command"] = function()
  local s = setup()
  local url = "https://example.invalid/a.zip"
  local cmd, opts = s.install.download_command("/usr/bin/curl", url, "a.zip", 60)
  -- "-q" only works as the first argument
  eq({ "/usr/bin/curl", "-q" }, vim.list_slice(cmd, 1, 2))
  eq(url, cmd[#cmd])
  has(joined(cmd), " --proto =https ")
  has(joined(cmd), " --proto-redir =https ")
  assert(not joined(cmd):find(" -k ", 1, true) and not joined(cmd):find("insecure", 1, true), "unsafe")
  eq(nil, opts.stdin)
  local password = [[http://me:p"a\ss@proxy:80]]
  cmd, opts = s.install.download_command("C:/Windows/System32/curl.exe", url, "a.zip", 60, password)
  has(joined(cmd), " --config - ")
  assert(not joined(cmd):find("me:", 1, true), "the proxy is in the arguments")
  eq([[proxy = "http://me:p\"a\\ss@proxy:80"]] .. "\n", opts.stdin)
end

T["builds the wget command"] = function()
  local s = setup()
  local url = "https://example.invalid/a.zip"
  local cmd, opts = s.install.download_command("/usr/bin/wget", url, "a.zip", 60)
  eq("/usr/bin/wget", cmd[1])
  eq(url, cmd[#cmd])
  has(joined(cmd), " --no-config ")
  has(joined(cmd), " --no-netrc ")
  assert(not joined(cmd):find("no-check-certificate", 1, true), "unsafe")
  eq(nil, opts.env)
  cmd, opts = s.install.download_command("/usr/bin/wget", url, "a.zip", 60, "http://me:pass@proxy:80")
  assert(not joined(cmd):find("me:", 1, true), "the proxy is in the arguments")
  eq({ https_proxy = "http://me:pass@proxy:80" }, opts.env)
end

T["downloads through the proxy and keeps its password quiet"] = function()
  local s = setup()
  helpers.write(s.config.file(), "[settings]\nproxy = http://someone:s3cret@127.0.0.1:%PORT%\nno_ssl_verify = true\n")
  local request = ""
  local server = uv.new_tcp()
  assert(server:bind("127.0.0.1", 0))
  helpers.write(s.config.file(), (read(s.config.file()):gsub("%%PORT%%", server:getsockname().port)))
  server:listen(8, function()
    local client = uv.new_tcp()
    server:accept(client)
    client:read_start(function(_, data)
      request = request .. (data or "")
      if data and request:find("\r\n\r\n", 1, true) then
        client:write("HTTP/1.1 502 No\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", function()
          client:close()
        end)
      elseif not data and not client:is_closing() then
        client:close()
      end
    end)
  end)
  s.install.base_url = "https://hackatime.invalid/files"
  local ok, message, ran = ensure(s)
  server:close()
  eq(false, ok)
  has(message, "download")
  has(request, "CONNECT hackatime.invalid:443")
  has(request, vim.base64.encode("someone:s3cret"))
  for _, text in ipairs({ message, vim.inspect(ran[1].cmd), read(s.memory) }) do
    assert(not text:find("s3cret", 1, true) and not text:find("someone", 1, true), "the proxy password leaked")
  end
  assert(not vim.inspect(ran):find("insecure", 1, true), "unsafe")
end

T["ignores a Windows login in the proxy setting"] = function()
  local s = setup()
  s.release:put("one")
  helpers.write(s.config.file(), "[settings]\nproxy = domain\\someone:s3cret\n")
  local ok, _, ran = ensure(s)
  eq(true, ok)
  assert(not vim.inspect(ran):find("s3cret", 1, true), "the login was used")
end

local child = [[
package.path = %q .. "/lua/?.lua;" .. package.path
local uv = vim.uv
local base, me, other, rounds = arg[1], arg[2], arg[3], tonumber(arg[4])
local install = require("hackatime.install")
install.base_url = arg[5]
local downloads = 0
local system = vim.system
vim.system = function(cmd, ...)
  if cmd[#cmd]:match("%%.zip$") and cmd[#cmd]:match("^file:") then
    downloads = downloads + 1
  end
  return system(cmd, ...)
end
local function mark(path)
  uv.fs_close(assert(uv.fs_open(path, "w", 420)))
end
local results = {}
for round = 1, rounds do
  local dir = base .. "/" .. round
  vim.env.WAKATIME_HOME = dir
  vim.env.XDG_STATE_HOME = dir .. "/state"
  downloads = 0
  mark(dir .. "/ready-" .. me)
  while not uv.fs_stat(dir .. "/ready-" .. other) do
    uv.sleep(0)
  end
  local answers = {}
  local function try()
    install.ensure(function(ok, message, seconds)
      if seconds == 60 then
        -- the other one is at it
        return vim.defer_fn(try, 5)
      end
      answers[#answers + 1] = { ok = ok, message = message }
    end)
  end
  try()
  vim.wait(60000, function()
    return #answers > 0
  end, 1)
  results[round] = { answers = answers, downloads = downloads }
end
local fd = assert(uv.fs_open(base .. "/result-" .. me, "w", 420))
uv.fs_write(fd, vim.json.encode(results))
uv.fs_close(fd)
os.exit(0)
]]

-- two real NeoVims start on the same folder at the same moment, a few times over
local function together(rounds, prepare)
  local s = setup()
  s.release:put("one")
  local base = helpers.tmpdir()
  local script = helpers.tmpdir() .. "/child.lua"
  helpers.write(script, child:format(root))
  for round = 1, rounds do
    vim.fn.mkdir(("%s/%d"):format(base, round), "p")
    prepare(("%s/%d/.wakatime"):format(base, round))
  end
  local running = {}
  for i, names in ipairs({ { "a", "b" }, { "b", "a" } }) do
    running[i] = system({
      vim.v.progpath, "--headless", "--clean", "-l", script,
      base, names[1], names[2], tostring(rounds), s.install.base_url,
    }, {
      timeout = 90000,
      -- NeoVim itself trips when two of them make their log folder at once
      env = { XDG_STATE_HOME = base .. "/state-" .. i },
    })
  end
  for _, process in ipairs(running) do
    local result = process:wait()
    eq({ 0, "" }, { result.code, result.stderr })
  end
  local downloads = {}
  local a = vim.json.decode(read(base .. "/result-a"))
  local b = vim.json.decode(read(base .. "/result-b"))
  for round = 1, rounds do
    local folder = ("%s/%d/.wakatime"):format(base, round)
    eq("one", read(folder .. "/" .. s.name .. ext))
    eq({ s.name .. ext }, contents(folder))
    eq({ { ok = true } }, a[round].answers)
    eq({ { ok = true } }, b[round].answers)
    downloads[round] = a[round].downloads + b[round].downloads
  end
  return downloads
end

-- A NeoVim without an uploader that runs the plugin and has one heartbeat to send.
-- Elsewhere than on Windows, the uploader it can install works.
local function session(s, before)
  local tests = root .. "/tests"
  s.release:put(("#!/bin/sh\nexec '%s' -l '%s/fake_cli.lua' \"$@\"\n"):format(vim.v.progpath, tests))
  local c = helpers.child({ setup = false })
  c.lua([[
    local base_url, before = ...
    require("hackatime.cli").override = nil
    assert(require("hackatime.config").get("api_url") == "http://127.0.0.1:9", "not a safe address")
    assert(not require("hackatime.cli").find(), "there is an uploader already")
    shown = {}
    vim.notify = function(text) shown[#shown + 1] = text end
    require("hackatime.messages").message_seconds = 0.01
    -- the age of the lock is judged by the real time
    passed = 0
    require("hackatime.clock").now = function() return vim.uv.gettimeofday() + passed end
    install = require("hackatime.install")
    install.base_url, install.lock_wait, install.failure_wait = base_url, 0.05, 0.05
    tries = 0
    local ensure = install.ensure
    install.ensure = function(...) tries = tries + 1; ensure(...) end
    loadstring(before)()
    child.setup()
  ]], s.install.base_url, before or "")
  function c.wait(code)
    assert(helpers.wait(30, function() return c.lua("return " .. code) end), "waited too long for: " .. code)
  end
  function c.installed()
    c.wait([[require("hackatime.cli").find() ~= nil]])
    local tries = c.lua("return tries")
    eq({ s.name .. ext }, vim.tbl_filter(function(name) return name:find("^hackatime") ~= nil end, contents(s.home)))
    if not win then
      c.wait([[require("hackatime.sender").last]])
      eq("a.txt", c.beats()[1].name)
    end
    -- and that was the last try
    uv.sleep(200)
    eq(tries, c.lua("return tries"))
  end
  return c
end

local held = "Hackatime: another NeoVim seems to be installing the uploader. Trying again in a minute."

T["a session installs the uploader itself once a lock is let go or old"] = function()
  for _, ending in ipairs({ "let go", "old" }) do
    local s = setup()
    vim.fn.delete(s.home, "rf")
    vim.fn.mkdir(s.lock, "p")
    local c = session(s)
    c.wait("tries > 3")
    eq({ held }, c.lua("return shown"))
    has(table.concat(c.lua([[return require("hackatime.ui").info()]]), "\n"), "another NeoVim seems to be installing")
    eq(nil, uv.fs_stat(c.log))
    if ending == "old" then
      c.lua("passed = 11 * 60")
    else
      assert(uv.fs_rmdir(s.lock))
    end
    c.installed()
    if not win then
      eq({ held }, c.lua("return shown"))
    end
    c.quit()
  end
end

T["a session installs the uploader itself once the download works"] = function()
  local s = setup()
  local list = s.release.dir .. "/checksums_sha256.txt"
  local c = session(s, ([[os.rename(%q, %q)]]):format(list, list .. ".away"))
  c.wait("tries > 3")
  eq({ "Hackatime: could not install its uploader (download). Run :HackatimeInfo for details." }, c.lua("return shown"))
  assert(uv.fs_rename(list .. ".away", list))
  c.lua("passed = 601")
  c.installed()
end

T["a session does not try again while it is blocked, or once NeoVim quits"] = function()
  local s = setup()
  vim.fn.mkdir(s.lock, "p")
  local c = session(s)
  c.wait("tries > 1")
  c.lua("vim.g.vscode = 1; blocked_at = tries")
  uv.sleep(300)
  eq(true, c.lua("return tries == blocked_at"))
  c.lua("vim.g.vscode = nil")
  c.wait("tries > blocked_at")
  local out = c.dir .. "/tries"
  c.lua([[
    local out = ...
    vim.api.nvim_create_autocmd("VimLeave", { callback = function()
      local before = tries
      vim.wait(300, function() end)
      vim.fn.writefile({ tries - before }, out)
    end })
  ]], out)
  c.quit()
  eq("0", vim.fn.readfile(out)[1])
end

T["two NeoVims at once install it once"] = function()
  eq({ 1, 1, 1 }, together(3, function() end))
end

T["two NeoVims at once take over an old lock"] = function()
  together(3, function(folder)
    vim.fn.mkdir(folder .. "/hackatime-nvim.lock", "p")
    age(folder .. "/hackatime-nvim.lock", 11 * 60)
  end)
end

return T
