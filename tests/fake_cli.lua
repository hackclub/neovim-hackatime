-- stands in for the uploader: writes down what it was given
local uv = vim.uv

local function env(name)
  return uv.os_getenv(name) or ""
end

local function write_down(path, run)
  local fd = assert(uv.fs_open(path, "a", 420))
  uv.fs_write(fd, vim.json.encode(run) .. "\n")
  uv.fs_close(fd)
end

if arg[1] == "--help" then
  io.stdout:write(env("FAKE_CLI_HELP"))
  os.exit(0)
elseif arg[1] == "--version" then
  io.stdout:write("v9.8.7\n")
  os.exit(0)
elseif arg[1] == "--today" then
  -- in a file of its own, as these runs are not heartbeats
  write_down(assert(uv.os_getenv("FAKE_CLI_LOG")) .. ".today", vim.list_slice(arg))
  io.stdout:write(env("FAKE_CLI_TODAY"), "\n")
  os.exit(tonumber(env("FAKE_CLI_EXIT")) or 0)
elseif arg[1] == "--config" then
  -- --config <file> --config-section <section> --config-write <key>=<value>
  write_down(assert(uv.os_getenv("FAKE_CLI_LOG")) .. ".config", vim.list_slice(arg))
  uv.sleep(tonumber(env("FAKE_CLI_WRITE_SLEEP")) or 0)
  io.stdout:write(env("FAKE_CLI_WRITE_PRINTS"))
  if env("FAKE_CLI_WRITE_EXIT") ~= "" then
    os.exit(tonumber(env("FAKE_CLI_WRITE_EXIT")))
  end
  local fd = uv.fs_open(arg[2], "r", 0)
  local old = fd and uv.fs_read(fd, uv.fs_fstat(fd).size, 0) or ""
  if fd then
    uv.fs_close(fd)
  end
  vim.fn.mkdir(vim.fs.dirname(arg[2]), "p")
  fd = assert(uv.fs_open(arg[2], "w", 384))
  uv.fs_write(fd, ("%s\n[%s]\n%s\n"):format(old, arg[4], (arg[6]:gsub("=", " = ", 1))))
  uv.fs_close(fd)
  os.exit(0)
end

local run = { args = {}, stdin = io.read("*a") }
for i = 1, #arg do
  run.args[i] = arg[i]
end
write_down(assert(uv.os_getenv("FAKE_CLI_LOG")), run)

uv.sleep(tonumber(env("FAKE_CLI_SLEEP")) or 0)
os.exit(tonumber(env("FAKE_CLI_EXIT")) or 0)
