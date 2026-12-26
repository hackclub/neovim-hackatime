local h = require("helpers")
local config = require("hackatime.config")
local clock = require("hackatime.clock")
local uv = vim.uv
local eq = h.eq

local text = "[settings]\n; note\napi_url = https://x.test/a?b=c\ndebug=TRUE\n[other]\ndebug = false\n"

local function cfg(contents)
  h.write(config.file(), contents)
end

-- a home folder of our own, with WAKATIME_HOME out of the way
local function fake_home()
  local home, xdg = h.tmpdir(), h.tmpdir()
  uv.os_unsetenv("WAKATIME_HOME")
  uv.os_setenv("HOME", home)
  uv.os_setenv("USERPROFILE", home)
  uv.os_setenv("XDG_CONFIG_HOME", xdg)
  return home, xdg
end

local function with_options(fn)
  local saved = vim.deepcopy(config.options)
  local ok, err = pcall(fn)
  config.options = saved
  assert(ok, err)
end

local function check_values()
  eq("https://x.test/a?b=c", config.get("api_url"))
  eq(true, config.flag("debug", false))
  eq(true, config.flag("status_bar_enabled", true))
  eq(false, config.has_key())
end

return {
  ["reads settings"] = function()
    cfg(text)
    check_values()
  end,

  ["reads Windows line endings and a byte-order mark"] = function()
    cfg("\239\187\191" .. text:gsub("\n", "\r\n"))
    check_values()
  end,

  ["trims, skips comments and matches any letter case"] = function()
    cfg("  [Settings]  \n\n  # api_url = no\n ; debug = true\n  API_URL =  https://y.test  \nDebug = False\nproxy =\n")
    eq("https://y.test", config.get("api_url"))
    eq("https://y.test", config.get("Api_Url"))
    eq(false, config.flag("debug", true))
    eq(nil, config.get("proxy"))
  end,

  ["ignores keys outside settings"] = function()
    cfg("api_key = a\n[other]\napi_key = b\n")
    eq(nil, config.get("api_key"))
    eq(false, config.has_key())
  end,

  ["uses the default for a flag it cannot read"] = function()
    cfg("[settings]\ndebug = maybe\n")
    eq(true, config.flag("debug", true))
    eq(false, config.flag("debug", false))
  end,

  ["missing file gives nothing and is not created"] = function()
    eq(nil, config.get("api_url"))
    eq(false, config.has_key())
    eq(nil, uv.fs_stat(config.file()))
  end,

  ["notices a rewritten or removed file"] = function()
    cfg("[settings]\napi_url = one\n")
    eq("one", config.get("api_url"))
    cfg("[settings]\napi_url = three\n")
    eq("three", config.get("api_url"))
    assert(uv.fs_unlink(config.file()))
    eq(nil, config.get("api_url"))
  end,

  ["re-reads only when the modified time or size changes"] = function()
    local function put(value, mtime)
      cfg("[settings]\napi_url = " .. value .. "\n")
      assert(uv.fs_utime(config.file(), mtime, mtime))
    end
    put("aaa", 1700000000)
    eq("aaa", config.get("api_url"))
    put("bbb", 1700000000)
    eq("aaa", config.get("api_url"))
    put("ccc", 1700000000.5)
    eq("ccc", config.get("api_url"))
  end,

  ["re-reads when only the size changes"] = function()
    local function put(value)
      cfg("[settings]\napi_url = " .. value .. "\n")
      assert(uv.fs_utime(config.file(), 1700000000, 1700000000))
    end
    put("aaa")
    eq("aaa", config.get("api_url"))
    put("bbbb")
    eq("bbbb", config.get("api_url"))
  end,

  ["strips surrounding quotes"] = function()
    cfg([==[
[settings]
a = "https://x.test/a"
b = 'two words'
c = ""'mixed'
d = it's "here" now
e = ""
debug = "true"
]==])
    eq("https://x.test/a", config.get("a"))
    eq("two words", config.get("b"))
    eq("mixed", config.get("c"))
    eq([[it's "here" now]], config.get("d"))
    eq(nil, config.get("e"))
    eq(true, config.flag("debug", false))
  end,

  ["cuts a value at # or ; like the uploader"] = function()
    cfg([==[
[settings]
a = plain # note
b = plain ; note
c = https://x.test/a#part
d = https://x.test/a?b=1;c=2
e = "quoted # inside"
f = # only a note
debug = true # note
]==])
    eq("plain", config.get("a"))
    eq("plain", config.get("b"))
    eq("https://x.test/a", config.get("c"))
    eq("https://x.test/a?b=1", config.get("d"))
    eq("quoted", config.get("e"))
    eq(nil, config.get("f"))
    eq(true, config.flag("debug", false))
  end,

  ["keeps # and ; in backtick and triple-quoted values"] = function()
    cfg([==[
[settings]
a = `http://u:p#w@h:1`
b = """http://u:p#w@h:1"""
c = `plain`
d = `x;y` # note
e = `"quoted#"`
]==])
    eq("http://u:p#w@h:1", config.get("a"))
    eq("http://u:p#w@h:1", config.get("b"))
    eq("plain", config.get("c"))
    eq("x;y", config.get("d"))
    eq("quoted#", config.get("e"))
  end,

  ["reads an unclosed backtick or triple quote as nothing"] = function()
    cfg([==[
[settings]
a = `http://u:p#w@h:1
b = """half
c = after
]==])
    eq(nil, config.get("a"))
    eq(nil, config.get("b"))
    eq("after", config.get("c"))
  end,

  ["has_key accepts a key, a vault command or the environment"] = function()
    cfg("[settings]\napi_key = abc\n")
    eq(true, config.has_key())
    cfg("[settings]\napi_key_vault_cmd = pass show x\n")
    eq(true, config.has_key())
    cfg("[settings]\napi_key =\n")
    eq(false, config.has_key())
    uv.os_setenv("WAKATIME_API_KEY", "abc")
    eq(true, config.has_key())
  end,

  ["has_key accepts the apikey spelling"] = function()
    cfg("[settings]\napikey = abc\n")
    eq(true, config.has_key())
  end,

  ["home and resources follow WAKATIME_HOME"] = function()
    local dir = uv.os_getenv("WAKATIME_HOME")
    eq(dir, config.home())
    eq(dir .. "/.wakatime", config.resources())
    local home = fake_home()
    eq(home, config.home())
    eq(home .. "/.wakatime", config.resources())
  end,

  ["expands a leading ~ in WAKATIME_HOME"] = function()
    local home = fake_home()
    for value, expected in pairs({
      ["~"] = home,
      ["~/waka"] = home .. "/waka",
      ["~\\waka/"] = home .. "\\waka",
    }) do
      uv.os_setenv("WAKATIME_HOME", value)
      eq(expected, config.home())
      eq(expected .. "/.wakatime", config.resources())
      eq(expected .. "/.wakatime.cfg", config.file())
    end
  end,

  ["treats ~name in WAKATIME_HOME as unset, like the uploader"] = function()
    local home, xdg = fake_home()
    h.write(xdg .. "/wakatime/wakatime.cfg", "")
    uv.os_setenv("WAKATIME_HOME", "~someone/waka")
    eq(home, config.home())
    eq(xdg .. "/wakatime/wakatime.cfg", config.file())
  end,

  ["file is in WAKATIME_HOME even if it does not exist"] = function()
    local dir = uv.os_getenv("WAKATIME_HOME")
    local home = fake_home()
    h.write(home .. "/.wakatime.cfg", "")
    uv.os_setenv("WAKATIME_HOME", dir)
    eq(dir .. "/.wakatime.cfg", config.file())
  end,

  ["file prefers an existing one in the home folder"] = function()
    local home, xdg = fake_home()
    h.write(home .. "/.wakatime.cfg", "")
    h.write(xdg .. "/wakatime/wakatime.cfg", "")
    eq(home .. "/.wakatime.cfg", config.file())
  end,

  ["file falls back to XDG_CONFIG_HOME"] = function()
    local _, xdg = fake_home()
    h.write(xdg .. "/wakatime/wakatime.cfg", "[settings]\napi_url = xdg\n")
    eq(xdg .. "/wakatime/wakatime.cfg", config.file())
    eq("xdg", config.get("api_url"))
  end,

  ["file looks in .config when XDG_CONFIG_HOME is unset or relative"] = function()
    local home = fake_home()
    local path = home .. "/.config/wakatime/wakatime.cfg"
    h.write(path, "")
    uv.os_unsetenv("XDG_CONFIG_HOME")
    eq(path, config.file())
    uv.os_setenv("XDG_CONFIG_HOME", "relative")
    eq(path, config.file())
  end,

  ["file is in the home folder when there is none"] = function()
    local home = fake_home()
    eq(home .. "/.wakatime.cfg", config.file())
  end,

  ["internal_file is in .wakatime, but not when WAKATIME_HOME is set"] = function()
    eq(uv.os_getenv("WAKATIME_HOME") .. "/wakatime-internal.cfg", config.internal_file())
    local home = fake_home()
    eq(home .. "/.wakatime/wakatime-internal.cfg", config.internal_file())
    uv.os_setenv("WAKATIME_HOME", "~/Zoë's files")
    eq(home .. "/Zoë's files/wakatime-internal.cfg", config.internal_file())
  end,

  ["WAKATIME_HOME with ~ uses HOME before USERPROFILE, like the uploader"] = function()
    local home = h.tmpdir()
    uv.os_setenv("HOME", home)
    uv.os_setenv("USERPROFILE", h.tmpdir())
    uv.os_setenv("WAKATIME_HOME", "~/files")
    eq(home .. "/files/wakatime-internal.cfg", config.internal_file())
    eq(home .. "/files/.wakatime.cfg", config.file())
  end,

  ["internal finds what the uploader finds"] = function()
    for text, expected in pairs({
      ["[internal]\ndate = 1"] = "1",
      ["[internal]\ndate: 2026-01-02T03:04:05Z\n"] = "2026-01-02T03:04:05Z",
      ["\239\187\191; note\r\n[other]\r\ndate = 1\r\n[internal] ; note\r\nx=2\r\nDATE=2\r\ndate=3 ; note\r\n"] = "3",
      ["[internal]\n  date = 1\n"] = "1",
      ["[internal]\nx = 1\n\n  date = 2\n"] = "2",
      ["[internal]\nx = 1\n  ; note\ndate = 2\n"] = "2",
      ["[internal]\nno value\n= 1\ndate = 2\n"] = "2",
      ["[internal]\nx = 1 \\\n[other]\ndate = 2\n"] = "2",
      ["[internal]\nx = \"\"\"1\n  date = 2\n[other]\n\"\"\"\ndate = 3\n"] = "3",
      ["[internal]\nx = `1\n[other]\n` ; note\ndate = 3\n"] = "3",
      ["[internal]\nx = `[other]`\ndate = '3'\n"] = "3",
      ["[internal]\ndate = `3`\n"] = "3",
      ["[internal]\ndate = 1\n[internal]\ndate = 2\n"] = "2",
      ["[Internal]\ndate =\n[internal]\ndate = 2\n"] = "2",
    }) do
      h.write(config.internal_file(), text)
      eq({ text, expected, false }, { text, config.internal("date") })
    end
  end,

  ["internal finds nothing the uploader would not find"] = function()
    for _, text in ipairs({
      "date = 1\n",
      "[settings]\ndate = 1\n",
      "[internal]\n",
      "[internal]\ndate\n",
      "[internal]\ndate =\n",
      "[internal]\ndate = ; 1\n",
      "[internal]\ndate = \"\"\n",
      "[internal]\ndate = \"\n",
      "[internal]\ndate = ``\n",
      "[internal]\ndate = \194\160\n",
      "[internal]\ndate = %(x)s\n",
      "[internal]\nx =\ndate = 1%(x)s\n",
      "[internal]\nx = \194\160`1\ndate = 1\n`\n",
      "[internal]\nx = \194\160\"\"\"1\ndate = 1\n\"\"\"\n",
      "[internal]\n; date = 1\n",
      "[ internal ]\ndate = 1\n",
      "[internal] ; see [1]\ndate = 1\n",
      "[internal]\nx = 1\n  date = 1\n",
      "[internal]\nx =\n\tdate = 1\n",
      "[internal]\nx = 1\n \n  date = 1\n",
      "[internal]\nx = 1\n  ; note\n  date = 1\n",
      "[internal]\nx = 1 \\\ndate = 1\n",
      "[internal]\r\nx = 1 \\ \r\ndate = 1\r\n",
      "[internal]\nx = 1 ; note \\\ndate = 1\n",
      "[internal]\nx = 1 \\\ny \\\ndate = 1\n",
      "[internal]\nx = 1 \\\194\160\ndate = 1\n",
      "[internal]\nx = \"\"\"1\ndate = 1\n\"\"\"\n",
      "[internal]\nx = `1\ndate = 1\n`\n",
      "[internal]\nx = `1\n` \\\ndate = 1\n`\n",
      "[internal]\n[other] ; note\ndate = 1\n",
      "[internal]\n[other] x\ndate = 1\n",
      "[internal]\n\194\160[other]\ndate = 1\n",
      "[internal]\n[other\ndate = 1\n",
      "[other]\n\"x\" = 1 \\\n[internal]\ndate = 1\n",
      "[internal]\n\"date\" = 1\n",
      "[internal]\ndate = 1\ndate =\n",
      "[Internal]\ndate = 1\n[internal]\ndate =\n",
      "[INTERNAL]\nx = 1\n[internal]\nDATE = 1\n",
      "[INTERNAL]\r\n\\\r\nx = 1 \\ \r\n[other\r\ndate = 1\r\n",
      "[Internal]\ndate = 1\n",
      "[internal]\nDATE = 1\n",
      "[Internal]\ndate = 1\n[internal]\nx = 1\n",
      "\255\254[\0i\0n\0t\0",
    }) do
      h.write(config.internal_file(), text)
      eq({ text, nil, false }, { text, config.internal("date") })
    end
  end,

  ["internal tells a missing file from one it cannot read"] = function()
    eq({ nil, false }, { config.internal("date") })
    h.write(config.internal_file(), "")
    eq({ nil, false }, { config.internal("date") })
    vim.fn.delete(config.internal_file())
    vim.fn.mkdir(config.internal_file())
    eq({ nil, true }, { config.internal("date") })
  end,

  ["options start with the defaults"] = function()
    eq({ cli = "hackatime", ai_transcripts = true }, config.options)
    eq(nil, config.options.cli_path)
  end,

  ["apply merges options"] = function()
    with_options(function()
      config.apply()
      config.apply({ cli_path = "/bin/x" })
      config.apply({ ai_transcripts = false })
      eq({ cli = "hackatime", cli_path = "/bin/x", ai_transcripts = false }, config.options)
    end)
  end,

  ["apply rejects unknown names and wrong types"] = function()
    with_options(function()
      for name, value in pairs({ clii = "x", cli = 1, cli_path = false, ai_transcripts = "no" }) do
        local ok, err = pcall(config.apply, { [name] = value })
        eq(false, ok)
        assert(err:find(name, 1, true), err)
      end
      local ok = pcall(config.apply, { cli = "wakatime", clii = "x" })
      eq(false, ok)
      eq("hackatime", config.options.cli)
      eq(false, (pcall(config.apply, "x")))
    end)
  end,

  ["apply only takes a known cli"] = function()
    with_options(function()
      config.apply({ cli = "wakatime" })
      eq("wakatime", config.options.cli)
      config.apply({ cli = "hackatime" })
      eq("hackatime", config.options.cli)
      for _, value in ipairs({ "", "Wakatime", "other" }) do
        local ok, err = pcall(config.apply, { cli = value, ai_transcripts = false })
        eq(false, ok)
        assert(err:find("'cli'", 1, true), err)
      end
      -- the mistake keeps the opt-out next to it
      eq({ cli = "hackatime", ai_transcripts = false }, config.options)
    end)
  end,

  ["a mistake never loses the choice to turn AI logs off"] = function()
    for label, opts in pairs({
      ["with another option"] = { ai_transcripts = false, cli_pth = "x" },
      ["with a wrong type"] = { ai_transcripts = false, cli = 1 },
      ["as text"] = { ai_transcripts = "false" },
      ["as a number"] = { ai_transcripts = 0 },
      ["as vim.NIL"] = { ai_transcripts = vim.NIL },
    }) do
      with_options(function()
        eq({ label, false }, { label, (pcall(config.apply, opts)) })
        eq({ label, false }, { label, config.options.ai_transcripts })
        -- as when the plugin starts by itself afterwards, or for another option
        config.apply()
        config.apply({ cli = "wakatime" })
        eq({ label, false }, { label, config.options.ai_transcripts })
        -- a mistake does not turn them on either; only a correct call does
        pcall(config.apply, { ai_transcripts = true, cli_pth = "x" })
        eq({ label, false }, { label, config.options.ai_transcripts })
        config.apply({ ai_transcripts = true })
        eq({ label, true }, { label, config.options.ai_transcripts })
      end)
    end
    with_options(function()
      eq(false, (pcall(config.apply, { cli_pth = "x" })))
      eq(true, config.options.ai_transcripts)
    end)
  end,

  ["clock gives the current time in seconds"] = function()
    assert(math.abs(clock.now() - os.time()) < 2)
  end,
}
