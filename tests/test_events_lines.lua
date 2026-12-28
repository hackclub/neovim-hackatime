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

local function saved(c, name, lines, human)
  c.keys(":w<CR>")
  local beat = c.last()
  eq({ name, true, lines, human }, { beat.name, beat.is_write, beat.lines, beat.human })
end

local function sees_typing(c, name)
  c.keys("dd")
  c.tick(130)
  c.keys("kj")
  local beat = c.last()
  eq({ name, -1 }, { beat.name, beat.human })
end

case("dd then a save counts one line less", {}, function(c)
  c.keys("dd")
  saved(c, "a.txt", 9, -1)
end)

local function counts(name, keys, added, removed)
  case(name, {}, function(c)
    c.lua("vim.o.autoindent, vim.o.shiftwidth = true, 2")
    c.lua("vim.api.nvim_win_set_cursor(0, { 3, 2 })")
    for _, key in ipairs(type(keys) == "table" and keys or { keys }) do
      c.keys(key)
    end
    c.keys(":silent w<CR>")
    local beat = c.last()
    eq({ added, removed }, { beat.added, beat.removed })
  end)
end

counts("deleting 2 lines and adding 3", { "2dd", "oone<CR>two<CR>three<Esc>" }, 3, 2)
counts("moving the cursor adds and deletes nothing", "jjkkll", 0, 0)
counts("rewriting a line counts once", { "xxx", "Amore<Esc>", "ccnew<Esc>", "rx" }, 1, 1)
counts("rewriting three lines", { "xx", "jx", "jx", "kx" }, 3, 3)
counts("opening a line above", "Oabc<Esc>", 1, 0)
counts("Enter at the end of a line", "Ax<BS><CR>abc<Esc>", 2, 1)
counts("Enter in the middle of a line", "i<CR><Esc>", 2, 1)
counts("a new line taken back", "ojunk<Esc>dd", 1, 1)
counts("lines added and undone", { "yy", "40p", "u" }, 40, 40)
counts("joining two lines", "J", 1, 2)
counts("copying lines", { "yy", "3p" }, 3, 0)
counts("replacing 2 lines with 3 others", { "yy", "P", "3yy", "jj", "Vjp" }, 4, 2)
counts("a replace command counts each line once", ":%s/[aeiou]/x/g<CR>", 10, 10)
counts("indenting only counts lines that move", { "2>>", "gg=G" }, 2, 2)
counts("a paste over 50 lines", { "yy", "300p" }, 300, 0)

case("each heartbeat counts a changed line again", {}, function(c)
  for _ = 1, 3 do
    c.tick(130)
    c.keys("x")
    c.keys("x")
  end
  c.tick(130)
  c.keys("j")
  local got = {}
  for i, beat in ipairs(c.beats()) do
    got[i] = { beat.added, beat.removed }
  end
  eq({ { 0, 0 }, { 1, 1 }, { 1, 1 }, { 1, 1 }, { 1, 1 } }, got)
end)

case("lines nobody typed are not added or deleted", {}, function(c)
  c.lua([[vim.fn.setreg("q", "yyp")]])
  c.keys("5@q")
  c.tick(30)
  c.lua("vim.api.nvim_buf_set_lines(0, 0, 3, false, { 'one' })")
  c.settle()
  h.write(c.dir .. "/a.txt", h.numbered(35))
  c.lua("vim.cmd('silent edit!')")
  c.settle()
  c.keys("dd")
  c.keys(":silent w<CR>")
  eq({ 0, 1 }, { c.last().added, c.last().removed })
end)

case("replacing in a large file counts every line", { limit = 120 }, function(c)
  c.tick(10)
  c.lua([[
    local lines = {}
    for i = 1, 100000 do lines[i] = i % 2 == 0 and "line" or "other" end
    vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
    child.settle()
  ]])
  c.keys(":silent %s/line/changed/<CR>")
  c.keys(":silent w<CR>")
  eq({ 50000, 50000 }, { c.last().added, c.last().removed })
end)

