local M = {}

function M.check()
  local health = vim.health
  local config = require("slurm.config").options
  health.start("slurm.nvim")

  if vim.fn.has("nvim-0.10") == 1 then
    health.ok("Neovim >= 0.10")
  else
    health.error("slurm.nvim requires Neovim >= 0.10 (vim.system, float footers)")
  end

  for name, exe in pairs(config.commands) do
    if vim.fn.executable(exe) == 1 then
      health.ok(string.format("`%s` found (%s)", name, vim.fn.exepath(exe)))
    elseif name == "sacct" then
      health.warn("`sacct` not found: the History view will be unavailable")
    else
      health.error(string.format("`%s` not found on $PATH (configure `commands.%s`)", exe, name))
    end
  end

  if vim.fn.executable(config.commands.sinfo) == 1 then
    local res = vim.system({ config.commands.sinfo, "--version" }, { text = true }):wait(5000)
    if res and res.code == 0 then
      health.ok("Slurm version: " .. vim.trim(res.stdout or ""))
    else
      health.warn("`sinfo --version` failed: " .. vim.trim((res and res.stderr) or "timeout"))
    end
    local ping = vim.system({ config.commands.sinfo, "-h", "-s" }, { text = true }):wait(10000)
    if ping and ping.code == 0 then
      health.ok("slurmctld reachable")
    else
      health.error("cannot query slurmctld: " .. vim.trim((ping and ping.stderr) or "timeout"))
    end
  end

  if vim.fn.executable(config.commands.sacct) == 1 then
    local res = vim.system({ config.commands.sacct, "-n", "-X", "-S", "now-1hours", "-o", "JobID" }, { text = true }):wait(10000)
    if res and res.code == 0 then
      health.ok("Slurm accounting (sacct) works")
    else
      health.warn("sacct failed (History view unavailable): " .. vim.trim((res and (res.stderr ~= "" and res.stderr or res.stdout)) or "timeout"))
    end
  end

  health.info("User: " .. tostring(config.user))
end

return M
