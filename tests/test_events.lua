local h = require("helpers")
local eq = h.eq
local T = {}

local function case(name, opts, fn)
  T[name] = function()
    local c = h.child(opts)
    fn(c)
    eq({ "", "" }, c.errors())
  end
end

case("opening a file makes a heartbeat", {}, function(c)
  eq({ "a.txt" }, c.brief())
  local beat = c.last()
  eq({ 0, 1, 1, 10 }, { beat.at, beat.lineno, beat.cursorpos, beat.lines })
end)

case("starting late records the open file", { setup = false }, function(c)
  c.keys("dd")
  c.lua("child.setup()")
  eq({ "a.txt" }, c.brief())
end)

case("nobody is there until a window is attached", { ui = false }, function(c)
  eq({}, c.brief())
  c.attach()
  eq({ "a.txt" }, c.brief())
end)

case("typing without a pause for 130 seconds makes two heartbeats", {}, function(c)
  c.keys("i")
  for _ = 1, 130 do
    c.tick(1)
    c.keys("x")
  end
  eq({ "a.txt", "a.txt" }, c.brief())
  eq({ 120.001, 121 }, { tonumber(("%.3f"):format(c.last().at)), c.last().cursorpos })
end)

case("nothing is made while nobody is there", {}, function(c)
  for _ = 1, 60 do
    c.tick(60)
    c.settle()
  end
  eq({ "a.txt" }, c.brief())
end)

case("scripts moving the cursor or changing lines make nothing", {}, function(c)
  c.tick(130)
  c.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  c.settle()
  c.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'one', 'two' })")
  c.settle()
  c.lua("vim.api.nvim_feedkeys('dd', 'n', false)")
  c.settle()
  eq({ "a.txt" }, c.brief())
  c.keys("j")
  eq({ "a.txt" }, c.brief(1))
end)

case("moving counts until 2 seconds after a key", {}, function(c)
  c.tick(130)
  c.keys("<Esc>")
  eq({}, c.brief(1))
  c.tick(2)
  c.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  eq({ "a.txt" }, c.brief(1))
end)

case("mouse clicks count as a person", {}, function(c)
  c.tick(130)
  c.input("<LeftMouse><5,3>")
  eq({ "a.txt" }, c.brief(1))
end)

case("keys inside a macro are not a person", {}, function(c)
  c.tick(130)
  c.lua([[vim.fn.setreg("q", ":lua child.tick(10)\rx")]])
  c.keys("@q")
  c.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  eq({ "a.txt" }, c.brief())
end)

case("typing with the completion menu open is seen", {}, function(c)
  c.lua([[
    vim.o.completeopt = "menu,menuone,noinsert,noselect"
    vim.keymap.set("i", "<F2>", function()
      vim.fn.complete(1, { "apple", "apply", "april" })
    end)
  ]])
  c.keys("O<F2>")
  c.tick(130)
  c.keys("a")
  eq(1, c.lua("return vim.fn.pumvisible()"))
  eq({ "a.txt" }, c.brief(1))
end)

case("mappings and abbreviations still work", {}, function(c)
  c.lua([[
    vim.keymap.set("n", "gz", "ddp")
    vim.keymap.set("i", "jk", "<Esc>")
    vim.cmd("iabbrev teh the")
  ]])
  c.keys("gz")
  c.keys("Oteh cat jk")
  eq({ "line 2", "the cat ", "line 1" }, c.lua("return vim.api.nvim_buf_get_lines(0, 0, 3, true)"))
  eq("n", c.lua("return vim.fn.mode()"))
end)

case("buffers that are not files make nothing", { files = {} }, function(c)
  c.keys(":help<CR>")
  c.keys("jjj")
  c.keys(":only | enew | setlocal buftype=nofile | file tree<CR>")
  c.keys("ione<CR>two<Esc>")
  c.lua("vim.cmd.terminal({ args = { vim.fn.fnameescape(vim.v.progpath), '--version' } })")
  c.keys("j")
  c.keys(":enew<CR>ihi<Esc>")
  eq({}, c.brief())
end)

case("a buffer that stops being a file makes nothing more", {}, function(c)
  c.keys(":setlocal buftype=nofile<CR>")
  c.tick(130)
  c.keys("ddj")
  eq({ "a.txt" }, c.brief())
end)

-- saving

case("a save remembers where it happened", {}, function(c)
  c.keys("5G")
  c.input(":w<CR>gg")
  eq({ "a.txt save" }, c.brief(1))
  eq(5, c.last().lineno)
end)

case("a save and a switch at once count for both files", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys("dd")
  c.keys(":w | bnext<CR>")
  eq({ "a.txt save", "b.txt" }, c.brief(1))
  eq({ 9, 10 }, { c.beats()[2].lines, c.beats()[3].lines })
end)

