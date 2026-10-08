-- Turns raw CLI records into an aggregated snapshot of the cluster.
local util = require("slurm.util")

local M = {}

local DOWN_PATTERNS = { "down", "fail$", "fail%+", "not_responding", "powered_down", "power_down", "powering", "future", "inval", "unknown", "reboot" }

--- Classify a node state ("mixed+drain", "down*", "idle~", ...).
---@return {label: string, base: string, usable: boolean, kind: string}
function M.node_state(raw)
  local s = (raw or ""):lower()
  local label = s:gsub("%+dynamic_norm", ""):gsub("%+dynamic_future", ""):gsub("%+cloud", "")
  local base = s:match("^[%a_]+") or s
  local kind
  if s:find("drain") then
    kind = "drain"
  elseif s:find("maint") then
    kind = "maint"
  elseif s:match("[%*]") then
    kind = "down"
  else
    for _, p in ipairs(DOWN_PATTERNS) do
      if s:find(p) then
        kind = "down"
        break
      end
    end
  end
  if not kind then
    if s:find("reserved") then
      kind = "reserved"
    elseif base == "idle" then
      kind = "idle"
    elseif base == "mixed" then
      kind = "mixed"
    elseif base == "allocated" or base == "alloc" or base == "completing" then
      kind = "alloc"
    else
      kind = base
    end
  end
  local usable = kind == "idle" or kind == "mixed" or kind == "alloc" or kind == "reserved" or kind == "planned"
  return { label = label, base = base, usable = usable, kind = kind }
end

M.STATE_ORDER = {
  RUNNING = 1, COMPLETING = 2, CONFIGURING = 3, PENDING = 4, REQUEUED = 5,
  SUSPENDED = 6, STOPPED = 7, PREEMPTED = 8,
}

local function num(s)
  return tonumber((s or ""):match("^[%d%.]+")) or 0
end

local function job_gpus(r, nnodes, ntasks)
  local n, typ = util.parse_tres_gpus(r["tres-alloc"])
  if n and n > 0 then
    return n, typ
  end
  local per_job, t1 = util.parse_tres_gpus(r["tres-per-job"])
  if per_job then
    return per_job, t1
  end
  local per_node, t2 = util.parse_tres_gpus(r["tres-per-node"])
  if per_node then
    return per_node * math.max(nnodes, 1), t2
  end
  local per_task, t3 = util.parse_tres_gpus(r["tres-per-task"])
  if per_task then
    return per_task * math.max(ntasks, 1), t3
  end
  return 0, nil
end

local function parse_job(r)
  local nnodes = num(r.NumNodes)
  local ntasks = num(r.NumTasks)
  local gpus, gpu_type = job_gpus(r, nnodes, ntasks)
  local state = r.State:upper()
  local job = {
    job_id = r.JobID,
    array_job_id = util.nullish(r.ArrayJobID) and "" or r.ArrayJobID,
    array_task_id = util.nullish(r.ArrayTaskID) and "" or r.ArrayTaskID,
    user = r.UserName,
    account = util.nullish(r.Account) and "" or r.Account,
    partition = r.Partition,
    partitions = util.split(r.Partition, ","),
    state = state,
    running = state == "RUNNING" or state == "COMPLETING" or state == "CONFIGURING",
    pending = state == "PENDING" or state == "REQUEUED",
    elapsed = util.parse_duration(r.TimeUsed),
    elapsed_str = r.TimeUsed,
    limit = util.parse_duration(r.TimeLimit),
    limit_str = r.TimeLimit,
    left = util.parse_duration(r.TimeLeft),
    nnodes = nnodes,
    cpus = num(r.NumCPUs),
    tasks = ntasks,
    mem_str = r.MinMemory,
    gpus = gpus,
    gpu_type = gpu_type,
    nodelist = r.NodeList,
    hosts = util.expand_hostlist(r.NodeList),
    reason = r.Reason,
    submit = r.SubmitTime,
    start = r.StartTime,
    priority = tonumber(r.PriorityLong),
    qos = util.nullish(r.QOS) and "" or r.QOS,
    stdout = r.STDOUT,
    stderr = r.STDERR,
    workdir = r.WorkDir,
    name = r.Name,
  }
  job.gpus_per_node = nnodes > 0 and gpus / nnodes or gpus
  return job
end

local function new_user(name)
  return {
    name = name, running = 0, pending = 0, other = 0,
    gpus = 0, gpus_pending = 0, cpus = 0, cpus_pending = 0, mem = 0,
    nodes = {}, nnodes = 0, partitions = {}, gpu_hours = 0,
  }
end

