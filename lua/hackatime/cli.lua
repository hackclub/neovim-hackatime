local config = require("hackatime.config")
local uv = vim.uv
local M = {
  version = "1.0.0",
  override = nil, -- a command to run instead, for tests
  check_seconds = 5,
}

local windows = vim.fn.has("win32") == 1
local extension = windows and ".exe" or ""
local server = "https://hackatime.hackclub.com/api/hackatime/v1"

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

local function absolute(path)
  if windows then
    return path:match("^%a:[/\\]") ~= nil or path:match("^[/\\][/\\]") ~= nil
  end
  return path:sub(1, 1) == "/"
end

local function runnable(path)
  -- any other path could lead to a program in the opened project
  if not absolute(path) then
    return nil
  end
  -- Windows would run .bat and .cmd files through a shell
  if windows and path:sub(-4):lower() ~= ".exe" then
    return nil
  end
  -- the quick look first: exepath is slow for files that do not exist
  if uv.fs_stat(path) then
    local exe = vim.fn.exepath(path)
    return exe ~= "" and exe or nil
  end
end

local looked = {}

-- exepath alone takes too long on Windows, and there it can also pick a
-- program from the working folder, so each folder on the PATH is tried here
local function on_path(name)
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
    local exe = on_path(kind .. "-cli")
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

-- an updated uploader is a different one
local function identity(found)
  local stat = uv.fs_stat(found.cmd[1])
  return table.concat(found.cmd, "\0") .. (stat and ("\0%d\0%d"):format(stat.mtime.sec, stat.size) or "")
end

function M.supports(found, flag)
  local help = answers[identity(found)]
  return help == nil or (help .. " "):find(vim.pesc(flag) .. "[^%w-]") ~= nil
end

-- reads the uploader's --help in the background, unless that was done before, then calls done
function M.check(found, done)
  local id = identity(found)
  if answers[id] then
    return done()
  end
  local output, chunks = uv.new_pipe(), {}
  local timer, process = uv.new_timer(), nil
  local ended, finished

  -- both the exit and the end of the output are needed: vim.system in 0.10
  -- stops reading at the exit, and half a help text looks like a clean answer
  local function finish(help)
    if finished then
      return
    end
    finished = true
    timer:close()
    output:close()
    if help and help ~= "" then
      answers[id] = help
    end
    vim.schedule(done)
  end

  process = uv.spawn(found.cmd[1], {
    args = vim.list_extend(vim.list_slice(found.cmd, 2), { "--help" }),
    stdio = { nil, output },
    hide = true,
  }, function(code, signal)
    process:close()
    if code ~= 0 or signal ~= 0 then
      finish()
    elseif ended then
      finish(table.concat(chunks))
    end
    process = nil
  end)
  if not process then
    return finish()
  end
  output:read_start(function(err, data)
    if err then
      finish()
    elseif data then
      table.insert(chunks, data)
    else
      ended = true
      if not process then
        finish(table.concat(chunks))
      end
    end
  end)
  timer:start(M.check_seconds * 1000, 0, function()
    if process then
      process:kill("sigkill")
    end
    finish()
  end)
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
    is_write = heartbeat.is_write == true,
    is_unsaved_entity = heartbeat.is_unsaved == true,
  }
end

-- the arguments, and the text for stdin when there is more than one heartbeat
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
  if first.is_write then
    table.insert(args, "--write")
  end
  if first.is_unsaved then
    table.insert(args, "--is-unsaved-entity")
  end
  if found.flavor == "wakatime" and not config.get("api_url") then
    add("--api-url", server)
  end
  if not config.options.ai_transcripts and M.supports(found, "--sync-ai-disabled") then
    table.insert(args, "--sync-ai-disabled")
  end
  if #heartbeats == 1 then
    return args, nil
  end
  table.insert(args, "--extra-heartbeats")
  return args, vim.json.encode(vim.tbl_map(extra, vim.list_slice(heartbeats, 2))) .. "\n"
end

return M
