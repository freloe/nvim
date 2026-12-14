# orchestra.nvim

Run and orchestrate multiple AI CLI agents (Copilot, Claude, Gemini, or your own) from Neovim.

## Install (lazy.nvim)

```lua
{ dir = "~/Projects/scripts/orchestra.nvim", config = function()
  require("orchestra").setup({ default_backend = "copilot" })
end }
```

## Commands (all accept a visual range to include code as context)

| Command | Purpose |
|---|---|
| `:OrchestraRun [backend] prompt` | Run one agent (default backend if omitted) |
| `:OrchestraBroadcast [b1,b2] prompt` | Same prompt to several/all installed backends in parallel |
| `:OrchestraChain b1,b2,... prompt` | Sequential pipeline; each agent gets the previous output |
| `:OrchestraOrchestrate prompt` | A planner agent decomposes the task, spawns sub-agents (any backend, with `depends_on`), reads their results and iterates until it gives a final answer |
| `:OrchestraSetDefault [backend]` | Set (and persist) the default backend |
| `:OrchestraList` | Floating dashboard: agent tree + live output preview. `<CR>` open, `x` kill, `d` remove, `y` yank, `n` new orchestration, `<Tab>` focus preview |
| `:OrchestraKillAll` | Stop everything |

Omit the prompt to be asked for it.

## Custom backends

```lua
require("orchestra").setup({
  backends = {
    claude = { cmd = { "claude", "-p", "{prompt}", "--model", "sonnet" } },
    local_llm = { cmd = { "ollama", "run", "llama3" }, stdin = true },
    gemini = false, -- disable
    fancy = { cmd = function(prompt, opts) return { "mycli", prompt } end },
  },
})
```

Backends run non-interactively (`-p`) in the current working directory. Default flags don't auto-approve tool use; add e.g. `--allow-all-tools` yourself if you want that.

## Orchestrator

`setup({ orchestrator = { backend = nil, max_agents = 6, max_rounds = 4 } })`. The planner replies with a
```` ```orchestra ```` JSON block (`{"spawn":[{"id","backend","prompt","depends_on"}]}`); a reply without one is the final answer.