case("lines from a macro are not counted", {}, function(c)
  c.lua([[vim.fn.setreg("q", "ohi\27")]])
  c.keys("5@q")
  c.keys("oone<Esc>")
  saved(c, "a.txt", 16, 1)
  c.lua([[vim.fn.setreg("q", "yyp")]])
  c.keys("4@q")
  c.keys("dd")
  saved(c, "a.txt", 19, -1)
end)

case("a macro that saves and switches files makes nothing itself", {}, function(c)
  c.lua([[vim.fn.setreg("q", "yyp:silent w\r:e b.txt\r:e a.txt\r")]])
  c.keys("@q")
  eq({ "a.txt" }, c.brief())
  c.keys("oone<Esc>")
  saved(c, "a.txt", 12, 1)
end)

case("lines a script adds while nobody types are not counted", {}, function(c)
  c.tick(10)
  c.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'one', 'two' })")
  c.settle()
  c.keys("dd")
  saved(c, "a.txt", 11, -1)
end)

case("changes in another buffer are nobody's", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys(":set hidden | bnext<CR>")
  c.keys("x")
  c.keys(":bprev<CR>")
  c.lua("vim.api.nvim_buf_set_lines(vim.fn.bufnr('b.txt'), 0, 0, false, { 'one', 'two', 'three' })")
  c.settle()
  c.keys(":bnext<CR>")
  local beat = c.last()
  eq({ "b.txt", 13, nil }, { beat.name, beat.lines, beat.human })
  c.keys("dd")
  saved(c, "b.txt", 12, -1)
end)

case("a file reread from disk is nobody's work", {}, function(c)
  c.keys("j")
  h.write(c.dir .. "/a.txt", h.numbered(35))
  c.lua("vim.o.autoread = true vim.cmd('checktime')")
  c.keys("dd")
  saved(c, "a.txt", 34, -1)
  h.write(c.dir .. "/a.txt", h.numbered(50))
  c.keys(":e!<CR>")
  sees_typing(c, "a.txt")
end)

case("a file closed, changed and opened again is nobody's work", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys(":bdelete a.txt<CR>")
  h.write(c.dir .. "/a.txt", h.numbered(35))
  c.keys(":e a.txt<CR>")
  sees_typing(c, "a.txt")
end)

case("starting late does not count earlier lines", { setup = false }, function(c)
  c.keys("dddd")
  c.lua("child.setup()")
  c.settle()
  sees_typing(c, "a.txt")
end)

case("a buffer that gets its name from :w", { files = {} }, function(c)
  c.keys("ione<CR>two<CR>three<Esc>")
  c.keys(":w new.txt<CR>")
  eq({ "new.txt save" }, c.brief())
  eq(nil, c.last().human)
  sees_typing(c, "new.txt")
end)

case("a buffer that gets its name from :file", { files = {} }, function(c)
  c.keys("ione<CR>two<CR>three<Esc>")
  c.keys(":file new.txt<CR>")
  eq({ "new.txt" }, c.brief())
  eq(true, c.last().is_unsaved)
  sees_typing(c, "new.txt")
end)

case("a buffer that gets another name from :saveas", {}, function(c)
  c.keys(":saveas new.txt<CR>")
  eq({ "new.txt save" }, c.brief(1))
  sees_typing(c, "new.txt")
end)

case("setup() again only changes options", {}, function(c)
  local count = "return #vim.api.nvim_get_autocmds({ group = 'hackatime' })"
  local before = c.lua(count)
  c.lua("require('hackatime').setup({ ai_transcripts = false })")
  c.lua("require('hackatime').setup()")
  eq(before, c.lua(count))
  eq(false, c.lua("return require('hackatime.config').options.ai_transcripts"))
  c.keys("dd")
  saved(c, "a.txt", 9, -1)
end)

case("many large inserts are AI coding when an AI plugin is there", {}, function(c)
  local function inserts()
    for _ = 1, 5 do
      c.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'one', 'two', 'three', 'four' })")
      c.settle()
    end
  end
  inserts()
  eq({ "a.txt" }, c.brief())
  c.lua("package.loaded.avante = {}")
  c.tick(5)
  inserts()
  eq({ "a.txt ai coding" }, c.brief(1))
  eq(4, c.last().ai)
  c.tick(5)
  c.keys(":w<CR>")
  eq({ "a.txt save" }, c.brief(2))
