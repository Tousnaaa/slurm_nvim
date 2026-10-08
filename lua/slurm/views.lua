-- Dashboard views: each renders the current snapshot into a canvas.
local render = require("slurm.render")
local util = require("slurm.util")

local M = {}

M.order = { "overview", "jobs", "nodes", "users", "partitions", "history" }
M.titles = {
  overview = "Overview",
  jobs = "Jobs",
  nodes = "Nodes",
  users = "Users",
  partitions = "Partitions",
  history = "History",
}

local fmt_dur = util.format_duration
local fmt_mem = util.format_mem

function M.job_state_hl(state)
  if state == "RUNNING" or state == "COMPLETED" then
    return "SlurmRunning"
  elseif state == "PENDING" or state == "REQUEUED" or state == "SUSPENDED" then
    return "SlurmPending"
  elseif state == "COMPLETING" or state == "CONFIGURING" or state == "RESIZING" then
    return "SlurmInfo"
  end
  return "SlurmFailed"
end

function M.node_state_hl(kind)
  return ({
    idle = "SlurmLow",
    mixed = "SlurmMid",
    alloc = "SlurmHigh",
    drain = "SlurmFailed",
    down = "SlurmFailed",
    maint = "SlurmInfo",
    reserved = "SlurmInfo",
  })[kind] or "SlurmDim"
end

local function is_me(name, st)
  return name == st.me
end

local function pct_str(used, total)
  return string.format("%3.0f%%", util.pct(used, total))
end

local function set_to_list(set)
  local out = vim.tbl_keys(set)
  table.sort(out, util.natural_lt)
  return out
end

local function matches(text, st)
  if not st.filter or st.filter == "" then
    return true
  end
  return text:lower():find(st.filter:lower(), 1, true) ~= nil
end

