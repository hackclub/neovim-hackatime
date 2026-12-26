local config = require("hackatime.config")
local M = {}

local ai_modules = {
  "copilot",
  "codeium",
  "neocodeium",
  "windsurf",
  "supermaven-nvim",
  "tabnine",
  "sg",
  "codecompanion",
  "avante",
  "claudecode",
}

local function has_ai()
  for _, name in ipairs(ai_modules) do
    if package.loaded[name] then
      return true
    end
  end
  return vim.g.loaded_copilot ~= nil or vim.g.loaded_codeium ~= nil
end

local started = false

-- may be called again to change options
function M.setup(opts)
  config.apply(opts)
  if not started then
    started = true
    require("hackatime.events").start(require("hackatime.rules").new({ has_ai = has_ai }))
  end
end

return M