end)

case("one command changing many lines is not AI coding", {}, function(c)
  c.lua("package.loaded.avante = {}")
  c.keys(":%s/line/" .. ("y"):rep(60) .. "/<CR>")
  c.keys(":w<CR>")
  eq({ "a.txt save" }, c.brief(1))
end)

case("inserts are measured without the space around them", {}, function(c)
  c.lua([[
    local change, read = child.rules.change, vim.api.nvim_buf_get_text
    function child.rules.change(self, now, file, what)
      table.insert(child.changes, { what.chars, what.breaks })
      return change(self, now, file, what)
    end
    function vim.api.nvim_buf_get_text(...)
      child.reads = child.reads + 1
      return read(...)
    end
  ]])
  local reads
  local function measure(code)
    reads = c.lua("child.changes, child.reads = {}, 0 " .. code .. " return child.reads")
    c.settle()
    return c.lua("return child.changes")
  end
  local set = "vim.api.nvim_buf_set_lines(0, %s, %s, false, %s)"
  eq({ { 7, 1 } }, measure(set:format(0, 0, "{ '', '  one', 'two  ', '' }")))
  eq({ { 3, 0 } }, measure(set:format(-1, -1, "{ 'end' }")))
  eq({ { 0, 0 } }, measure(set:format(0, 0, "{ '', '', '', '', '' }")))
  eq({ { 0, 0 } }, measure(set:format(0, 3, "{}")))
  eq({ { 4, 0 } }, measure("vim.api.nvim_buf_set_text(0, 0, 0, 0, 0, { ' h\195\169\195\169\240\159\142\137 ' })"))
  eq(1, reads)
  eq({ { 1000001, 1 } }, measure(set:format(0, 0, "{ ('x'):rep(1000000) }")))
  eq(0, reads)
end)

local add20 = "vim.api.nvim_buf_set_lines(0, 0, 0, false, vim.fn['repeat']({ 'new' }, 20)) "

case("lines a script adds and saves are not counted", {}, function(c)
  c.keys("j")
  c.tick(30)
  c.lua(add20 .. "vim.cmd('silent write')")
  eq({ "a.txt save" }, c.brief(1))
  eq({ 30, nil }, { c.last().lines, c.last().human })
  c.keys("jdd")
  saved(c, "a.txt", 29, -1)
end)

case("lines a script changes before it switches files are not counted", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys(":set hidden<CR>")
  for _, code in ipairs({ add20, "vim.api.nvim_buf_set_lines(0, 0, 5, false, {}) " }) do
    c.tick(30)
    c.lua(code .. "vim.cmd('bnext')")
    c.settle()
    c.keys(":bprev<CR>")
    local beat = c.last()
    eq({ "a.txt", nil }, { beat.name, beat.human })
  end
  saved(c, "a.txt", 25, nil)
end)

case("lines a script adds before a build are not counted", {}, function(c)
  c.keys("dd")
  c.tick(30)
  c.lua(add20 .. "vim.api.nvim_exec_autocmds('QuickFixCmdPre', { pattern = 'make' })")
  eq({ "a.txt building" }, c.brief(1))
  eq({ 29, -1 }, { c.last().lines, c.last().human })
end)

case("lines a script adds while a command is typed are not counted", {}, function(c)
  c.input(":")
  c.tick(30)
  c.lua(add20)
  c.keys("w<CR>")
  eq({ "a.txt save" }, c.brief(1))
  eq({ 30, nil }, { c.last().lines, c.last().human })
  c.input("j:")
  c.tick(30)
  c.lua(add20)
  c.paste("w")
  c.keys("<CR>")
  eq({ "a.txt save" }, c.brief(2))
  eq({ 50, nil }, { c.last().lines, c.last().human })
end)

case("a person's edit and save in one command counts", {}, function(c)
  c.keys(":d | w<CR>")
  eq({ "a.txt save" }, c.brief(1))
  eq({ 9, -1 }, { c.last().lines, c.last().human })
end)

