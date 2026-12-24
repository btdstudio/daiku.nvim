local M = {}

---@class DaikuConfig
---@field workspaces string[]
---@field auto_open boolean
---@field position "left"|"right"|"top"
---@field width integer
---@field height integer
---@field default_tab "build"|"plan"
---@field daiku_cmd string
---@field watch boolean
---@field icons table<string, string>
---@field keymaps table<string, string>
M.defaults = {
  workspaces = {},
  auto_open = false,
  position = "left",
  width = 38,
  height = 12,
  default_tab = "build",
  daiku_cmd = "daiku",
  watch = true,
  icons = {
    half = "◐",
    open = "○",
    dashed = "◌",
    check = "●",
    slashed = "⊘",
    expanded = "▾",
    collapsed = "▸",
    next = "▸",
    file = "󰈚",
  },
  keymaps = {
    open = "<CR>",
    toggle_tab = "<Tab>",
    tab_build = "1",
    tab_plan = "2",
    expand = "l",
    collapse = "h",
    refresh = "r",
    resize = "w",
    close = "q",
  },
}

---@type DaikuConfig
local current = vim.deepcopy(M.defaults)

---@param opts? table
---@return DaikuConfig
function M.setup(opts)
  current = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  local pos = current.position
  if pos ~= "left" and pos ~= "right" and pos ~= "top" then
    vim.notify(
      ("daiku.nvim: invalid position %q (expected 'left', 'right', or 'top'); falling back to 'left'"):format(
        tostring(pos)
      ),
      vim.log.levels.WARN
    )
    current.position = "left"
  end
  if current.default_tab ~= "build" and current.default_tab ~= "plan" then
    current.default_tab = "build"
  end
  return current
end

---@return DaikuConfig
function M.get()
  return current
end

return M
