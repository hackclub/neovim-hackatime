local h = require("helpers")
local snapshot = require("hackatime.snapshot")
local uv = vim.uv
local eq = h.eq
local windows = vim.fn.has("win32") == 1

-- runs a test with its own folder, then puts the editor back as it was
local function case(fn)
  return function()
    local cwd = vim.fn.getcwd()
    vim.o.showmode = false
    local dir = vim.fs.normalize(assert(uv.fs_realpath(h.tmpdir())), { expand_env = false })
    local ok, err = xpcall(fn, debug.traceback, dir)
    _G.hackatime_test = nil
    vim.cmd("silent! tabonly! | silent! only! | silent! %bwipeout!")
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    assert(ok, err)
  end
end

local function cd(dir)
  vim.fn.mkdir(dir, "p")
  vim.cmd.cd(vim.fn.fnameescape(dir))
end

local function edit(path)
  vim.cmd("silent edit! " .. vim.fn.fnameescape(path))
end

local function buffer(dir, lines)
  edit(dir .. "/a.txt")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
end

-- the snapshot taken right after these keys, still in the mode they lead to
local function after(keys, change)
  local snap
  _G.hackatime_test = function()
    if change then
      change()
    end
    snap = snapshot.take()
  end
  keys = "<Esc>" .. keys .. "<Cmd>lua hackatime_test()<CR><Esc>"
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), "xt", false)
  return assert(snap, "no snapshot taken")
end

local function at(keys)
  local snap = after(keys)
  return { snap.lineno, snap.cursorpos }
end

local function same_path(expected, actual)
  local function plain(path)
    return windows and vim.fn.tolower((path:gsub("\\", "/"))) or path
  end
  eq(plain(expected), plain(actual))
end

local function project(dir, file)
  cd(dir)
  edit(file)
  return snapshot.take().alternate_project
end

local function fake_home(dir)
  vim.fn.mkdir(dir, "p")
  uv.os_setenv("HOME", dir)
  uv.os_setenv("USERPROFILE", dir)
end

-- swaps functions in a table while fn runs
local function with(target, stubs, fn)
  local real = {}
  for name, stub in pairs(stubs) do
    real[name], target[name] = target[name], stub
  end
  local ok, err = pcall(fn)
  for name, value in pairs(real) do
    target[name] = value
  end
  assert(ok, err)
end

local function link(target, path)
  vim.fn.mkdir(target, "p")
  assert(uv.fs_symlink(target, path, { junction = true }))
end