case("a person's edit and switch in one command counts", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys(":set hidden<CR>")
  c.keys(":d | bnext<CR>")
  c.keys(":bprev<CR>")
  eq({ "a.txt", 9, -1 }, { c.last().name, c.last().lines, c.last().human })
end)

T["a person's edit and :wq in one command counts"] = function()
  local c = h.child()
  assert(h.wait(20, function()
    return c.lua("return require('hackatime.sender').last ~= nil")
  end))
  c.quit(":d | wq<CR>")
  eq({ "a.txt save" }, c.brief(1))
  eq(-1, c.last().human)
end

case("lines typed ahead of a slow NeoVim count", {}, function(c)
  c.lua("vim.api.nvim_buf_attach(0, false, { on_lines = function() child.tick(3) end })")
  c.keys("oone<CR>two<CR>three<Esc>:w<CR>")
  eq({ "a.txt save" }, c.brief(1))
  eq({ 13, 3 }, { c.last().lines, c.last().human })
end)

case("an edit counts when something slow runs before the save", {}, function(c)
  c.lua([[vim.api.nvim_create_autocmd("BufWritePre", { callback = function() child.tick(3) end })]])
  c.keys(":d | w<CR>")
  eq({ 9, -1 }, { c.last().lines, c.last().human })
end)

case("lines added by something slow before the save are not counted", {}, function(c)
  c.lua([[
    vim.api.nvim_create_autocmd("BufWritePre", { callback = function()
      child.tick(3)
      vim.api.nvim_buf_set_lines(0, 0, 0, false, { "one", "two" })
    end })
  ]])
  c.keys("oone<Esc>:w<CR>")
  eq({ 13, 1 }, { c.last().lines, c.last().human })
end)

case("an edit minutes before the next event makes nothing", {}, function(c)
  c.keys(":d | lua child.tick(300)<CR>")
  eq({}, c.brief(1))
  saved(c, "a.txt", 9, nil)
end)

case("lines a script adds soon after a command was begun are not counted", {}, function(c)
  c.input(":")
  c.tick(1)
  c.lua(add20)
  c.tick(30)
  c.keys("w<CR>")
  eq({ 30, nil }, { c.last().lines, c.last().human })
end)

local visit_b = [[
  vim.fn.bufload("b.txt")
  vim.api.nvim_buf_call(vim.fn.bufnr("b.txt"), function() vim.cmd("silent edit") end)
]]

case("typing counts after another plugin opened a file elsewhere", { files = { "a.txt", "b.txt" } }, function(c)
  c.keys("dd")
  c.lua(visit_b)
  c.settle()
  saved(c, "a.txt", 9, -1)
  c.lua(visit_b)
  c.settle()
  c.keys("jdd")
  saved(c, "a.txt", 8, -1)
end)

case("a paste counts after another plugin opened a file elsewhere", { files = { "a.txt", "b.txt" } }, function(c)
  c.tick(5)
  c.lua(visit_b)
  c.settle()
  c.paste("one\ntwo\n")
  saved(c, "a.txt", 12, 2)
end)

case("an edit in the file another plugin opened elsewhere is nobody's", { files = { "a.txt", "b.txt" } }, function(c)
  c.lua("vim.o.hidden = true")
  c.keys("j")
  c.tick(30)
  c.lua(visit_b .. "vim.api.nvim_buf_set_lines(vim.fn.bufnr('b.txt'), 0, 0, false, { 'one', 'two' })")
  c.keys("dd")
  saved(c, "a.txt", 9, -1)
  c.keys(":bnext<CR>")
  c.keys("dd")
  saved(c, "b.txt", 11, -1)
end)

case("two windows on one file count each line once", {}, function(c)
  c.keys("dd")
  c.keys(":split<CR>")
  c.keys("Gdd")
  c.keys("<C-w>w")
  c.keys("dd")
  saved(c, "a.txt", 7, -3)
  c.keys("<C-w>w")
  c.keys("dd")
  saved(c, "a.txt", 6, -1)
end)

