local config = require("daiku.config")

local M = {}

-- Decode JSON null as nil: vim.NIL is truthy and errors when indexed.
local JSON_OPTS = { luanil = { object = true, array = true } }

---Decode a daiku --json envelope.
---@param raw string
---@return table|nil envelope, string|nil err
function M.decode_envelope(raw)
  if not raw or raw == "" then
    return nil, "empty output from daiku"
  end
  local ok, decoded = pcall(vim.json.decode, raw, JSON_OPTS)
  if not ok or type(decoded) ~= "table" then
    return nil, "failed to parse JSON output from daiku"
  end
  if decoded.error and type(decoded.error) == "table" then
    return decoded, decoded.error.message or decoded.error.kind or "daiku error"
  end
  return decoded, nil
end

---@param args string[]
---@param cwd string
---@param cb fun(data: table|nil, warnings: string[], err: string|nil)
local function run_json(args, cwd, cb)
  local cmd = { config.get().daiku_cmd }
  vim.list_extend(cmd, args)
  table.insert(cmd, "--json")

  local ok, err_or_obj = pcall(vim.system, cmd, { cwd = cwd, text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local _, env_err = M.decode_envelope(res.stdout or "")
        local msg = env_err
          or (res.stderr and res.stderr ~= "" and vim.trim(res.stderr))
          or ("daiku exited with code %d"):format(res.code or -1)
        cb(nil, {}, msg)
        return
      end
      local env, dec_err = M.decode_envelope(res.stdout or "")
      if dec_err or not env or type(env.data) ~= "table" then
        cb(nil, {}, dec_err or "invalid response from daiku")
        return
      end
      local warnings = type(env.warnings) == "table" and env.warnings or {}
      cb(env.data, warnings, nil)
    end)
  end)

  if not ok then
    vim.schedule(function()
      cb(nil, {}, ("failed to launch daiku: %s"):format(tostring(err_or_obj)))
    end)
  end
end

---Fetch `daiku view --json` for a workspace root.
---@param root string
---@param cb fun(data: table|nil, warnings: string[], err: string|nil)
function M.view(root, cb)
  run_json({ "view" }, root, cb)
end

---Fetch `daiku artifacts <change> --json` for a workspace root.
---@param root string
---@param change string
---@param cb fun(data: table|nil, warnings: string[], err: string|nil)
function M.artifacts(root, change, cb)
  run_json({ "artifacts", change }, root, cb)
end

---Start `daiku watch --json` streaming NDJSON events until stopped.
---@param root string
---@param on_event fun(event: table)
---@param on_error? fun(msg: string)
---@return { stop: fun() }|nil
function M.watch(root, on_event, on_error)
  local cmd = { config.get().daiku_cmd, "watch", "--json" }
  local buffer = ""
  local stopped = false

  local ok, obj = pcall(vim.system, cmd, {
    cwd = root,
    stdin = true,
    stdout = function(_, chunk)
      if stopped or not chunk then
        return
      end
      buffer = buffer .. chunk
      while true do
        local nl = buffer:find("\n", 1, true)
        if not nl then
          break
        end
        local line = buffer:sub(1, nl - 1)
        buffer = buffer:sub(nl + 1)
        if line ~= "" then
          local dec_ok, decoded = pcall(vim.json.decode, line, JSON_OPTS)
          if dec_ok and type(decoded) == "table" then
            if decoded.error and on_error then
              local msg = decoded.error.message or decoded.error.kind or "watch error"
              vim.schedule(function()
                if not stopped then
                  on_error(msg)
                end
              end)
            elseif type(decoded.data) == "table" then
              vim.schedule(function()
                if not stopped then
                  on_event(decoded.data)
                end
              end)
            end
          end
        end
      end
    end,
    stderr = function(_, chunk)
      if stopped or not chunk or chunk == "" or not on_error then
        return
      end
      local msg = vim.trim(chunk)
      if msg ~= "" then
        vim.schedule(function()
          if not stopped then
            on_error(msg)
          end
        end)
      end
    end,
  }, function()
    stopped = true
  end)

  if not ok or not obj then
    if on_error then
      vim.schedule(function()
        on_error(("failed to start daiku watch: %s"):format(tostring(obj)))
      end)
    end
    return nil
  end

  return {
    stop = function()
      if stopped then
        return
      end
      stopped = true
      pcall(function()
        obj:write(nil)
      end)
      pcall(function()
        obj:kill("SIGTERM")
      end)
    end,
  }
end

return M
