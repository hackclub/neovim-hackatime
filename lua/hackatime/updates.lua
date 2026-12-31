local cli = require("hackatime.cli")
local clock = require("hackatime.clock")
local config = require("hackatime.config")
local install = require("hackatime.install")
local memory = require("hackatime.memory")
local messages = require("hackatime.messages")
local uv = vim.uv

local source = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p")

local M = {
  url = "https://raw.githubusercontent.com/hackclub/neovim-hackatime/main/lua/hackatime/cli.lua",
  page = "https://github.com/hackclub/neovim-hackatime#updating",
  setup = "https://hackatime.hackclub.com/setup",
  root = vim.fs.normalize(source, { expand_env = false }):gsub("/lua/hackatime/[^/]+$", ""),
}

local hour = 60 * 60
local day = 24 * hour
local file_name = "hackatime-updates.json"
local fields = { latest = "string", told = "string", next_check = "number" }

local timer, process
local stopped = false

function M.version_in(text)
  return text:match('%f[%w]version = "(%d+%.%d+%.%d+)"')
end

function M.available()
  local latest = config.options.check_updates and memory.read(file_name, fields).latest
  if latest and latest:match("^%d+%.%d+%.%d+$") and vim.version.gt(latest, cli.version) then
    return latest
  end
end

local function is_locked(plugin)
  local is_local = plugin._ and plugin._.is_local
  return plugin.pin or plugin.commit or plugin.tag or plugin.version or plugin.dev or is_local
end

local function in_lazy()
  local lazy = package.loaded["lazy.core.config"]
  local root = uv.fs_realpath(M.root)
  for _, plugin in pairs(type(lazy) == "table" and lazy.plugins or {}) do
    if root and plugin.dir and uv.fs_realpath(plugin.dir) == root then
      return plugin
    end
  end
end

function M.how()
  local plugin = in_lazy()
  if plugin and not is_locked(plugin) then
    return ("Run :Lazy update %s, then restart NeoVim."):format(plugin.name)
  end
  local name = vim.pack and M.root:match("/site/pack/core/opt/([^/]+)$")
  if name and not plugin then
    return ('Run :lua vim.pack.update({ "%s" }), confirm with :w, then restart NeoVim.'):format(name)
  end
  local site = uv.fs_realpath(vim.fn.stdpath("data") .. "/site")
  if site and site == uv.fs_realpath(M.root) then
    return "Go through " .. M.setup .. " again, then restart NeoVim."
  end
  return "See " .. M.page
end

local function tell()
  local latest = M.available()
  if not latest or memory.read(file_name, fields).told == latest then
    return
  end
  local text = ("Hackatime %s is out, you have %s. %s"):format(latest, cli.version, M.how())
  messages.once("update " .. latest, text, vim.log.levels.INFO, function()
    local saved = memory.read(file_name, fields)
    saved.told = latest
    memory.write(file_name, saved)
  end)
end

function M.check()
  if stopped or process or not config.options.check_updates or messages.reason() then
    return
  end
  tell()
  local saved, now = memory.read(file_name, fields), clock.now()
  local wait = (saved.next_check or 0) - now
  if wait > 0 and wait <= day then
    return
  end
  saved.next_check = now + hour
  if not memory.write(file_name, saved) then
    return
  end
  process = install.fetch(M.url, function(text)
    process = nil
    local latest = text and M.version_in(text)
    messages.log("newest version: " .. (latest or "could not be checked"))
    if stopped or not latest then
      return
    end
    saved = memory.read(file_name, fields)
    saved.latest, saved.next_check = latest, clock.now() + day
    memory.write(file_name, saved)
    tell()
  end)
end

function M.start()
  timer = timer or uv.new_timer()
  timer:start(0, hour * 1000, vim.schedule_wrap(M.check))
end

function M.stop()
  stopped = true
  if timer then
    timer:stop()
  end
  if process then
    pcall(process.kill, process, "sigkill")
  end
end

return M
