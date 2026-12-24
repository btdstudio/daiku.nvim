local config = require("daiku.config")

local M = {}

---@param path string
---@return string
function M.normalize(path)
  local expanded = vim.fn.expand(path)
  local abs = vim.fn.fnamemodify(expanded, ":p")
  -- Strip trailing slash except for filesystem root
  if #abs > 1 then
    abs = abs:gsub("[/\\]+$", "")
  end
  return abs
end

---Lightweight check for whether a directory looks like a daiku workspace.
---@param dir string
---@return boolean
function M.is_workspace(dir)
  local root = M.normalize(dir)
  if vim.fn.isdirectory(root) ~= 1 then
    return false
  end
  local markers = { ".daiku", "plan", "build" }
  for _, name in ipairs(markers) do
    local p = root .. "/" .. name
    if vim.fn.isdirectory(p) == 1 or vim.fn.filereadable(p) == 1 then
      return true
    end
  end
  return false
end

---Return normalized configured workspaces that exist on disk.
---@return string[]
function M.configured()
  local out = {}
  local seen = {}
  for _, ws in ipairs(config.get().workspaces or {}) do
    local norm = M.normalize(ws)
    if not seen[norm] and vim.fn.isdirectory(norm) == 1 then
      seen[norm] = true
      table.insert(out, norm)
    end
  end
  return out
end

---Check whether `dir` is equal to or inside one of the configured workspaces.
---@param dir string
---@return string|nil
function M.match_configured(dir)
  local norm = M.normalize(dir)
  local best = nil
  for _, ws in ipairs(M.configured()) do
    if norm == ws or norm:sub(1, #ws + 1) == ws .. "/" then
      if not best or #ws > #best then
        best = ws
      end
    end
  end
  return best
end

---Resolve the active workspace root.
---@param preferred? string
---@return string|nil
function M.resolve(preferred)
  if preferred and preferred ~= "" then
    return M.normalize(preferred)
  end

  local cwd = M.normalize(vim.fn.getcwd())
  local matched = M.match_configured(cwd)
  if matched then
    return matched
  end
  if M.is_workspace(cwd) then
    return cwd
  end

  local list = M.configured()
  if #list == 1 then
    return list[1]
  end

  return nil
end

---Prompt the user to pick a workspace from configured workspaces (and cwd if valid).
---@param cb fun(root: string|nil)
function M.select(cb)
  local items = {}
  local seen = {}
  local cwd = M.normalize(vim.fn.getcwd())
  if M.is_workspace(cwd) then
    seen[cwd] = true
    table.insert(items, cwd)
  end
  for _, ws in ipairs(M.configured()) do
    if not seen[ws] then
      seen[ws] = true
      table.insert(items, ws)
    end
  end

  if #items == 0 then
    vim.notify("daiku.nvim: no workspaces configured or detected in cwd", vim.log.levels.WARN)
    cb(nil)
    return
  end

  if #items == 1 then
    cb(items[1])
    return
  end

  vim.ui.select(items, { prompt = "Select Daiku workspace:" }, function(choice)
    cb(choice)
  end)
end

return M
