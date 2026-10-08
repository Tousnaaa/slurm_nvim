-- Runs the Slurm CLI tools asynchronously and returns their raw records.
local config = require("slurm.config")
local util = require("slurm.util")

local M = {}

-- ASCII unit separator: never appears in job names, paths or reasons.
M.SEP = "\31"

local JOB_FIELDS = {
  "JobID", "ArrayJobID", "ArrayTaskID", "UserName", "Account", "Partition", "State",
  "TimeUsed", "TimeLimit", "TimeLeft", "NumNodes", "NumCPUs", "NumTasks", "MinMemory",
  "tres-per-node", "tres-per-job", "tres-per-task", "tres-alloc", "NodeList", "Reason",
  "SubmitTime", "StartTime", "PriorityLong", "QOS", "STDOUT", "STDERR", "WorkDir", "Name",
}

local NODE_FIELDS = {
  "NodeHost", "Partition", "StateComplete", "CPUsState", "CPUsLoad", "Memory", "AllocMem",
  "FreeMem", "Gres", "GresUsed", "Features", "Reason", "Timestamp", "User",
}

local PARTITION_FIELDS = { "Partition", "Available", "Time", "NodeAIOT", "DefaultTime", "NodeList" }

local HISTORY_FIELDS = {
  "JobID", "User", "Partition", "State", "ExitCode", "Elapsed", "Submit", "Start", "End",
  "NNodes", "AllocCPUS", "AllocTRES", "ReqTRES", "NodeList", "JobName",
}

local function format_arg(fields)
  local parts = {}
  for _, f in ipairs(fields) do
    parts[#parts + 1] = f .. ":0" .. M.SEP
  end
  return table.concat(parts, ",")
end

--- Run a command; calls cb(err, stdout) on the main loop.
function M.run(cmd, cb)
  local ok, err = pcall(vim.system, cmd, { text = true, timeout = config.options.timeout }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        local msg = util.trim((res.stderr or "") .. (res.stdout or ""))
        if msg == "" then
          msg = string.format("%s exited with code %d%s", cmd[1], res.code, res.signal == 15 and " (timeout)" or "")
        end
        cb(msg, nil)
      else
        cb(nil, res.stdout or "")
      end
    end)
  end)
  if not ok then
    vim.schedule(function()
      cb(tostring(err), nil)
    end)
  end
end

--- Parse delimited output into a list of {field = value} records.
local function records(stdout, fields)
  local out = {}
  for line in stdout:gmatch("[^\n]+") do
    local vals = util.split(line, M.SEP)
    if #vals >= #fields then
      local rec = {}
      for i, f in ipairs(fields) do
        rec[f] = util.trim(vals[i] or "")
      end
      out[#out + 1] = rec
    end
  end
  return out
end

--- Fetch jobs, nodes and partitions in parallel. cb(errors, raw)
function M.snapshot(cb)
  local cmds = config.options.commands
  local raw, errors, pending = {}, {}, 3
  local function done()
    pending = pending - 1
    if pending == 0 then
      cb(errors, raw)
    end
  end
  M.run({ cmds.squeue, "-h", "-a", "-O", format_arg(JOB_FIELDS) }, function(err, out)
    if err then
      errors.squeue = err
    end
    raw.jobs = out and records(out, JOB_FIELDS) or {}
    done()
  end)
  M.run({ cmds.sinfo, "-h", "-N", "-O", format_arg(NODE_FIELDS) }, function(err, out)
    if err then
      errors.sinfo = err
    end
    raw.nodes = out and records(out, NODE_FIELDS) or {}
    done()
  end)
  M.run({ cmds.sinfo, "-h", "-O", format_arg(PARTITION_FIELDS) }, function(err, out)
    if err then
      errors.partitions = err
    end
    raw.partitions = out and records(out, PARTITION_FIELDS) or {}
    done()
  end)
end

local cluster_name
--- Cluster name from `scontrol show config` (cached).
function M.cluster_name(cb)
  if cluster_name then
    return cb(cluster_name)
  end
  M.run({ config.options.commands.scontrol, "show", "config" }, function(err, out)
    if not err and out then
      cluster_name = out:match("ClusterName%s*=%s*(%S+)")
    end
    cb(cluster_name)
  end)
end

--- Job history from sacct. cb(err, records)
function M.history(cb)
  local opts = config.options
  local cmd = {
    opts.commands.sacct, "-X", "-n", "-P", "--delimiter=" .. M.SEP,
    "-S", "now-" .. opts.history.days .. "days",
    "-o", table.concat(HISTORY_FIELDS, ","),
  }
  if opts.history.all_users then
    table.insert(cmd, "-a")
  else
    vim.list_extend(cmd, { "-u", opts.user })
  end
  M.run(cmd, function(err, out)
    if err then
      return cb(err, {})
    end
    -- sacct -P has no trailing separator, records() expects >= #fields values
    local recs = {}
    for line in out:gmatch("[^\n]+") do
      local vals = util.split(line, M.SEP)
      if #vals >= #HISTORY_FIELDS then
        local rec = {}
        for i, f in ipairs(HISTORY_FIELDS) do
          rec[f] = util.trim(vals[i] or "")
        end
        recs[#recs + 1] = rec
      end
    end
    cb(nil, recs)
  end)
end

--- `scontrol show <kind> <id>` output. cb(err, text)
function M.show(kind, id, cb)
  local cmd = { config.options.commands.scontrol, "show", kind, id }
  if kind == "job" then
    table.insert(cmd, 2, "-dd")
  end
  M.run(cmd, cb)
end

function M.cancel(job_id, cb)
  M.run({ config.options.commands.scancel, job_id }, cb)
end

return M