case(":wa saves once, for the current file", { files = { "a.txt", "b.txt", "c.txt" } }, function(c)
  c.keys("x:set hidden | bnext<CR>")
  c.keys("x:bnext<CR>")
  c.keys("x:bprev<CR>")
  local before = #c.beats()
  c.keys(":wa<CR>")
  eq({ "b.txt save" }, c.brief(before))
  eq({ 0, 0, 0 }, c.lua("return vim.tbl_map(function(b) return b.changed end, vim.fn.getbufinfo({ buflisted = 1 }))"))
end)

case("a buffer another plugin works in for a moment is left out", { files = { "a.txt", "b.txt" } }, function(c)
  c.lua([[
    vim.o.hidden = true
    vim.fn.bufload("b.txt")
    vim.keymap.set("n", "gz", function()
      vim.cmd("normal! j")
      vim.cmd("doautocmd CursorMoved")
      vim.api.nvim_buf_call(vim.fn.bufnr("b.txt"), function() vim.wait(50) end)
      child.done = true
    end)
  ]])
  c.tick(130)
  c.keys("gz")
  eq(true, h.wait(10, function()
    return c.lua("return child.done == true")
  end))
  eq({ "a.txt" }, c.brief(1))
end)

-- building

case(":make makes a heartbeat before and after", {}, function(c)
  c.lua([[
    vim.o.makeprg = "echo"
    if vim.fn.has("win32") == 1 then
      -- $SHELL may name another one
      vim.o.shell, vim.o.shellcmdflag, vim.o.shellpipe, vim.o.shellxquote = "cmd.exe", "/s /c", ">%s 2>&1", '"'
    end
    vim.api.nvim_create_autocmd("QuickFixCmdPost", { callback = function() child.at_end = child.pushed end })
  ]])
  c.input("dd:w | silent make! hi | redraw!<CR><CR>")
  eq({ "a.txt save", "a.txt building", "a.txt" }, c.brief(1))
  eq(3, c.lua("return child.at_end"))
end)

case("searching into the quickfix list is not a build", {}, function(c)
  c.keys(":silent vimgrep /line 1/j b.txt<CR>")
  eq({ "a.txt" }, c.brief())
end)

case("an edit and a build in one command make no extra heartbeat", {}, function(c)
  c.tick(130)
  c.keys(":d | doautocmd QuickFixCmdPre make<CR>")
  eq("a.txt building", c.brief(1)[1])
  eq(-1, c.beats()[2].human)
end)

-- a build that does not end the usual way must not count as going on
local function build_is_over(c)
  local before = #c.beats()
  c.tick(130)
  c.keys("j")
  eq({ "a.txt" }, c.brief(before))
end

T["a build that another plugin stops is over"] = function()
  local c = h.child()
  c.lua([[vim.cmd("autocmd QuickFixCmdPre make throw 'no'")]])
  c.lua("pcall(vim.cmd, 'silent make!')")
  eq({ "a.txt building" }, c.brief(1))
  build_is_over(c)
end

case("a build during which the plugin becomes blocked is over", {}, function(c)
  -- in one go, so that only the end of the build can end it
  c.lua([[
    vim.api.nvim_exec_autocmds("QuickFixCmdPre", { pattern = "make" })
    child.events.blocked = function() return "disabled" end
    vim.api.nvim_exec_autocmds("QuickFixCmdPost", { pattern = "make" })
    child.building = child.rules:category()
    child.events.blocked = function() end
  ]])
  eq(true, c.lua("return child.building == nil"))
  build_is_over(c)
end)

-- debugging

local stub_dap = [[
  local function listeners()
    return setmetatable({}, { __index = function(t, k) t[k] = {} return t[k] end })
  end
  local dap = { listeners = { before = listeners(), after = listeners() } }
  package.loaded.dap = dap
  child.sessions = { {}, {} }
  function child.fire(event, session)
    for _, listener in pairs(dap.listeners.after[event]) do
      listener(child.sessions[session], {})
    end
  end
]]

case("debugging lasts until the last session ends", {}, function(c)
  c.lua(stub_dap)
  c.keys("j")
  c.lua("child.fire('event_initialized', 1)")
  eq({ "a.txt debugging" }, c.brief(1))
  c.lua("child.fire('event_initialized', 2)")
  c.lua("child.fire('event_terminated', 1)")
  c.lua("child.fire('event_exited', 1)")
  c.keys(":w<CR>")
  eq({ "a.txt save debugging" }, c.brief(2))
  c.lua("child.fire('event_exited', 2)")
  eq({ "a.txt" }, c.brief(3))
  c.lua("child.fire('event_initialized', 1)")
  eq({ "a.txt debugging" }, c.brief(4))
  c.lua("child.fire('disconnect', 1)")
  eq({ "a.txt" }, c.brief(5))
end)

