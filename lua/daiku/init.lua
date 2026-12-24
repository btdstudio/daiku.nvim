local config = require("daiku.config")
local view = require("daiku.view")
local workspace = require("daiku.workspace")

local M = {}

local augroup = vim.api.nvim_create_augroup("daiku_nvim", { clear = true })

---@param opts? table
function M.setup(opts)
  local cfg = config.setup(opts)
  view.setup_highlights()

  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = augroup,
    callback = function()
      view.stop_watch()
    end,
  })

  if cfg.auto_open then
    vim.api.nvim_create_autocmd("VimEnter", {
      group = augroup,
      callback = function()
        if vim.fn.argc() > 0 then
          return
        end
        local cwd = workspace.normalize(vim.fn.getcwd())
        local matched = workspace.match_configured(cwd)
        if matched or workspace.is_workspace(cwd) then
          view.open(matched or cwd)
        end
      end,
    })
  end
end

---@param root? string
function M.open(root)
  local resolved = workspace.resolve(root)
  if resolved then
    view.open(resolved)
    return
  end
  workspace.select(function(choice)
    if choice then
      view.open(choice)
    end
  end)
end

function M.close()
  view.close()
end

---@param root? string
function M.toggle(root)
  if view.is_open() then
    view.close()
    return
  end
  M.open(root)
end

---@param tab "build"|"plan"
function M.set_tab(tab)
  if not view.is_open() then
    M.open()
  end
  view.set_tab(tab)
end

function M.refresh()
  view.refresh(true)
end

function M.select_workspace()
  workspace.select(function(choice)
    if choice then
      view.open(choice)
    end
  end)
end

return M
