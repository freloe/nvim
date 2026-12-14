local backends = require("orchestra.backends")
local agent = require("orchestra.agent")
local ui = require("orchestra.ui")

local M = {}
local with_context

M.config = {
  default_backend = "copilot",
  open_on_start = true, -- open the agent's output window when it starts
  backends = {},
  orchestrator = {
    backend = nil, -- planner backend (defaults to default_backend)
    max_agents = 6, -- sub-agents per round
    max_rounds = 4, -- planner <-> workers iterations
  },
}

local default_file = vim.fn.stdpath("data") .. "/orchestra_default"

function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  backends.setup(M.config.backends)
  local f = io.open(default_file)
  if f then
    local saved = vim.trim(f:read("*a"))
    f:close()
    if backends.registry[saved] then
      M.config.default_backend = saved
    end
  end
end

function M.set_default(name)
  if not backends.registry[name] then
    return vim.notify("orchestra: unknown backend " .. name, vim.log.levels.ERROR)
  end
  M.config.default_backend = name
  local f = io.open(default_file, "w")
  if f then
    f:write(name)
    f:close()
  end
  vim.notify("orchestra: default backend set to " .. name)
end

--- Spawn an orchestrator agent that plans and delegates to sub-agents.
function M.orchestrate(prompt, ctx)
  local function go(p)
    local s = require("orchestra.orchestrator").start(with_context(p, ctx))
    if s then
      ui.dashboard()
    end
  end
  if prompt and vim.trim(prompt) ~= "" then
    return go(prompt)
  end
  vim.ui.input({ prompt = "Orchestrate: " }, function(input)
    if input and input ~= "" then
      go(input)
    end
  end)
end

--- Build prompt text, optionally embedding a visual range / buffer context.
---@param prompt string
---@param ctx? { range?: {integer,integer}, buf?: integer }
with_context = function(prompt, ctx)
  if not ctx or not ctx.range then
    return prompt
  end
  local buf = ctx.buf or 0
  local lines = vim.api.nvim_buf_get_lines(buf, ctx.range[1] - 1, ctx.range[2], false)
  local name = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":.")
  return ("%s\n\nContext (%s, lines %d-%d):\n```%s\n%s\n```"):format(
    prompt, name, ctx.range[1], ctx.range[2], vim.bo[buf].filetype, table.concat(lines, "\n")
  )
end

local function open(a)
  if a and M.config.open_on_start then
    local cur = vim.api.nvim_get_current_win()
    ui.open_output(a)
    vim.api.nvim_set_current_win(cur)
  end
end

---@param backend string
function M.run(backend, prompt, ctx)
  local a = agent.start(backend, with_context(prompt, ctx), { label = prompt })
  open(a)
  return a
end

