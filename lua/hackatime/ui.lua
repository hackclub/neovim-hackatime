local ai_logs = require("hackatime.ai_logs")
local cli = require("hackatime.cli")
local config = require("hackatime.config")
local events = require("hackatime.events")
local install = require("hackatime.install")
local messages = require("hackatime.messages")
local sender = require("hackatime.sender")
local today = require("hackatime.today")
local api, uv = vim.api, vim.uv
local clean, log, reason, short = messages.clean, messages.log, messages.reason, messages.short
local when_ready = messages.when_ready

local M = {
  once = messages.once,
  status = today.status,
}

-- what the uploader's exit codes mean
local results = {
  [0] = "ok",
  [102] = "saved for later, could not reach Hackatime",
  [103] = "not sent, could not read the config file",
  [104] = "saved for later, no working API key",
  [112] = "saved for later, Hackatime asked to wait a bit",
}

local install_problem -- why there is no uploader
local install_timer -- for the next try, only while there is no uploader

local function tell_config()
  M.once("config", messages.unreadable())
end

local function tell_key()
  local text, id = messages.key_problem()
  M.once(id, text)
end

local get_uploader

local function get_uploader_later(seconds)
  install_timer = install_timer or uv.new_timer()
  install_timer:start(math.floor(seconds * 1000), 0, vim.schedule_wrap(function()
    if reason() then
      get_uploader_later(seconds)
    else
      get_uploader()
    end
  end))
end

function get_uploader()
  install.ensure(function(ok, problem, seconds)
    install_problem = not ok and problem or nil
    log(ok and "the uploader is ready" or problem)
    if not ok then
      local step = problem:match("the (%w+) step failed")
      local text = "Hackatime: could not install its uploader (%s). Run :HackatimeInfo for details."
      text = step and text:format(step) or "Hackatime: " .. problem
      M.once(text, text)
      get_uploader_later(seconds)
    end
    sender.flush()
  end)
end

local function begin()
  if not config.has_key() and not config.get("import_cfg") then
    tell_key()
  end
  get_uploader()
end

local function quitting()
  if install_timer then
    install_timer:stop()
  end
  install.stop()
end

local function tell_start_problem()
  M.once("start", "Hackatime: could not start its uploader. Run :HackatimeInfo for details.")
end

local ready, begun = false, false
local last_reason = false

-- asked at every event, as the old plugin may load late
function M.blocked()
  local why, is_old_plugin = reason()
  if why ~= last_reason then
    last_reason = why
    log(why and "not recording: " .. why or "recording")
  end
  if is_old_plugin then
    M.once("old plugin", messages.old_plugin)
  end
  if not why and ready and not begun then
    begun = true
    vim.schedule(begin)
  end
  return why
end

local function describe(code)
  local text = results[code] or "failed"
  return code == 0 and text or ("%s (code %d)"):format(text, code)
end

local logged_error

local function uploaded(code)
  log("upload: " .. describe(code))
  if events.last_error and events.last_error ~= logged_error then
    logged_error = events.last_error
    log("problem: " .. logged_error)
  end
  if code == 103 then
    tell_config()
  elseif code == 104 then
    tell_key()
  end
end

local versions = {} -- of uploaders, by path

-- the lines :HackatimeInfo shows
function M.info()
  local lines = {}
  local function add(label, value)
    table.insert(lines, clean(("%-14s %s"):format(label .. ":", value)))
  end
  local why, found, last = reason(), cli.find(), sender.last
  local file = config.file()
  local logs = "on"
  if not ai_logs.enabled() then
    logs = "off, time marked as AI coding is not sent"
  elseif ai_logs.problem then
    logs = "off for now, " .. ai_logs.problem
  end
  local key = config.has_key() and "yes" or config.get("import_cfg") and "not here, but import_cfg is set" or "no"

  local recording = found and "yes" or "yes, but nothing can be sent without the uploader"
  add("Recording", why and "no, because " .. why or recording)
  local upload = last and os.date("%Y-%m-%d %H:%M, ", math.floor(last.time)) .. describe(last.code)
  add("Last upload", upload or "nothing yet")
  table.insert(lines, "")
  add("Plugin", cli.version)
  add("NeoVim", (tostring(vim.version()):gsub("%+.*", "")))
  local missing = install.downloading and "still being downloaded" or "not found"
  add("Uploader", found and found.flavor .. "-cli" .. (versions[found.cmd[1]] or "") or missing)
  if found then
    add("Uploader path", short(found.cmd[1]))
  end
  add("Config file", short(file) .. (uv.fs_stat(file) and "" or " (does not exist)"))
  add("API key found", key)
  add("AI chat logs", logs)

  local problems = {
    -- not one that is over, or being solved
    not found and not install.downloading and install_problem or "",
    sender.problem or "",
    today.problem or "",
    install.last_error or "",
    events.last_error or "",
  }
  for _, problem in ipairs(problems) do
    if problem ~= "" then
      if lines[#lines]:find("^AI chat") then
        table.insert(lines, "")
      end
      add("Problem", problem)
    end
  end
  return lines
end

local info_window

-- what :HackatimeInfo does
function M.show_info()
  -- NeoVim 0.10 opens no other window from the command-line window
  if vim.fn.getcmdwintype() ~= "" then
    return messages.show("Hackatime: close this window first, then run :HackatimeInfo again.", vim.log.levels.WARN)
  end
  if info_window and api.nvim_win_is_valid(info_window) then
    api.nvim_win_close(info_window, true)
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf, nowait = true, desc = "Close" })
  local window = { relative = "editor", row = 0, col = 0, width = 1, height = 1 }
  local win = api.nvim_open_win(buf, true, vim.tbl_extend("error", window, {
    style = "minimal",
    border = "rounded",
    title = " Hackatime ",
    title_pos = "center",
  }))
  info_window = win
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].breakindent = true
  vim.wo[win].breakindentopt = "shift:15"

  local function draw()
    if not api.nvim_win_is_valid(win) or not api.nvim_buf_is_valid(buf) then
      return
    end
    local lines = vim.list_extend(M.info(), { "", "Press q to close." })
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    local widest = math.max(unpack(vim.tbl_map(vim.fn.strdisplaywidth, lines)))
    window.width = math.max(1, math.min(widest, 76, vim.o.columns - 4))
    api.nvim_win_set_config(win, window)
    window.height = math.max(1, math.min(api.nvim_win_text_height(win, {}).all, vim.o.lines - 4))
    window.row = math.max(0, math.floor((vim.o.lines - window.height) / 2) - 1)
    window.col = math.max(0, math.floor((vim.o.columns - window.width) / 2) - 1)
    api.nvim_win_set_config(win, window)
  end

  draw()
  local found = cli.find()
  today.ask(found, { "--version" }, function(code, text)
    versions[found.cmd[1]] = " " .. (code == 0 and text:match("%d+%.%d+[%w.+-]*") or "(version unknown)")
    draw()
  end)
end

-- called once, before anything is recorded
function M.start()
  events.blocked = M.blocked
  sender.on_result = uploaded
  sender.on_problem = tell_start_problem
  api.nvim_create_autocmd("VimLeavePre", { callback = quitting })
  log("started, " .. cli.plugin())
  when_ready(function()
    ready = true
    M.blocked()
  end)
end

return M
