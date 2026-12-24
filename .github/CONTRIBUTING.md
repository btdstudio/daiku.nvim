# Contributing

Thanks for taking an interest in `daiku.nvim`.

## Scope

`daiku.nvim` is a lightweight, read-only Neovim 0.12+ sidebar plugin that talks
to the `daiku` CLI via its `--json` contract (`view`, `artifacts`, `watch`).
It intentionally has zero external plugin dependencies and delegates markdown
rendering to whatever plugin the user prefers.

## Local setup

Add your checkout to Neovim's runtimepath:

```lua
vim.opt.rtp:prepend("/path/to/daiku.nvim")
require("daiku").setup({
  workspaces = { "/path/to/a-daiku-workspace" },
})
```

## Commits & PRs

- Use [Conventional Commits](https://www.conventionalcommits.org/) (`feat:`, `fix:`, `docs:`, `chore:`).
- Keep changes focused, and run the tests from the repo root: `nvim --headless -u NONE -l tests/smoke.lua`.
