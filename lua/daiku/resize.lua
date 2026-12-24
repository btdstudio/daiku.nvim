local M = {}

-- Same steps as the daiku TUI
local COL_STEP = 2
local ROW_STEP = 1

local MIN_WIDTH = 16
local MIN_HEIGHT = 3
-- Space always left for the windows next to the sidebar
local REST_WIDTH = 20
local REST_HEIGHT = 5

local active = nil -- { stop = fun() }

---@param text string
local function echo(text)
  vim.api.nvim_echo({ { text, "DaikuDim" } }, false, {})
end

---@param vertical boolean
local function show_hint(vertical)
  local keys = vertical and "Up/Down (k/j)" or "Left/Right (h/l)"
  local text = "[resize] " .. keys .. " move boundary, Enter/Esc done"
  -- Text wider than the command line would raise a hit-enter prompt
  if #text > vim.v.echospace then
    text = "[resize]"
  end
  echo(text)
end

---Floating windows don't count: they share no boundary with the sidebar.
---@param win integer
---@return boolean
local function has_neighbor(win)
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(win))) do
    if w ~= win and vim.api.nvim_win_get_config(w).relative == "" then
      return true
    end
  end
  return false
end

---@param win integer
---@param vertical boolean
---@param delta integer
---@return integer size the size after the change
local function resize_by(win, vertical, delta)
  if vertical then
    local max = math.max(MIN_HEIGHT, vim.o.lines - vim.o.cmdheight - REST_HEIGHT)
    local want = vim.api.nvim_win_get_height(win) + delta
    vim.api.nvim_win_set_height(win, math.max(MIN_HEIGHT, math.min(want, max)))
    return vim.api.nvim_win_get_height(win)
  end
  local max = math.max(MIN_WIDTH, vim.o.columns - REST_WIDTH)
  local want = vim.api.nvim_win_get_width(win) + delta
  vim.api.nvim_win_set_width(win, math.max(MIN_WIDTH, math.min(want, max)))
  return vim.api.nvim_win_get_width(win)
end

---@return boolean
function M.is_active()
  return active ~= nil
end

function M.stop()
  if active then
    active.stop()
  end
end

---Start resize mode in the sidebar, which must be the current window.
---Its keys are mapped only while the mode is on; earlier mappings then return.
---@param win integer
---@param position "left"|"right"|"top"
---@param on_size fun(size: integer) called with the new height ("top") or width
function M.start(win, position, on_size)
  if active or not has_neighbor(win) then
    return
  end
  local buf = vim.api.nvim_win_get_buf(win)
  local vertical = position == "top"

  -- Keys move the boundary the way they point, so Left widens a right sidebar
  local keys
  if vertical then
    keys = { ["<Up>"] = -ROW_STEP, k = -ROW_STEP, ["<Down>"] = ROW_STEP, j = ROW_STEP }
    keys["<Left>"], keys.h, keys["<Right>"], keys.l = 0, 0, 0, 0
  else
    local step = position == "right" and -COL_STEP or COL_STEP
    keys = { ["<Left>"] = -step, h = -step, ["<Right>"] = step, l = step }
    keys["<Up>"], keys.k, keys["<Down>"], keys.j = 0, 0, 0, 0
  end

  local saved = {}
  local function map(lhs, rhs)
    local prev = vim.fn.maparg(lhs, "n", false, true)
    saved[lhs] = prev.buffer == 1 and prev or false
    vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = "Daiku: resize" })
  end

  for lhs, delta in pairs(keys) do
    map(lhs, function()
      if delta ~= 0 and has_neighbor(win) then
        on_size(resize_by(win, vertical, delta))
      end
      show_hint(vertical)
    end)
  end
  map("<CR>", M.stop)
  map("<Esc>", M.stop)

  local autocmd = vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, { buffer = buf, callback = M.stop })

  active = {
    stop = function()
      active = nil
      pcall(vim.api.nvim_del_autocmd, autocmd)
      if vim.api.nvim_buf_is_valid(buf) then
        vim.api.nvim_buf_call(buf, function()
          for lhs, prev in pairs(saved) do
            pcall(vim.keymap.del, "n", lhs, { buffer = buf })
            if prev then
              vim.fn.mapset("n", false, prev)
            end
          end
        end)
      end
      echo("")
    end,
  }
  show_hint(vertical)
end

return M
