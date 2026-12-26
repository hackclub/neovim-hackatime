-- stands in for the uploader: writes down what it was given
local uv = vim.uv

if arg[1] == "--help" then
  io.stdout:write(uv.os_getenv("FAKE_CLI_HELP") or "")
  os.exit(0)
end

local run = { args = {}, stdin = io.read("*a") }
for i = 1, #arg do
  run.args[i] = arg[i]
end

local fd = assert(uv.fs_open(assert(uv.os_getenv("FAKE_CLI_LOG")), "a", 420))
uv.fs_write(fd, vim.json.encode(run) .. "\n")
uv.fs_close(fd)

uv.sleep(tonumber(uv.os_getenv("FAKE_CLI_SLEEP") or "") or 0)
os.exit(tonumber(uv.os_getenv("FAKE_CLI_EXIT") or "") or 0)
