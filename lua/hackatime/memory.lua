local M = {}

local function path(name)
  return vim.fn.stdpath("state") .. "/" .. name
end

function M.read(name, fields)
  local ok, saved = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path(name)), "\n"))
  end)
  local memory = {}
  for field, kind in pairs(ok and type(saved) == "table" and fields or {}) do
    memory[field] = type(saved[field]) == kind and saved[field] or nil
  end
  return memory
end

function M.write(name, memory)
  local ok, result = pcall(function()
    vim.fn.mkdir(vim.fn.stdpath("state"), "p")
    return vim.fn.writefile({ vim.json.encode(memory) }, path(name))
  end)
  return ok and result == 0
end

return M
