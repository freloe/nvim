local agent_mod = require("orchestra.agent")

local M = {}
local ns = vim.api.nvim_create_namespace("orchestra_ui")
local st = {} -- list_buf, list_win, prev_win, empty_buf, timer, rows

local spinner = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local icons = { done = "✔", failed = "✘", killed = "■" }
local hls = {
  OrchestraRunning = "DiagnosticInfo",
  OrchestraDone = "DiagnosticOk",
  OrchestraFailed = "DiagnosticError",
  OrchestraKilled = "DiagnosticWarn",
  OrchestraTitle = "Title",
  OrchestraDim = "Comment",
  OrchestraBackend = "Special",
  OrchestraId = "Number",
  OrchestraOrch = "Function",
}

local function setup_hl()
  for name, link in pairs(hls) do
    vim.api.nvim_set_hl(0, name, { link = link, default = true })
  end
end

local function open_float_win(buf, enter, cfg)
  return vim.api.nvim_open_win(buf, enter, vim.tbl_extend("force", { relative = "editor", style = "minimal", border = "rounded" }, cfg))
end

function M.open_output(agent)
  if not vim.api.nvim_buf_is_valid(agent.buf) then
    return
  end
  local win = vim.fn.win_findbuf(agent.buf)[1]
  if win then
    vim.api.nvim_set_current_win(win)
    return
  end
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, agent.buf)
  vim.wo.wrap = true
  vim.wo.linebreak = true
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = agent.buf, silent = true })
end

local function elapsed(x)
  local e = x.elapsed or (vim.uv.hrtime() - x.started) / 1e9
  return e >= 60 and ("%dm%02ds"):format(e / 60, e % 60) or ("%.1fs"):format(e)
end

