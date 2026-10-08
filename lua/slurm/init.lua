local config = require("slurm.config")

local M = {}

---@type table|nil latest snapshot (shared by the dashboard and the statusline component)
M.last_snapshot = nil

local did_setup = false

---@param opts? SlurmConfig
function M.setup(opts)
  config.setup(opts)
  require("slurm.highlights").setup()
  did_setup = true
end

local function ensure_setup()
  if not did_setup then
    M.setup({})
  end
end

--- Open the dashboard, optionally on a given view
--- ("overview", "jobs", "nodes", "users", "partitions", "history").
function M.open(view)
  ensure_setup()
  require("slurm.ui").open(view)
end

function M.toggle(view)
  ensure_setup()
  require("slurm.ui").toggle(view)
end

function M.close()
  require("slurm.ui").close()
end

function M.refresh()
  ensure_setup()
  local ui = require("slurm.ui")
  if ui.is_open() then
    ui.refresh()
  else
    M.update_status()
  end
end

function M.job(id)
  ensure_setup()
  require("slurm.ui").state.me = config.options.user
  require("slurm.ui").show_job(id)
end

function M.node(name)
  ensure_setup()
  require("slurm.ui").state.me = config.options.user
  require("slurm.ui").show_node(name)
end

-- Statusline component -------------------------------------------------------------

local status_loading, status_time = false, 0

--- Fetch a snapshot in the background (used by the statusline component).
function M.update_status(cb)
  ensure_setup()
  if status_loading then
    return
  end
  status_loading = true
  require("slurm.fetch").snapshot(function(_, raw)
    status_loading = false
    status_time = os.time()
    if raw.jobs then
      M.last_snapshot = require("slurm.model").build(raw, config.options.user)
    end
    if cb then
      cb(M.last_snapshot)
    end
  end)
end

--- Short status string for statuslines, e.g. "slurm 3R 1P · 38 GPUs free".
--- Refreshes itself in the background at most every `max_age` seconds (default 60).
---@param opts? { max_age?: integer, format?: fun(snap: table, me: table|nil): string }
function M.status(opts)
  opts = opts or {}
  if os.time() - status_time > (opts.max_age or 60) then
    status_time = os.time()
    M.update_status()
  end
  local snap = M.last_snapshot
  if not snap then
    return ""
  end
  local me = snap.users[config.options.user]
  if opts.format then
    return opts.format(snap, me)
  end
  local parts = {}
  if me and (me.running + me.pending) > 0 then
    parts[#parts + 1] = string.format("%dR %dP", me.running, me.pending)
  end
  if snap.totals.gpus > 0 then
    parts[#parts + 1] = string.format("%d GPUs free", snap.totals.gpus_free)
  end
  return "slurm " .. table.concat(parts, " · ")
end

return M
