-- Line/highlight builder used by the views.
local util = require("slurm.util")

---@class SlurmCanvas
---@field lines string[]
---@field hls table[] {row, col_start, col_end, group}
---@field items table<integer, table> 1-based line -> item under cursor
---@field width integer
local Canvas = {}
Canvas.__index = Canvas

local M = {}

function M.new(width)
  return setmetatable({ lines = {}, hls = {}, items = {}, width = width }, Canvas)
end

--- Append a line made of segments: { {text, hl?}, ... } (or a plain string).
function Canvas:line(segs, item)
  if type(segs) == "string" then
    segs = { { segs } }
  end
  local parts, col, row = {}, 0, #self.lines
  for _, s in ipairs(segs) do
    local text, hl = s[1] or "", s[2]
    parts[#parts + 1] = text
    if hl and #text > 0 then
      self.hls[#self.hls + 1] = { row, col, col + #text, hl }
    end
    col = col + #text
  end
  self.lines[#self.lines + 1] = table.concat(parts)
  if item then
    self.items[#self.lines] = item
  end
end

function Canvas:blank()
  self:line({})
end

--- Section title with a rule filling the rest of the width.
function Canvas:section(title, note)
  local segs = { { " " .. title .. " ", "SlurmSection" } }
  local used = vim.fn.strdisplaywidth(title) + 2
  if note and note ~= "" then
    segs[#segs + 1] = { note .. " ", "SlurmDim" }
    used = used + vim.fn.strdisplaywidth(note) + 1
  end
  segs[#segs + 1] = { string.rep("─", math.max(self.width - used - 2, 3)), "SlurmRule" }
  self:line(segs)
end

--- Usage bar segments. `parts` = { {value, hl}, ... } stacked left to right.
function M.bar(parts, total, width)
  local segs, filled = {}, 0
  if total and total > 0 then
    local acc = 0
    for _, p in ipairs(parts) do
      acc = acc + p[1]
      local upto = math.floor(acc / total * width + 0.5)
      if p[1] > 0 and upto == filled and upto < width then
        upto = filled + 1 -- never hide a non-zero part
      end
      upto = math.min(upto, width)
      if upto > filled then
        segs[#segs + 1] = { string.rep("█", upto - filled), p[2] }
        filled = upto
      end
    end
  end
  segs[#segs + 1] = { string.rep("░", width - filled), "SlurmBarEmpty" }
  return segs
end

--- Render a table.
---@param columns table[] { title, get(row) -> text, hl?; align?, max?, min?, flex? }
---@param rows table[]
---@param opts? { item?: fun(row): table, row_hl?: fun(row): string|nil, indent?: integer, header?: boolean }
function Canvas:table(columns, rows, opts)
  opts = opts or {}
  local indent = string.rep(" ", opts.indent or 1)
  local cells, widths = {}, {}
  for ci, col in ipairs(columns) do
    widths[ci] = vim.fn.strdisplaywidth(col.title)
  end
  for ri, row in ipairs(rows) do
    cells[ri] = {}
    for ci, col in ipairs(columns) do
      local text, hl = col.get(row)
      text = tostring(text == nil and "" or text)
      cells[ri][ci] = { text, hl }
      widths[ci] = math.max(widths[ci], vim.fn.strdisplaywidth(text))
    end
  end
  for ci, col in ipairs(columns) do
    if col.max then
      widths[ci] = math.min(widths[ci], col.max)
    end
    widths[ci] = math.max(widths[ci], col.min or 1)
  end
  -- shrink flexible columns to fit the window
  local sep = 2
  local total = #indent
  for _, w in ipairs(widths) do
    total = total + w + sep
  end
  local overflow = total - self.width
  if overflow > 0 then
    for ci = #columns, 1, -1 do
      if columns[ci].flex and overflow > 0 then
        local floor = math.max(vim.fn.strdisplaywidth(columns[ci].title), columns[ci].min or 8)
        local cut = math.min(overflow, widths[ci] - floor)
        if cut > 0 then
          widths[ci] = widths[ci] - cut
          overflow = overflow - cut
        end
      end
    end
  end

  if opts.header ~= false then
    local segs = { { indent } }
    for ci, col in ipairs(columns) do
      local text = util.fit(col.title, widths[ci], col.align)
      if ci == #columns then
        text = text:gsub("%s+$", "")
      end
      segs[#segs + 1] = { text, "SlurmColHeader" }
      if ci < #columns then
        segs[#segs + 1] = { string.rep(" ", sep) }
      end
    end
    self:line(segs)
  end
  for ri, row in ipairs(rows) do
    local row_hl = opts.row_hl and opts.row_hl(row)
    local segs = { { indent } }
    for ci, col in ipairs(columns) do
      local c = cells[ri][ci]
      local text = util.fit(c[1], widths[ci], col.align)
      if ci == #columns then
        text = text:gsub("%s+$", "")
      end
      segs[#segs + 1] = { text, c[2] or row_hl }
      if ci < #columns then
        segs[#segs + 1] = { string.rep(" ", sep) }
      end
    end
    self:line(segs, opts.item and opts.item(row) or nil)
  end
end

M.Canvas = Canvas
return M
