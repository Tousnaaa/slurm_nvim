-- Dashboard window, state and actions.
local config = require("slurm.config")
local fetch = require("slurm.fetch")
local model = require("slurm.model")
local render = require("slurm.render")
local util = require("slurm.util")
local views = require("slurm.views")

local M = {}

local ns = vim.api.nvim_create_namespace("slurm")

-- Persistent across open/close so filters and view are remembered.
M.state = {
  view = nil,
  me = nil,
  mine = false,
  user = nil,
  partition = nil,
  filter = nil,
  state_idx = {},
  sort = {},
  auto = true,
  -- runtime
  buf = nil,
  win = nil,
  tab = nil,
  timer = nil,
  snap = nil,
  errors = {},
  loading = false,
  cluster = nil,
  history = nil,
  history_err = nil,
  history_loading = false,
  items = {},
}
local S = M.state

local function valid_win()
  return S.win and vim.api.nvim_win_is_valid(S.win)
end

function M.is_open()
  return valid_win() and S.buf and vim.api.nvim_buf_is_valid(S.buf)
end

-- Rendering ---------------------------------------------------------------------------

local function tabs_winbar()
  local parts = { "%#SlurmTitle# Slurm" }
  if S.cluster then
    parts[#parts + 1] = "%#SlurmDim# @ %#SlurmFilter#" .. S.cluster:gsub("%%", "%%%%")
  end
  parts[#parts + 1] = "%#SlurmDim#  │ "
  for i, v in ipairs(views.order) do
    local hl = v == S.view and "%#SlurmTabActive#" or "%#SlurmTab#"
    local label = string.format("%d %s", i, views.titles[v])
    if v == S.view then
      label = "[" .. label .. "]"
    else
      label = " " .. label .. " "
    end
    parts[#parts + 1] = hl .. label .. " "
  end
  parts[#parts + 1] = "%=%#SlurmDim#"
  if S.loading then
    parts[#parts + 1] = "refreshing… "
  elseif S.snap then
    parts[#parts + 1] = "updated " .. os.date("%H:%M:%S", S.snap.time) .. " "
  end
  local interval = config.options.refresh_interval
  if interval > 0 then
    parts[#parts + 1] = S.auto and ("· auto " .. interval .. "s ") or "· auto off "
  end
  return table.concat(parts)
end

local function cursor_item()
  if not valid_win() then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(S.win)[1]
  return S.items[row], row
end

function M.render()
  if not M.is_open() then
    return
  end
  local width = vim.api.nvim_win_get_width(S.win)
  local c = render.new(width - 1)
  local cfg = config.options

  for name, err in pairs(S.errors or {}) do
    c:line({ { " " .. name .. ": ", "SlurmError" }, { (err:gsub("\n", " ")) } })
  end
  if not S.snap then
    c:line({ { "  Loading cluster state…", "SlurmDim" } })
  else
    views[S.view](c, S.snap, S, cfg)
  end

  -- remember what was under the cursor so the refresh does not move it
  local prev_item, prev_row = cursor_item()
  local prev_view = S.rendered_view

  vim.bo[S.buf].modifiable = true
  vim.api.nvim_buf_set_lines(S.buf, 0, -1, false, c.lines)
  vim.bo[S.buf].modifiable = false
  vim.api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
  for _, h in ipairs(c.hls) do
    pcall(vim.api.nvim_buf_set_extmark, S.buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4], priority = 200 })
  end
  S.items = c.items
  S.rendered_view = S.view
  vim.wo[S.win].winbar = tabs_winbar()

  local target
  if prev_view == S.view and prev_item and prev_item.id then
    for row, item in pairs(c.items) do
      if item.kind == prev_item.kind and item.id == prev_item.id then
        target = row
        break
      end
    end
  end
  if not target then
    if prev_view == S.view and prev_row then
      target = math.min(prev_row, #c.lines)
    else
      -- first selectable row of a fresh view
      local rows = vim.tbl_keys(c.items)
      table.sort(rows)
      target = rows[1] or 1
      if S.view == "overview" then
        target = 1
      end
    end
  end
  pcall(vim.api.nvim_win_set_cursor, S.win, { target, 0 })
end

local function update_winbar()
  if valid_win() then
    vim.wo[S.win].winbar = tabs_winbar()
  end
end

-- Data ---------------------------------------------------------------------------------

function M.load_history(force)
  if S.history_loading or (S.history and not force) then
    return
  end
  S.history_loading = true
  fetch.history(function(err, recs)
    S.history_loading = false
    S.history_err = err
    S.history = err and nil or model.history(recs)
    if S.view == "history" then
      M.render()
    end
  end)
end

function M.refresh()
  if S.loading then
    return
  end
  S.loading = true
  update_winbar()
  fetch.cluster_name(function(name)
    S.cluster = name
  end)
  fetch.snapshot(function(errors, raw)
    S.loading = false
    S.errors = errors
    if raw.jobs and (not errors.squeue or not errors.sinfo) then
      S.snap = model.build(raw, S.me)
    end
    require("slurm").last_snapshot = S.snap
    M.render()
  end)
  if S.view == "history" then
    M.load_history(true)
  end
end

local function start_timer()
  if S.timer then
    S.timer:stop()
    S.timer:close()
    S.timer = nil
  end
  local interval = config.options.refresh_interval
  if not S.auto or interval <= 0 then
    return
  end
  S.timer = vim.uv.new_timer()
  S.timer:start(interval * 1000, interval * 1000, vim.schedule_wrap(function()
    if M.is_open() then
      M.refresh()
    end
  end))
end

local function stop_timer()
  if S.timer then
    S.timer:stop()
    if not S.timer:is_closing() then
      S.timer:close()
    end
    S.timer = nil
  end
end

-- Window -------------------------------------------------------------------------------

local function float_config()
  local fo = config.options.float
  local cols, lines = vim.o.columns, vim.o.lines - vim.o.cmdheight
  local w = fo.width <= 1 and math.floor(cols * fo.width) or math.min(fo.width, cols - 2)
  local h = fo.height <= 1 and math.floor(lines * fo.height) or math.min(fo.height, lines - 2)
  local cfg = {
    relative = "editor",
    width = w,
    height = h,
    row = math.floor((lines - h) / 2) - 1,
    col = math.floor((cols - w) / 2),
    style = "minimal",
    border = fo.border,
    title = " Slurm ",
    title_pos = "center",
  }
  if vim.fn.has("nvim-0.10") == 1 then
    local km = config.options.keymaps
    local function key(k)
      return type(k) == "table" and k[1] or k
    end
    cfg.footer = string.format(" %s help · %s views · %s refresh · %s filter · %s close ",
      key(km.help) or "?", key(km.next_view) or "<Tab>", key(km.refresh) or "r", key(km.filter) or "/", key(km.close) or "q")
    cfg.footer_pos = "center"
  end
  return cfg
end

function M.close()
  stop_timer()
  local win, tab = S.win, S.tab
  S.win, S.tab = nil, nil
  if tab and vim.api.nvim_tabpage_is_valid(tab) and #vim.api.nvim_list_tabpages() > 1 then
    vim.cmd.tabclose(vim.api.nvim_tabpage_get_number(tab))
  elseif win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
  if S.buf and vim.api.nvim_buf_is_valid(S.buf) then
    pcall(vim.api.nvim_buf_delete, S.buf, { force = true })
  end
  S.buf = nil
end

local function set_view(view)
  if not vim.tbl_contains(views.order, view) then
    return vim.notify("slurm.nvim: unknown view " .. tostring(view), vim.log.levels.WARN)
  end
  S.view = view
  if view == "history" then
    M.load_history(false)
  end
  M.render()
end

local function cycle_view(delta)
  local idx = 1
  for i, v in ipairs(views.order) do
    if v == S.view then
      idx = i
    end
  end
  set_view(views.order[(idx - 1 + delta) % #views.order + 1])
end

-- Popups --------------------------------------------------------------------------------

local function popup(title, lines, opts)
  opts = opts or {}
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = opts.filetype or "slurmdetails"
  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.min(math.max(width + 2, 50), vim.o.columns - 8)
  local height = math.min(#lines, vim.o.lines - 8)
  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = math.max(height, 1),
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = config.options.float.border,
    title = " " .. title .. " ",
    title_pos = "center",
    zindex = 60,
  })
  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  for _, h in ipairs(opts.hls or {}) do
    pcall(vim.api.nvim_buf_set_extmark, buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
  if opts.keyvalue then
    vim.api.nvim_buf_call(buf, function()
      vim.cmd([[syntax match SlurmKey /\v(^|\s)\zs[A-Za-z][A-Za-z0-9_:/]*\ze\=/]])
      vim.cmd([[syntax match SlurmRunning /\v\=@<=RUNNING/]])
      vim.cmd([[syntax match SlurmPending /\v\=@<=PENDING/]])
    end)
  end
  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, k in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", k, close, { buffer = buf, nowait = true })
  end
  for k, fn in pairs(opts.keys or {}) do
    vim.keymap.set("n", k, function()
      fn(close, buf, win)
    end, { buffer = buf, nowait = true })
  end
  return buf, win
end

local function find_job(id)
  if not S.snap then
    return nil
  end
  for _, j in ipairs(S.snap.jobs) do
    if j.job_id == id then
      return j
    end
  end
end

local function open_log(job, which)
  local raw = which == "stderr" and job.stderr or job.stdout
  local path = util.expand_log_path(raw, job)
  if not path then
    return vim.notify("slurm.nvim: no " .. which .. " path for job " .. job.job_id, vim.log.levels.WARN)
  end
  if vim.fn.filereadable(path) == 0 then
    return vim.notify("slurm.nvim: cannot read " .. path, vim.log.levels.WARN)
  end
  if config.options.layout == "float" then
    M.close()
  end
  vim.cmd.tabedit(vim.fn.fnameescape(path))
  vim.bo.autoread = true
  vim.cmd("normal! G")
end

function M.show_job(id)
  fetch.show("job", id, function(err, out)
    if err then
      return vim.notify("slurm.nvim: " .. err, vim.log.levels.ERROR)
    end
    local lines = {}
    for l in out:gmatch("[^\n]+") do
      lines[#lines + 1] = l
    end
    local job = find_job(id)
    local hints = "q close"
    local keys = {}
    if job then
      hints = "o stdout · O stderr · dd cancel · q close"
      keys.o = function(close)
        close()
        open_log(job, "stdout")
      end
      keys.O = function(close)
        close()
        open_log(job, "stderr")
      end
      keys.dd = function(close)
        close()
        M.cancel({ job })
      end
    end
    table.insert(lines, 1, "")
    table.insert(lines, 1, " " .. hints)
    popup("Job " .. id, lines, {
      keyvalue = true,
      keys = keys,
      hls = { { 0, 0, #lines[1], "SlurmDim" } },
    })
  end)
end

function M.show_node(name)
  fetch.show("node", name, function(err, out)
    if err then
      return vim.notify("slurm.nvim: " .. err, vim.log.levels.ERROR)
    end
    -- scontrol packs several key=value pairs per line; keep its layout
    local c = render.new(math.min(vim.o.columns - 12, 160))
    for l in out:gmatch("[^\n]+") do
      c:line(l)
    end
    local node = S.snap and S.snap.nodes[name]
    if node and #node.jobs > 0 then
      c:blank()
      c:section("Jobs on " .. name, "(" .. #node.jobs .. ")")
      views.job_table(c, node.jobs, S)
    end
    local buf, win = popup("Node " .. name, c.lines, { keyvalue = true, hls = c.hls })
    vim.keymap.set("n", "<CR>", function()
      local row = vim.api.nvim_win_get_cursor(win)[1]
      local item = c.items[row]
      if item and item.kind == "job" then
        vim.api.nvim_win_close(win, true)
        M.show_job(item.id)
      end
    end, { buffer = buf, nowait = true })
  end)
end

function M.show_partition(name)
  fetch.show("partition", name, function(err, out)
    if err then
      return vim.notify("slurm.nvim: " .. err, vim.log.levels.ERROR)
    end
    local lines = { " n nodes in this partition · j jobs in this partition · q close", "" }
    for l in out:gmatch("[^\n]+") do
      lines[#lines + 1] = l
    end
    popup("Partition " .. name, lines, {
      keyvalue = true,
      hls = { { 0, 0, #lines[1], "SlurmDim" } },
      keys = {
        n = function(close)
          close()
          S.partition = name
          set_view("nodes")
        end,
        j = function(close)
          close()
          S.partition = name
          set_view("jobs")
        end,
      },
    })
  end)
end

function M.help()
  local km = config.options.keymaps
  local desc = {
    { "close", "close the dashboard" },
    { "refresh", "refresh now" },
    { "toggle_auto_refresh", "toggle auto-refresh" },
    { "next_view", "next view" },
    { "prev_view", "previous view" },
    { "details", "details (job / node / partition), user → their jobs" },
    { "filter", "free-text filter (empty clears)" },
    { "filter_user", "filter by user" },
    { "filter_partition", "filter by partition" },
    { "filter_state", "cycle state filter (jobs: running/pending/gpu, nodes: free/busy/…)" },
    { "toggle_mine", "only my jobs / nodes running my jobs" },
    { "clear_filters", "clear all filters" },
    { "sort", "cycle sort column" },
    { "reverse_sort", "reverse sort order" },
    { "cancel_job", "cancel job(s) under cursor / visual selection (asks first)" },
    { "open_stdout", "open the job's stdout file" },
    { "open_stderr", "open the job's stderr file" },
    { "yank", "yank job id / node / user name" },
    { "help", "this help" },
  }
  local lines, hls = { "" }, {}
  for _, d in ipairs(desc) do
    local k = km[d[1]]
    if k then
      local keys = type(k) == "table" and table.concat(k, " ") or k
      local l = string.format("  %-14s %s", keys, d[2])
      hls[#hls + 1] = { #lines, 2, 2 + #keys, "SlurmKey" }
      lines[#lines + 1] = l
    end
  end
  lines[#lines + 1] = string.format("  %-14s %s", "1-" .. #views.order, "jump to view (" .. table.concat(vim.tbl_map(function(v)
    return views.titles[v]
  end, views.order), ", ") .. ")")
  hls[#hls + 1] = { #lines - 1, 2, 2 + #("1-" .. #views.order), "SlurmKey" }
  lines[#lines + 1] = ""
  popup("Slurm keymaps", lines, { hls = hls })
end

-- Actions ---------------------------------------------------------------------------------

function M.cancel(jobs)
  jobs = vim.tbl_filter(function(j)
    return j.running or j.pending or j.state == "SUSPENDED"
  end, jobs)
  if #jobs == 0 then
    return vim.notify("slurm.nvim: no active job selected", vim.log.levels.WARN)
  end
  local others = vim.tbl_filter(function(j)
    return j.user ~= S.me
  end, jobs)
  local desc = #jobs == 1 and string.format("job %s (%s, %s)", jobs[1].job_id, jobs[1].name, jobs[1].user)
    or string.format("%d jobs", #jobs)
  local msg = "Cancel " .. desc .. "?"
  if #others > 0 then
    msg = msg .. string.format("\n%d of them belong to other users (scancel will likely refuse).", #others)
  end
  if vim.fn.confirm(msg, "&Yes\n&No", 2) ~= 1 then
    return
  end
  local remaining = #jobs
  for _, j in ipairs(jobs) do
    fetch.cancel(j.job_id, function(err)
      if err then
        vim.notify("slurm.nvim: scancel " .. j.job_id .. ": " .. err, vim.log.levels.ERROR)
      else
        vim.notify("slurm.nvim: cancelled " .. j.job_id)
      end
      remaining = remaining - 1
      if remaining == 0 then
        M.refresh()
      end
    end)
  end
end

local function items_in_range(l1, l2)
  local out = {}
  for row = math.min(l1, l2), math.max(l1, l2) do
    local item = S.items[row]
    if item and item.kind == "job" and item.job then
      out[#out + 1] = item.job
    end
  end
  return out
end

local function on_details()
  local item = cursor_item()
  if not item then
    return
  end
  if item.kind == "job" and item.history then
    local lines = {}
    for _, k in ipairs({ "job_id", "name", "user", "partition", "state_raw", "exit_code", "submit", "start", "end", "nnodes", "cpus", "gpus", "nodelist" }) do
      lines[#lines + 1] = string.format(" %-10s %s", k, tostring(item.history[k]))
    end
    popup("Job " .. item.id .. " (history)", lines)
  elseif item.kind == "job" then
    M.show_job(item.id)
  elseif item.kind == "node" then
    M.show_node(item.id)
  elseif item.kind == "partition" then
    M.show_partition(item.id)
  elseif item.kind == "user" then
    S.mine = false
    S.user = item.name or item.id
    set_view("jobs")
  end
end

local function choose(prompt, values, current, cb)
  local items = { "(all)" }
  vim.list_extend(items, values)
  vim.ui.select(items, {
    prompt = prompt,
    format_item = function(v)
      return v == current and (v .. "  ✓") or v
    end,
  }, function(choice)
    if choice then
      cb(choice ~= "(all)" and choice or nil)
      M.render()
    end
  end)
end

local function sortable_view()
  return views.sorts[S.view] ~= nil
end

local function map_keys()
  local km = config.options.keymaps
  local buf = S.buf
  local function map(name, fn, mode)
    local keys = km[name]
    if not keys then
      return
    end
    if type(keys) ~= "table" then
      keys = { keys }
    end
    for _, k in ipairs(keys) do
      vim.keymap.set(mode or "n", k, fn, { buffer = buf, nowait = true, silent = true, desc = "slurm: " .. name })
    end
  end

  map("close", M.close)
  map("refresh", function()
    if S.view == "history" then
      S.history = nil
    end
    M.refresh()
  end)
  map("toggle_auto_refresh", function()
    S.auto = not S.auto
    start_timer()
    update_winbar()
    vim.notify("slurm.nvim: auto-refresh " .. (S.auto and "on" or "off"))
  end)
  map("next_view", function() cycle_view(1) end)
  map("prev_view", function() cycle_view(-1) end)
  for i, v in ipairs(views.order) do
    vim.keymap.set("n", tostring(i), function() set_view(v) end, { buffer = buf, nowait = true, desc = "slurm: " .. v })
  end
  map("details", on_details)
  map("filter", function()
    vim.ui.input({ prompt = "Filter: ", default = S.filter or "" }, function(input)
      if input ~= nil then
        S.filter = input ~= "" and input or nil
        M.render()
      end
    end)
  end)
  map("filter_user", function()
    if not S.snap then
      return
    end
    local names = vim.tbl_map(function(u) return u.name end, S.snap.user_list)
    table.sort(names)
    choose("User", names, S.user, function(v)
      S.user = v
      S.mine = false
    end)
  end)
  map("filter_partition", function()
    if not S.snap then
      return
    end
    local names = vim.tbl_map(function(p) return p.name end, S.snap.partition_list)
    choose("Partition", names, S.partition, function(v) S.partition = v end)
  end)
  map("filter_state", function()
    local list = views.state_filters[S.view]
    if not list then
      return vim.notify("slurm.nvim: no state filter in this view", vim.log.levels.INFO)
    end
    S.state_idx[S.view] = (S.state_idx[S.view] or 1) % #list + 1
    M.render()
  end)
  map("toggle_mine", function()
    S.mine = not S.mine
    if S.mine then
      S.user = nil
    end
    if S.view == "overview" or S.view == "partitions" or S.view == "users" then
      S.view = "jobs"
    end
    M.render()
  end)
  map("clear_filters", function()
    S.mine, S.user, S.partition, S.filter = false, nil, nil, nil
    S.state_idx = {}
    M.render()
  end)
  map("sort", function()
    if not sortable_view() then
      return
    end
    local s = S.sort[S.view] or { idx = 1, reverse = false }
    s.idx = s.idx % #views.sorts[S.view] + 1
    S.sort[S.view] = s
    M.render()
  end)
  map("reverse_sort", function()
    if not sortable_view() then
      return
    end
    local s = S.sort[S.view] or { idx = 1, reverse = false }
    s.reverse = not s.reverse
    S.sort[S.view] = s
    M.render()
  end)
  map("cancel_job", function()
    local item = cursor_item()
    if item and item.kind == "job" and item.job then
      M.cancel({ item.job })
    end
  end)
  -- visual selection: cancel every job in range
  local ck = km.cancel_job
  if ck then
    local vkey = type(ck) == "table" and ck[1] or ck
    vkey = vkey == "dd" and "d" or vkey
    vim.keymap.set("x", vkey, function()
      local l1, l2 = vim.fn.line("v"), vim.fn.line(".")
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
      M.cancel(items_in_range(l1, l2))
    end, { buffer = buf, nowait = true, desc = "slurm: cancel selected jobs" })
  end
  local function with_job(fn)
    return function()
      local item = cursor_item()
      if item and item.kind == "job" and item.job then
        fn(item.job)
      else
        vim.notify("slurm.nvim: no live job under cursor", vim.log.levels.INFO)
      end
    end
  end
  map("open_stdout", with_job(function(j) open_log(j, "stdout") end))
  map("open_stderr", with_job(function(j) open_log(j, "stderr") end))
  map("yank", function()
    local item = cursor_item()
    if not item then
      return
    end
    local text = item.id or item.name
    vim.fn.setreg('"', text)
    pcall(vim.fn.setreg, "+", text)
    vim.notify("slurm.nvim: yanked " .. text)
  end)
  map("help", M.help)
end

function M.open(view)
  S.me = config.options.user
  if view then
    S.view = view
  end
  S.view = S.view or config.options.default_view
  if M.is_open() then
    vim.api.nvim_set_current_win(S.win)
    set_view(S.view)
    M.refresh()
    return
  end

  S.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[S.buf].bufhidden = "wipe"
  vim.bo[S.buf].filetype = "slurm"
  pcall(vim.api.nvim_buf_set_name, S.buf, "slurm://dashboard")

  if config.options.layout == "tab" then
    vim.cmd.tabnew()
    S.tab = vim.api.nvim_get_current_tabpage()
    local scratch = vim.api.nvim_get_current_buf()
    S.win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(S.win, S.buf)
    if scratch ~= S.buf and vim.api.nvim_buf_is_valid(scratch) then
      pcall(vim.api.nvim_buf_delete, scratch, { force = true })
    end
    vim.wo[S.win].number = false
    vim.wo[S.win].relativenumber = false
    vim.wo[S.win].signcolumn = "no"
    vim.wo[S.win].foldcolumn = "0"
    vim.wo[S.win].list = false
  else
    S.win = vim.api.nvim_open_win(S.buf, true, float_config())
  end
  vim.wo[S.win].wrap = false
  vim.wo[S.win].cursorline = true
  vim.wo[S.win].spell = false
  vim.wo[S.win].sidescrolloff = 0

  map_keys()

  local group = vim.api.nvim_create_augroup("SlurmDashboard", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWipeout", "BufHidden" }, {
    group = group,
    buffer = S.buf,
    callback = function()
      stop_timer()
      S.win, S.tab, S.buf = nil, nil, nil
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      if M.is_open() then
        if config.options.layout == "float" then
          vim.api.nvim_win_set_config(S.win, float_config())
        end
        M.render()
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(S.win),
    callback = function()
      stop_timer()
    end,
  })

  M.render()
  M.refresh()
  if S.view == "history" then
    M.load_history(false)
  end
  start_timer()
end

function M.toggle(view)
  if M.is_open() then
    M.close()
  else
    M.open(view)
  end
end

return M
