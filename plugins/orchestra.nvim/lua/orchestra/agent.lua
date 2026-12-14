-- A single running (or finished) agent: one backend process streaming into a scratch buffer.
local backends = require("orchestra.backends")

local M = {}
M.agents = {}
local next_id = 1

local function append(agent, lines)
  local buf = agent.buf
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  vim.bo[buf].modifiable = true
  local count = vim.api.nvim_buf_line_count(buf)
  local last = vim.api.nvim_buf_get_lines(buf, count - 1, count, false)[1]
  -- jobstart chunks: first element continues the previous partial line
  lines[1] = last .. lines[1]
  vim.api.nvim_buf_set_lines(buf, count - 1, count, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  -- follow tail in any window showing the buffer unless the user is scrolled away
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    if win ~= vim.api.nvim_get_current_win() then
      pcall(vim.api.nvim_win_set_cursor, win, { vim.api.nvim_buf_line_count(buf), 0 })
    end
  end
end

---@param backend string
---@param prompt string
---@param opts? { cwd?: string, on_exit?: fun(agent:table), label?: string, group?: integer, role?: string }
---@return table|nil agent
function M.start(backend, prompt, opts)
  opts = opts or {}
  local argv, stdin, err = backends.build(backend, prompt, opts)
  if not argv then
    vim.notify("orchestra: " .. err, vim.log.levels.ERROR)
    return nil
  end

  local id = next_id
  next_id = next_id + 1

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  pcall(vim.api.nvim_buf_set_name, buf, ("orchestra://%d/%s"):format(id, backend))
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
  vim.bo[buf].modifiable = false

  local agent = {
    id = id,
    backend = backend,
    prompt = prompt,
    label = opts.label,
    group = opts.group,
    role = opts.role,
    buf = buf,
    status = "running",
    started = vim.uv.hrtime(),
    cwd = opts.cwd or vim.fn.getcwd(),
  }

  local function on_data(_, data)
    if data and #data > 0 then
      append(agent, data)
    end
  end

  local ok, job = pcall(vim.fn.jobstart, argv, {
    cwd = agent.cwd,
    stdin = stdin and "pipe" or "null",
    on_stdout = on_data,
    on_stderr = on_data,
    on_exit = function(_, code)
      if agent.status == "running" then
        agent.status = code == 0 and "done" or "failed"
      end
      agent.code = code
      agent.elapsed = (vim.uv.hrtime() - agent.started) / 1e9
      vim.schedule(function()
        append(agent, { "", ("--- %s (exit %d, %.1fs) ---"):format(agent.status, code, agent.elapsed) })
        local ui = package.loaded["orchestra.ui"]
        if ui then
          ui.refresh()
        end
        if opts.on_exit then
          opts.on_exit(agent)
        end
      end)
    end,
  })

  if not ok or job <= 0 then
    vim.notify("orchestra: failed to start " .. backend, vim.log.levels.ERROR)
    return nil
  end
  agent.job = job
  if stdin then
    vim.fn.chansend(job, stdin)
    vim.fn.chanclose(job, "stdin")
  end

  M.agents[id] = agent
  return agent
end

function M.kill(agent)
  if agent.status == "running" then
    agent.status = "killed"
    vim.fn.jobstop(agent.job)
  end
end

function M.output(agent)
  if not vim.api.nvim_buf_is_valid(agent.buf) then
    return ""
  end
  return vim.trim(table.concat(vim.api.nvim_buf_get_lines(agent.buf, 0, -1, false), "\n"))
end

--- Raw output without the trailing status footer.
function M.result(agent)
  return (M.output(agent):gsub("\n*%-%-%- [%a]+ %(exit .-%) %-%-%-$", ""))
end

function M.sorted()
  local list = vim.tbl_values(M.agents)
  table.sort(list, function(a, b)
    return a.id < b.id
  end)
  return list
end

function M.remove(agent)
  M.kill(agent)
  M.agents[agent.id] = nil
  if vim.api.nvim_buf_is_valid(agent.buf) then
    vim.api.nvim_buf_delete(agent.buf, { force = true })
  end
end

return M
