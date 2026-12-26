local cli = require("hackatime.cli")
local clock = require("hackatime.clock")
local config = require("hackatime.config")
local uv = vim.uv

local M = {
  base_url = "https://github.com/hackclub/hackatime-cli/releases/latest/download",
  last_error = nil, -- the text of the last unexpected error, for help requests
  downloading = false, -- whether this NeoVim is installing or updating right now
  -- how many seconds to wait before another try, if there is no uploader:
  lock_wait = 60, -- while another NeoVim seems to be installing it
  failure_wait = 10 * 60 + 5, -- after a failure, a little longer than retry_seconds
}

local windows = vim.fn.has("win32") == 1
local extension = windows and ".exe" or ""
-- where Windows keeps its own curl, tar and certutil
local system_folder = windows and (uv.os_getenv("SystemRoot") or "C:\\Windows") .. "\\System32"
local old_name = "old" .. extension
local list_name = "checksums_sha256.txt"
local check_seconds = 4 * 60 * 60
local retry_seconds = 10 * 60
-- longer than all the time limits below together
local stale_seconds = 10 * 60

-- Ends the update. The person may see the detail, so it must not hold what a
-- program printed: that can include the proxy's password.
local function fail(step, detail)
  error({ message = ("Could not install hackatime-cli, the %s step failed: %s."):format(step, detail) }, 0)
end

-- Runs work as a coroutine. It yields a command and its options, and gets the
-- result back once the program has ended, so NeoVim never waits. It can also
-- yield a number of milliseconds to pause. Gives back a function that stops it
-- where it is; done is not called then.
local function start(work, done)
  local thread = coroutine.create(work)
  local process, cancelled
  local function continue(result)
    process = nil
    if cancelled then
      return
    end
    local ok, value, opts = coroutine.resume(thread, result)
    if coroutine.status(thread) == "dead" then
      return done(ok, value)
    end
    if type(value) == "number" then
      return vim.defer_fn(continue, value)
    end
    local started
    started, process = pcall(vim.system, value, opts, vim.schedule_wrap(continue))
    if not started then
      vim.schedule(function()
        continue({})
      end)
    end
  end
  continue()
  return function()
    cancelled = true
    if process then
      pcall(process.kill, process, "sigkill")
    end
  end
end

-- gives back what the program printed, or nil and why there is nothing
local function run(cmd, opts)
  opts.stderr = false
  opts.timeout = opts.timeout or 60000
  local result = coroutine.yield(cmd, opts)
  if result.code == 0 and result.signal == 0 then
    return result.stdout or ""
  end
  local name = vim.fs.basename(cmd[1])
  if not result.code then
    return nil, name .. " could not be started"
  end
  if result.code == 124 or result.signal ~= 0 then
    return nil, name .. " took too long or was stopped"
  end
  return nil, ("%s ended with code %d"):format(name, result.code)
end

-- the first of these programs that is in the folder, or without one on the
-- PATH: its full path and its name
function M.find_tool(names, folder)
  for _, name in ipairs(names) do
    local path
    if folder then
      path = folder .. "\\" .. name .. ".exe"
      path = uv.fs_stat(path) and path
    else
      path = cli.on_path(name)
    end
    if path then
      return path, name
    end
  end
end

local function tool(names)
  return M.find_tool(names, system_folder)
end

-- the proxy may hold a password, so it stays out of the arguments
function M.download_command(program, url, file, seconds, proxy)
  local opts = { timeout = (seconds + 5) * 1000 }
  if vim.fs.basename(program):find("wget", 1, true) then
    opts.env = proxy and { https_proxy = proxy }
    return {
      program,
      "--no-config",
      "--no-netrc",
      "--quiet",
      "--tries=2",
      "--timeout=20",
      "--output-document=" .. file,
      url,
    }, opts
  end
  local protocol = url:match("^file://") and "=file" or "=https"
  -- "-q" first: a personal .curlrc could turn certificate checks off
  local cmd = { program, "-q", "--silent", "--fail", "--location" }
  vim.list_extend(cmd, { "--proto", protocol, "--proto-redir", protocol })
  vim.list_extend(cmd, { "--connect-timeout", "20", "--max-time", tostring(seconds) })
  if proxy then
    opts.stdin = ('proxy = "%s"\n'):format((proxy:gsub('[\\"]', "\\%0")))
    vim.list_extend(cmd, { "--config", "-" })
  end
  return vim.list_extend(cmd, { "--output", file, url }), opts
end

