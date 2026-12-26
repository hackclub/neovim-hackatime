local config = require("hackatime.config")
local api, uv = vim.api, vim.uv

-- what the person is told, and the reasons and settings that decide it
local M = {
  message_seconds = 8, -- how long a message stays before the next one
  reread_seconds = 1, -- how old an answer from the settings file may be
  old_plugin = 'Hackatime: not recording. Remove "wakatime/vim-wakatime" from your plugins and restart NeoVim.',
  no_key = "Hackatime: API key missing or wrong. See https://hackatime.hackclub.com/setup",
}

local log_size = 1024 * 1024

function M.seconds()
  return uv.hrtime() / 1e9
end

local settings_cache

-- the switches in the settings file
function M.settings()
  local now = M.seconds()
  if not settings_cache or now - settings_cache.time >= M.reread_seconds then
    settings_cache = {
      time = now,
      disabled = config.flag("disabled", false),
      debug = config.flag("debug", false),
      status_bar = config.flag("status_bar_enabled", true),
    }
  end
  return settings_cache
end

function M.short(path)
  return vim.fn.fnamemodify(path, ":~")
end

-- whether a program that NeoVim runs inside of has set this variable
local function inside(name)
  local value = vim.g[name]
  return value ~= nil and value ~= false and value ~= 0
end

-- why nothing is recorded, and whether the old plugin is the cause
function M.reason()
  if M.settings().disabled then
    return "disabled = true is set in " .. M.short(config.file()), false
  end
  if inside("vscode") then
    return "this is VS Code, use its Hackatime extension", false
  elseif inside("started_by_firenvim") then
    return "this is a text box in a browser", false
  end
  if vim.g.loaded_wakatime ~= nil or package.loaded.wakatime ~= nil then
    return "vim-wakatime is also installed", true
  end
end

local secret_names = {
  "WAKATIME_API_KEY",
  "https_proxy",
  "HTTPS_PROXY",
  "http_proxy",
  "HTTP_PROXY",
  "all_proxy",
  "ALL_PROXY",
}
local key_pattern = ("%x"):rep(8) .. ("%-" .. ("%x"):rep(4)):rep(3) .. "%-%x+"

-- a secret, and the parts of it that are secret on their own: a proxy can be
-- "https://user:password@host" or "domain\\user:password"
local function add_secret(list, secret)
  local address = secret:gsub("^%w+://", "")
  local login = address:match("^(.*)@") or address:find("\\", 1, true) and address or ""
  for _, part in ipairs({ secret, login, login:match(":(.*)$") or "" }) do
    if #part > 3 then
      table.insert(list, part)
    end
  end
end

-- one line of text without the API key, proxies or passwords in addresses
function M.clean(text)
  text = tostring(text):gsub("%s*[\r\n]+%s*", " ")
  local secrets = {}
  for _, name in ipairs({ "api_key", "apikey", "proxy" }) do
    add_secret(secrets, config.get(name) or "")
  end
  for _, name in ipairs(secret_names) do
    add_secret(secrets, uv.os_getenv(name) or "")
  end
  for _, secret in ipairs(secrets) do
    text = text:gsub(vim.pesc(secret), "***")
  end
  return (text:gsub("://[^/%s]*@", "://***@"):gsub(key_pattern, "***"))
end

function M.log(text)
  if not M.settings().debug then
    return
  end
  pcall(function()
    local dir = vim.fn.stdpath("log")
    vim.fn.mkdir(dir, "p")
    local path = dir .. "/hackatime.log"
    local stat = uv.fs_stat(path)
    local fd = assert(uv.fs_open(path, stat and stat.size > log_size and "w" or "a", 384))
    uv.fs_write(fd, os.date("%Y-%m-%d %H:%M:%S ") .. M.clean(text) .. "\n")
    uv.fs_close(fd)
  end)
end

-- whether there is a settings file that cannot be opened
local function cannot_open()
  local path = config.file()
  local stat = uv.fs_stat(path)
  if not stat or stat.type == "directory" then
    return stat ~= nil
  end
  local fd = uv.fs_open(path, "r", 438)
  if fd then
    uv.fs_close(fd)
  end
  return not fd
end

