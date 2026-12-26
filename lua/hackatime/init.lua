local M = {}

-- NeoVim before 0.10 cannot load the rest; plugin/hackatime.lua says so
local supported = vim.fn.has("nvim-0.10") == 1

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
  if not supported then
    return
  end
  require("hackatime.config").apply(opts)
  if not started then
    started = true
    require("hackatime.ui").start()
    require("hackatime.events").start(require("hackatime.rules").new({ has_ai = has_ai }))
  end
end

-- today's time as last known, for a status line
function M.status()
  return supported and require("hackatime.ui").status() or ""
end

return M
