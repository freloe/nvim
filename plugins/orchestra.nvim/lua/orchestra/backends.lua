-- Backend definitions. A backend maps (prompt, opts) -> argv for a non-interactive CLI run.
-- Add your own via setup({ backends = { mine = { cmd = {...} } } }).
local M = {}

---@class orchestra.Backend
---@field cmd string[]|fun(prompt:string, opts:table):string[]  command; if a table, prompt is appended (or substituted for "{prompt}")
---@field executable? string  binary to check for availability (defaults to cmd[1])
---@field stdin? boolean  send prompt on stdin instead of argv

M.defaults = {
  copilot = { cmd = { "copilot", "-p", "{prompt}" } },
  claude = { cmd = { "claude", "-p", "{prompt}" } },
  gemini = { cmd = { "gemini", "-p", "{prompt}" } },
}

M.registry = vim.deepcopy(M.defaults)

function M.setup(user)
  M.registry = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), user or {})
  for name, b in pairs(M.registry) do
    if b == false then
      M.registry[name] = nil
    end
  end
end

function M.names()
  local names = vim.tbl_keys(M.registry)
  table.sort(names)
  return names
end

function M.available(name)
  local b = M.registry[name]
  if not b then
    return false
  end
  local exe = b.executable
  if not exe and type(b.cmd) == "table" then
    exe = b.cmd[1]
  end
  return exe == nil or vim.fn.executable(exe) == 1
end

---@return string[]|nil argv, string|nil stdin, string|nil err
function M.build(name, prompt, opts)
  local b = M.registry[name]
  if not b then
    return nil, nil, "unknown backend: " .. name
  end
  if not M.available(name) then
    return nil, nil, ("backend '%s' is not installed (executable not found)"):format(name)
  end
  local argv
  if type(b.cmd) == "function" then
    argv = b.cmd(prompt, opts or {})
  else
    argv = {}
    local substituted = false
    for _, a in ipairs(b.cmd) do
      if a == "{prompt}" then
        argv[#argv + 1] = prompt
        substituted = true
      else
        argv[#argv + 1] = a
      end
    end
    if not substituted and not b.stdin then
      argv[#argv + 1] = prompt
    end
  end
  return argv, b.stdin and prompt or nil, nil
end

return M
