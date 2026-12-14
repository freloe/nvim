return {
  dir = vim.fn.stdpath 'config' .. '/plugins/orchestra.nvim',
  name = 'orchestra.nvim',
  cmd = { 'OrchestraRun', 'OrchestraBroadcast', 'OrchestraChain', 'OrchestraList', 'OrchestraKillAll', 'OrchestraOrchestrate', 'OrchestraSetDefault' },
  keys = {
    { '<leader>ar', ':OrchestraRun<CR>', mode = { 'n', 'v' }, desc = '[A]gent [R]un (default backend)', silent = true },
    { '<leader>ao', ':OrchestraOrchestrate<CR>', mode = { 'n', 'v' }, desc = '[A]gent [O]rchestrate (planner spawns agents)', silent = true },
    { '<leader>al', '<cmd>OrchestraList<CR>', desc = '[A]gent [L]ist dashboard' },
    { '<leader>ak', '<cmd>OrchestraKillAll<CR>', desc = '[A]gent [K]ill all' },
  },
  config = function()
    require('orchestra').setup { default_backend = 'copilot' }
  end,
}
