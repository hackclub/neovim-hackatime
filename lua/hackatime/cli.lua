local ai_logs = require("hackatime.ai_logs")
local config = require("hackatime.config")
local uv = vim.uv
local M = {
  version = "1.1.2",
  server = "https://hackatime.hackclub.com/api/hackatime/v1",
  override = nil,
  check_seconds = 5,
}

local windows = vim.fn.has("win32") == 1
local extension = windows and ".exe" or ""

function M.plugin()
  local v = vim.version()
  return ("neovim/%d.%d.%d neovim-hackatime/%s"):format(v.major, v.minor, v.patch, M.version)
end

local systems = { windows_nt = "windows" }
local machines = {
  x86_64 = "amd64",
  x64 = "amd64",
  aarch64 = "arm64",
  x86 = "386",
  i386 = "386",
  i486 = "386",
  i586 = "386",
  i686 = "386",
}

function M.platform()
  local uname = uv.os_uname()
  local os, arch = uname.sysname:lower(), uname.machine:lower()
  if vim.fn.has("android") == 1 then
    os = "android"
  end
  if arch:match("^armv[5-8]") then
    arch = "arm"
  end
  return systems[os] or os, machines[arch] or arch
end

local function runnable(path)
  if not config.absolute(path) then
    return nil
  end
  if windows and path:sub(-4):lower() ~= ".exe" then
    return nil
  end
  if uv.fs_stat(path) then
    local exe = vim.fn.exepath(path)
    return exe ~= "" and exe or nil
  end
end

local looked = {}

function M.on_path(name)
  local path = uv.os_getenv("PATH", 131072) or ""
  local last, now = looked[name], uv.hrtime()
  if last and last.path == path and now - last.time < 5e9 then
    return last.exe
  end
  local exe
  for _, dir in ipairs(vim.split(path, windows and ";" or ":", { plain = true, trimempty = true })) do
    dir = windows and dir:gsub('"', "") or dir
    exe = runnable(dir .. "/" .. name .. extension)
    if exe then
      break
    end
  end
  looked[name] = { path = path, time = now, exe = exe }
  return exe
end

function M.find()
  local flavor = config.options.cli
  if M.override then
    return { cmd = M.override, flavor = flavor, managed = false }
  end
  local own = config.options.cli_path
  own = own and runnable(vim.fs.normalize(own, { expand_env = false }))
  if own then
    local name = vim.fs.basename(vim.fs.normalize(own, { expand_env = false })):lower()
    flavor = name:find("wakatime", 1, true) and "wakatime" or name:find("hackatime", 1, true) and "hackatime" or flavor
    return { cmd = { own }, flavor = flavor, managed = false }
  end
  local os, arch = M.platform()
  for _, kind in ipairs({ flavor, flavor == "hackatime" and "wakatime" or "hackatime" }) do
    local exe = M.on_path(kind .. "-cli")
    if exe then
      return { cmd = { exe }, flavor = kind, managed = false }
    end
    exe = runnable(("%s/%s-cli-%s-%s%s"):format(config.resources(), kind, os, arch, extension))
    if exe then
      return { cmd = { exe }, flavor = kind, managed = true }
    end
  end
end

local answers = {}

local function identity(found)
  local stat = uv.fs_stat(found.cmd[1])
  return table.concat(found.cmd, "\0") .. (stat and ("\0%d\0%d"):format(stat.mtime.sec, stat.size) or "")
end

local function lists(help, flag)
  return (help .. " "):find(vim.pesc(flag) .. "[^%w-]") ~= nil
end

function M.supports(found, flag)
  local help = answers[identity(found)]
  return help == nil or lists(help, flag)
end

function M.surely_supports(found, flag)
  local help = answers[identity(found)]
  return help ~= nil and lists(help, flag)
end

function M.run(found, args, seconds, done)
  local output, chunks = uv.new_pipe(), {}
  local timer, process = uv.new_timer(), nil
  local code, ended, finished

  local function finish(result)
    if finished then
      return
    end
    finished = true
    timer:close()
    output:close()
    vim.schedule(function()
      done(result, table.concat(chunks))
    end)
  end

  process = uv.spawn(found.cmd[1], {
    args = vim.list_extend(vim.list_slice(found.cmd, 2), args),
    stdio = { nil, output },
    hide = true,
  }, function(exit_code, signal)
    process:close()
    process = nil
    code = signal ~= 0 and exit_code == 0 and 128 + signal or exit_code
    if ended or code ~= 0 then
      finish(code)
    end
  end)
  if not process then
    timer:close()
    output:close()
    return false
  end
  output:read_start(function(err, data)
    if err then
      finish(1)
    elseif data then
      table.insert(chunks, data)
    else
      ended = true
      if code then
        finish(code)
      end
    end
  end)
  timer:start(math.floor(seconds * 1000), 0, function()
    if process then
      process:kill("sigkill")
    end
    finish(124)
  end)
  return true
end

function M.check(found, done)
  local id = identity(found)
  if answers[id] then
    return done()
  end
  local started = M.run(found, { "--help" }, M.check_seconds, function(code, help)
    if code == 0 and help ~= "" then
      answers[id] = help
    end
    done()
  end)
  if not started then
    vim.schedule(done)
  end
end

function M.server_flags(found)
  if found.flavor == "wakatime" and not config.get("api_url") then
    return { "--api-url", M.server }
  end
  return {}
end

local function count(value)
  return value ~= 0 and value or nil
end

local function seconds(time)
  return ("%.3f"):format(time)
end

local function extra(heartbeat)
  return {
    entity = heartbeat.entity,
    time = seconds(heartbeat.time),
    lineno = heartbeat.lineno,
    cursorpos = heartbeat.cursorpos,
    lines = heartbeat.lines,
    alternate_language = heartbeat.language,
    alternate_project = heartbeat.alternate_project,
    category = heartbeat.category,
    human_line_changes = count(heartbeat.human_line_changes),
    ai_line_changes = count(heartbeat.ai_line_changes),
    line_additions = heartbeat.line_additions,
    line_deletions = heartbeat.line_deletions,
    is_write = heartbeat.is_write == true,
    is_unsaved_entity = heartbeat.is_unsaved == true,
  }
end

function M.args(found, heartbeats)
  local first, args = heartbeats[1], {}
  local function add(flag, value)
    if value ~= nil then
      vim.list_extend(args, { flag, tostring(value) })
    end
  end
  add("--entity", first.entity)
  add("--time", seconds(first.time))
  add("--plugin", M.plugin())
  add("--lineno", first.lineno)
  add("--cursorpos", first.cursorpos)
  add("--lines-in-file", first.lines)
  add("--alternate-language", first.language)
  add("--alternate-project", first.alternate_project)
  add("--category", first.category)
  add("--human-line-changes", count(first.human_line_changes))
  add("--ai-line-changes", count(first.ai_line_changes))
  if M.surely_supports(found, "--line-additions") then
    add("--line-additions", first.line_additions)
    add("--line-deletions", first.line_deletions)
  end
  if first.is_write then
    table.insert(args, "--write")
  end
  if first.is_unsaved then
    table.insert(args, "--is-unsaved-entity")
  end
  vim.list_extend(args, M.server_flags(found))
  if not ai_logs.ready() and M.supports(found, "--sync-ai-disabled") then
    table.insert(args, "--sync-ai-disabled")
  end
  if #heartbeats == 1 then
    return args, nil
  end
  table.insert(args, "--extra-heartbeats")
  return args, vim.json.encode(vim.tbl_map(extra, vim.list_slice(heartbeats, 2))) .. "\n"
end

return M
