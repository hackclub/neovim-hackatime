local uv = vim.uv
local M = {}

M.options = { cli = "hackatime", cli_path = nil, ai_transcripts = true }

local types = { cli = "string", cli_path = "string", ai_transcripts = "boolean" }

local clis = { hackatime = true, wakatime = true }

function M.apply(opts)
  opts = opts or {}
  assert(type(opts) == "table", "hackatime: options must be a table")
  -- first of all, so that a mistake in any option cannot leave them on
  if opts.ai_transcripts ~= nil and opts.ai_transcripts ~= true then
    M.options.ai_transcripts = false
  end
  for name, value in pairs(opts) do
    if not types[name] then
      error(("hackatime: unknown option '%s'"):format(tostring(name)), 2)
    end
    if type(value) ~= types[name] then
      error(("hackatime: option '%s' must be a %s"):format(name, types[name]), 2)
    end
    if name == "cli" and not clis[value] then
      error("hackatime: option 'cli' must be 'hackatime' or 'wakatime'", 2)
    end
  end
  for name, value in pairs(opts) do
    M.options[name] = value
  end
end

local function env(name)
  -- os.getenv misses changes made while NeoVim runs (Windows, 0.10)
  local value = uv.os_getenv(name)
  if value ~= "" then
    return value
  end
end

-- WAKATIME_HOME with "~" expanded; "~name" is not supported by the uploader
local function waka_home()
  local path = env("WAKATIME_HOME")
  if not path or path:sub(1, 1) ~= "~" then
    return path
  end
  if path == "~" or path:match("^~[/\\]") then
    -- HOME first, on Windows too, as the uploader does here
    return ((env("HOME") or uv.os_homedir()) .. path:sub(2):gsub("[/\\]+$", ""))
  end
end

function M.home()
  return waka_home() or uv.os_homedir()
end

function M.resources()
  return M.home() .. "/.wakatime"
end

-- where the uploader keeps its own values
function M.internal_file()
  return (waka_home() or M.resources()) .. "/wakatime-internal.cfg"
end

function M.absolute(path)
  if vim.fn.has("win32") == 1 then
    return path:match("^%a:[/\\]") ~= nil or path:match("^[/\\][/\\]") ~= nil
  end
  return path:sub(1, 1) == "/"
end

-- the same order the uploader uses, so both read one file
function M.file()
  local own = M.home() .. "/.wakatime.cfg"
  if waka_home() then
    return own
  end
  local _, _, code = uv.fs_stat(own)
  if code ~= "ENOENT" then
    return own
  end
  local xdg = env("XDG_CONFIG_HOME")
  if not (xdg and M.absolute(xdg)) then
    xdg = M.home() .. "/.config"
  end
  local other = xdg .. "/wakatime/wakatime.cfg"
  return uv.fs_stat(other) and other or own
end

-- Reads a value as the uploader does. Between backticks or triple quotes it is
-- taken as written; otherwise "#" or ";" starts a comment, even in quotes or a
-- URL. Quotes around the result are dropped. Multi-line values are not read.
local function clean(value)
  value = vim.trim(value)
  local quote = value:sub(1, 1) == "`" and "`" or #value > 3 and value:sub(1, 3) == '"""' and '"""'
  if quote then
    -- up to the last closing mark; nothing if there is none
    value = value:sub(#quote + 1):match("^(.*)" .. quote) or ""
  else
    value = vim.trim((value:gsub("[#;].*", "")))
  end
  return (value:gsub("^[\"']+", ""):gsub("[\"']+$", ""))
end

local function parse(text)
  local settings, section = {}, nil
  for line in text:gsub("^\239\187\191", ""):gmatch("[^\n]+") do
    line = vim.trim(line)
    local name = line:match("^%[(.-)%]$")
    if name then
      section = vim.trim(name):lower()
    elseif section == "settings" and not line:match("^[;#]") then
      local key, value = line:match("^([^=]+)=(.*)$")
      if key then
        settings[vim.trim(key):lower()] = clean(value)
      end
    end
  end
  return settings
end

-- the text, or nil and the reason when the file cannot be opened
local function read(path)
  local fd, _, code = uv.fs_open(path, "r", 438)
  if not fd then
    return nil, code
  end
  local stat = uv.fs_fstat(fd)
  local text = stat and stat.type == "file" and uv.fs_read(fd, stat.size, 0) or nil
  uv.fs_close(fd)
  return text
end

local cache = { settings = {} }

local function settings()
  local path = M.file()
  local stat = uv.fs_stat(path)
  local stamp = stat and table.concat({ path, stat.mtime.sec, stat.mtime.nsec, stat.size }, "\0")
  if stamp ~= cache.stamp then
    local text = stat and read(path)
    -- a failed read is tried again next time
    cache = { stamp = text and stamp, settings = parse(text or "") }
  end
  return cache.settings
end

function M.get(key)
  local value = settings()[key:lower()]
  if value ~= "" then
    return value
  end
end

-- Finds a value in the uploader's own file only if the uploader finds it too.
-- A value can go on below: after a "\", inside """ or `, or in an indented line.
-- Lines that are hard to judge, and names in other letter cases, make the answer nil.
local function lookup(text, wanted)
  if text:find("%z") or text:find("\\[%s\128-\255]*[\128-\255]%s*\n") then
    return nil
  end
  local section, found
  local mark -- the closing mark still to come
  local joined, value_above = false, false
  for line in (text:gsub("^\239\187\191", "") .. "\n"):gmatch("([^\n]*)\n") do
    local rest, indented = vim.trim(line), line:find("^%s") ~= nil
    local name, value = rest:match("^([^=:]+)[=:]%s*(.*)$")
    if mark then
      local after = rest:match("^.*" .. mark .. "(.*)$")
      mark = (not after or after:sub(-1) == "\\") and mark or nil
    elseif joined then
      joined = rest:sub(-1) == "\\"
    elseif rest == "" or rest:find("^[#;]") then
      value_above = value_above and indented
    elseif value_above and indented or rest:find("^[^!-~]") or rest:find('^["`]') then
      return nil
    elseif rest:sub(1, 1) == "[" then
      section, value_above = rest:match("^%[(.*)%]"), false
      if not section then
        return nil
      end
    else
      value_above = name ~= nil
      if name then
        if value:find("^[\128-\255]") then
          return nil
        end
        mark = value:match('^"""') or value:match("^`")
        joined = not mark and value:sub(-1) == "\\"
        if mark and value:find(mark, #mark + 1, true) then
          mark = nil
        end
        value = (mark or joined) and "" or clean(value)
        -- "%(name)s" stands for another value, which may be empty
        value = value:find("%w") and not value:find("%(", 1, true) and value or ""
        if section == "internal" and vim.trim(name) == wanted then
          found = value
        end
      end
    end
  end
  return found ~= "" and found or nil
end

-- a value from the uploader's own file, and whether that file could not be read
function M.internal(key)
  local text, code = read(M.internal_file())
  return lookup(text or "", key), not text and code ~= "ENOENT"
end

local booleans = { ["true"] = true, t = true, ["1"] = true, ["false"] = false, f = false, ["0"] = false }

function M.flag(key, default)
  local value = booleans[(M.get(key) or ""):lower()]
  if value == nil then
    return default
  end
  return value
end

function M.has_key()
  local key = M.get("api_key") or M.get("apikey") or M.get("api_key_vault_cmd")
  return (key or env("WAKATIME_API_KEY")) ~= nil
end

return M