case("a floating window over a file changes nothing", {}, function(c)
  c.keys("dd")
  c.lua([[
    local buf = vim.api.nvim_create_buf(false, true)
    local place = { relative = "editor", row = 1, col = 1, width = 20, height = 3, noautocmd = true }
    child.float = vim.api.nvim_open_win(buf, true, place)
  ]])
  c.keys("ione<CR>two<CR>three<Esc>")
  c.lua("vim.cmd('noautocmd call nvim_win_close(' .. child.float .. ', v:true)')")
  c.keys("dd")
  saved(c, "a.txt", 8, -2)
end)

case("commands from the command-line window count", {}, function(c)
  c.keys(":3d<CR>")
  c.keys(":w<CR>")
  c.keys("q:")
  c.keys("kk<CR>")
  eq(8, c.lua("return vim.api.nvim_buf_line_count(0)"))
  c.keys("j")
  c.keys("q:")
  c.keys("?w<CR>")
  c.keys("<CR>")
  local beat = c.last()
  eq({ "a.txt", true, 8, -1 }, { beat.name, beat.is_write, beat.lines, beat.human })
end)

case("undo and redo count like typing", {}, function(c)
  c.keys("3dd")
  c.keys("u")
  c.keys("<C-r>")
  saved(c, "a.txt", 7, -3)
  c.keys("u")
  c.tick(130)
  c.keys("j")
  eq(3, c.last().human)
end)

case("a file a script reads again is nobody's work", {}, function(c)
  c.keys("j")
  h.write(c.dir .. "/a.txt", h.numbered(35))
  c.lua("vim.cmd('silent edit!')")
  c.settle()
  c.keys("dd")
  saved(c, "a.txt", 34, -1)
end)

case("a macro after a very large edit in the same command is nobody's", {}, function(c)
  c.lua([[vim.fn.setreg("q", "yyp")]])
  c.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn['repeat']({ 'line' }, 200))")
  c.settle()
  c.keys(":%s/line/other/ | normal 5@q<CR>")
  saved(c, "a.txt", 205, nil)
end)

case("a paste in normal mode is the person's", {}, function(c)
  c.tick(5)
  c.paste(h.numbered(20))
  saved(c, "a.txt", 30, 20)
  c.tick(130)
  c.paste(h.numbered(20))
  eq({ "a.txt" }, c.brief(2))
end)

case("a paste in insert mode is the person's", {}, function(c)
  c.keys("i")
  c.tick(5)
  c.paste(h.numbered(20))
  c.keys("<Esc>")
  saved(c, "a.txt", 30, 20)
  c.keys("i")
  c.tick(130)
  c.paste(h.numbered(20))
  eq({ "a.txt" }, c.brief(2))
end)

case("a paste of 60 lines counts as none", {}, function(c)
  c.tick(5)
  c.paste(h.numbered(60))
  saved(c, "a.txt", 70, nil)
end)

case("a paste in pieces counts each line once", {}, function(c)
  c.tick(5)
  c.paste(h.numbered(5), 1)
  c.paste(h.numbered(6), 2)
  c.paste(h.numbered(7), 3)
  saved(c, "a.txt", 28, 18)
end)

case("a paste whose empty last piece comes late counts", {}, function(c)
  c.tick(5)
  c.paste(h.numbered(5), 1)
  c.tick(3)
  c.paste("", 3)
  saved(c, "a.txt", 15, 5)
end)

case("a paste with an empty first piece counts", {}, function(c)
  c.tick(5)
  c.paste("", 1)
  c.paste(h.numbered(5), 2)
  c.paste("", 2)
  c.paste(h.numbered(6), 2)
  c.paste("", 3)
  saved(c, "a.txt", 21, 11)
end)