function M.unreadable()
  return ("Hackatime: could not read %s."):format(config.file())
end

-- what to say when there is no working key, and an id for M.once
function M.key_problem()
  -- the key may well be in there
  if cannot_open() then
    return M.unreadable(), "config"
  end
  return M.no_key, "key"
end

-- a message now would get in the way of a command being typed or a prompt
local function busy()
  return vim.fn.mode():match("^[cr]") ~= nil
end

-- The command line made taller for a message, by tab: each has its own height,
-- and a new tab copies that of the tab it is opened from.
local taller = {} -- height: the one made, before: the one to give back
local giving_back = false
local latest = 0 -- the message that decides when the space is given back

local function give_back(message)
  if message ~= latest then
    return
  end
  giving_back = true
  if busy() then
    return vim.defer_fn(function()
      give_back(message)
    end, 200)
  end
  local tab = api.nvim_get_current_tabpage()
  local mine = taller[tab]
  taller[tab] = nil
  if mine and vim.o.cmdheight == mine.height then
    vim.o.cmdheight = mine.before
  end
  for other in pairs(taller) do
    if not api.nvim_tabpage_is_valid(other) then
      taller[other] = nil
    end
  end
end

local function watch_tabs()
  local group = api.nvim_create_augroup("hackatime_room", { clear = true })
  api.nvim_create_autocmd("TabNew", {
    group = group,
    callback = function()
      local parent = api.nvim_list_tabpages()[vim.fn.tabpagenr("#")]
      taller[api.nvim_get_current_tabpage()] = taller[parent]
    end,
  })
  -- the other tabs get theirs when the person goes there
  api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      if giving_back then
        give_back(latest)
      end
    end,
  })
end

-- NeoVim's own messages ask for a key press when they do not fit
local function make_room(text)
  local source = debug.getinfo(vim.notify, "S").source
  if source ~= "?" and not source:find("^@?vim/") then
    return
  end
  local tab, now = api.nvim_get_current_tabpage(), vim.o.cmdheight
  local mine = taller[tab]
  if mine and mine.height ~= now then
    -- the person has chosen another height since
    mine, taller[tab] = nil, nil
  end
  -- the end of the last line is used for other things
  local height = math.ceil((vim.fn.strdisplaywidth(text) + 13) / vim.o.columns)
  if height > vim.o.lines / 2 or (height <= now and not mine) then
    return
  end
  height = math.max(height, now)
  watch_tabs()
  vim.o.cmdheight = height
  taller[tab] = { height = height, before = mine and mine.before or now }
  giving_back = false
  latest = latest + 1
  local this = latest
  vim.defer_fn(function()
    give_back(this)
  end, M.message_seconds * 1000)
end

local function is_ready()
  return vim.v.vim_did_enter == 1 and #api.nvim_list_uis() > 0
end

-- runs fn once NeoVim has started and has a window
function M.when_ready(fn)
  if is_ready() then
    return vim.schedule(fn)
  end
  local id
  id = api.nvim_create_autocmd({ "VimEnter", "UIEnter" }, {
    callback = function()
      if is_ready() then
        -- both events may come
        api.nvim_del_autocmd(id)
        vim.schedule(fn)
      end
    end,
  })
end

-- shows a message as soon as that disturbs nothing, then calls done after a while
function M.show(text, level, done)
  local function again()
    M.show(text, level, done)
  end
  if vim.v.vim_did_enter == 0 then
    return M.when_ready(again)
  elseif busy() then
    return vim.defer_fn(again, 200)
  end
  text = M.clean(text)
  M.log("message: " .. text)
  pcall(make_room, text)
  pcall(vim.notify, text, level)
  if done then
    vim.defer_fn(done, M.message_seconds * 1000)
  end
end

local said, queue, showing = {}, {}, false

local function show_next()
  local message = table.remove(queue, 1)
  showing = message ~= nil
  if message then
    M.show(message.text, message.level, show_next)
  end
end

-- shows a message, unless one with this id was shown before
function M.once(id, text, level)
  if said[id] then
    return
  end
  said[id] = true
  table.insert(queue, { text = text, level = level or vim.log.levels.WARN })
  if not showing then
    showing = true
    M.when_ready(show_next)
  end
end

return M