case("lines a script adds before debugging starts are not counted", {}, function(c)
  c.lua(stub_dap)
  c.keys("dd")
  c.tick(30)
  c.lua([[
    vim.api.nvim_buf_set_lines(0, 0, 0, false, { "one", "two" })
    child.fire("event_initialized", 1)
  ]])
  c.settle()
  c.keys(":w<CR>")
  eq({ "a.txt debugging", "a.txt save debugging" }, c.brief(1))
  eq({ 11, -1 }, { c.beats()[2].lines, c.beats()[2].human })
  eq({ 11, nil }, { c.last().lines, c.last().human })
end)

case("a debug session that was cut off ends too", {}, function(c)
  c.lua(stub_dap)
  c.keys("j")
  c.lua("child.fire('event_initialized', 1)")
  eq({ "a.txt debugging" }, c.brief(1))
  c.lua("child.sessions[1].closed = true")
  c.keys("j")
  eq({ "a.txt" }, c.brief(2))
end)

case("a debug session older than the listeners is seen", {}, function(c)
  c.lua(stub_dap)
  c.lua("package.loaded.dap.sessions = function() return { child.sessions[1] } end")
  c.keys("j")
  eq({ "a.txt debugging" }, c.brief(1))
end)

for name, code in pairs({
  ["a broken nvim-dap stops nothing"] = "package.loaded.dap = { listeners = { after = {} } }",
  ["an nvim-dap that raises errors stops nothing"] = stub_dap .. [[
    dap.sessions = function()
      child.asked = (child.asked or 0) + 1
      error("SECRET")
    end
  ]],
  ["an nvim-dap with odd sessions stops nothing"] = stub_dap .. "dap.sessions = function() return { 1, true } end",
}) do
  case(name, {}, function(c)
    c.lua(code)
    c.tick(130)
    c.keys("j")
    eq({ "a.txt" }, c.brief(1))
    c.keys("dd")
    c.keys(":w<CR>")
    eq({ "a.txt save" }, c.brief(2))
    eq(-1, c.last().human)
    eq(true, c.lua("return (child.asked or 1) == 1"))
  end)
end

case("nvim-dap is not loaded by the plugin", {}, function(c)
  c.lua("package.preload.dap = function() child.loaded = true return {} end")
  c.keys("jdd:w<CR>")
  eq(false, c.lua("return child.loaded == true"))
end)

-- the second NeoVim itself

for name, code in pairs({
  ["a second NeoVim that is stuck fails the test"] = "while true do end",
  ["a second NeoVim that never stops waiting fails the test"] = "vim.wait(1e8)",
}) do
  T[name] = function()
    local c = h.child({ setup = false, limit = 5 })
    local ok, err = pcall(c.lua, code)
    eq({ false, "the second NeoVim did not answer within 5 seconds" }, { ok, err })
  end
end

-- quitting

-- an upload that has not ended when NeoVim quits is sent again
local function first_upload_ends(c)
  assert(h.wait(20, function()
    return c.lua("return require('hackatime.sender').last ~= nil")
  end))
end

-- the usual wait and the next batch are too far away to help
local function quits(name, keys, expected)
  T[name] = function()
    local c = h.child()
    c.tick(130)
    eq({ "a.txt" }, c.brief())
    first_upload_ends(c)
    c.lua("child.events.wait_ms = 60000 require('hackatime.sender').batch_seconds = 60")
    c.quit(keys)
    eq(expected, c.brief(1))
  end
end

quits("an edit right before quitting is sent", "dd:qa!<CR>", { "a.txt" })
quits("an edit and a quit in one command are sent", ":d | qa!<CR>", { "a.txt" })
quits("a move right before quitting is sent", "j:qa!<CR>", { "a.txt" })
quits("the save of :wq is sent", "dd:wq<CR>", { "a.txt save" })
quits("the save of :x is sent", "dd:x<CR>", { "a.txt save" })
quits("only quitting sends nothing", ":qa!<CR>", {})

T["a file saved by another plugin while quitting is sent"] = function()
  local c = h.child()
  first_upload_ends(c)
  c.lua([[
    vim.api.nvim_create_autocmd("VimLeavePre", {
      nested = true,
      callback = function() vim.cmd("silent write") end,
    })
  ]])
  c.quit("dd:qa!<CR>")
  eq({ "a.txt save" }, c.brief(1))
  eq(-1, c.last().human)
end

return T