--- Same prompt to many backends in parallel.
function M.broadcast(prompt, ctx, names)
  names = names or vim.tbl_filter(backends.available, backends.names())
  local full = with_context(prompt, ctx)
  local started = {}
  for _, name in ipairs(names) do
    local a = agent.start(name, full, { label = prompt })
    if a then
      started[#started + 1] = a
      open(a)
    end
  end
  return started
end

--- Sequential pipeline: each stage receives the previous stage's output.
function M.chain(names, prompt, ctx)
  local function step(i, previous)
    if i > #names then
      return
    end
    local p
    if previous then
      p = ("%s\n\nOutput from previous agent (%s):\n%s"):format(prompt, names[i - 1], previous)
    else
      p = with_context(prompt, ctx)
    end
    local a = agent.start(names[i], p, {
      label = ("[%d/%d] %s"):format(i, #names, prompt),
      on_exit = function(done)
        if done.status == "done" then
          step(i + 1, agent.result(done))
        else
          vim.notify(("orchestra: chain stopped, #%d %s"):format(done.id, done.status), vim.log.levels.WARN)
        end
      end,
    })
    open(a)
  end
  step(1, nil)
end

function M.dashboard()
  ui.dashboard()
end

function M.kill_all()
  local orch = package.loaded["orchestra.orchestrator"]
  if orch then
    for _, s in pairs(orch.sessions) do
      orch.kill(s)
    end
  end
  for _, a in pairs(agent.agents) do
    agent.kill(a)
  end
end

-- Command plumbing ---------------------------------------------------------

local function ctx_from(cmd)
  if cmd.range > 0 then
    return { range = { cmd.line1, cmd.line2 }, buf = vim.api.nvim_get_current_buf() }
  end
end

local function with_prompt(text, fn)
  if text and vim.trim(text) ~= "" then
    return fn(text)
  end
  vim.ui.input({ prompt = "Prompt: " }, function(input)
    if input and input ~= "" then
      fn(input)
    end
  end)
end

local function complete_backends()
  return backends.names()
end

function M.create_commands()
  -- :Orchestra[Run] [backend] prompt   (backend optional if first word matches one)
  vim.api.nvim_create_user_command("OrchestraRun", function(cmd)
    local first, rest = cmd.args:match("^(%S+)%s*(.*)$")
    local backend = M.config.default_backend
    local text = cmd.args
    if first and backends.registry[first] then
      backend, text = first, rest
    end
    local ctx = ctx_from(cmd)
    with_prompt(text, function(p) M.run(backend, p, ctx) end)
  end, { nargs = "*", range = true, complete = complete_backends, desc = "Run an agent" })

  -- :OrchestraBroadcast [b1,b2] prompt   -- all available backends if list omitted
  vim.api.nvim_create_user_command("OrchestraBroadcast", function(cmd)
    local first, rest = cmd.args:match("^(%S+)%s*(.*)$")
    local names, text = nil, cmd.args
    if first and first:find(",") or (first and backends.registry[first]) then
      names, text = vim.split(first, ",", { trimempty = true }), rest
    end
    local ctx = ctx_from(cmd)
    with_prompt(text, function(p) M.broadcast(p, ctx, names) end)
  end, { nargs = "*", range = true, desc = "Run a prompt on several backends in parallel" })

  -- :OrchestraChain b1,b2,b3 prompt
  vim.api.nvim_create_user_command("OrchestraChain", function(cmd)
    local first, rest = cmd.args:match("^(%S+)%s*(.*)$")
    if not first then
      return vim.notify("usage: :OrchestraChain backend1,backend2 prompt", vim.log.levels.ERROR)
    end
    local names = vim.split(first, ",", { trimempty = true })
    for _, n in ipairs(names) do
      if not backends.registry[n] then
        return vim.notify("orchestra: unknown backend " .. n, vim.log.levels.ERROR)
      end
    end
    local ctx = ctx_from(cmd)
    with_prompt(rest, function(p) M.chain(names, p, ctx) end)
  end, { nargs = "+", range = true, desc = "Pipe output through backends sequentially" })

  vim.api.nvim_create_user_command("OrchestraOrchestrate", function(cmd)
    M.orchestrate(cmd.args, ctx_from(cmd))
  end, { nargs = "*", range = true, desc = "Spawn an orchestrator agent that delegates to sub-agents" })

  vim.api.nvim_create_user_command("OrchestraSetDefault", function(cmd)
    if cmd.args ~= "" then
      return M.set_default(cmd.args)
    end
    vim.ui.select(backends.names(), { prompt = "Default backend (now: " .. M.config.default_backend .. ")" }, function(choice)
      if choice then
        M.set_default(choice)
      end
    end)
  end, { nargs = "?", complete = complete_backends, desc = "Set the default backend" })

  vim.api.nvim_create_user_command("OrchestraList", function() M.dashboard() end, { desc = "Agent dashboard" })
  vim.api.nvim_create_user_command("OrchestraKillAll", function() M.kill_all() end, { desc = "Stop all agents" })
end

return M