local function download(name, dir, seconds)
  local base = M.base_url
  if not base:match("^https://") and not base:match("^file://") then
    fail("download", "the address is not https")
  end
  local program = tool(windows and { "curl" } or { "curl", "wget" })
  if not program then
    fail("download", windows and "Windows' own curl.exe is missing" or "it needs curl or wget")
  end
  local proxy = config.get("proxy")
  -- "domain\user:password" is a Windows login, not an address
  if proxy and proxy:find("\\", 1, true) and not proxy:find("://", 1, true) then
    proxy = nil
  end
  local cmd, opts = M.download_command(program, base .. "/" .. name, name, seconds, proxy)
  opts.cwd = dir
  local ok, problem = run(cmd, opts)
  if not ok then
    fail("download", problem)
  end
end

local function listed_checksum(path, name)
  local ok, lines = pcall(vim.fn.readfile, path, "", 1000)
  for _, line in ipairs(ok and lines or {}) do
    local checksum, file = line:match("^(%x+)%s+(%S+)%s*$")
    if checksum and #checksum == 64 and file == name then
      return checksum:lower()
    end
  end
  fail("checksum", "the release does not list " .. name)
end

local function file_checksum(name, dir)
  local program, kind = tool(windows and { "certutil" } or { "sha256sum", "shasum" })
  if not program then
    fail("checksum", windows and "certutil.exe is missing" or "it needs sha256sum or shasum")
  end
  local cmd = ({
    certutil = { program, "-hashfile", name, "SHA256" },
    sha256sum = { program, name },
    shasum = { program, "-a", "256", name },
  })[kind]
  local text, problem = run(cmd, { cwd = dir })
  if not text then
    fail("checksum", problem)
  end
  for line in text:gmatch("[^\r\n]+") do
    -- certutil puts it on a line of its own, on old Windows with spaces in it
    local checksum = windows and line:gsub("%s", "") or line:match("^%x+")
    if checksum and checksum:match("^%x+$") and #checksum == 64 then
      return checksum:lower()
    end
  end
  fail("checksum", kind .. " gave no checksum")
end

-- the names in "tar -tf" or "unzip -l" output
local function names_in(text, kind)
  local names, inside = {}, kind ~= "unzip"
  for line in text:gmatch("[^\r\n]+") do
    if kind == "unzip" and line:match("^%s*%-%-%-") then
      -- unzip prints the files between two rows of dashes
      inside = not inside
    elseif inside then
      -- its lines are: size, date, time, name
      names[#names + 1] = kind == "unzip" and line:match("^%s*%d+%s+%S+%s+%S+%s+(.*)$") or line
    end
  end
  return names
end

-- unpacks the one file the zip should hold; gives back its path
local function unpack_file(zip, name, dir)
  local program, kind = tool(windows and { "tar" } or { "unzip", "bsdtar" })
  if not program then
    fail("unpack", windows and "Windows' own tar.exe is missing" or "it needs unzip or bsdtar")
  end
  local list, problem = run({ program, kind == "unzip" and "-l" or "-tf", zip }, { cwd = dir })
  if not list then
    fail("unpack", problem)
  end
  if not vim.deep_equal(names_in(list, kind), { name }) then
    fail("unpack", "the zip does not hold just " .. name)
  end
  local folder = dir .. "/new"
  assert(uv.fs_mkdir(folder, 448))
  local cmd = kind == "unzip" and { program, "-q", "../" .. zip, name } or { program, "-xf", "../" .. zip, name }
  local ok
  ok, problem = run(cmd, { cwd = folder })
  if not ok then
    fail("unpack", problem)
  end
  local path = folder .. "/" .. name
  local stat = uv.fs_lstat(path)
  if not stat or stat.type ~= "file" or stat.size == 0 then
    fail("unpack", name .. " is not a proper file")
  end
  return path, stat.size
end

-- Puts back an old uploader that was moved to this folder, if there is none
-- now. Gives back whether the folder can be deleted.
local function put_back(dir, target)
  local old = dir .. "/" .. old_name
  if uv.fs_lstat(old) and not uv.fs_lstat(target) then
    return uv.fs_rename(old, target) == true
  end
  return true
end

-- Tries for about 2 seconds on Windows, where a virus scanner can hold a new
-- program for a moment.
local function patiently(try)
  for _ = 1, windows and 20 or 1 do
    if try() then
      return true
    end
    coroutine.yield(100)
  end
  return false
end

local function put_in_place(new, target, dir)
  if not windows and not uv.fs_chmod(new, 493) then
    fail("install", "the new file cannot be made runnable")
  end
  local placed = patiently(function()
    if uv.fs_rename(new, target) then
      return true
    end
    -- Windows does not replace a running program, but it can be moved away. The
    -- folder it goes to is deleted at a later check, once it has ended.
    local stat = uv.fs_lstat(target)
    if windows and stat and stat.type == "file" and uv.fs_rename(target, dir .. "/" .. old_name) then
      if uv.fs_rename(new, target) then
        return true
      end
      put_back(dir, target)
    end
  end)
  if not placed then
    patiently(function()
      return put_back(dir, target)
    end)
    fail("install", "the new file cannot be put in " .. vim.fs.dirname(target))
  end
end

local function within(time, seconds)
  local passed = clock.now() - time
  -- negative when the clock was moved back
  return passed >= 0 and passed < seconds
end

-- the clock of a network drive may run a little ahead
local function stale(stat)
  return math.abs(clock.now() - stat.mtime.sec) > stale_seconds
end

-- mkdir complains when another NeoVim makes the same folder at that moment
local function have_folder(path)
  pcall(vim.fn.mkdir, path, "p")
  local stat = uv.fs_stat(path)
  return stat ~= nil and stat.type == "directory"
end

local function memory_file()
  return vim.fn.stdpath("state") .. "/hackatime.json"
end

local fields = { checksum = "string", size = "number", checked = "number", failed = "number", message = "string" }

-- checksum: of the installed zip; size: of the program in it; checked: when
-- that was last the newest one; failed, message: about the last try, if it
-- went wrong
local function recall()
  local ok, saved = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(memory_file()), "\n"))
  end)
  local memory = {}
  for name, kind in pairs(ok and type(saved) == "table" and fields or {}) do
    memory[name] = type(saved[name]) == kind and saved[name] or nil
  end
  return memory
