local uv = vim.uv
local M = {}
local made = {}

function M.eq(expected, actual)
  if not vim.deep_equal(expected, actual) then
    error(("expected %s, got %s"):format(vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

function M.tmpdir()
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir, "p")
  made[#made + 1] = dir
  return dir
end

function M.write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local fd = assert(uv.fs_open(path, "w", 420))
  assert(uv.fs_write(fd, text, 0))
  assert(uv.fs_close(fd))
end

-- removes every folder handed out by tmpdir
function M.cleanup()
  for _, dir in ipairs(made) do
    vim.fn.delete(dir, "rf")
  end
  made = {}
end

return M