--- Sorting options per view: { name, less(a, b) }.
M.sorts = {
  jobs = {
    { "state", nil },
    { "gpus", function(a, b) return a.gpus > b.gpus end },
    { "elapsed", function(a, b) return (a.elapsed or 0) > (b.elapsed or 0) end },
    { "time left", function(a, b) return (a.left or math.huge) < (b.left or math.huge) end },
    { "user", function(a, b) return a.user < b.user end },
    { "job id", function(a, b) return util.natural_lt(b.job_id, a.job_id) end },
    { "partition", function(a, b) return a.partition < b.partition end },
    { "priority", function(a, b) return (a.priority or 0) > (b.priority or 0) end },
  },
  nodes = {
    { "name", nil },
    { "free gpus", function(a, b) return a.gpus_free > b.gpus_free end },
    { "free cpus", function(a, b) return a.cpus_free > b.cpus_free end },
    { "load", function(a, b) return (a.load or 0) > (b.load or 0) end },
    { "state", function(a, b) return a.state.kind < b.state.kind end },
    { "jobs", function(a, b) return #a.jobs > #b.jobs end },
  },
  users = {
    { "gpus", nil },
    { "running", function(a, b) return a.running > b.running end },
    { "pending", function(a, b) return a.pending > b.pending end },
    { "cpus", function(a, b) return a.cpus > b.cpus end },
    { "gpu hours", function(a, b) return a.gpu_hours > b.gpu_hours end },
    { "name", function(a, b) return a.name < b.name end },
  },
  partitions = {
    { "name", nil },
    { "free gpus", function(a, b) return a.gpus_free > b.gpus_free end },
    { "pending", function(a, b) return a.pending > b.pending end },
  },
  history = {
    { "job id", nil },
    { "elapsed", function(a, b) return (a.elapsed or 0) > (b.elapsed or 0) end },
    { "gpus", function(a, b) return a.gpus > b.gpus end },
    { "state", function(a, b) return a.state < b.state end },
  },
}

local function apply_sort(view, list, st)
  local s = st.sort[view] or { idx = 1, reverse = false }
  local def = M.sorts[view] and M.sorts[view][s.idx]
  local out = vim.list_slice(list)
  if def and def[2] then
    -- stable: fall back on the original order
    local pos = {}
    for i, v in ipairs(out) do
      pos[v] = i
    end
    table.sort(out, function(a, b)
      if def[2](a, b) then
        return true
      elseif def[2](b, a) then
        return false
      end
      return pos[a] < pos[b]
    end)
  end
  if s.reverse then
    local rev = {}
    for i = #out, 1, -1 do
      rev[#rev + 1] = out[i]
    end
    out = rev
  end
  return out
end

function M.sort_label(view, st)
  local s = st.sort[view] or { idx = 1, reverse = false }
  local def = M.sorts[view] and M.sorts[view][s.idx]
  if not def then
    return nil
  end
  return def[1] .. (s.reverse and " ↑" or "")
end

-- Filters ------------------------------------------------------------------------

--- Values cycled by the "state filter" key, per view.
M.state_filters = {
  jobs = { "all", "running", "pending", "gpu" },
  nodes = { "all", "free gpus", "free cpus", "busy", "idle", "unavailable" },
}

function M.state_filter(view, st)
  local list = M.state_filters[view]
  return list and list[st.state_idx[view] or 1] or nil
end

function M.filter_jobs(snap, st)
  local out = {}
  for _, j in ipairs(snap.jobs) do
    local ok = true
    if st.mine and j.user ~= st.me then
      ok = false
    elseif st.user and j.user ~= st.user then
      ok = false
    elseif st.partition and not vim.tbl_contains(j.partitions, st.partition) then
      ok = false
    else
      local sf = M.state_filter("jobs", st)
      if sf == "running" and not j.running then
        ok = false
      elseif sf == "pending" and not j.pending then
        ok = false
      elseif sf == "gpu" and j.gpus == 0 then
        ok = false
      end
    end
    if ok then
      ok = matches(table.concat({ j.job_id, j.user, j.account, j.partition, j.name, j.state, j.nodelist, j.reason, j.qos }, " "), st)
    end
    if ok then
      out[#out + 1] = j
    end
  end
  return apply_sort("jobs", out, st)
end

local function node_users(node, st)
  local parts = {}
  for _, name in ipairs(set_to_list(node.users)) do
    local g = node.users[name]
    parts[#parts + 1] = g > 0 and string.format("%s(%s)", name, (g % 1 == 0) and g or string.format("%.1f", g)) or name
  end
  return table.concat(parts, " ")
end

function M.filter_nodes(snap, st)
  local out = {}
  for _, n in ipairs(snap.node_list) do
    local ok = true
    if st.partition and not vim.tbl_contains(n.partitions, st.partition) then
      ok = false
    elseif (st.user or st.mine) and not n.users[st.mine and st.me or st.user] then
      ok = false
    else
      local sf = M.state_filter("nodes", st)
      if sf == "free gpus" and n.gpus_free == 0 then
        ok = false
      elseif sf == "free cpus" and n.cpus_free == 0 then
        ok = false
      elseif sf == "busy" and #n.jobs == 0 then
        ok = false
      elseif sf == "idle" and n.state.kind ~= "idle" then
        ok = false
      elseif sf == "unavailable" and n.state.usable then
        ok = false
      end
    end
    if ok then
      ok = matches(table.concat({ n.name, n.state.label, table.concat(n.partitions, ","), n.features, n.reason, node_users(n, st) }, " "), st)
    end
    if ok then
      out[#out + 1] = n
    end
  end
  return apply_sort("nodes", out, st)
end

-- Shared table definitions -----------------------------------------------------------

local function job_columns(width, opts)
  opts = opts or {}
  local cols = {
    { title = "JOBID", get = function(j) return j.job_id end, align = "right" },
  }
  if not opts.hide_user then
    cols[#cols + 1] = { title = "USER", get = function(j) return j.user end, max = 16 }
  end
  vim.list_extend(cols, {
    { title = "PARTITION", get = function(j) return j.partition end, max = 16 },
    { title = "NAME", get = function(j) return j.name end, max = 40, flex = true, min = 12 },
    { title = "STATE", get = function(j) return j.state, M.job_state_hl(j.state) end },
    { title = "ELAPSED", get = function(j) return j.pending and "-" or fmt_dur(j.elapsed) end, align = "right" },
    {
      title = "LEFT",
      get = function(j)
        if not j.left then
          return j.limit_str == "UNLIMITED" and "∞" or "-", "SlurmDim"
        end
        local hl = (j.running and j.left < 1800) and "SlurmFailed" or nil
        return fmt_dur(j.left), hl
      end,
      align = "right",
    },
    { title = "NODES", get = function(j) return j.nnodes end, align = "right" },
    { title = "CPUS", get = function(j) return j.cpus end, align = "right" },
    {
      title = "GPUS",
      get = function(j)
        if j.gpus == 0 then
          return "-", "SlurmDim"
        end
        return j.gpus, "SlurmGpu"
      end,
      align = "right",
    },
    { title = "MEM", get = function(j) return j.mem_str end, align = "right" },
    {
      title = "NODELIST(REASON)",
      get = function(j)
        if j.pending then
          local est = (not util.nullish(j.start) and j.start ~= "Unknown") and ("  est. " .. j.start:gsub("T", " ")) or ""
          return "(" .. j.reason .. ")" .. est, "SlurmPending"
        end
        return j.nodelist
      end,
      flex = true,
      min = 16,
    },
  })
  return cols
end

local function job_row_hl(st)
  return function(j)
    return is_me(j.user, st) and "SlurmMe" or nil
  end
end

local function job_item(j)
  return { kind = "job", id = j.job_id, job = j }
end

-- Header -------------------------------------------------------------------------

local function filter_line(c, view, st, count_text)
  local segs = { { " " } }
  local function chip(label, value)
    segs[#segs + 1] = { label .. ":", "SlurmDim" }
    segs[#segs + 1] = { value, "SlurmFilter" }
    segs[#segs + 1] = { "  " }
  end
  if count_text then
    segs[#segs + 1] = { count_text, "SlurmTitle" }
    segs[#segs + 1] = { "   " }
  end
  if st.mine then
    chip("user", st.me .. " (mine)")
  elseif st.user then
    chip("user", st.user)
  end
  if st.partition then
    chip("partition", st.partition)
  end
  local sf = M.state_filter(view, st)
  if sf and sf ~= "all" then
    chip("show", sf)
  end
  if st.filter and st.filter ~= "" then
    chip("filter", "/" .. st.filter)
  end
  local sort = M.sort_label(view, st)
  if sort then
    chip("sort", sort)
  end
  c:line(segs)
  c:blank()
end

-- Overview ---------------------------------------------------------------------------

local function stat_bar(c, label, parts, total, width, text)
  local segs = { { "  " }, { util.fit(label, 9), "SlurmLabel" } }
  vim.list_extend(segs, render.bar(parts, total, width))
  vim.list_extend(segs, text)
  c:line(segs)
end

function M.overview(c, snap, st, cfg)
  local T = snap.totals
  local bw = math.max(10, math.min(cfg.bar_width, c.width - 70))

  -- Headline
  local users_active = 0
  for _, u in ipairs(snap.user_list) do
    if u.running > 0 then
      users_active = users_active + 1
    end
  end
  c:line({
    { "  " },
    { tostring(T.nodes), "SlurmTitle" }, { " nodes  · ", "SlurmDim" },
    { tostring(T.jobs), "SlurmTitle" }, { " jobs (", "SlurmDim" },
    { T.running .. " running", "SlurmRunning" }, { ", ", "SlurmDim" },
    { T.pending .. " pending", T.pending > 0 and "SlurmPending" or "SlurmDim" }, { ")  · ", "SlurmDim" },
    { tostring(users_active), "SlurmTitle" }, { " active users", "SlurmDim" },
  })
  local me = snap.users[st.me]
  if me then
    c:line({
      { "  " }, { "you", "SlurmMe" }, { " (" .. st.me .. "): ", "SlurmDim" },
      { me.running .. " running", "SlurmRunning" }, { ", ", "SlurmDim" },
      { me.pending .. " pending", me.pending > 0 and "SlurmPending" or "SlurmDim" }, { ", ", "SlurmDim" },
      { me.gpus .. " GPUs", "SlurmGpu" }, { ", ", "SlurmDim" },
      { me.cpus .. " CPUs", "SlurmTitle" }, { " in use", "SlurmDim" },
    }, { kind = "user", name = st.me })
  end
  c:blank()

  -- Resource bars
  c:section("Resources")
  if T.gpus > 0 then
    local p = util.pct(T.gpus_used, T.gpus)
    stat_bar(c, "GPUs", { { T.gpus_used, util.usage_hl(p) }, { T.gpus_unavail, "SlurmUnavail" } }, T.gpus, bw, {
      { string.format("  %d/%d used ", T.gpus_used, T.gpus) },
      { pct_str(T.gpus_used, T.gpus), util.usage_hl(p) },
      { "   " },
      { T.gpus_free .. " free", T.gpus_free > 0 and "SlurmLow" or "SlurmFailed" },
      T.gpus_unavail > 0 and { "  " .. T.gpus_unavail .. " unavailable", "SlurmUnavail" } or { "" },
      T.gpus_pending > 0 and { "  " .. T.gpus_pending .. " requested by pending jobs", "SlurmPending" } or { "" },
    })
  end
  local cp = util.pct(T.cpus_alloc, T.cpus)
  stat_bar(c, "CPUs", { { T.cpus_alloc, util.usage_hl(cp) } }, T.cpus, bw, {
    { string.format("  %d/%d used ", T.cpus_alloc, T.cpus) },
    { pct_str(T.cpus_alloc, T.cpus), util.usage_hl(cp) },
    { "   " .. (T.cpus - T.cpus_alloc) .. " idle", "SlurmDim" },
  })
  local mp = util.pct(T.mem_alloc, T.mem)
  stat_bar(c, "Memory", { { T.mem_alloc, util.usage_hl(mp) } }, T.mem, bw, {
    { string.format("  %s/%s allocated ", fmt_mem(T.mem_alloc), fmt_mem(T.mem)) },
    { pct_str(T.mem_alloc, T.mem), util.usage_hl(mp) },
  })
  local K = T.nodes_by_kind
  local busy = (K.alloc or 0) + (K.mixed or 0)
  local bad = (K.drain or 0) + (K.down or 0) + (K.maint or 0)
  stat_bar(c, "Nodes", {
    { K.alloc or 0, "SlurmHigh" }, { K.mixed or 0, "SlurmMid" }, { bad, "SlurmUnavail" },
  }, T.nodes, bw, {
    { string.format("  %d/%d busy  ", busy, T.nodes) },
    { (K.alloc or 0) .. " alloc", "SlurmHigh" }, { " · ", "SlurmDim" },
    { (K.mixed or 0) .. " mixed", "SlurmMid" }, { " · ", "SlurmDim" },
    { (K.idle or 0) .. " idle", "SlurmLow" }, { " · ", "SlurmDim" },
    { bad .. " drain/down", bad > 0 and "SlurmFailed" or "SlurmDim" },
  })

  -- GPU types
  local types = vim.tbl_values(snap.gpu_types)
  if #types > 0 then
    table.sort(types, function(a, b) return a.total > b.total end)
    c:blank()
    c:section("GPU types")
    for _, g in ipairs(types) do
      local p = util.pct(g.used, g.total)
      local segs = { { "  " }, { util.fit(g.name, 9), "SlurmGpu" } }
      vim.list_extend(segs, render.bar({ { g.used, util.usage_hl(p) }, { g.unavail, "SlurmUnavail" } }, g.total, bw))
      vim.list_extend(segs, {
        { string.format("  %d/%d used ", g.used, g.total) },
        { pct_str(g.used, g.total), util.usage_hl(p) },
        { "   " }, { g.free .. " free", g.free > 0 and "SlurmLow" or "SlurmFailed" },
        g.unavail > 0 and { "  " .. g.unavail .. " unavailable", "SlurmUnavail" } or { "" },
      })
      c:line(segs)
    end
  end

  -- Where can I run?
  if T.gpus > 0 then
    local free_nodes = {}
    local buckets = { 0, 0, 0, 0 } -- >=1, >=2, >=4, >=8
    for _, n in ipairs(snap.node_list) do
      if n.gpus_free > 0 then
        free_nodes[#free_nodes + 1] = n
        for i, th in ipairs({ 1, 2, 4, 8 }) do
          if n.gpus_free >= th then
            buckets[i] = buckets[i] + 1
          end
        end
      end
    end
    table.sort(free_nodes, function(a, b)
      if a.gpus_free ~= b.gpus_free then
        return a.gpus_free > b.gpus_free
      end
      if a.cpus_free ~= b.cpus_free then
        return a.cpus_free > b.cpus_free
      end
      return util.natural_lt(a.name, b.name)
    end)
    c:blank()
    c:section("Free GPUs", "(nodes where a job could start now)")
    c:line({
      { "  nodes with ≥8 free: ", "SlurmDim" }, { tostring(buckets[4]), buckets[4] > 0 and "SlurmLow" or "SlurmFailed" },
      { "   ≥4: ", "SlurmDim" }, { tostring(buckets[3]), "SlurmTitle" },
      { "   ≥2: ", "SlurmDim" }, { tostring(buckets[2]), "SlurmTitle" },
      { "   ≥1: ", "SlurmDim" }, { tostring(buckets[1]), "SlurmTitle" },
    })
    if #free_nodes > 0 then
      local shown = vim.list_slice(free_nodes, 1, cfg.max_free_nodes)
      c:table({
        { title = "NODE", get = function(n) return n.name end },
        {
          title = "FREE GPUS",
          get = function(n)
            local types = table.concat(vim.tbl_keys(n.gpu_types), ",")
            return string.format("%d/%d %s", n.gpus_free, n.gpus, types), "SlurmLow"
          end,
        },
        { title = "FREE CPUS", get = function(n) return n.cpus_free .. "/" .. n.cpus end, align = "right" },
        { title = "FREE MEM", get = function(n) return fmt_mem(n.mem_free) end, align = "right" },
        { title = "STATE", get = function(n) return n.state.label, M.node_state_hl(n.state.kind) end },
        { title = "PARTITIONS", get = function(n) return table.concat(n.partitions, ","), "SlurmDim" end, flex = true },
      }, shown, { indent = 2, item = function(n) return { kind = "node", id = n.name, node = n } end })
      if #free_nodes > #shown then
        c:line({ { string.format("  … %d more (see Nodes view, `t` in Nodes view filters on free GPUs)", #free_nodes - #shown), "SlurmDim" } })
      end
    end
  end

  -- Partitions
  c:blank()
  c:section("Partitions")
  M.partition_table(c, snap.partition_list, snap, st, true)

  -- Users
  c:blank()
  c:section("Users", "(running + pending)")
  M.user_table(c, snap.user_list, snap, st, true)

  -- Pending reasons
  local reasons = vim.tbl_values(snap.pending_reasons)
  if #reasons > 0 then
    table.sort(reasons, function(a, b) return a.jobs > b.jobs end)
    c:blank()
    c:section("Pending queue")
    c:table({
      { title = "REASON", get = function(r) return r.reason, "SlurmPending" end },
      { title = "JOBS", get = function(r) return r.jobs end, align = "right" },
      { title = "GPUS", get = function(r) return r.gpus end, align = "right" },
      { title = "USERS", get = function(r) return table.concat(set_to_list(r.users), ", "), "SlurmDim" end, flex = true },
    }, reasons, { indent = 2 })
  end

  -- Problem nodes
  local problems = {}
  for _, n in ipairs(snap.node_list) do
    if not n.state.usable or n.reason ~= "" then
      problems[#problems + 1] = n
    end
  end
  if #problems > 0 then
    c:blank()
    c:section("Unavailable nodes", "(" .. #problems .. ")")
    c:table({
      { title = "NODE", get = function(n) return n.name end },
      { title = "STATE", get = function(n) return n.state.label, M.node_state_hl(n.state.kind) end },
      { title = "GPUS", get = function(n) return n.gpus end, align = "right" },
      { title = "SINCE", get = function(n) return (n.reason_time:gsub("T", " ")), "SlurmDim" end },
      { title = "BY", get = function(n) return n.reason_user, "SlurmDim" end },
      { title = "REASON", get = function(n) return n.reason, "SlurmFailed" end, flex = true },
    }, problems, { indent = 2, item = function(n) return { kind = "node", id = n.name, node = n } end })
  end
end

-- Partitions -------------------------------------------------------------------------

function M.partition_table(c, list, snap, st, compact)
  local has_gpus = snap.totals.gpus > 0
  local cols = {
    {
      title = "PARTITION",
      get = function(p) return p.name .. (p.default and "*" or ""), p.default and "SlurmTitle" or nil end,
    },
    { title = "AVAIL", get = function(p) return p.avail, p.avail == "up" and "SlurmLow" or "SlurmFailed" end },
    { title = "TIMELIMIT", get = function(p) return p.timelimit end, align = "right" },
    {
      title = "NODES A/I/O/T",
      get = function(p) return string.format("%d/%d/%d/%d", p.nodes_alloc, p.nodes_idle, p.nodes_other, p.nodes_total) end,
      align = "right",
    },
  }
  if has_gpus then
    vim.list_extend(cols, {
      {
        title = "GPUS USED",
        get = function(p)
          if p.gpus == 0 then
            return "-", "SlurmDim"
          end
          return string.format("%d/%d %s", p.gpus_used, p.gpus, pct_str(p.gpus_used, p.gpus)), util.usage_hl(util.pct(p.gpus_used, p.gpus))
        end,
        align = "right",
      },
      {
        title = "FREE",
        get = function(p)
          if p.gpus == 0 then
            return "-", "SlurmDim"
          end
          return p.gpus_free, p.gpus_free > 0 and "SlurmLow" or "SlurmFailed"
        end,
        align = "right",
      },
    })
  end
  vim.list_extend(cols, {
    {
      title = "CPUS USED",
      get = function(p) return string.format("%d/%d %s", p.cpus_alloc, p.cpus, pct_str(p.cpus_alloc, p.cpus)), util.usage_hl(util.pct(p.cpus_alloc, p.cpus)) end,
      align = "right",
    },
    { title = "RUN", get = function(p) return p.running, p.running > 0 and "SlurmRunning" or "SlurmDim" end, align = "right" },
    { title = "PEND", get = function(p) return p.pending, p.pending > 0 and "SlurmPending" or "SlurmDim" end, align = "right" },
  })
  if not compact then
    vim.list_extend(cols, {
      { title = "PEND GPUS", get = function(p) return p.gpus_pending end, align = "right" },
      {
        title = "MEM USED",
        get = function(p) return string.format("%s/%s", fmt_mem(p.mem_alloc), fmt_mem(p.mem)) end,
        align = "right",
      },
      { title = "DEF TIME", get = function(p) return p.default_time, "SlurmDim" end },
    })
  end
  cols[#cols + 1] = {
    title = "USERS",
    get = function(p) return table.concat(set_to_list(p.users), ","), "SlurmDim" end,
    flex = true,
  }
  if not compact then
    cols[#cols + 1] = { title = "NODELIST", get = function(p) return p.nodelist, "SlurmDim" end, flex = true }
  end
  c:table(cols, list, { indent = 2, item = function(p) return { kind = "partition", id = p.name, partition = p } end })
end

function M.partitions(c, snap, st)
  local list = {}
  for _, p in ipairs(snap.partition_list) do
    if matches(p.name .. " " .. p.nodelist, st) then
      list[#list + 1] = p
    end
  end
  list = apply_sort("partitions", list, st)
  filter_line(c, "partitions", st, #list .. " partitions")
  M.partition_table(c, list, snap, st, false)

  -- Per-partition user breakdown
  for _, p in ipairs(list) do
    local rows = {}
    for _, u in ipairs(snap.user_list) do
      local r = { name = u.name, running = 0, pending = 0, gpus = 0, cpus = 0 }
      for _, j in ipairs(snap.jobs) do
        if j.user == u.name and vim.tbl_contains(j.partitions, p.name) then
          if j.running then
            r.running = r.running + 1
            r.gpus = r.gpus + j.gpus
            r.cpus = r.cpus + j.cpus
          elseif j.pending then
            r.pending = r.pending + 1
          end
        end
      end
      if r.running + r.pending > 0 then
        rows[#rows + 1] = r
      end
    end
    if #rows > 0 then
      table.sort(rows, function(a, b) return a.gpus > b.gpus end)
      c:blank()
      c:section(p.name, string.format("· %d running · %d pending", p.running, p.pending))
      c:table({
        { title = "USER", get = function(r) return r.name, is_me(r.name, st) and "SlurmMe" or nil end },
        { title = "RUN", get = function(r) return r.running end, align = "right" },
        { title = "PEND", get = function(r) return r.pending end, align = "right" },
        { title = "GPUS", get = function(r) return r.gpus, "SlurmGpu" end, align = "right" },
        { title = "SHARE", get = function(r) return pct_str(r.gpus, p.gpus), "SlurmDim" end, align = "right" },
        { title = "CPUS", get = function(r) return r.cpus end, align = "right" },
      }, rows, { indent = 4, item = function(r) return { kind = "user", id = r.name, name = r.name } end })
    end
  end
end

-- Users -------------------------------------------------------------------------------

function M.user_table(c, list, snap, st, compact)
  local T = snap.totals
  local share_w = 12
  local cols = {
    { title = "USER", get = function(u) return u.name, is_me(u.name, st) and "SlurmMe" or "SlurmTitle" end },
    { title = "RUN", get = function(u) return u.running, u.running > 0 and "SlurmRunning" or "SlurmDim" end, align = "right" },
    { title = "PEND", get = function(u) return u.pending, u.pending > 0 and "SlurmPending" or "SlurmDim" end, align = "right" },
  }
  if T.gpus > 0 then
    vim.list_extend(cols, {
      { title = "GPUS", get = function(u) return u.gpus, "SlurmGpu" end, align = "right" },
      {
        title = "GPU SHARE",
        get = function(u)
          local filled = math.floor(u.gpus / T.gpus * share_w + 0.5)
          if u.gpus > 0 and filled == 0 then
            filled = 1
          end
          return string.rep("■", filled) .. string.rep("·", share_w - filled) .. pct_str(u.gpus, T.gpus), "SlurmGpu"
        end,
      },
      { title = "PEND GPUS", get = function(u) return u.gpus_pending, u.gpus_pending > 0 and "SlurmPending" or "SlurmDim" end, align = "right" },
    })
  end
  vim.list_extend(cols, {
    { title = "CPUS", get = function(u) return u.cpus end, align = "right" },
    { title = "NODES", get = function(u) return u.nnodes end, align = "right" },
  })
  if not compact then
    if T.gpus > 0 then
      cols[#cols + 1] = {
        title = "GPU·H (running)",
        get = function(u) return string.format("%.0f", u.gpu_hours) end,
        align = "right",
      }
    end
    cols[#cols + 1] = { title = "OTHER", get = function(u) return u.other, "SlurmDim" end, align = "right" }
  end
  cols[#cols + 1] = {
    title = "PARTITIONS",
    get = function(u) return table.concat(set_to_list(u.partitions), ","), "SlurmDim" end,
    flex = true,
  }
  c:table(cols, list, { indent = 2, item = function(u) return { kind = "user", id = u.name, name = u.name } end })
end

function M.users(c, snap, st)
  local list = {}
  for _, u in ipairs(snap.user_list) do
    if matches(u.name .. " " .. table.concat(vim.tbl_keys(u.partitions), " "), st) and (not st.partition or u.partitions[st.partition]) then
      list[#list + 1] = u
    end
  end
  list = apply_sort("users", list, st)
  filter_line(c, "users", st, #list .. " users")
  M.user_table(c, list, snap, st, false)
  c:blank()
  c:line({ { "  <CR> on a user shows their jobs", "SlurmDim" } })
end

-- Jobs ---------------------------------------------------------------------------------

function M.jobs(c, snap, st)
  local list = M.filter_jobs(snap, st)
  local run, pend, gpus = 0, 0, 0
  for _, j in ipairs(list) do
    if j.running then
      run = run + 1
      gpus = gpus + j.gpus
    elseif j.pending then
      pend = pend + 1
    end
  end
  filter_line(c, "jobs", st, string.format("%d jobs · %d running · %d pending · %d GPUs in use", #list, run, pend, gpus))
  if #list == 0 then
    c:line({ { "  No jobs match.", "SlurmDim" } })
    return
  end
  c:table(job_columns(c.width), list, { indent = 1, row_hl = job_row_hl(st), item = job_item })
end

-- Nodes ---------------------------------------------------------------------------------

function M.nodes(c, snap, st)
  local list = M.filter_nodes(snap, st)
  local free = 0
  for _, n in ipairs(list) do
    free = free + n.gpus_free
  end
  filter_line(c, "nodes", st, string.format("%d nodes · %d free GPUs", #list, free))
  local has_gpus = snap.totals.gpus > 0
  local cols = {
    { title = "NODE", get = function(n) return n.name end },
    { title = "STATE", get = function(n) return n.state.label, M.node_state_hl(n.state.kind) end, max = 22 },
  }
  if has_gpus then
    cols[#cols + 1] = {
      title = "GPUS",
      get = function(n)
        if n.gpus == 0 then
          return "-", "SlurmDim"
        end
        local cells = string.rep("■", n.gpus_used) .. string.rep("·", n.gpus - n.gpus_used)
        if n.gpus > 16 then
          cells = ""
        end
        local hl = not n.state.usable and "SlurmUnavail" or (n.gpus_free == 0 and "SlurmHigh" or (n.gpus_used == 0 and "SlurmLow" or "SlurmMid"))
        return string.format("%s %d/%d", cells, n.gpus_used, n.gpus), hl
      end,
    }
    cols[#cols + 1] = { title = "TYPE", get = function(n) return table.concat(vim.tbl_keys(n.gpu_types), ","), "SlurmDim" end }
  end
  vim.list_extend(cols, {
    {
      title = "CPUS A/T",
      get = function(n) return n.cpus_alloc .. "/" .. n.cpus, util.usage_hl(util.pct(n.cpus_alloc, n.cpus)) end,
      align = "right",
    },
    {
      title = "LOAD",
      get = function(n)
        if not n.load then
          return "-", "SlurmDim"
        end
        local hl = n.load > n.cpus and "SlurmFailed" or nil
        return string.format("%.1f", n.load), hl
      end,
      align = "right",
    },
    {
      title = "MEM A/T",
      get = function(n) return fmt_mem(n.mem_alloc) .. "/" .. fmt_mem(n.mem), util.usage_hl(util.pct(n.mem_alloc, n.mem)) end,
      align = "right",
    },
    { title = "JOBS", get = function(n) return #n.jobs, #n.jobs > 0 and nil or "SlurmDim" end, align = "right" },
    { title = "USERS (GPUS)", get = function(n) return node_users(n, st) end, flex = true, min = 12 },
    { title = "PARTITIONS", get = function(n) return table.concat(n.partitions, ","), "SlurmDim" end, flex = true, max = 30 },
    { title = "REASON", get = function(n) return n.reason, "SlurmFailed" end, flex = true, max = 40 },
  })
  c:table(cols, list, {
    indent = 1,
    row_hl = function(n) return n.users[st.me] and "SlurmMe" or nil end,
    item = function(n) return { kind = "node", id = n.name, node = n } end,
  })
end

-- History ---------------------------------------------------------------------------------

function M.history(c, snap, st, cfg)
  if st.history_loading and not st.history then
    c:line({ { "  Loading job history (sacct)…", "SlurmDim" } })
    return
  end
  if st.history_err then
    c:line({ { "  sacct failed: ", "SlurmFailed" }, { st.history_err } })
    c:blank()
    c:line({ { "  Job history needs Slurm accounting (slurmdbd). Live data is still available in the other views.", "SlurmDim" } })
    return
  end
  local list = {}
  for _, h in ipairs(st.history or {}) do
    if matches(table.concat({ h.job_id, h.user, h.name, h.partition, h.state_raw, h.nodelist }, " "), st)
      and (not st.partition or h.partition == st.partition)
      and (not st.user or h.user == st.user) then
      list[#list + 1] = h
    end
  end
  list = apply_sort("history", list, st)
  local counts = {}
  for _, h in ipairs(list) do
    counts[h.state] = (counts[h.state] or 0) + 1
  end
  local summary = {}
  for state, n in pairs(counts) do
    summary[#summary + 1] = n .. " " .. state:lower()
  end
  table.sort(summary)
  filter_line(c, "history", st, string.format("%d jobs in the last %d days%s · %s",
    #list, cfg.history.days, cfg.history.all_users and " (all users)" or "", table.concat(summary, ", ")))
  c:table({
    { title = "JOBID", get = function(h) return h.job_id end, align = "right" },
    { title = "USER", get = function(h) return h.user end },
    { title = "NAME", get = function(h) return h.name end, max = 40, flex = true, min = 12 },
    { title = "PARTITION", get = function(h) return h.partition end },
    { title = "STATE", get = function(h) return h.state_raw, M.job_state_hl(h.state) end, max = 20 },
    { title = "EXIT", get = function(h) return h.exit_code, h.exit_code ~= "0:0" and "SlurmFailed" or "SlurmDim" end },
    { title = "ELAPSED", get = function(h) return fmt_dur(h.elapsed) end, align = "right" },
    { title = "START", get = function(h) return (h.start:gsub("T", " ")), "SlurmDim" end },
    { title = "END", get = function(h) return (h["end"]:gsub("T", " ")), "SlurmDim" end },
    { title = "NODES", get = function(h) return h.nnodes end, align = "right" },
    { title = "GPUS", get = function(h) return h.gpus > 0 and h.gpus or "-", h.gpus > 0 and "SlurmGpu" or "SlurmDim" end, align = "right" },
    { title = "NODELIST", get = function(h) return h.nodelist, "SlurmDim" end, flex = true },
  }, list, { indent = 1, item = function(h) return { kind = "job", id = h.job_id, history = h } end })
end

--- Jobs table for a details popup (e.g. jobs on a node).
function M.job_table(c, jobs, st)
  c:table(job_columns(c.width), jobs, { indent = 1, row_hl = job_row_hl(st), item = job_item })
end

return M