end

local function remember(memory)
  pcall(function()
    have_folder(vim.fn.stdpath("state"))
    vim.fn.writefile({ vim.json.encode(memory) }, memory_file())
  end)
end

-- whether the file that was installed last is still there, also if it cannot be
-- run: installing the same one again would not help
local function installed(memory, target)
  local stat = uv.fs_stat(target)
  return stat ~= nil and stat.type == "file" and stat.size == memory.size
end

-- whether it is too early to check, and the last problem if there was one
local function too_early(memory, target)
  if memory.failed and memory.message and within(memory.failed, retry_seconds) then
    return true, memory.message
  end
  return memory.checked ~= nil and within(memory.checked, check_seconds) and installed(memory, target)
end

local function same_folder(a, b)
  return a and b and a.ino == b.ino and a.mtime.sec == b.mtime.sec and a.mtime.nsec == b.mtime.nsec
end

local function make_folder(path)
  local ok, _, code
  for _ = 1, 20 do
    ok, _, code = uv.fs_mkdir(path, 448)
    if not windows or ok or code == "EEXIST" then
      break
    end
    -- Windows refuses for a moment after another NeoVim deleted this folder
    coroutine.yield(50)
  end
  return ok, code
end

-- the lock is an empty folder; gives back nothing if another NeoVim has it
local function take_lock(path)
  local ok, code = make_folder(path)
  if code == "EEXIST" then
    local stat = uv.fs_lstat(path)
    if stat and not stale(stat) then
      return nil
    end
    local problem
    -- nothing there means it was let go just now
    if stat then
      problem = select(3, uv.fs_rmdir(path))
    end
    ok, code = make_folder(path)
    stat = not ok and uv.fs_lstat(path)
    if stat and stale(stat) then
      fail("install", ("an old lock is in the way (%s), delete %s"):format(problem or code, path))
    end
  end
  if ok then
    return uv.fs_lstat(path)
  elseif code ~= "EEXIST" then
    fail("install", "no folder can be made in " .. vim.fs.dirname(path))
  end
end

local function drop_lock(path, lock)
  -- another NeoVim may have taken it over, for example while this PC slept
  if same_folder(lock, uv.fs_lstat(path)) then
    uv.fs_rmdir(path)
  end
end

-- Deletes folders left by a NeoVim that quit halfway, or that held a running
-- uploader. Gives back whether an old uploader was put back from one.
local function clean_up(home, target)
  local missing = not uv.fs_lstat(target)
  for name, kind in vim.fs.dir(home) do
    if kind == "directory" and name:match("^hackatime%-nvim%-tmp%-%w%w%w%w%w%w$") then
      local path = home .. "/" .. name
      local stat = uv.fs_lstat(path)
      if put_back(path, target) and stat and stale(stat) then
        vim.fn.delete(path, "rf")
      end
    end
  end
  return missing and uv.fs_lstat(target) ~= nil
end

-- installs the newest release unless that is already there, and gives back what
-- to remember about it
local function update(name, target, dir, memory)
  local zip = name .. ".zip"
  download(list_name, dir, 45)
  local wanted = listed_checksum(dir .. "/" .. list_name, zip)
  if wanted == memory.checksum and installed(memory, target) then
    return { checksum = wanted, size = memory.size, checked = clock.now() }
  end
  download(zip, dir, 300)
  if file_checksum(zip, dir) ~= wanted then
    fail("checksum", "the download is not the file the release lists")
  end
  local new, size = unpack_file(zip, name .. extension, dir)
  put_in_place(new, target, dir)
  return { checksum = wanted, size = size, checked = clock.now() }
