# slurm.nvim

A Slurm cluster dashboard inside Neovim. It shows who is running what, how many GPUs are
free and where, how loaded each partition is, which nodes are down and why, and your own
jobs. You can also act on jobs (details, logs, cancel) without leaving the editor.

It is pure Lua with no dependencies. It calls the standard Slurm CLI tools (`squeue`, `sinfo`,
`scontrol`, `scancel`, `sacct`) asynchronously, so the editor never blocks.

```
 Slurm @ mycluster │ [1 Overview]  2 Jobs   3 Nodes   4 Users   5 Partitions   6 History    updated 14:02:11 · auto 15s
  32 nodes  · 41 jobs (38 running, 3 pending)  · 4 active users
  you (alice): 6 running, 1 pending, 24 GPUs, 192 CPUs in use

 Resources ─────────────────────────────────────────────────────────────────────────────
  GPUs     ███████████████████████████░░░░░  216/256 used  84%   32 free  8 unavailable
  CPUs     ██████████████░░░░░░░░░░░░░░░░░░  2496/5632 used  44%   3136 idle
  Memory   ████████████░░░░░░░░░░░░░░░░░░░░  11.2T/29.5T allocated  38%
  Nodes    ██████████████████████████████░░  29/32 busy  12 alloc · 17 mixed · 2 idle · 1 drain/down

 Free GPUs (nodes where a job could start now) ─────────────────────────────────────────
  nodes with ≥8 free: 2   ≥4: 3   ≥2: 4   ≥1: 5
  NODE      FREE GPUS  FREE CPUS  FREE MEM  STATE  PARTITIONS
  gpu-07    8/8 a100     176/176      945G  idle   gpu,preempt
  gpu-21    8/8 a100     176/176      945G  idle   gpu,preempt
  gpu-12    4/8 a100     112/176      545G  mixed  gpu,preempt
  ...
 Partitions ────────────────────────────────────────────────────────────────────────────
  PARTITION  AVAIL  TIMELIMIT  NODES A/I/O/T     GPUS USED  FREE       CPUS USED  RUN  PEND  USERS
  gpu*       up     2-00:00:00     29/2/1/32  216/256  84%    32  2496/5632  44%   30     3  alice,bob,carol
  preempt    up       infinite     29/2/1/32  216/256  84%    32  2496/5632  44%    8     0  dave
 Users (running + pending) ─────────────────────────────────────────────────────────────
  USER   RUN  PEND  GPUS  GPU SHARE         PEND GPUS  CPUS  NODES  PARTITIONS
  bob     14     0    96  ■■■■■·······  38%          0   768     12  gpu
  carol   10     2    64  ■■■·········  25%         16   512      8  gpu
  alice    6     1    24  ■···········   9%          8   192      4  gpu
  dave     8     0    32  ■■··········  13%          0  1024      5  preempt
 Unavailable nodes (1) ─────────────────────────────────────────────────────────────────
  gpu-03    drained       8  2026-10-07 20:12:33  root  gpu xid error
```

## Features

- **Overview**: shows the cluster at a glance:
  - Usage bars for GPUs, CPUs, memory and nodes. GPUs on drained or down nodes count as *unavailable*, not as free.
  - A breakdown per GPU type.
  - "Where can I run?": how many nodes have ≥8, ≥4, ≥2 or ≥1 free GPUs, plus the best nodes with their free CPUs and memory.
  - A partition summary and a per-user summary.
  - The pending queue grouped by reason.
  - Drained or down nodes, with the reason, who set it, and when.
- **Jobs**: every job in the queue, including elapsed time, time left (red when under 30 minutes), GPUs and nodelist. Pending jobs show their reason and expected start time. Your own jobs are highlighted.
- **Nodes**: one row per node, with a per-GPU usage strip, CPU, load and memory, the users on the node with their GPU counts, its partitions, and the drain reason.
- **Users**: running and pending jobs, GPUs, share of the cluster, pending GPUs, CPUs, nodes, and GPU-hours of the running jobs.
- **Partitions**: availability, time limits, nodes, GPU, CPU and memory usage, running and pending jobs. Below the table, each partition gets a per-user breakdown.
- **History**: your recent jobs from `sacct`, including state, exit code, elapsed time and GPUs. This view needs Slurm accounting; without it you get a clear message instead.
- **Actions**:
  - Show job, node or partition details (`scontrol show`). The node details also list the jobs on that node.
  - Open a job's stdout or stderr. `%j`, `%A`, `%a`, `%x`, `%u` and `%N` in the path are expanded.
  - Cancel the job under the cursor, or every job in a visual selection. You are always asked to confirm first.
  - Yank a job id, node name or user name.
