local cli = require("hackatime.cli")
local install = require("hackatime.install")
local messages = require("hackatime.messages")
local log, seconds, show = messages.log, messages.seconds, messages.show

local M = {
  today_seconds = 60, -- the time between two looks at today's time
  look_seconds = 5, -- how often status() checks whether it may look
  limit_seconds = 30, -- how long the uploader may take to answer
  problem = nil, -- why the last look failed, for :HackatimeInfo
}

local INFO, WARN = vim.log.levels.INFO, vim.log.levels.WARN

-- Runs the uploader in the background and calls done(code, last line of its
-- output). Gives back false if it cannot be run.
function M.ask(found, args, done)
  if not found then
    return false
  end
  return cli.run(found, args, M.limit_seconds, function(code, output)
    local line = vim.trim(output):match("[^\n]*$")
    -- "%" could start a command in a status line
    done(code, vim.fn.strcharpart(line:gsub("[%c%%]", ""), 0, 60))
  end)
end

local today = {} -- text: the last answer, time: when it came
local asked -- when the uploader was last asked
local waiting -- who waits for the answer

local function look_up_today(done)
  if waiting then
    table.insert(waiting, done)
    return true
  end
  local found = cli.find()
  local args = { "--today", "--plugin", cli.plugin() }
  vim.list_extend(args, found and cli.server_flags(found) or {})
  waiting = { done }
  local started = M.ask(found, args, function(code, text)
    local answers = waiting
    waiting = nil
    log("today's time: " .. (code == 0 and text or ("failed (code %d)"):format(code)))
    M.problem = code ~= 0 and ("Could not get today's time (code %d)."):format(code) or nil
    if code == 0 and text ~= "" then
      local changed = today.text ~= text
      today = { text = text, time = seconds() }
      if changed then
        pcall(vim.cmd.redrawstatus)
      end
    end
    for _, answer in ipairs(answers) do
      answer(code, text)
    end
  end)
  if started then
    asked = seconds()
  else
    waiting = nil
    M.problem = found and "The uploader could not be started." or nil
  end
  return started
end

local function refresh()
  if not messages.reason() and not (asked and seconds() - asked < M.today_seconds) then
    look_up_today(function() end)
  end
end

local looked

-- today's time as last known, for a status line; "" if there is none
function M.status()
  local ok, text = pcall(function()
    if not messages.settings().status_bar then
      return ""
    end
    if not looked or seconds() - looked >= M.look_seconds then
      looked = seconds()
      vim.schedule(function()
        pcall(refresh)
      end)
    end
    return today.text or ""
  end)
  return ok and text or ""
end

-- what :HackatimeToday does
function M.show()
  local why, is_old_plugin = messages.reason()
  if why then
    return show(is_old_plugin and messages.old_plugin or ("Hackatime: not recording, because %s."):format(why), WARN)
  end
  if today.time and seconds() - today.time < M.today_seconds then
    return show("Hackatime today: " .. today.text, INFO)
  end
  local started = look_up_today(function(code, text)
    if code == 0 then
      show(text ~= "" and "Hackatime today: " .. text or "Hackatime: no time recorded today yet.", INFO)
    elseif code == 104 then
      show((messages.key_problem()), WARN)
    elseif code == 102 or code == 112 then
      show("Hackatime: could not get today's time, because Hackatime cannot be reached right now.", WARN)
    else
      show(("Hackatime: could not get today's time (code %d). Run :HackatimeInfo for details."):format(code), WARN)
    end
  end)
  if not started and install.downloading and not cli.find() then
    show("Hackatime: its uploader is still being downloaded. Try again in a minute.", WARN)
  elseif not started then
    show("Hackatime: could not run its uploader. Run :HackatimeInfo for details.", WARN)
  end
end

return M