end

local proxy_names = { "https_proxy", "HTTPS_PROXY", "all_proxy", "ALL_PROXY" }

local function has_proxy()
  if config.get("proxy") then
    return true
  end
  for _, name in ipairs(proxy_names) do
    if (uv.os_getenv(name) or "") ~= "" then
      return true
    end
  end
  return false
end

-- the text of an error, or only its place when it could name the proxy
local function safe_text(problem)
  local text = tostring(problem)
  if not has_proxy() then
    return text
  end
  local place = text:match("^.-([%w_-]+%.lua:%d+):")
  return (place and place .. ": " or "") .. "the rest is not shown because a proxy is set"
end

local unusable = false -- whether an uploader was installed that cannot be run
local stopped = false -- whether NeoVim is quitting
local abandon -- while installing: stops that and tidies up

local function check(callback)
  local home = config.resources()
  if not config.absolute(home) then
    if cli.find() then
      return callback(true)
    end
    local example = windows and "C:\\Users\\me" or "/home/me"
    local message = "Could not install hackatime-cli: WAKATIME_HOME has to be a full path, like %s."
    return callback(false, message:format(example), M.failure_wait)
  end
  local lock_path = home .. "/hackatime-nvim.lock"
  local name = ("hackatime-cli-%s-%s"):format(cli.platform())
  local target = home .. "/" .. name .. extension
  local lock, dir, memory, held, cancel
  M.last_error = nil

  -- each part on its own, so the lock goes in any case
  local function tidy_up()
    M.downloading = false
    abandon = nil
    if dir then
      pcall(function()
        if put_back(dir, target) then
          vim.fn.delete(dir, "rf")
        end
      end)
    end
    if lock then
      pcall(drop_lock, lock_path, lock)
    end
  end

  abandon = function()
    if cancel then
      cancel()
    end
    tidy_up()
  end

  cancel = start(function()
    memory = recall()
    if not cli.find() then
      if installed(memory, target) then
        -- it may only have lost its permission to run
        uv.fs_chmod(target, 493)
      end
      if unusable and not cli.find() then
        return
      end
    end
    local early, problem = too_early(memory, target)
    if early then
      return problem
    end
    if not have_folder(home) then
      fail("install", "the folder cannot be made: " .. home)
    end
    lock = take_lock(lock_path)
    if not lock then
      held = true
      return
    end
    M.downloading = true
    -- another NeoVim may have finished just now
    memory = recall()
    early, problem = too_early(memory, target)
    if early then
      return problem
    end
    if clean_up(home, target) then
      -- it may be older than the one remembered
      memory = {}
      remember(memory)
    end
    dir = uv.fs_mkdtemp(home .. "/hackatime-nvim-tmp-XXXXXX")
    if not dir then
      fail("install", "no folder can be made in " .. home)
    end
    remember(update(name, target, dir, memory))
  end, function(ok, problem)
    if not ok and type(problem) == "table" then
      problem = problem.message
    elseif not ok then
      local clean, text = pcall(safe_text, problem)
      M.last_error = clean and text or "An error that cannot be shown"
      problem = "Could not install hackatime-cli, something unexpected went wrong."
    end
    if not ok and lock then
      pcall(function()
        memory.failed, memory.message = clock.now(), problem
        remember(memory)
      end)
    end
    tidy_up()
    -- any uploader that is there still works
    local looked, found = pcall(cli.find)
    if looked and not found and held then
      problem = "another NeoVim seems to be installing the uploader. Trying again in a minute."
    elseif looked and not found and not problem then
      unusable = true
      problem = "hackatime-cli was installed, but it cannot be run from " .. vim.fn.fnamemodify(home, ":~") .. "."
    end
    if problem and not (looked and found) then
      callback(false, problem, held and M.lock_wait or M.failure_wait)
    else
      callback(true)
    end
  end)
end

-- Installs or updates the uploader in the background. Calls callback(true) when
-- there is nothing to complain about, else callback(false, message, seconds):
-- another try can help after that many seconds.
function M.ensure(callback)
  vim.schedule(function()
    if stopped then
      return
    end
    if config.options.cli_path then
      return callback(true)
    end
    local found = cli.find()
    if config.options.cli == "wakatime" then
      if found then
        return callback(true)
      end
      local message = "wakatime-cli was not found. It is not downloaded for you, please install it by hand."
      return callback(false, message, M.failure_wait)
    end
    if found and not found.managed and found.flavor == "hackatime" then
      return callback(true)
    end
    check(callback)
  end)
end

-- for when NeoVim quits, so that the next one does not find a lock nobody holds
function M.stop()
  stopped = true
  if abandon then
    abandon()
  end
end

return M
