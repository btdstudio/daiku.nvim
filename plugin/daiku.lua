if vim.g.loaded_daiku_nvim then
  return
end
vim.g.loaded_daiku_nvim = true

local subcommands = { "toggle", "open", "close", "build", "plan", "refresh", "workspace" }

vim.api.nvim_create_user_command("Daiku", function(opts)
  local daiku = require("daiku")
  local arg = opts.fargs[1] or "toggle"

  if arg == "toggle" then
    daiku.toggle(opts.fargs[2])
  elseif arg == "open" then
    daiku.open(opts.fargs[2])
  elseif arg == "close" then
    daiku.close()
  elseif arg == "build" then
    daiku.set_tab("build")
  elseif arg == "plan" then
    daiku.set_tab("plan")
  elseif arg == "refresh" then
    daiku.refresh()
  elseif arg == "workspace" then
    daiku.select_workspace()
  else
    vim.notify("daiku.nvim: unknown subcommand: " .. arg, vim.log.levels.ERROR)
  end
end, {
  nargs = "*",
  desc = "Daiku workspace sidebar",
  complete = function(arg_lead, cmd_line)
    local parts = vim.split(vim.trim(cmd_line), "%s+")
    if #parts <= 2 then
      return vim.tbl_filter(function(item)
        return item:sub(1, #arg_lead) == arg_lead
      end, subcommands)
    end
    return {}
  end,
})
