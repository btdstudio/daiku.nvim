# daiku.nvim

A lightweight, read-only Neovim 0.12 sidebar plugin inspired by the `daiku` TUI list view.

- Zero external plugin dependencies (uses `vim.system` and `vim.json.decode`).
- Powered by `daiku view --json`, `daiku artifacts <change> --json`, and live `daiku watch --json`.
- Opens `.md` files in your regular Neovim buffers so `render-markdown.nvim` (or any markdown plugin) works naturally.
- Supports `left`, `right`, and `top` docking positions.
- Inline expandable Plan rows with clickable phase artifact files.

## Install

With Neovim 0.12 `vim.pack`:

```lua
vim.pack.add({
  "https://github.com/btdstudio/daiku.nvim",
})
```

Or locally:

```lua
vim.opt.rtp:prepend("/path/to/daiku.nvim")
```

## Setup

```lua
require("daiku").setup({
  workspaces = {
    -- "~/path/to/your-daiku-workspace",
  },
  auto_open = false,
  position = "left",     -- "left" | "right" | "top"
  width = 38,            -- used for "left" / "right"
  height = 12,           -- used for "top"
  default_tab = "build", -- "build" | "plan"
  daiku_cmd = "daiku",
  watch = true,
})
```

## Commands

| Command | Action |
| --- | --- |
| `:Daiku` / `:Daiku toggle` | Toggle the sidebar |
| `:Daiku open [path]` | Open the sidebar (auto-detects `cwd`, or prompts if multiple `workspaces` are configured) |
| `:Daiku close` | Close the sidebar |
| `:Daiku build` | Open/switch to the Build tab |
| `:Daiku plan` | Open/switch to the Plan tab |
| `:Daiku refresh` | Reload view and expanded plan artifacts |
| `:Daiku workspace` | Pick a workspace from configured `workspaces` |

## Sidebar Keymaps

| Key | Action |
| --- | --- |
| `<CR>` / click | Open file in editor window, expand/collapse plan or phase, or switch tabs on the header line |
| `l` / `h` | Expand / collapse plan or phase row |
| `<Tab>` | Toggle between Build and Plan tabs |
| `1` / `2` | Jump to Build / Plan tab |
| `r` | Refresh |
| `w` | Resize: arrows or `h`/`j`/`k`/`l` move the boundary, `<CR>` or `<Esc>` finishes |
| `q` | Close sidebar |

- A new size lasts until you quit Neovim. `width` and `height` set the starting size.
- To change a key, set it in `keymaps`, for example `keymaps = { resize = "s" }`.
