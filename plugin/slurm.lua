if vim.g.loaded_slurm then
  return
end
vim.g.loaded_slurm = true

local subcommands = {
  overview = function() require("slurm").open("overview") end,
  jobs = function() require("slurm").open("jobs") end,
  nodes = function() require("slurm").open("nodes") end,
  users = function() require("slurm").open("users") end,
  partitions = function() require("slurm").open("partitions") end,
  history = function() require("slurm").open("history") end,
  mine = function()
    require("slurm.ui").state.mine = true
    require("slurm").open("jobs")
  end,
  toggle = function() require("slurm").toggle() end,
  close = function() require("slurm").close() end,
  refresh = function() require("slurm").refresh() end,
  job = function(arg)
    if not arg then
      return vim.notify("Usage: :Slurm job <jobid>", vim.log.levels.WARN)
    end
    require("slurm").job(arg)
  end,
  node = function(arg)
    if not arg then
      return vim.notify("Usage: :Slurm node <nodename>", vim.log.levels.WARN)
    end
    require("slurm").node(arg)
  end,
}

vim.api.nvim_create_user_command("Slurm", function(cmd)
  local sub, arg = cmd.fargs[1], cmd.fargs[2]
  if not sub then
    return require("slurm").open()
  end
  local fn = subcommands[sub]
  if not fn then
    return vim.notify("slurm.nvim: unknown subcommand '" .. sub .. "'", vim.log.levels.ERROR)
  end
  fn(arg)
end, {
  nargs = "*",
  desc = "Slurm cluster dashboard",
  complete = function(arglead, line)
    local words = vim.split(line, "%s+", { trimempty = true })
    if #words > 2 or (#words == 2 and line:match("%s$")) then
      return {}
    end
    local out = {}
    for name in pairs(subcommands) do
      if name:find("^" .. vim.pesc(arglead)) then
        out[#out + 1] = name
      end
    end
    table.sort(out)
    return out
  end,
})
