if vim.g.loaded_hackatime ~= nil then
  return
end
vim.g.loaded_hackatime = 1
-- 'autochdir' changes the working folder once NeoVim has started
if vim.v.vim_did_enter == 0 then
  vim.g.hackatime_started_in = vim.fn.getcwd()
end

local start
if vim.fn.has("nvim-0.10") == 0 then
  start = function()
    vim.notify("Hackatime needs NeoVim 0.10 or newer.", vim.log.levels.WARN)
  end
else
  start = function()
    require("hackatime").setup()
  end
  vim.api.nvim_create_user_command("HackatimeToday", function()
    require("hackatime.today").show()
  end, { desc = "Show today's coding time" })
  vim.api.nvim_create_user_command("HackatimeInfo", function()
    require("hackatime.ui").show_info()
  end, { desc = "Show how Hackatime is doing" })
end

-- after the first screen, so opening NeoVim takes no longer
if vim.v.vim_did_enter == 1 then
  vim.schedule(start)
else
  _G.hackatime_start = function()
    _G.hackatime_start = nil
    vim.schedule(start)
  end
  -- the way that old versions know too
  vim.cmd("autocmd VimEnter * ++once lua hackatime_start()")
end
