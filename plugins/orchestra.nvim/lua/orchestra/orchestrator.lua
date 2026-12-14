-- Orchestrator: one planner agent decomposes a task into sub-agents (possibly on different
-- backends), the plugin runs them (respecting depends_on), then feeds results back to the
-- planner until it produces a final answer.
--
-- Protocol: the planner replies with a fenced ```orchestra JSON block:
--   {"spawn":[{"id":"a","backend":"claude","prompt":"...","depends_on":["b"]}]}
-- Any reply without such a block is treated as the final answer.
local agent_mod = require("orchestra.agent")
local backends = require("orchestra.backends")

local M = {}
M.sessions = {}
local next_id = 1

local MAX_RESULT = 8000

local function cfg()
  return require("orchestra").config
end

local function refresh()
  local ui = package.loaded["orchestra.ui"]
  if ui then
    ui.refresh()
  end
end

local function clip(s)
  if #s > MAX_RESULT then
    return s:sub(1, MAX_RESULT) .. "\n[...truncated]"
  end
  return s
end

local SYSTEM = [[
You are the ORCHESTRATOR of a team of AI coding agents working in the current directory.
You can delegate work by spawning sub-agents. Each sub-agent runs independently with its own
prompt, so make every prompt fully self-contained (they cannot see this conversation).

Available backends: %s

To spawn agents, reply with ONE fenced block and nothing essential outside it:

```orchestra
{"spawn":[
  {"id":"research","backend":"%s","prompt":"complete standalone instructions"},
  {"id":"impl","backend":"%s","prompt":"...","depends_on":["research"]}
]}
```

Rules:
- "id" must be unique; "depends_on" is optional and lists ids whose output is appended to that agent's prompt.
- Agents without dependencies run in parallel. Spawn at most %d agents per round.
- Choose backends deliberately; use different ones for independent verification when useful.
- After the agents finish you will receive all their outputs and may spawn more (round %d of %d).
- When the task is complete (or you need no helpers), reply with the final answer as plain text WITHOUT an orchestra block.
%s]]

local function build_prompt(s)
  local names = vim.tbl_filter(backends.available, backends.names())
  local c = cfg()
  local default = c.default_backend
  local last = s.round >= c.orchestrator.max_rounds
  local sys = SYSTEM:format(
    table.concat(names, ", "), default, names[2] or default, c.orchestrator.max_agents,
    s.round, c.orchestrator.max_rounds,
    last and "- THIS IS THE LAST ROUND: you must now give the final answer; spawning is disabled.\n" or ""
  )
  return sys .. "\n\n=== TASK ===\n" .. s.task .. "\n" .. table.concat(s.history, "\n")
end

local function parse(text)
  local last
  for body in text:gmatch("```orchestra%s*\n(.-)\n```") do
    last = body
  end
  if not last then
    return nil
  end
  local ok, data = pcall(vim.json.decode, last)
  if ok and type(data) == "table" and type(data.spawn) == "table" and #data.spawn > 0 then
    return data.spawn
  end
  return nil
end

local plan -- forward

local function finish(s, status, final)
  s.status = status
  s.final = final
  s.elapsed = (vim.uv.hrtime() - s.started) / 1e9
  refresh()
  vim.notify(("orchestra: orchestration #%d %s"):format(s.id, status), status == "done" and vim.log.levels.INFO or vim.log.levels.WARN)
end

local function run_workers(s, specs)
  local c = cfg()
  local tasks, by_id = {}, {}
  for i, sp in ipairs(specs) do
    if #tasks >= c.orchestrator.max_agents then
      break
    end
    local id = tostring(sp.id or ("t" .. i))
    if not by_id[id] and type(sp.prompt) == "string" then
      local b = sp.backend
      if not (b and backends.registry[b] and backends.available(b)) then
        b = c.default_backend
      end
      local t = { id = id, backend = b, prompt = sp.prompt, deps = sp.depends_on or {}, state = "pending" }
      tasks[#tasks + 1] = t
      by_id[id] = t
    end
  end
  if #tasks == 0 then
    s.history[#s.history + 1] = "\n=== SYSTEM ===\nYour spawn block had no valid tasks. Give the final answer or fix it."
    return plan(s)
  end

  s.status = "working"
  s.round_tasks = tasks

  local function deps_done(t)
    for _, d in ipairs(t.deps) do
      local dt = by_id[d]
      if dt and dt.state ~= "done" then
        return false
      end
    end
    return true
  end

  local function all_done()
    for _, t in ipairs(tasks) do
      if t.state ~= "done" then
        return false
      end
    end
    return true
  end

  local pump
  local function start(t)
    t.state = "running"
    local p = t.prompt
    local extra = {}
    for _, d in ipairs(t.deps) do
      local dt = by_id[d]
      if dt and dt.agent then
        extra[#extra + 1] = ("### Output of '%s'\n%s"):format(d, clip(agent_mod.result(dt.agent)))
      end
    end
    if #extra > 0 then
      p = p .. "\n\n## Results from prerequisite tasks\n" .. table.concat(extra, "\n\n")
    end
    t.agent = agent_mod.start(t.backend, p, {
      group = s.id,
      role = "worker",
      label = ("%s: %s"):format(t.id, t.prompt),
      on_exit = function()
        t.state = "done"
        if s.killed then
          return
        end
        pump()
      end,
    })
    if not t.agent then
      t.state = "done"
    end
  end

  pump = function()
    if s.killed then
      return
    end
    if all_done() then
      local parts = { "\n=== AGENT RESULTS (round " .. s.round .. ") ===" }
      for _, t in ipairs(tasks) do
        local out = t.agent and clip(agent_mod.result(t.agent)) or "(failed to start)"
        local st = t.agent and t.agent.status or "failed"
        parts[#parts + 1] = ("### %s [%s, %s]\n%s"):format(t.id, t.backend, st, out)
      end
      s.history[#s.history + 1] = table.concat(parts, "\n")
      return plan(s)
    end
    local running, started = false, false
    for _, t in ipairs(tasks) do
      if t.state == "running" then
        running = true
      elseif t.state == "pending" and deps_done(t) then
        start(t)
        started = true
      end
    end
    -- dependency cycle: nothing runnable, break it by forcing the first pending task
    if not running and not started and not all_done() then
      for _, t in ipairs(tasks) do
        if t.state == "pending" then
          start(t)
          break
        end
      end
    end
    refresh()
  end

  pump()
end

plan = function(s)
  if s.killed then
    return
  end
  s.round = s.round + 1
  s.status = "planning"
  local a = agent_mod.start(s.backend, build_prompt(s), {
    group = s.id,
    role = "orchestrator",
    label = ("plan (round %d)"):format(s.round),
    on_exit = function(done)
      if s.killed then
        return
      end
      if done.status ~= "done" then
        return finish(s, "failed")
      end
      local result = agent_mod.result(done)
      local specs = s.round < cfg().orchestrator.max_rounds and parse(result)
      if specs then
        s.history[#s.history + 1] = "\n=== YOUR PREVIOUS REPLY (round " .. s.round .. ") ===\n" .. clip(result)
        run_workers(s, specs)
      else
        finish(s, "done", (result:gsub("```orchestra.-```", "")))
        local ui = package.loaded["orchestra.ui"]
        if ui and cfg().open_on_start then
          ui.open_output(done)
        end
      end
    end,
  })
  if not a then
    return finish(s, "failed")
  end
  s.last_agent = a
  refresh()
end

---@param task string
---@param opts? { backend?: string }
function M.start(task, opts)
  opts = opts or {}
  local s = {
    id = next_id,
    task = task,
    backend = opts.backend or cfg().orchestrator.backend or cfg().default_backend,
    history = {},
    round = 0,
    status = "planning",
    started = vim.uv.hrtime(),
  }
  next_id = next_id + 1
  if not (backends.registry[s.backend] and backends.available(s.backend)) then
    vim.notify("orchestra: orchestrator backend '" .. s.backend .. "' unavailable", vim.log.levels.ERROR)
    return nil
  end
  M.sessions[s.id] = s
  plan(s)
  return s
end

function M.kill(s)
  s.killed = true
  for _, a in pairs(agent_mod.agents) do
    if a.group == s.id then
      agent_mod.kill(a)
    end
  end
  if s.status == "planning" or s.status == "working" then
    s.status = "killed"
    s.elapsed = (vim.uv.hrtime() - s.started) / 1e9
  end
  refresh()
end

function M.remove(s)
  M.kill(s)
  for _, a in pairs(vim.deepcopy(agent_mod.agents)) do
    if a.group == s.id then
      agent_mod.remove(agent_mod.agents[a.id])
    end
  end
  M.sessions[s.id] = nil
end

function M.sorted()
  local list = vim.tbl_values(M.sessions)
  table.sort(list, function(a, b)
    return a.id < b.id
  end)
  return list
end

return M
