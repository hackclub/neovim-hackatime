local config = require("hackatime.config")
local api, uv = vim.api, vim.uv
local M = {}

local windows = vim.fn.has("win32") == 1
local new_utfindex = vim.fn.has("nvim-0.11") == 1

local function absolute(name)
  if config.absolute(name) then
    return name
  end
  if windows and name:match("^[/\\]") then
    name = (vim.fn.getcwd():match("^%a:") or "") .. name
  else
    name = vim.fn.fnamemodify(name, ":p")
  end
  return config.absolute(name) and name or nil
end

local function has_scheme(name)
  return ("/" .. name):match("[/\\][%w_][%w_+.-]+:[/\\][/\\]") ~= nil
end

local seen = {}

local function full_path(bufnr)
  local name = api.nvim_buf_get_name(bufnr)
  if name == "" or has_scheme(name) then
    return nil
  end
  local id = bufnr == 0 and api.nvim_get_current_buf() or bufnr
  local key = windows and name:gsub("\\", "/") or name
  local known = seen[id]
  if not known or known.key ~= key then
    known = { key = key, path = absolute(name) }
    seen[id] = known
  end
  return known.path
end

local function locate(bufnr)
  if not api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local kind = vim.bo[bufnr].buftype
  if kind ~= "" and kind ~= "acwrite" then
    return nil
  end
  local path = full_path(bufnr)
  if not path or path:match(windows and "[/\\]$" or "/$") then
    return nil
  end
  local stat, _, code = uv.fs_stat(path)
  if stat and stat.type == "directory" then
    return nil
  end
  if kind == "acwrite" and not stat then
    return nil
  end
  return path, stat ~= nil or (code ~= "ENOENT" and code ~= "ENOTDIR")
end

function M.path(bufnr)
  return (locate(bufnr))
end

function M.forget(bufnr)
  seen[bufnr == 0 and api.nvim_get_current_buf() or bufnr] = nil
end

local line_modes = { V = true, S = true }
local other_selections = { v = true, s = true, ["\22"] = true, ["\19"] = true }

local function position()
  local cursor = api.nvim_win_get_cursor(0)
  local line, col = cursor[1], cursor[2]
  local mode = vim.fn.mode()
  if line_modes[mode] then
    return math.min(line, vim.fn.line("v")), 0
  end
  if other_selections[mode] then
    local other = vim.fn.getpos("v")
    if other[2] < line or (other[2] == line and other[3] - 1 < col) then
      return other[2], other[3] - 1
    end
  end
  return line, col
end

local function utf16_length(text)
  if new_utfindex then
    return vim.str_utfindex(text, "utf-16", #text, false)
  end
  local _, length = vim.str_utfindex(text, #text)
  return length
end

local function cursorpos(line, col)
  return utf16_length(api.nvim_buf_get_text(0, line - 1, 0, line - 1, col, {})[1]) + 1
end

local function tidy(path)
  return (vim.fs.normalize(path, { expand_env = false }):gsub("/+$", ""))
end

local function comparable(path)
  path = tidy(path)
  return windows and vim.fn.tolower(path) or path
end

local function common_names(home)
  local tops = { "" }
  local entries = uv.fs_scandir(home)
  local name = entries and uv.fs_scandir_next(entries)
  while name do
    local plain = windows and name:lower() or name
    if vim.startswith(plain .. " ", windows and "onedrive " or "OneDrive ") then
      tops[#tops + 1] = "/" .. name
    end
    name = uv.fs_scandir_next(entries)
  end
  local names = {}
  for _, top in ipairs(tops) do
    vim.list_extend(names, { top, top .. "/Desktop", top .. "/Documents", top .. "/Downloads" })
  end
  return names
end

local function find_common_folders(home)
  local folders = {}
  local real_home = uv.fs_realpath(home) or home
  for _, name in ipairs(common_names(home)) do
    for _, path in ipairs({ home .. name, real_home .. name, uv.fs_realpath(home .. name) }) do
      folders[comparable(path)] = true
    end
  end
  return folders
end

local cache = {}

local function common_folders()
  local home = uv.os_homedir()
  if not home then
    return {}
  end
  if cache.home ~= home then
    cache = { home = home, folders = find_common_folders(home) }
  end
  return cache.folders
end

local function is_root(folder)
  return folder == "" or folder:match("^%a:$") ~= nil or (windows and folder:match("^//[^/]+/[^/]+$") ~= nil)
end

local started_in = vim.g.hackatime_started_in
if not started_in and (vim.v.vim_did_enter == 0 or not vim.o.autochdir) then
  started_in = vim.fn.getcwd()
end

local function project(path)
  local cwd = vim.fn.getcwd()
  if vim.o.autochdir then
    cwd = started_in
  end
  if not cwd then
    return nil
  end
  local folder = comparable(cwd)
  if is_root(folder) or common_folders()[folder] then
    return nil
  end
  if comparable(path):sub(1, #folder + 1) ~= folder .. "/" then
    return nil
  end
  return tidy(cwd):match("[^/]+$")
end

function M.take()
  local path, exists = locate(0)
  if not path then
    return nil
  end
  local line, col = position()
  local language = vim.bo.filetype
  return {
    entity = path,
    lineno = line,
    cursorpos = cursorpos(line, col),
    lines = api.nvim_buf_line_count(0),
    is_unsaved = not exists,
    language = language ~= "" and language or nil,
    alternate_project = project(path),
  }
end

return M