return {
  ["reads every field"] = case(function(dir)
    cd(dir .. "/proj")
    edit("a.lua")
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one", "two", "three" })
    vim.bo.filetype = "lua"
    local snap = after("2G0l")
    same_path(dir .. "/proj/a.lua", snap.entity)
    snap.entity = nil
    eq({
      lineno = 2,
      cursorpos = 2,
      lines = 3,
      is_unsaved = true,
      language = "lua",
      alternate_project = "proj",
    }, snap)
  end),

  ["has no language without a file type"] = case(function(dir)
    buffer(dir, { "x" })
    vim.bo.filetype = ""
    eq(nil, snapshot.take().language)
  end),

  ["counts the cursor in UTF-16 units"] = case(function(dir)
    buffer(dir, { "héllo 🎉x" })
    eq({ 1, 1 }, at("0"))
    eq({ 1, 2 }, at("0l"))
    eq({ 1, 3 }, at("0ll"))
    eq({ 1, 7 }, at("06l"))
    eq({ 1, 9 }, at("0fx"))
  end),

  ["counts the cursor at the end of a line in insert mode"] = case(function(dir)
    buffer(dir, { "héllo 🎉x", "é🎉" })
    eq({ 1, 10 }, at("1GA"))
    eq({ 2, 4 }, at("2GA"))
    eq({ 2, 2 }, at("2G$i"))
  end),

  ["starts at 1 on an empty line"] = case(function(dir)
    buffer(dir, { "", "x", "" })
    eq({ 1, 1 }, at("1G"))
    eq({ 3, 1 }, at("3Gi"))
    eq({ 3, 1 }, at("3Gv"))
  end),

  ["accepts bytes that are not UTF-8"] = case(function(dir)
    buffer(dir, { "a\255bc", "\240\159", "a\195" })
    eq({ 1, 4 }, at("1G$"))
    eq({ 1, 5 }, at("1GA"))
    eq(2, after("2GA").lineno)
    eq(3, after("3GA").lineno)
  end),

  ["uses the start of a character selection, whichever way it was made"] = case(function(dir)
    buffer(dir, { "one", "é🎉two", "three", "four", "five six" })
    eq({ 2, 4 }, at("2G0llv5G$"))
    eq({ 2, 4 }, at("5G$v2G0ll"))
    eq({ 5, 3 }, at("5G0llv$"))
    eq({ 5, 3 }, at("5G$v0ll"))
    -- from the line break of line 1, down to line 3
    eq({ 1, 4 }, at("1G0v$oj"))
  end),

  ["uses the start of a select mode selection"] = case(function(dir)
    buffer(dir, { "one", "two", "three" })
    eq({ 2, 2 }, at("2G0lv3G$<C-G>"))
    eq({ 2, 2 }, at("3G$v2G0l<C-G>"))
    eq({ 2, 1 }, at("3G$V2G<C-G>"))
    eq({ 2, 2 }, at("2G0l<C-V>3G$<C-G>"))
  end),

  ["uses column 1 of the first line in line mode"] = case(function(dir)
    buffer(dir, { "one", "two", "three", "four", "five" })
    eq({ 2, 1 }, at("5G$V2G$"))
    eq({ 2, 1 }, at("2G$V5G$"))
    eq({ 2, 1 }, at("2G$V"))
  end),

  ["uses the earlier end in block mode"] = case(function(dir)
    buffer(dir, { "abcdef", "abcdef", "abcdef" })
    eq({ 1, 5 }, at("1G04l<C-V>3G0l"))
    eq({ 1, 5 }, at("3G0l<C-V>1G04l"))
    eq({ 2, 2 }, at("2G$<C-V>0l"))
  end),

  ["copes with a selected line that got shorter"] = case(function(dir)
    buffer(dir, { "abcdef", "abcdef" })
    local snap = after("1G$vj", function()
      vim.api.nvim_buf_set_lines(0, 0, 1, false, { "é" })
    end)
    eq({ 1, 2 }, { snap.lineno, snap.cursorpos })
  end),

  ["goes back to the cursor after a selection ends"] = case(function(dir)
    buffer(dir, { "one", "two", "three" })
    eq({ 3, 3 }, at("1G0v3G0ll<Esc>"))
  end),

  ["counts lines in the buffer, not in the file"] = case(function(dir)
    h.write(dir .. "/a.txt", "1\n2\n")
    edit(dir .. "/a.txt")
    eq(2, snapshot.take().lines)
    vim.api.nvim_buf_set_lines(0, -1, -1, false, { "3", "4", "5" })
    eq(5, snapshot.take().lines)
  end),

  ["is unsaved only while no file exists"] = case(function(dir)
    edit(dir .. "/new.txt")
    eq(true, snapshot.take().is_unsaved)
    vim.cmd("silent write")
    eq(false, snapshot.take().is_unsaved)
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "changed" })
    eq(false, snapshot.take().is_unsaved)
    assert(uv.fs_unlink(dir .. "/new.txt"))
    eq(true, snapshot.take().is_unsaved)
  end),

  ["skips buffers that are not files"] = case(function(dir)
    local function skipped()
      eq(nil, snapshot.path(vim.api.nvim_get_current_buf()))
      eq(nil, snapshot.take())
    end
    vim.cmd("enew")
    skipped()
    vim.cmd("silent help")
    skipped()
    vim.cmd("copen")
    skipped()
    for _, kind in ipairs({ "nofile", "nowrite", "prompt", "quickfix", "help" }) do
      vim.cmd("enew!")
      vim.api.nvim_buf_set_name(0, dir .. "/" .. kind)
      vim.bo.buftype = kind
      skipped()
    end
  end),

  ["skips a terminal"] = case(function()
    vim.cmd("enew")
    vim.api.nvim_open_term(0, {})
    eq("terminal", vim.bo.buftype)
    eq(nil, snapshot.take())
  end),

  ["skips scheme:// names"] = case(function()
    local names = {
      "oil:///tmp",
      "fugitive://x//0/a.lua",
      "git+ssh://x/a.lua",
      "s3://x/a.lua",
      "fugitive:\\\\x\\a.lua",
      "foo_bar://x",
      "my_plugin:///abs",
      "_x://y",
      "1pw://x",
    }
    for _, name in ipairs(names) do
      for _, kind in ipairs({ "", "acwrite" }) do
        local buf = vim.api.nvim_create_buf(true, false)
        vim.api.nvim_buf_set_name(buf, name)
        vim.bo[buf].buftype = kind
        eq(nil, snapshot.path(buf))
        vim.api.nvim_buf_delete(buf, { force = true })
      end
    end
  end),

  ["does not take a drive letter for a scheme"] = case(function(dir)
    if not windows then
      return
    end
    local plain = dir .. "/a.lua"
    for _, name in ipairs({ plain, (plain:gsub("/", "\\")), (plain:gsub("/", "//", 1)) }) do
      with(vim.api, {
        nvim_buf_get_name = function()
          return name
        end,
      }, function()
        eq(name, snapshot.path(0))
      end)
      snapshot.forget(0)
    end
  end),

  ["skips folders"] = case(function(dir)
    cd(dir .. "/folder")
    edit(dir .. "/folder")
    vim.bo.buftype = ""
    eq(nil, snapshot.take())
    edit(dir .. "/missing/")
    eq(nil, snapshot.take())
  end),

  ["skips a buffer that no longer exists"] = case(function()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_delete(buf, { force = true })
    eq(nil, snapshot.path(buf))
  end),

  ["accepts acwrite only when the file exists"] = case(function(dir)
    edit(dir .. "/a.txt")
    vim.bo.buftype = "acwrite"
    eq(nil, snapshot.path(0))
    eq(nil, snapshot.take())
    h.write(dir .. "/a.txt", "x\n")
    same_path(dir .. "/a.txt", snapshot.path(0))
    same_path(dir .. "/a.txt", snapshot.take().entity)
  end),

  ["gives NeoVim's own path, also for a buffer that is not current"] = case(function(dir)
    cd(dir)
    edit("sp ace é 🎉.lua")
    local buf = vim.api.nvim_get_current_buf()
    local name = vim.api.nvim_buf_get_name(buf)
    edit("other.lua")
    eq(name, snapshot.path(buf))
    same_path(dir .. "/sp ace é 🎉.lua", name)
    same_path(dir .. "/other.lua", snapshot.path(0))
  end),

  ["keeps the same path when the folder or 'shellslash' changes"] = case(function(dir)
    cd(dir .. "/one")
    edit("a.lua")
    local path = assert(snapshot.path(0))
    cd(dir .. "/two")
    eq(path, snapshot.path(0))
    if windows then
      local slash = vim.o.shellslash
      for _, value in ipairs({ not slash, slash }) do
        vim.o.shellslash = value
        eq(path, snapshot.path(vim.api.nvim_get_current_buf()))
      end
    end
  end),

  ["follows a rename"] = case(function(dir)
    edit(dir .. "/a.lua")
    same_path(dir .. "/a.lua", snapshot.path(0))
    vim.cmd("silent file " .. vim.fn.fnameescape(dir .. "/b.lua"))
    same_path(dir .. "/b.lua", snapshot.path(0))
  end),

  ["resolves a relative name once"] = case(function(dir)
    cd(dir .. "/one")
    vim.cmd("enew")
    local real = vim.api.nvim_buf_get_name
    vim.api.nvim_buf_get_name = function()
      return "sub/a.lua"
    end
    local ok, err = pcall(function()
      same_path(dir .. "/one/sub/a.lua", snapshot.path(0))
      cd(dir .. "/two")
      same_path(dir .. "/one/sub/a.lua", snapshot.path(0))
    end)
    vim.api.nvim_buf_get_name = real
    assert(ok, err)
  end),

  ["adds the drive to a Windows path without one"] = case(function(dir)
    if not windows then
      return
    end
    cd(dir)
    vim.cmd("enew")
    local real = vim.api.nvim_buf_get_name
    vim.api.nvim_buf_get_name = function()
      return "/hackatime-test-missing/a.lua"
    end
    local ok, path = pcall(snapshot.path, 0)
    vim.api.nvim_buf_get_name = real
    assert(ok, path)
    same_path(dir:sub(1, 2) .. "/hackatime-test-missing/a.lua", path)
  end),

  ["forgets a buffer, so its number can be used again"] = case(function(dir)
    cd(dir .. "/one")
    vim.cmd("enew")
    local buf = vim.api.nvim_get_current_buf()
    with(vim.api, {
      nvim_buf_get_name = function()
        return "a.lua"
      end,
    }, function()
      for _, number in ipairs({ buf, 0 }) do
        cd(dir .. "/one")
        same_path(dir .. "/one/a.lua", snapshot.path(buf))
        snapshot.forget(number)
        cd(dir .. "/two")
        same_path(dir .. "/two/a.lua", snapshot.path(buf))
        snapshot.forget(number)
      end
    end)
  end),

  ["names the working folder when the file is inside it"] = case(function(dir)
    eq("proj", project(dir .. "/proj", dir .. "/proj/a.lua"))
    eq("proj", project(dir .. "/proj", dir .. "/proj/deep/er/a.lua"))
    eq("My Prój 🎉", project(dir .. "/My Prój 🎉", dir .. "/My Prój 🎉/a.lua"))
    eq("a.b-c%d", project(dir .. "/a.b-c%d", dir .. "/a.b-c%d/a.lua"))
  end),

  ["has no project for a file outside the working folder"] = case(function(dir)
    eq(nil, project(dir .. "/proj", dir .. "/a.lua"))
    eq(nil, project(dir .. "/proj", dir .. "/proj-two/a.lua"))
    eq(nil, project(dir .. "/proj", dir .. "/proj/../other/a.lua"))
  end),

  ["ignores letter case on Windows only"] = case(function(dir)
    local other = dir .. "/PRÓJ/new/a.lua"
    eq(windows and "prój" or nil, project(dir .. "/prój", other))
  end),

  ["uses the folder of the window and the tab"] = case(function(dir)
    for _, name in ipairs({ "all", "tab", "win" }) do
      vim.fn.mkdir(dir .. "/" .. name, "p")
    end
    eq("all", project(dir .. "/all", dir .. "/all/a.lua"))
    vim.cmd("tabnew")
    vim.cmd.tcd(vim.fn.fnameescape(dir .. "/tab"))
    edit(dir .. "/tab/a.lua")
    eq("tab", snapshot.take().alternate_project)
    vim.cmd("split")
    vim.cmd.lcd(vim.fn.fnameescape(dir .. "/win"))
    edit(dir .. "/win/a.lua")
    eq("win", snapshot.take().alternate_project)
    vim.cmd("wincmd p")
    eq("tab", snapshot.take().alternate_project)
    vim.cmd("tabfirst")
    eq("all", snapshot.take().alternate_project)
  end),

  ["refuses the home folder and its common folders"] = case(function(dir)
    local home = dir .. "/me"
    fake_home(home)
    eq(nil, project(home, home .. "/a.lua"))
    for _, name in ipairs({ "Desktop", "Documents", "Downloads" }) do
      local folder = home .. "/" .. name
      eq(nil, project(folder, folder .. "/a.lua"))
      eq("proj", project(folder .. "/proj", folder .. "/proj/a.lua"))
      eq(name, project(home .. "/code/" .. name, home .. "/code/" .. name .. "/a.lua"))
    end
    eq("code", project(home .. "/code", home .. "/code/a.lua"))
  end),

  ["refuses home written another way"] = case(function(dir)
    local home = dir .. "/me"
    fake_home(home)
    uv.os_setenv("HOME", home .. "/")
    uv.os_setenv("USERPROFILE", windows and home:upper():gsub("/", "\\") .. "\\" or home .. "/")
    eq(nil, project(home, home .. "/a.lua"))
    eq(nil, project(home .. "/Desktop", home .. "/Desktop/a.lua"))
  end),

  ["refuses home when it is a link"] = case(function(dir)
    local home = dir .. "/me"
    vim.fn.mkdir(home, "p")
    assert(uv.fs_symlink(home, dir .. "/link", { junction = true }))
    uv.os_setenv("HOME", dir .. "/link")
    uv.os_setenv("USERPROFILE", dir .. "/link")
    eq(nil, project(home, home .. "/a.lua"))
    eq(nil, project(home .. "/Downloads", home .. "/Downloads/a.lua"))
  end),

  ["refuses common folders that are links"] = case(function(dir)
    local home, data = dir .. "/me", dir .. "/data"
    fake_home(home)
    link(data .. "/Papers", home .. "/Documents")
    link(data .. "/Cloud", home .. "/OneDrive - School")
    link(data .. "/Screen", data .. "/Cloud/Desktop")
    for _, folder in ipairs({ home .. "/Documents", data .. "/Papers", data .. "/Cloud", data .. "/Screen" }) do
      eq(nil, project(folder, folder .. "/a.lua"))
    end
    eq("proj", project(data .. "/Papers/proj", data .. "/Papers/proj/a.lua"))
    eq("data", project(data, data .. "/a.lua"))
  end),

  ["refuses OneDrive and its common folders"] = case(function(dir)
    local home = dir .. "/me"
    for _, name in ipairs({ "OneDrive", "OneDrive - School" }) do
      vim.fn.mkdir(home .. "/" .. name .. "/Desktop", "p")
      vim.fn.mkdir(home .. "/" .. name .. "/Documents", "p")
      vim.fn.mkdir(home .. "/" .. name .. "/Downloads", "p")
    end
    vim.fn.mkdir(home .. "/OneDriveTool", "p")
    fake_home(home)
    for _, name in ipairs({ "OneDrive", "OneDrive - School" }) do
      local drive = home .. "/" .. name
      eq(nil, project(drive, drive .. "/a.lua"))
      for _, sub in ipairs({ "Desktop", "Documents", "Downloads" }) do
        eq(nil, project(drive .. "/" .. sub, drive .. "/" .. sub .. "/a.lua"))
      end
      eq("proj", project(drive .. "/proj", drive .. "/proj/a.lua"))
      eq("proj", project(drive .. "/Desktop/proj", drive .. "/Desktop/proj/a.lua"))
    end
    eq("OneDriveTool", project(home .. "/OneDriveTool", home .. "/OneDriveTool/a.lua"))
    eq("OneDrive", project(home .. "/code/OneDrive", home .. "/code/OneDrive/a.lua"))
  end),

  ["reads the home folder at most once"] = case(function(dir)
    fake_home(dir .. "/me")
    cd(dir .. "/proj")
    edit("a.lua")
    local count, scandir = 0, uv.fs_scandir
    with(uv, {
      fs_scandir = function(...)
        count = count + 1
        return scandir(...)
      end,
    }, function()
      for _ = 1, 20 do
        snapshot.take()
      end
    end)
    assert(count <= 1, "read " .. count .. " times")
  end),

  ["refuses the root of a network share"] = case(function()
    if not windows then
      return
    end
    -- nothing here may reach for a real server
    local function share_project(cwd)
      local result
      with(uv, {
        fs_stat = function()
          return { type = "file" }
        end,
      }, function()
        with(vim.api, {
          nvim_buf_get_name = function()
            return "\\\\server\\share\\proj\\a.lua"
          end,
        }, function()
          with(vim.fn, {
            getcwd = function()
              return cwd
            end,
          }, function()
            result = snapshot.take().alternate_project
          end)
        end)
      end)
      return result
    end
    eq(nil, share_project("\\\\server\\share"))
    eq(nil, share_project("\\\\server\\share\\"))
    eq(nil, share_project("//SERVER/share"))
    eq("proj", share_project("\\\\server\\share\\proj"))
  end),

  ["with 'autochdir' the project is the folder NeoVim started in"] = function()
    local c = h.child()
    for _, file in ipairs({ "src/b.txt", "src/deep/c.txt" }) do
      h.write(c.dir .. "/" .. file, "one\n")
    end
    local function projects(first)
      local list = {}
      for i, beat in ipairs(c.beats()) do
        list[#list + 1] = i >= first and (beat.name .. " " .. (beat.project or "-")) or nil
      end
      return list
    end
    c.lua("vim.o.autochdir = true")
    c.keys(":e src/b.txt<CR>")
    eq("src", c.lua("return vim.fs.basename((vim.fn.getcwd():gsub('\\\\', '/')))"))
    c.keys(":e deep/c.txt<CR>")
    h.write(vim.fs.dirname(c.dir) .. "/out.txt", "one\n")
    c.keys(":e ../../../out.txt<CR>")
    eq({ "a.txt work", "b.txt work", "c.txt work", "out.txt -" }, projects(1))
    -- without it, the working folder of now is what counts
    c.lua("vim.o.autochdir = false")
    c.lua("vim.cmd.cd(vim.fn.fnameescape(...))", c.dir .. "/src")
    c.keys(":e deep/c.txt<CR>")
    eq({ "c.txt src" }, projects(5))
  end,

  ["with 'autochdir', the folder is known only if it was seen in time"] = function()
    for noted, expected in pairs({ [false] = "-", [true] = "work" }) do
      local c = h.child({ setup = false })
      h.write(c.dir .. "/src/b.txt", "one\n")
      if noted then
        c.lua("vim.g.hackatime_started_in = vim.fn.getcwd()")
      end
      c.lua("vim.o.autochdir = true; vim.cmd.edit('src/b.txt'); child.setup()")
      eq({ noted, expected }, { noted, c.last().project or "-" })
    end
  end,

  ["with 'autochdir', starting in the home folder gives no project"] = function()
    local c = h.child({ setup = false })
    h.write(c.dir .. "/src/b.txt", "one\n")
    c.lua([[
      vim.uv.os_setenv("HOME", ...)
      vim.uv.os_setenv("USERPROFILE", ...)
      vim.g.hackatime_started_in = ...
      vim.o.autochdir = true
      vim.cmd.edit("src/b.txt")
      child.setup()
    ]], c.dir)
    eq(nil, c.last().project)
  end,

  ["does not treat WAKATIME_HOME as the home folder"] = case(function(dir)
    uv.os_setenv("WAKATIME_HOME", dir .. "/proj")
    eq("proj", project(dir .. "/proj", dir .. "/proj/a.lua"))
  end),

  ["refuses a drive root"] = case(function(dir)
    local root = windows and dir:sub(1, 3) or "/"
    vim.cmd.cd(root)
    edit(root .. "hackatime-test-missing.lua")
    local snap = snapshot.take()
    same_path(root .. "hackatime-test-missing.lua", snap.entity)
    eq(nil, snap.alternate_project)
  end),

  ["stays quick in a very long file"] = case(function(dir)
    local lines = {}
    for i = 1, 100000 do
      lines[i] = "some line of text"
    end
    buffer(dir, lines)
    vim.cmd("normal! G$")
    local fastest = math.huge
    for _ = 1, 50 do
      local start = uv.hrtime()
      snapshot.take()
      fastest = math.min(fastest, (uv.hrtime() - start) / 1e6)
    end
    assert(fastest < 2, ("a snapshot took %.1f ms"):format(fastest))
  end),
}
