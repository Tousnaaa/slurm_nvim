local M = {}

--- Split `s` on a plain separator, keeping empty fields.
function M.split(s, sep)
  local out, start = {}, 1
  while true do
    local i, j = s:find(sep, start, true)
    if not i then
      out[#out + 1] = s:sub(start)
      return out
    end
    out[#out + 1] = s:sub(start, i - 1)
    start = j + 1
  end
end

function M.trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Split on commas that are not nested inside () or [].
function M.split_top(s)
  local out, depth, cur = {}, 0, {}
  for c in s:gmatch(".") do
    if c == "(" or c == "[" then
      depth = depth + 1
    elseif c == ")" or c == "]" then
      depth = depth - 1
    end
    if c == "," and depth == 0 then
      out[#out + 1] = table.concat(cur)
      cur = {}
    else
      cur[#cur + 1] = c
    end
  end
  if #cur > 0 then
    out[#out + 1] = table.concat(cur)
  end
  return out
end

--- Treat Slurm's placeholder values as empty.
function M.nullish(s)
  return s == nil or s == "" or s == "(null)" or s == "N/A" or s == "n/a" or s == "none" or s == "None"
end

--- Expand a Slurm hostlist expression ("gpu-[01-03,7],cpu1") into a list of hosts.
function M.expand_hostlist(expr)
  local hosts = {}
  if M.nullish(expr) then
    return hosts
  end
  local function expand(piece)
    local pre, inner, post = piece:match("^(.-)%[([^%]]*)%](.*)$")
    if not pre then
      hosts[#hosts + 1] = piece
      return
    end
    for _, range in ipairs(M.split(inner, ",")) do
      local a, b = range:match("^(%d+)%-(%d+)$")
      if a then
        local width = #a
        for n = tonumber(a), tonumber(b) do
          expand(pre .. string.format("%0" .. width .. "d", n) .. post)
        end
      else
        expand(pre .. range .. post)
      end
    end
  end
  for _, piece in ipairs(M.split_top(expr)) do
    expand(piece)
  end
  return hosts
end

--- Parse a node GRES string ("gpu:h100:8(S:0-1),gpu:a100:2") into total + per-type counts.
---@return integer total, table<string, integer> by_type
function M.parse_node_gpus(s)
  local total, by_type = 0, {}
  if M.nullish(s) or s == "(null)" then
    return 0, by_type
  end
  for _, entry in ipairs(M.split_top(s)) do
    entry = entry:gsub("%b()", "")
    local parts = M.split(entry, ":")
    if parts[1] == "gpu" then
      local count = tonumber((parts[#parts] or ""):match("^(%d+)")) or 0
      local typ = #parts >= 3 and parts[2] or "gpu"
      total = total + count
      by_type[typ] = (by_type[typ] or 0) + count
    end
  end
  return total, by_type
end

--- Parse GPUs out of a TRES string ("cpu=8,gres/gpu:h100=4", "gres/gpu:8", "gres:gpu:2").
---@return integer|nil count, string|nil gpu_type
function M.parse_tres_gpus(s)
  if M.nullish(s) then
    return nil
  end
  local untyped, typed, typ = nil, nil, nil
  for _, entry in ipairs(M.split_top(s)) do
    local e = entry:gsub("^gres[/:]", "")
    if e:match("^gpu[:=]") then
      local rest = e:sub(4)
      local t, n = rest:match("^[:=]([^:=]+)[:=](%d+)")
      if t and n then
        typed = (typed or 0) + tonumber(n)
        typ = typ or t
      else
        n = rest:match("^[:=](%d+)")
        if n then
          untyped = (untyped or 0) + tonumber(n)
        end
      end
    end
  end
  return untyped or typed, typ
end

--- Parse a memory string ("60G", "967512", "1.5T", "500M") into MiB.
function M.parse_mem(s)
  if M.nullish(s) then
    return nil
  end
  local num, unit = tostring(s):match("^([%d%.]+)([KMGTP]?)")
  num = tonumber(num)
  if not num then
    return nil
  end
  local mult = ({ K = 1 / 1024, M = 1, G = 1024, T = 1024 * 1024, P = 1024 * 1024 * 1024 })[unit] or 1
  return num * mult
end

function M.format_mem(mib)
  if not mib then
    return "-"
  end
  if mib >= 1024 * 1024 then
    return string.format("%.1fT", mib / 1024 / 1024)
  elseif mib >= 1024 then
    return string.format("%.0fG", mib / 1024)
  end
  return string.format("%.0fM", mib)
end

--- Parse a Slurm duration ("2-03:04:05", "1:02:03", "4:05", "UNLIMITED") into seconds.
function M.parse_duration(s)
  if M.nullish(s) or s == "UNLIMITED" or s == "INVALID" or s == "NOT_SET" or s == "infinite" then
    return nil
  end
  local days, rest = s:match("^(%d+)%-(.*)$")
  days = tonumber(days) or 0
  rest = rest or s
  local parts = M.split(rest, ":")
  local secs = 0
  for _, p in ipairs(parts) do
    secs = secs * 60 + (tonumber(p) or 0)
  end
  if #parts == 1 and days > 0 then
    secs = secs * 3600 -- "D-HH"
  end
  return days * 86400 + secs
end

function M.format_duration(secs)
  if not secs then
    return "-"
  end
  local d = math.floor(secs / 86400)
  local h = math.floor(secs % 86400 / 3600)
  local m = math.floor(secs % 3600 / 60)
  if d > 0 then
    return string.format("%dd%02dh", d, h)
  elseif h > 0 then
    return string.format("%dh%02dm", h, m)
  end
  return string.format("%dm%02ds", m, secs % 60)
end

function M.pct(used, total)
  if not total or total == 0 then
    return 0
  end
  return used / total * 100
end

--- Highlight group for a utilisation percentage.
function M.usage_hl(p)
  if p >= 90 then
    return "SlurmHigh"
  elseif p >= 60 then
    return "SlurmMid"
  end
  return "SlurmLow"
end

--- Compare strings so that embedded numbers sort numerically ("node2" < "node10").
function M.natural_lt(a, b)
  a, b = tostring(a), tostring(b)
  local ia, ib = 1, 1
  while ia <= #a and ib <= #b do
    local na, nb = a:match("^%d+", ia), b:match("^%d+", ib)
    if na and nb then
      local x, y = tonumber(na), tonumber(nb)
      if x ~= y then
        return x < y
      end
      ia, ib = ia + #na, ib + #nb
    else
      local ca, cb = a:sub(ia, ia), b:sub(ib, ib)
      if ca ~= cb then
        return ca < cb
      end
      ia, ib = ia + 1, ib + 1
    end
  end
  return #a - ia < #b - ib
end

--- Truncate/pad `s` to exactly `width` display cells.
function M.fit(s, width, align)
  s = tostring(s or "")
  local w = vim.fn.strdisplaywidth(s)
  if w > width then
    if width <= 1 then
      return vim.fn.strcharpart(s, 0, width)
    end
    local cut = vim.fn.strcharpart(s, 0, width - 1)
    while vim.fn.strdisplaywidth(cut) > width - 1 do
      cut = vim.fn.strcharpart(cut, 0, vim.fn.strchars(cut) - 1)
    end
    s = cut .. "…"
    w = vim.fn.strdisplaywidth(s)
  end
  local pad = string.rep(" ", width - w)
  if align == "right" then
    return pad .. s
  end
  return s .. pad
end

--- Expand the %-patterns Slurm allows in stdout/stderr paths.
function M.expand_log_path(path, job)
  if M.nullish(path) then
    return nil
  end
  local first_node = job.hosts and job.hosts[1] or ""
  local repl = {
    ["%%"] = "%",
    j = job.job_id,
    i = job.job_id,
    A = job.array_job_id ~= "" and job.array_job_id or job.job_id,
    a = job.array_task_id ~= "" and job.array_task_id or "4294967294",
    u = job.user,
    x = job.name,
    N = first_node,
    n = "0",
    t = "0",
  }
  path = path:gsub("%%(%d*)([%%jiAauxNnt])", function(pad, c)
    if c == "%" then
      return "%"
    end
    local v = tostring(repl[c] or "")
    if pad ~= "" and v:match("^%d+$") then
      v = string.format("%0" .. tonumber(pad) .. "d", tonumber(v))
    end
    return v
  end)
  if not path:match("^/") and job.workdir and not M.nullish(job.workdir) then
    path = job.workdir .. "/" .. path
  end
  return path
end

return M
