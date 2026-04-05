--- ticktick.highlight — highlight groups and extmark-based syntax colouring.
---
--- Groups defined (all linked to built-ins so any colorscheme works):
---   TickTickId            dim short ID prefix
---   TickTickDone          dim + strikethrough for completed tasks
---   TickTickOverdue       red  — due date is in the past
---   TickTickToday         yellow — due today
---   TickTickPriorityHigh  red
---   TickTickPriorityMed   yellow
---   TickTickPriorityLow   blue/hint

local M = {}

M.ns = vim.api.nvim_create_namespace("ticktick")

local _GROUPS = {
  TickTickId           = { link = "Comment" },
  TickTickDone         = { link = "Comment", strikethrough = true },
  TickTickOverdue      = { link = "DiagnosticError" },
  TickTickToday        = { link = "DiagnosticWarn" },
  TickTickPriorityHigh = { link = "DiagnosticError" },
  TickTickPriorityMed  = { link = "DiagnosticWarn" },
  TickTickPriorityLow  = { link = "DiagnosticHint" },
}

--- (Re-)define all highlight groups. Safe to call multiple times.
function M.setup()
  for name, attrs in pairs(_GROUPS) do
    vim.api.nvim_set_hl(0, name, vim.tbl_extend("force", { default = true }, attrs))
  end
end

--- Apply extmark highlights to *bufnr* based on the rendered *lines* and their
--- corresponding *line_tasks* (parallel arrays returned by buf.tasks_to_lines).
---@param bufnr      integer
---@param lines      string[]
---@param line_tasks table[]   Task objects parallel to lines
function M.apply(bufnr, lines, line_tasks)
  vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
  local today = os.date("%Y-%m-%d") --[[@as string]]

  for i, line in ipairs(lines) do
    local row = i - 1  -- nvim uses 0-indexed rows

    -- [id8] prefix — dim
    local id_s, id_e = line:find("%[[%w]+%]")
    if id_s then
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickId", row, id_s - 1, id_e)
    end

    -- Completed tasks — dim the entire line
    if line:find("%[x%]", 1, true) then
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickDone", row, 0, -1)
    else
      -- Priority marker !high / !med / !low
      local pri_s, pri_e = line:find("![%a]+")
      if pri_s then
        local label = line:sub(pri_s, pri_e)
        local hl = "TickTickPriorityLow"
        if label == "!high" then hl = "TickTickPriorityHigh"
        elseif label == "!med"  then hl = "TickTickPriorityMed"
        end
        vim.api.nvim_buf_add_highlight(bufnr, M.ns, hl, row, pri_s - 1, pri_e)
      end

      -- Due date @YYYY-MM-DD — colour by urgency
      local due_s, due_e, due_date = line:find("@(%d%d%d%d%-%d%d%-%d%d)")
      if due_s and due_date then
        local hl
        if due_date < today then
          hl = "TickTickOverdue"
        elseif due_date == today then
          hl = "TickTickToday"
        end
        if hl then
          vim.api.nvim_buf_add_highlight(bufnr, M.ns, hl, row, due_s - 1, due_e)
        end
      end
    end
  end
end

return M