local function status_icon(status, frame)
  if status == "running" or status == "planning" or status == "working" then
    return spinner[frame % #spinner + 1], "OrchestraRunning"
  end
  local hl = ({ done = "OrchestraDone", failed = "OrchestraFailed", killed = "OrchestraKilled" })[status]
  return icons[status] or "?", hl
end

local function one_line(s, n)
  s = (s or ""):gsub("%s+", " ")
  return vim.fn.strchars(s) > n and vim.fn.strcharpart(s, 0, n - 1) .. "…" or s
end

-- rows: { segs = {{text, hl}...}, agent?, session? }
local function build_rows(frame)
  local rows = {}
  local orch = package.loaded["orchestra.orchestrator"]
  local grouped = {}
  for _, a in ipairs(agent_mod.sorted()) do
    if a.group then
      grouped[a.group] = grouped[a.group] or {}
      table.insert(grouped[a.group], a)
    end
  end

  local function agent_row(a, prefix)
    local icon, ihl = status_icon(a.status, frame)
    return {
      agent = a,
      segs = {
        { prefix, "OrchestraDim" },
        { icon .. " ", ihl },
        { ("#%-2d "):format(a.id), "OrchestraId" },
        { ("%-8s "):format(a.backend), "OrchestraBackend" },
        { ("%7s  "):format(elapsed(a)), "OrchestraDim" },
        { a.role == "orchestrator" and "◆ " or "", "OrchestraOrch" },
        { one_line(a.label or a.prompt, 40), nil },
      },
    }
  end

  if orch then
    for _, s in ipairs(orch.sorted()) do
      local icon, ihl = status_icon(s.status, frame)
      rows[#rows + 1] = {
        session = s,
        agent = s.last_agent,
        segs = {
          { icon .. " ", ihl },
          { ("Orchestration %d "):format(s.id), "OrchestraTitle" },
          { ("[%s · round %d · %s] "):format(s.status, s.round, elapsed(s)), "OrchestraDim" },
          { one_line(s.task, 40), nil },
        },
      }
      local kids = grouped[s.id] or {}
      for i, a in ipairs(kids) do
        rows[#rows + 1] = agent_row(a, i == #kids and "  └─ " or "  ├─ ")
      end
      rows[#rows + 1] = { segs = {} }
    end
  end

  local loose = {}
  for _, a in ipairs(agent_mod.sorted()) do
    if not a.group then
      loose[#loose + 1] = a
    end
  end
  if #loose > 0 then
    rows[#rows + 1] = { segs = { { "Standalone agents", "OrchestraTitle" } } }
    for _, a in ipairs(loose) do
      rows[#rows + 1] = agent_row(a, "  ")
    end
  end
  if #rows == 0 then
    rows[1] = { segs = { { "  No agents yet.", "OrchestraDim" } } }
    rows[2] = { segs = { { "  n: new orchestration   :OrchestraRun <prompt>", "OrchestraDim" } } }
  end
  return rows
end

local function valid(win)
  return win and vim.api.nvim_win_is_valid(win)
end

local function show_preview()
  if not (valid(st.list_win) and valid(st.prev_win)) then
    return
  end
  local row = st.rows and st.rows[vim.api.nvim_win_get_cursor(st.list_win)[1]]
  local a = row and row.agent
  local buf = (a and vim.api.nvim_buf_is_valid(a.buf)) and a.buf or st.empty_buf
  if vim.api.nvim_win_get_buf(st.prev_win) ~= buf then
    vim.api.nvim_win_set_buf(st.prev_win, buf)
    vim.wo[st.prev_win].wrap = true
    vim.wo[st.prev_win].linebreak = true
    pcall(vim.api.nvim_win_set_cursor, st.prev_win, { vim.api.nvim_buf_line_count(buf), 0 })
  end
  local title = a and (" #%d %s%s "):format(a.id, a.backend, a.role == "orchestrator" and " · planner" or "") or " Output "
  vim.api.nvim_win_set_config(st.prev_win, { title = title, title_pos = "center" })
end

local frame = 0
function M.refresh()
  if not (st.list_buf and vim.api.nvim_buf_is_valid(st.list_buf) and valid(st.list_win)) then
    return
  end
  frame = frame + 1
  st.rows = build_rows(frame)
  local lines = {}
  for i, r in ipairs(st.rows) do
    local parts = {}
    for _, seg in ipairs(r.segs) do
      parts[#parts + 1] = seg[1]
    end
    lines[i] = table.concat(parts)
  end
  vim.bo[st.list_buf].modifiable = true
  vim.api.nvim_buf_set_lines(st.list_buf, 0, -1, false, lines)
  vim.bo[st.list_buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(st.list_buf, ns, 0, -1)
  for i, r in ipairs(st.rows) do
    local col = 0
    for _, seg in ipairs(r.segs) do
      if seg[2] and #seg[1] > 0 then
        vim.api.nvim_buf_set_extmark(st.list_buf, ns, i - 1, col, { end_col = col + #seg[1], hl_group = seg[2] })
      end
      col = col + #seg[1]
    end
  end
  show_preview()
end

local function current_row()
  return st.rows and st.rows[vim.api.nvim_win_get_cursor(st.list_win)[1]] or {}
end

function M.close()
  if st.timer then
    st.timer:stop()
    st.timer:close()
    st.timer = nil
  end
  for _, w in ipairs({ st.prev_win, st.list_win }) do
    if valid(w) then
      pcall(vim.api.nvim_win_close, w, true)
    end
  end
  st.list_win, st.prev_win = nil, nil
end

local function map(key, fn, desc)
  vim.keymap.set("n", key, fn, { buffer = st.list_buf, silent = true, nowait = true, desc = desc })
end

function M.dashboard()
  if valid(st.list_win) then
    vim.api.nvim_set_current_win(st.list_win)
    return M.refresh()
  end
  setup_hl()

  if not (st.list_buf and vim.api.nvim_buf_is_valid(st.list_buf)) then
    st.list_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.list_buf].buftype = "nofile"
    vim.bo[st.list_buf].bufhidden = "hide"
    vim.bo[st.list_buf].filetype = "orchestra"
    st.empty_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[st.empty_buf].bufhidden = "hide"
    vim.api.nvim_buf_set_lines(st.empty_buf, 0, -1, false, { "", "  Select an agent to preview its live output." })

    map("<CR>", function()
      local a = current_row().agent
      if a then
        M.close()
        M.open_output(a)
      end
    end, "Open output")
    map("x", function()
      local r = current_row()
      if r.session then
        require("orchestra.orchestrator").kill(r.session)
      elseif r.agent then
        agent_mod.kill(r.agent)
      end
      M.refresh()
    end, "Kill")
    map("d", function()
      local r = current_row()
      if r.session then
        require("orchestra.orchestrator").remove(r.session)
      elseif r.agent then
        agent_mod.remove(r.agent)
      end
      M.refresh()
    end, "Remove")
    map("y", function()
      local r = current_row()
      local text = r.session and r.session.final or (r.agent and agent_mod.result(r.agent))
      if text then
        vim.fn.setreg("+", text)
        vim.fn.setreg('"', text)
        vim.notify("orchestra: yanked result")
      end
    end, "Yank result")
    map("n", function()
      M.close()
      require("orchestra").orchestrate()
    end, "New orchestration")
    map("r", M.refresh, "Refresh")
    map("<Tab>", function()
      if valid(st.prev_win) then
        vim.api.nvim_set_current_win(st.prev_win)
      end
    end, "Focus preview")
    map("q", M.close, "Close")
    map("<Esc>", M.close, "Close")
    vim.api.nvim_create_autocmd("CursorMoved", { buffer = st.list_buf, callback = show_preview })
  end

  local W, H = vim.o.columns, vim.o.lines - 2
  local width = math.min(W - 4, 150)
  local height = math.min(H - 4, 40)
  local row = math.floor((H - height) / 2)
  local col = math.floor((W - width) / 2)
  local lw = math.min(math.floor(width * 0.45), 70)

  st.list_win = open_float_win(st.list_buf, true, {
    row = row, col = col, width = lw, height = height,
    title = "  Orchestra ", title_pos = "center",
    footer = " ⏎ open  x kill  d del  y yank  n new  ⇥ preview  q close ", footer_pos = "center",
  })
  st.prev_win = open_float_win(st.empty_buf, false, {
    row = row, col = col + lw + 2, width = width - lw - 2, height = height,
    title = " Output ", title_pos = "center",
  })
  vim.wo[st.list_win].cursorline = true
  vim.wo[st.list_win].wrap = false
  vim.wo[st.prev_win].wrap = true
  vim.api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(st.list_win),
    once = true,
    callback = function()
      vim.schedule(M.close)
    end,
  })

  M.refresh()
  st.timer = vim.uv.new_timer()
  st.timer:start(100, 100, vim.schedule_wrap(function()
    if not valid(st.list_win) then
      return M.close()
    end
    M.refresh()
  end))
end

return M
