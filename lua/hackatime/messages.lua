local config = require("hackatime.config")
local api, uv = vim.api, vim.uv

local M = {
  message_seconds = 8,
  reread_seconds = 1,
  old_plugin = 'Hackatime: not recording. Remove "wakatime/vim-wakatime" from your plugins and restart NeoVim.',
  no_key = "Hackatime: API key missing or wrong. See https://hackatime.hackclub.com/setup",
}

local log_size = 1024 * 1024

function M.seconds()
  return uv.hrtime() / 1e9
end

local settings_cache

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

local function inside(name)
  local value = vim.g[name]
  return value ~= nil and value ~= false and value ~= 0
end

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

local function add_secret(list, secret)
  local address = secret:gsub("^%w+://", "")
  local login = address:match("^(.*)@") or address:find("\\", 1, true) and address or ""
  for _, part in ipairs({ secret, login, login:match(":(.*)$") or "" }) do
    if #part > 3 then
      table.insert(list, part)
    end
  end
end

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

function M.key_problem()
  if cannot_open() then
    return M.unreadable(), "config"
  end
  return M.no_key, "key"
end

local function busy()
  return vim.fn.mode():match("^[cr]") ~= nil
end

local taller = {}
local giving_back = false
local latest = 0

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
  api.nvim_create_autocmd("TabEnter", {
    group = group,
    callback = function()
      if giving_back then
        give_back(latest)
      end
    end,
  })
end

local function has_popups()
  if type(vim.notify) ~= "function" then
    return true
  end
  local source = debug.getinfo(vim.notify, "S").source
  return source ~= "?" and not source:find("^@?vim/")
end

local function fold(text)
  local width = math.max(38, math.floor(vim.o.columns * 0.4) - 2)
  local lines = { "" }
  for word in text:gmatch("%S+") do
    local longer = lines[#lines] == "" and word or lines[#lines] .. " " .. word
    if lines[#lines] == "" or vim.fn.strdisplaywidth(longer) <= width then
      lines[#lines] = longer
    else
      table.insert(lines, word)
    end
  end
  return table.concat(lines, "\n")
end

local function make_room(text)
  local tab, now = api.nvim_get_current_tabpage(), vim.o.cmdheight
  local mine = taller[tab]
  if mine and mine.height ~= now then
    mine, taller[tab] = nil, nil
  end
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

function M.when_ready(fn)
  if is_ready() then
    return vim.schedule(fn)
  end
  local id
  id = api.nvim_create_autocmd({ "VimEnter", "UIEnter" }, {
    callback = function()
      if is_ready() then
        api.nvim_del_autocmd(id)
        vim.schedule(fn)
      end
    end,
  })
end

function M.show(text, level, done, shown)
  local function again()
    M.show(text, level, done, shown)
  end
  if vim.v.vim_did_enter == 0 then
    return M.when_ready(again)
  elseif busy() then
    return vim.defer_fn(again, 200)
  end
  text = M.clean(text)
  M.log("message: " .. text)
  local popups = has_popups()
  if not popups then
    pcall(make_room, text)
  end
  local options = { title = "Hackatime", timeout = M.message_seconds * 1000 }
  pcall(vim.notify, popups and fold(text) or text, level, options)
  if shown then
    shown()
  end
  if done then
    vim.defer_fn(done, M.message_seconds * 1000)
  end
end

local said, queue, showing = {}, {}, false

local function show_next()
  local message = table.remove(queue, 1)
  showing = message ~= nil
  if message then
    M.show(message.text, message.level, show_next, message.shown)
  end
end

function M.once(id, text, level, shown)
  if said[id] then
    return
  end
  said[id] = true
  table.insert(queue, { text = text, level = level or vim.log.levels.WARN, shown = shown })
  if not showing then
    showing = true
    M.when_ready(show_next)
  end
end

return M