---@param raw {jobs: table[], nodes: table[], partitions: table[]}
function M.build(raw, me)
  local snap = {
    time = os.time(),
    jobs = {},
    nodes = {},
    node_list = {},
    partitions = {},
    partition_list = {},
    users = {},
    user_list = {},
    gpu_types = {},
    pending_reasons = {},
    totals = {
      nodes = 0, nodes_by_kind = {},
      cpus = 0, cpus_alloc = 0, cpus_unavail = 0,
      mem = 0, mem_alloc = 0,
      gpus = 0, gpus_used = 0, gpus_unavail = 0, gpus_free = 0,
      jobs = 0, running = 0, pending = 0, other = 0, gpus_pending = 0,
    },
  }
  local T = snap.totals

  -- Partitions (summary rows) -------------------------------------------------
  for _, r in ipairs(raw.partitions or {}) do
    local name = r.Partition:gsub("%*$", "")
    local a, i, o, t = r.NodeAIOT:match("(%d+)/(%d+)/(%d+)/(%d+)")
    local p = {
      name = name,
      default = r.Partition:sub(-1) == "*",
      avail = r.Available,
      timelimit = r.Time,
      default_time = r.DefaultTime,
      nodelist = r.NodeList,
      nodes_alloc = tonumber(a) or 0, nodes_idle = tonumber(i) or 0,
      nodes_other = tonumber(o) or 0, nodes_total = tonumber(t) or 0,
      cpus = 0, cpus_alloc = 0, mem = 0, mem_alloc = 0,
      gpus = 0, gpus_used = 0, gpus_free = 0, gpus_unavail = 0,
      running = 0, pending = 0, gpus_pending = 0, users = {},
      free_nodes = 0, node_names = {},
    }
    snap.partitions[name] = p
    snap.partition_list[#snap.partition_list + 1] = p
  end

  -- Nodes (one row per node x partition) ---------------------------------------
  for _, r in ipairs(raw.nodes or {}) do
    local pname = r.Partition:gsub("%*$", "")
    local node = snap.nodes[r.NodeHost]
    if not node then
      local cpu_a, cpu_i, cpu_o, cpu_t = r.CPUsState:match("(%d+)/(%d+)/(%d+)/(%d+)")
      local gpus, gpu_types = util.parse_node_gpus(r.Gres)
      local gpus_used = util.parse_node_gpus(r.GresUsed)
      local st = M.node_state(r.StateComplete)
      node = {
        name = r.NodeHost,
        state = st,
        partitions = {},
        cpus = tonumber(cpu_t) or 0,
        cpus_alloc = tonumber(cpu_a) or 0,
        cpus_idle = tonumber(cpu_i) or 0,
        cpus_other = tonumber(cpu_o) or 0,
        load = tonumber(r.CPUsLoad),
        mem = num(r.Memory),
        mem_alloc = num(r.AllocMem),
        mem_free_os = tonumber(r.FreeMem),
        gpus = gpus,
        gpus_used = math.min(gpus_used, gpus),
        gpu_types = gpu_types,
        gres = r.Gres,
        features = util.nullish(r.Features) and "" or r.Features,
        reason = util.nullish(r.Reason) and "" or r.Reason,
        reason_time = util.nullish(r.Timestamp) and "" or r.Timestamp,
        reason_user = util.nullish(r.User) and "" or r.User,
        jobs = {},
        users = {},
      }
      node.gpus_free = node.state.usable and (node.gpus - node.gpus_used) or 0
      node.cpus_free = node.state.usable and node.cpus_idle or 0
      node.mem_free = node.state.usable and math.max(node.mem - node.mem_alloc, 0) or 0
      snap.nodes[node.name] = node
      snap.node_list[#snap.node_list + 1] = node

      T.nodes = T.nodes + 1
      T.nodes_by_kind[st.kind] = (T.nodes_by_kind[st.kind] or 0) + 1
      T.cpus = T.cpus + node.cpus
      T.cpus_alloc = T.cpus_alloc + node.cpus_alloc
      T.mem = T.mem + node.mem
      T.mem_alloc = T.mem_alloc + node.mem_alloc
      T.gpus = T.gpus + node.gpus
      T.gpus_used = T.gpus_used + node.gpus_used
      T.gpus_free = T.gpus_free + node.gpus_free
      if not st.usable then
        T.gpus_unavail = T.gpus_unavail + (node.gpus - node.gpus_used)
        T.cpus_unavail = T.cpus_unavail + node.cpus_idle
      end
      local used_left = node.gpus_used
      for typ, n in pairs(gpu_types) do
        local g = snap.gpu_types[typ] or { name = typ, total = 0, used = 0, free = 0, unavail = 0 }
        -- GresUsed is attributed to types in order; good enough for single-type nodes
        local u = math.min(used_left, n)
        used_left = used_left - u
        g.total = g.total + n
        g.used = g.used + u
        if st.usable then
          g.free = g.free + (n - u)
        else
          g.unavail = g.unavail + (n - u)
        end
        snap.gpu_types[typ] = g
      end
    end
    node.partitions[#node.partitions + 1] = pname

    local p = snap.partitions[pname]
    if p then
      p.cpus = p.cpus + node.cpus
      p.cpus_alloc = p.cpus_alloc + node.cpus_alloc
      p.mem = p.mem + node.mem
      p.mem_alloc = p.mem_alloc + node.mem_alloc
      p.gpus = p.gpus + node.gpus
      p.gpus_used = p.gpus_used + node.gpus_used
      p.gpus_free = p.gpus_free + node.gpus_free
      if not node.state.usable then
        p.gpus_unavail = p.gpus_unavail + (node.gpus - node.gpus_used)
      end
      if node.gpus_free > 0 or (node.gpus == 0 and node.cpus_free > 0) then
        p.free_nodes = p.free_nodes + 1
      end
      p.node_names[#p.node_names + 1] = node.name
    end
  end
  table.sort(snap.node_list, function(a, b)
    return util.natural_lt(a.name, b.name)
  end)
  -- sinfo -N lists a node's partitions in arbitrary order; use the partition order
  local prank = {}
  for i, p in ipairs(snap.partition_list) do
    prank[p.name] = i
  end
  for _, node in ipairs(snap.node_list) do
    table.sort(node.partitions, function(a, b)
      return (prank[a] or math.huge) < (prank[b] or math.huge)
    end)
  end

  -- Jobs ------------------------------------------------------------------------
  for _, r in ipairs(raw.jobs or {}) do
    local job = parse_job(r)
    snap.jobs[#snap.jobs + 1] = job
    T.jobs = T.jobs + 1

    local u = snap.users[job.user]
    if not u then
      u = new_user(job.user)
      snap.users[job.user] = u
      snap.user_list[#snap.user_list + 1] = u
    end
    for _, pn in ipairs(job.partitions) do
      u.partitions[pn] = true
    end

    if job.running then
      T.running = T.running + 1
      u.running = u.running + 1
      u.gpus = u.gpus + job.gpus
      u.cpus = u.cpus + job.cpus
      u.gpu_hours = u.gpu_hours + job.gpus * (job.elapsed or 0) / 3600
      for _, h in ipairs(job.hosts) do
        if not u.nodes[h] then
          u.nodes[h] = true
          u.nnodes = u.nnodes + 1
        end
        local node = snap.nodes[h]
        if node then
          node.jobs[#node.jobs + 1] = job
          node.users[job.user] = (node.users[job.user] or 0) + job.gpus_per_node
        end
      end
      local p = snap.partitions[job.partition]
      if p then
        p.running = p.running + 1
        p.users[job.user] = true
      end
    elseif job.pending then
      T.pending = T.pending + 1
      T.gpus_pending = T.gpus_pending + job.gpus
      u.pending = u.pending + 1
      u.gpus_pending = u.gpus_pending + job.gpus
      u.cpus_pending = u.cpus_pending + job.cpus
      for _, pn in ipairs(job.partitions) do
        local p = snap.partitions[pn]
        if p then
          p.pending = p.pending + 1
          p.gpus_pending = p.gpus_pending + job.gpus
        end
      end
      local reason = (job.reason or "?"):gsub("^%((.*)%)$", "%1")
      local pr = snap.pending_reasons[reason] or { reason = reason, jobs = 0, gpus = 0, users = {} }
      pr.jobs = pr.jobs + 1
      pr.gpus = pr.gpus + job.gpus
      pr.users[job.user] = true
      snap.pending_reasons[reason] = pr
    else
      T.other = T.other + 1
      u.other = u.other + 1
    end
  end

  table.sort(snap.jobs, function(a, b)
    local sa, sb = M.STATE_ORDER[a.state] or 99, M.STATE_ORDER[b.state] or 99
    if sa ~= sb then
      return sa < sb
    end
    if (a.user == me) ~= (b.user == me) then
      return a.user == me
    end
    if a.user ~= b.user then
      return a.user < b.user
    end
    return util.natural_lt(a.job_id, b.job_id)
  end)
  table.sort(snap.user_list, function(a, b)
    if a.gpus ~= b.gpus then
      return a.gpus > b.gpus
    end
    if a.running ~= b.running then
      return a.running > b.running
    end
    return a.name < b.name
  end)

  return snap
end

--- Build history rows from sacct records.
function M.history(records)
  local rows = {}
  for _, r in ipairs(records) do
    local gpus = util.parse_tres_gpus(r.AllocTRES) or util.parse_tres_gpus(r.ReqTRES) or 0
    rows[#rows + 1] = {
      job_id = r.JobID,
      user = r.User,
      partition = r.Partition,
      state = (r.State:match("^(%S+)") or r.State):upper(),
      state_raw = r.State,
      exit_code = r.ExitCode,
      elapsed = util.parse_duration(r.Elapsed),
      submit = r.Submit,
      start = r.Start,
      ["end"] = r.End,
      nnodes = tonumber(r.NNodes) or 0,
      cpus = tonumber(r.AllocCPUS) or 0,
      gpus = gpus,
      nodelist = r.NodeList,
      name = r.JobName,
    }
  end
  table.sort(rows, function(a, b)
    return util.natural_lt(b.job_id, a.job_id)
  end)
  return rows
end

return M
