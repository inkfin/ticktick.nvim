--- ticktick.buf — render tasks into a Neovim scratch buffer and parse lines back.
---
--- Buffer line format (one task per line):
---   [id8]  [ ] title  !priority  @due
---
--- Examples:
---   [a1b2c3d4]  [ ] Buy milk  !high  @2025-06-01   (depth 0)
---   [e5f6a7b8]  └─ [ ] Sub-task                    (depth 1: └─ at col 12)
---   [c3d4e5f6]      └─ [ ] Sub-sub-task             (depth 2: └─ at col 16)
---               └─ [x] checklist item               (no id; col 0-11 blank)

local M = {}

local PRIORITY_LABEL = { [0] = "", [1] = "!low", [3] = "!med", [5] = "!high" }

--- Format a single task (or subtask) into one line string.
--- depth 0 → [id8]  [ ] title
--- depth 1 →     [id8]  [ ] title   (4 spaces per level, no tree character)
---@param t      table   task object
---@param depth  integer 0 = top-level, 1 = first subtask level, …
---@return string
local function _task_line(t, depth)
  local short_id = string.sub(t.id or "", 1, 8)
  local check    = (t.status == 2) and "x" or " "
  local pri      = PRIORITY_LABEL[t.priority] or ""
  local due      = ""
  if t.dueDate and t.dueDate ~= vim.NIL and t.dueDate ~= "" then
    due = "@" .. string.sub(tostring(t.dueDate), 1, 10)
  end
  local indent = string.rep("    ", depth)
  local prefix = indent .. string.format("[%s]  [%s] ", short_id, check)
  local parts  = { prefix .. t.title }
  if pri ~= "" then table.insert(parts, "  " .. pri) end
  if due ~= "" then table.insert(parts, "  " .. due) end
  return table.concat(parts)
end

--- Render a list of task objects (decoded JSON) into buffer lines.
--- Subtasks (parentId set) are rendered indented directly below their parent.
--- Checklist items (task.items[]) are rendered as further-indented rows.
---@param tasks table[]   Each element has: id, title, priority, dueDate, status, parentId?, items?
---@return string[], table[]   lines, line_tasks (parallel arrays)
function M.tasks_to_lines(tasks)
  local lines      = {}
  local line_tasks = {}

  -- Build lookup: id → task, and collect top-level tasks
  local by_id     = {}
  local top_level = {}
  for _, t in ipairs(tasks) do
    by_id[t.id] = t
  end
  for _, t in ipairs(tasks) do
    local pid = t.parentId
    if not pid or pid == vim.NIL or pid == "" or not by_id[pid] then
      table.insert(top_level, t)
    end
  end

  -- Collect subtasks per parent
  local children = {}  -- parent_id → list of child tasks
  for _, t in ipairs(tasks) do
    local pid = t.parentId
    if pid and pid ~= vim.NIL and pid ~= "" and by_id[pid] then
      children[pid] = children[pid] or {}
      table.insert(children[pid], t)
    end
  end

  local function emit(t, depth)
    table.insert(lines,      _task_line(t, depth))
    table.insert(line_tasks, t)

    -- Checklist items (embedded, no own task id).
    -- They sit one level deeper than the task that owns them.
    if t.items and #t.items > 0 then
      local item_indent = " " .. string.rep("    ", depth) .. "└─ "
      -- "            " = 12 spaces to align with the [ ] column of the owning task
      local id_placeholder = string.rep(" ", 12)
      for _, item in ipairs(t.items) do
        local item_check = (item.status ~= 0) and "x" or " "
        table.insert(lines,
          id_placeholder .. item_indent .. string.format("[%s] %s", item_check, item.title))
        table.insert(line_tasks, { _is_item = true, item = item, parent = t })
      end
    end

    -- Subtasks (separate Task objects with parentId pointing here)
    if children[t.id] then
      for _, child in ipairs(children[t.id]) do
        emit(child, depth + 1)
      end
    end
  end

  for _, t in ipairs(top_level) do
    emit(t, 0)
  end

  return lines, line_tasks
end

--- Parse a buffer line back into {id, done}.
--- Returns nil for checklist-item lines (which have no leading [id]).
--- Handles both depth-0 "[id8]  [ ] title" and depth-N "[id8]  └─ … [ ] title".
---@param  line string
---@return {id: string, done: boolean}|nil
function M.parse_line(line)
  local id, check = string.match(line, "^%s*%[([%w]+)%]%s+%[([x ])%]")
  if not id then return nil end
  return { id = id, done = check == "x" }
end

--- Create or reuse a scratch buffer for TickTick tasks.
---@param name string   Buffer name, e.g. "TickTick: Inbox"
---@return integer      Buffer handle
function M.get_or_create_buf(name)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b):find(name, 1, true) then
      return b
    end
  end

  local b = vim.api.nvim_create_buf(false, true)  -- unlisted, scratch
  vim.api.nvim_buf_set_name(b, name)
  vim.bo[b].filetype   = "ticktick"
  vim.bo[b].buftype    = "nofile"
  vim.bo[b].bufhidden  = "wipe"
  vim.bo[b].swapfile   = false
  vim.bo[b].modifiable = false
  return b
end

--- Replace all lines in *bufnr*, keeping the cursor row stable.
---@param bufnr  integer
---@param lines  string[]
function M.set_lines(bufnr, lines)
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = false
end

--- Open *bufnr* in a right vertical split, or focus its existing window.
---@param bufnr integer
function M.open_in_split(bufnr)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == bufnr then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd("botright vsplit")
  vim.api.nvim_win_set_buf(0, bufnr)
end

return M