- **Filters**: free text, user, partition, "only mine", a state filter for each view (running, pending, GPU jobs, nodes with free GPUs or CPUs, busy, idle, unavailable), and a sort order for each view.
- **Auto-refresh** while the dashboard is open. The cursor stays on the same job or node across refreshes.
- A **statusline component** and a **`:checkhealth slurm`** check.

## Requirements

- Neovim ≥ 0.10
- Slurm client tools on `$PATH` (tested with Slurm 25.11; uses only long-standing `-O`/`-o` fields)

To try it without installing: `git clone https://github.com/Tousnaaa/slurm_nvim && nvim --cmd "set rtp^=./slurm_nvim"`, then `:Slurm`.

## Installation (lazy.nvim / LazyVim)

```lua
-- ~/.config/nvim/lua/plugins/slurm.lua
return {
  "Tousnaaa/slurm_nvim",
  main = "slurm",
  cmd = "Slurm",
  keys = {
    { "<leader>S", "<cmd>Slurm<cr>", desc = "Slurm dashboard" },
    { "<leader>Sj", "<cmd>Slurm mine<cr>", desc = "Slurm: my jobs" },
  },
  opts = {},
}
```

To show the status in LazyVim's lualine:

```lua
{
  "nvim-lualine/lualine.nvim",
  opts = function(_, opts)
    table.insert(opts.sections.lualine_x, {
      function() return require("slurm").status() end,
      cond = function() return package.loaded["slurm"] ~= nil end,
    })
  end,
}
```

## Commands

| Command | Description |
| --- | --- |
| `:Slurm` | Open the dashboard (last used view) |
| `:Slurm overview\|jobs\|nodes\|users\|partitions\|history` | Open on a specific view |
| `:Slurm mine` | Jobs view, filtered to your jobs |
| `:Slurm toggle` / `:Slurm close` | Toggle or close the dashboard |
| `:Slurm refresh` | Refresh now |
| `:Slurm job <id>` | `scontrol show job` popup |
| `:Slurm node <name>` | `scontrol show node` popup, plus the jobs on that node |

## Keymaps (inside the dashboard)

| Key | Action |
| --- | --- |
| `1`–`6`, `<Tab>`, `<S-Tab>` | Switch view |
| `<CR>`, `K` | Details for the job, node or partition under the cursor; on a user, show their jobs |
| `/` | Free-text filter (submit an empty string to clear it) |
| `u` / `p` | Filter by user / partition |
| `t` | Cycle the state filter for this view |
| `m` | Show only my jobs (or, in the Nodes view, only nodes running my jobs) |
| `F` | Clear all filters |
| `s` / `S` | Cycle the sort column / reverse the order |
| `dd` (or `d` in visual mode) | Cancel the job(s), after confirmation |
| `o` / `O` | Open the job's stdout / stderr in a new tab |
| `y` | Yank the job id, node name or user name |
| `r` / `R` | Refresh / toggle auto-refresh |
| `?` | Help |
| `q`, `<Esc>` | Close |

## Configuration

These are the defaults:

```lua
require("slurm").setup({
  refresh_interval = 15,          -- seconds, 0 disables auto-refresh
  layout = "float",               -- "float" or "tab"
  float = { width = 0.92, height = 0.88, border = "rounded" },
  default_view = "overview",
  user = vim.env.USER,            -- who "me" is
  history = { days = 7, all_users = false },
  bar_width = 32,
  max_free_nodes = 12,            -- rows in the overview's free-GPU list
  timeout = 20000,                -- ms per Slurm command
  commands = {                    -- override for wrappers or non-standard paths
    squeue = "squeue", sinfo = "sinfo", scontrol = "scontrol",
    scancel = "scancel", sacct = "sacct",
  },
  keymaps = { ... },              -- see :h slurm-keymaps; set a key to false to disable it
})
```

All highlight groups (`SlurmLow`, `SlurmMid`, `SlurmHigh`, `SlurmRunning`, `SlurmPending`,
`SlurmGpu`, `SlurmMe`, …) are defined with `default = true`, so your colorscheme can override them.

## How GPU numbers are computed

- **Node GPUs** come from `sinfo`'s `Gres` (total) and `GresUsed` (in use), so they are correct
  even on clusters that do not track `gres/gpu` in `AccountingStorageTRES`.
- **Free GPUs** counts only nodes that can accept jobs. GPUs on drained, down or maintenance
  nodes are reported as *unavailable*.
- **Job GPUs** come from the first of these that is set: `tres-alloc`, `tres-per-job`,
  `tres-per-node × nodes`, `tres-per-task × tasks`.