case("a paste with no text at all is not a person", {}, function(c)
  c.tick(130)
  local function script()
    c.lua("vim.api.nvim_win_set_cursor(0, { vim.fn.line('.') + 1, 0 })")
    c.settle()
  end
  c.paste("")
  script()
  for phase = 1, 3 do
    c.paste("", phase)
    script()
  end
  c.lua("vim.paste({}, -1)")
  script()
  eq({ "a.txt" }, c.brief())
  c.paste("x", 1)
  c.settle()
  local before = #c.beats()
  c.tick(130)
  c.paste("")
  script()
  eq(before, #c.beats())
  c.paste("\n")
  eq(before + 1, #c.beats())
end)

case("a long paste in pieces is one paste", {}, function(c)
  c.lua("package.loaded.avante = {}")
  c.tick(5)
  for i = 1, 6 do
    c.paste(h.numbered(20), i == 1 and 1 or 2)
  end
  c.paste("", 3)
  eq(false, c.lua("return child.rules:is_ai()"))
  saved(c, "a.txt", 130, nil)
end)

case("a paste that is given up halfway does not stop the recording", { setup = false }, function(c)
  c.lua("vim.paste = function() return false end")
  c.lua("child.setup()")
  c.paste(h.numbered(20), 1)
  c.tick(130)
  c.keys("j")
  eq({ "a.txt" }, c.brief(1))
  c.keys("dd")
  saved(c, "a.txt", 9, -1)
end)

case("a paste handler set up before keeps working", { setup = false }, function(c)
  c.lua([[
    vim.paste = function(...)
      child.given = { select("#", ...), ... }
      if child.fail then
        error("from the handler", 0)
      end
      return "one", nil, "three"
    end
  ]])
  c.lua("child.setup()")
  eq({ 3, "one", "three", 2, { "x", "y" }, 1 }, c.lua([[
    local function pack(...) return select("#", ...), { ... } end
    local count, back = pack(vim.paste({ "x", "y" }, 1))
    return { count, back[1], back[3], unpack(child.given) }
  ]]))
  eq({ false, "from the handler" }, c.lua("child.fail = true return { pcall(vim.paste, {}, -1) }"))
end)

case("a paste while blocked is not recorded", {}, function(c)
  c.lua("child.reason = 'disabled' child.events.blocked = function() return child.reason end")
  c.tick(130)
  c.paste(h.numbered(20))
  eq({ "a.txt" }, c.brief())
  eq(30, c.lua("return vim.api.nvim_buf_line_count(0)"))
  c.lua("child.reason = nil")
  saved(c, "a.txt", 30, nil)
end)

case("a paste inside a macro is nobody's", {}, function(c)
  c.lua([[
    function child.paste() vim.api.nvim_paste("one\ntwo\nthree\n", true, -1) end
    vim.fn.setreg("q", ":lua child.tick(10) child.paste()\r")
  ]])
  c.tick(130)
  c.keys("@q")
  c.lua("vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  eq({ "a.txt" }, c.brief())
  saved(c, "a.txt", 13, nil)
end)

case("a paste does not end AI coding", {}, function(c)
  c.lua("package.loaded.avante = {}")
  for _ = 1, 5 do
    c.lua("vim.api.nvim_buf_set_lines(0, 0, 0, false, { 'one', 'two', 'three', 'four' })")
    c.settle()
  end
  eq(true, c.lua("return child.rules:is_ai()"))
  for _ = 1, 3 do
    c.tick(2)
    c.paste(h.numbered(20))
  end
  eq(true, c.lua("return child.rules:is_ai()"))
end)

local large_file = [[
  local lines = {}
  for i = 1, 100000 do lines[i] = "line " .. i end
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
]]

case("a change in every line of a large file is looked at only a few times", {}, function(c)
  c.lua(large_file)
  c.settle()
  local reads = c.lua([[
    local count, read = 0, vim.api.nvim_buf_get_text
    function vim.api.nvim_buf_get_text(...)
      count = count + 1
      return read(...)
    end
    vim.cmd("silent %s/line/" .. ("y"):rep(60) .. "/")
    return count
  ]])
  eq(true, reads > 0 and reads <= 100)
end)

case("10,000 moves in a large file are cheap", { limit = 120 }, function(c)
  c.lua(large_file)
  c.tick(130)
  c.settle()
  local before = #c.beats()
  c.input(("j"):rep(10000))
  c.settle()
  eq(10001, c.lua("return vim.fn.line('.')"))
  eq(true, #c.beats() - before <= 1)
  local ms = c.lua([[
    local moved = vim.api.nvim_get_autocmds({ group = "hackatime", event = "CursorMoved" })[1].callback
    local began = vim.uv.hrtime()
    for _ = 1, 10000 do moved({}) end
    return (vim.uv.hrtime() - began) / 1e6
  ]])
  assert(ms < 2000, ("took %d ms"):format(ms))
end)

case("while blocked only input is noticed", { files = { "a.txt", "b.txt" } }, function(c)
  c.lua("child.reason = 'disabled' child.events.blocked = function() return child.reason end")
  c.tick(130)
  c.keys("dddd:w<CR>")
  c.lua("vim.api.nvim_exec_autocmds('QuickFixCmdPre', { pattern = 'make' })")
  c.lua("vim.api.nvim_exec_autocmds('QuickFixCmdPost', { pattern = 'make' })")
  c.keys(":bnext<CR>")
  c.keys(":bprev<CR>")
  c.keys("dd")
  eq({ "a.txt" }, c.brief())
  c.tick(1)
  c.lua("child.reason = nil vim.api.nvim_win_set_cursor(0, { 5, 0 })")
  eq({ "a.txt" }, c.brief(1))
  c.keys("dd")
  saved(c, "a.txt", 6, -1)
end)

case("what is waiting when the plugin becomes blocked is dropped", {}, function(c)
  c.tick(130)
  c.lua("child.events.wait_ms = 300")
  c.input("j")
  c.lua("child.events.blocked = function() return 'disabled' end vim.wait(600)")
  eq({ "a.txt" }, c.brief())
end)

T["an error inside never reaches the person"] = function()
  local c = h.child()
  c.lua([[
    local snapshot, rules = require("hackatime.snapshot"), child.rules
    child.take = snapshot.take
    local function broken() error("broken\nsecond line") end
    snapshot.take, rules.note, rules.change, rules.input = broken, broken, broken, broken
  ]])
  c.keys("dd")
  c.keys("ohello<Esc>")
  c.keys(":silent w<CR>")
  local seen = c.errors()
  eq({ true, "" }, { seen[1]:match("broken$") ~= nil, seen[2] })
  eq("", c.lua("return vim.api.nvim_exec2('messages', { output = true }).output"))
  eq("hello", c.lua("return vim.api.nvim_get_current_line()"))
  c.lua([[
    local rules = child.rules
    require("hackatime.snapshot").take = child.take
    rules.note, rules.change, rules.input = nil, nil, nil
  ]])
  c.tick(130)
  c.keys("dd")
  eq({ "a.txt" }, c.brief(1))
end

T["what was typed is not in anything sent or kept"] = function()
  local c = h.child()
  c.keys("oSECRET_xyz<Esc>")
  c.keys("yyp")
  c.keys(":silent w<CR>")
  c.tick(130)
  c.keys("ccSECRET_xyz")
  c.beats()
  eq({}, c.lua([[
    local found, seen = {}, { [_G] = true, [package.loaded] = true, [vim] = true }
    local function look(value)
      if type(value) == "string" and value:find("SECRET", 1, true) then
        found[#found + 1] = value
      elseif type(value) == "table" and not seen[value] then
        seen[value] = true
        for k, v in pairs(value) do
          look(k)
          look(v)
        end
      elseif type(value) == "function" and not seen[value] then
        seen[value] = true
        for i = 1, 60 do
          look(select(2, debug.getupvalue(value, i)))
        end
      end
    end
    for name, module in pairs(package.loaded) do
      if name:find("^hackatime") then
        look(module)
      end
    end
    look(child.rules)
    return found
  ]]))
  c.quit("<Esc>:qa!<CR>")

  local files = { c.log }
  for _, name in ipairs({ "WAKATIME_HOME", "XDG_STATE_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "XDG_CONFIG_HOME" }) do
    vim.list_extend(files, vim.fn.globpath(vim.uv.os_getenv(name), "**", true, true))
  end
  for _, path in ipairs(files) do
    if vim.fn.isdirectory(path) == 0 then
      eq(-1, vim.fn.match(vim.fn.readfile(path), "SECRET"))
    end
  end
end

return T
