local M = {}

---@class SlurmConfig
M.defaults = {
  -- Seconds between automatic refreshes while the dashboard is open (0 disables).
  refresh_interval = 15,
  -- "float" (centered floating window) or "tab" (dedicated tabpage).
  layout = "float",
  float = {
    width = 0.92, -- fraction of the editor (<= 1) or absolute columns
    height = 0.88,
    border = "rounded",
  },
  default_view = "overview",
  -- User considered "me" (highlighting, the `m` filter, history view).
  user = vim.env.USER or vim.env.LOGNAME,
  -- How far back the history view (sacct) looks.
  history = { days = 7, all_users = false },
  -- Width of the usage bars in the overview.
  bar_width = 32,
  -- Max rows of the "nodes with free GPUs" list in the overview.
  max_free_nodes = 12,
  -- Command timeout in milliseconds.
  timeout = 20000,
  -- Executables (override if they are not on $PATH or need a wrapper).
  commands = {
    squeue = "squeue",
    sinfo = "sinfo",
    scontrol = "scontrol",
    scancel = "scancel",
    sacct = "sacct",
  },
  -- Buffer-local keymaps in the dashboard. Set a key to false to disable it.
  keymaps = {
    close = { "q", "<Esc>" },
    refresh = "r",
    toggle_auto_refresh = "R",
    next_view = "<Tab>",
    prev_view = "<S-Tab>",
    details = { "<CR>", "K" },
    filter = "/",
    filter_user = "u",
    filter_partition = "p",
    filter_state = "t",
    toggle_mine = "m",
    clear_filters = "F",
    sort = "s",
    reverse_sort = "S",
    cancel_job = "dd",
    open_stdout = "o",
    open_stderr = "O",
    yank = "y",
    help = "?",
  },
}

---@type SlurmConfig
M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts or {})
  -- keymap lists should replace, not merge index-by-index
  if opts and opts.keymaps then
    for k, v in pairs(opts.keymaps) do
      M.options.keymaps[k] = v
    end
  end
end

return M
