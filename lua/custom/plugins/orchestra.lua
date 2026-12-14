-- Local plugin living in <config>/plugins/orchestra.nvim
vim.opt.rtp:prepend(vim.fn.stdpath 'config' .. '/plugins/orchestra.nvim')
vim.cmd 'runtime plugin/orchestra.lua'

require('orchestra').setup { default_backend = 'copilot' }

vim.keymap.set({ 'n', 'v' }, '<leader>ar', ':OrchestraRun<CR>', { desc = '[A]gent [R]un (default backend)', silent = true })
vim.keymap.set({ 'n', 'v' }, '<leader>ao', ':OrchestraOrchestrate<CR>', { desc = '[A]gent [O]rchestrate (planner spawns agents)', silent = true })
vim.keymap.set('n', '<leader>al', '<cmd>OrchestraList<CR>', { desc = '[A]gent [L]ist dashboard' })
vim.keymap.set('n', '<leader>ak', '<cmd>OrchestraKillAll<CR>', { desc = '[A]gent [K]ill all' })
