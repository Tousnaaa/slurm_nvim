local M = {}

local links = {
  SlurmTitle = "Title",
  SlurmSection = "Function",
  SlurmRule = "FloatBorder",
  SlurmLabel = "Identifier",
  SlurmDim = "Comment",
  SlurmColHeader = "Statement",
  SlurmTab = "Comment",
  SlurmTabActive = "Title",
  SlurmFilter = "Constant",
  SlurmMe = "Special",
  SlurmGpu = "Type",
  SlurmLow = "DiagnosticOk",
  SlurmMid = "DiagnosticWarn",
  SlurmHigh = "DiagnosticInfo",
  SlurmBarEmpty = "NonText",
  SlurmUnavail = "DiagnosticError",
  SlurmRunning = "DiagnosticOk",
  SlurmPending = "DiagnosticWarn",
  SlurmFailed = "DiagnosticError",
  SlurmInfo = "DiagnosticHint",
  SlurmKey = "Identifier",
  SlurmError = "ErrorMsg",
}

function M.setup()
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end
  -- usage bars: high usage is "warning-ish" red for the cluster at a glance
  vim.api.nvim_set_hl(0, "SlurmHigh", { link = "DiagnosticError", default = true })
end

return M
