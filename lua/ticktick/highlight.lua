--- ticktick.highlight — highlight groups and extmark-based syntax colouring.
---
--- Groups:
---   TickTickIcon         the ○/✓ checkbox icon
---   TickTickDone         completed lines (dim + strikethrough)
---   TickTickOverdue      red — due date in the past
---   TickTickToday        yellow — due today
---   TickTickPriorityHigh red ↑
---   TickTickPriorityMed  yellow →
---   TickTickPriorityLow  blue ↓
---   TickTickTag          #tag labels
---   TickTickTree         └─ tree connectors
---   TickTickHint         dim hint line at bottom

local M = {}

local buf = require("ticktick.buf")

M.ns = vim.api.nvim_create_namespace("ticktick")

local _GROUPS = {
  TickTickIcon         = { fg = "#61afef", bold = true, default = true },
  TickTickCheckbox     = { fg = "#98c379", default = true },  -- ☐/☑ checklist items
  TickTickTitle        = { bold = true, default = true, link = "Title" },
  TickTickSep          = { link = "Comment" },
  TickTickDone         = { link = "Comment", strikethrough = true },
  TickTickOverdue      = { link = "DiagnosticError" },
  TickTickToday        = { link = "DiagnosticWarn" },
  TickTickPriorityHigh = { link = "DiagnosticError" },
  TickTickPriorityMed  = { link = "DiagnosticWarn" },
  TickTickPriorityLow  = { link = "DiagnosticHint" },
  TickTickTag          = { link = "Identifier" },
  TickTickTree         = { link = "Comment" },
  TickTickHint         = { link = "Comment" },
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
---@param line_tasks table[]
function M.apply(bufnr, lines, line_tasks)
  vim.api.nvim_buf_clear_namespace(bufnr, M.ns, 0, -1)
  local today = os.date("%Y-%m-%d") --[[@as string]]
  local cur_year = os.date("%Y")

  for i, line in ipairs(lines) do
    local row = i - 1  -- 0-indexed

    -- Tree connectors └─
    local tree_s, tree_e = line:find("└─", 1, true)
    if tree_s then
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickTree", row, tree_s - 1, tree_e)
    end

    -- Checklist items (☐/☑) — distinct from task icons (○/✓)
    local check_on_s = line:find(buf.ICON_CHECK_ON, 1, true)
    local check_off_s = line:find(buf.ICON_CHECK_OFF, 1, true)
    if check_on_s then
      -- Completed checklist item — dim line + highlight checkbox
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickDone", row, 0, -1)
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickCheckbox", row, check_on_s - 1, check_on_s - 1 + #buf.ICON_CHECK_ON)
    elseif check_off_s then
      -- Active checklist item — highlight checkbox
      vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickCheckbox", row, check_off_s - 1, check_off_s - 1 + #buf.ICON_CHECK_OFF)
    -- Completed tasks — ✓ icon present → dim the whole line
    else
      local done_s = line:find(buf.ICON_DONE, 1, true)
      if done_s then
        vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickDone", row, 0, -1)
        vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickIcon", row, done_s - 1, done_s - 1 + #buf.ICON_DONE)
      else
        -- Active icon ○
        local active_s = line:find(buf.ICON_ACTIVE, 1, true)
        if active_s then
          vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickIcon", row, active_s - 1, active_s - 1 + #buf.ICON_ACTIVE)
        end

        -- Priority: !!! (high), !! (med), ! (low)
        -- Match longest first to avoid !!! matching as ! + !!
        local pri_s, pri_e = line:find("!!!", 1, true)
        if pri_s then
          vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickPriorityHigh", row, pri_s - 1, pri_e)
        else
          pri_s, pri_e = line:find("!!", 1, true)
          if pri_s then
            vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickPriorityMed", row, pri_s - 1, pri_e)
          else
            pri_s, pri_e = line:find("!", 1, true)
            if pri_s then
              vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickPriorityLow", row, pri_s - 1, pri_e)
            end
          end
        end

        -- Due date @MM-DD or @YYYY-MM-DD — colour by urgency
        local due_s, due_e, due_date = line:find("@(%d%d%d%d%-%d%d%-%d%d)")
        if not due_s then
          -- Short form @MM-DD → expand to full for comparison
          local short_s, short_e, mm_dd = line:find("@(%d%d%-%d%d)")
          if short_s and mm_dd then
            due_s, due_e = short_s, short_e
            due_date = cur_year .. "-" .. mm_dd
          end
        end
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

        -- Tags #tagname
        local search_start = 1
        while true do
          local tag_s, tag_e = line:find("#%w+", search_start)
          if not tag_s then break end
          vim.api.nvim_buf_add_highlight(bufnr, M.ns, "TickTickTag", row, tag_s - 1, tag_e)
          search_start = tag_e + 1
        end
      end
    end
  end
end

return M
