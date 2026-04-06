--- ticktick.buf — render tasks into buffer lines and parse them back.
---
--- Line format (icon-based, no visible ID):
---   ○  Buy milk  ↑  @06-15  #errand        (active, high priority)
---   ✓  Old task  ↓  @06-01                  (completed, low priority)
---     └─ ○  Sub-task                        (subtask, depth 1)
---         └─ ✓  checklist item              (checklist item)

local M = {}

-- ── Icons ────────────────────────────────────────────────────────────────────

M.ICON_ACTIVE    = "○"
M.ICON_DONE      = "✓"
M.ICON_TREE      = "└─"
M.ICON_CHECK_OFF = "☐"
M.ICON_CHECK_ON  = "☑"

M.PRI_ICON = {
  [0] = "",        -- none
  [1] = " !",     -- low
  [3] = " !!",    -- medium
  [5] = " !!!",   -- high
}

-- ── Helpers ──────────────────────────────────────────────────────────────────

--- Format a due date for display: @MM-DD (or @YYYY-MM-DD if different year).
---@param dt_str string|nil
---@return string
local function _short_due(dt_str)
  if not dt_str or dt_str == "" or dt_str == vim.NIL then return "" end
  local s = tostring(dt_str)
  local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
  if not y then return "" end
  local cur_year = os.date("%Y")
  if y == cur_year then
    return "@" .. m .. "-" .. d
  end
  return "@" .. y .. "-" .. m .. "-" .. d
end

--- Format a single task (or subtask) into one display line.
---@param t      table   task object
---@param depth  integer 0 = top-level, 1+ = subtask
---@return string
local function _task_line(t, depth)
  local icon = (t.status == 2) and M.ICON_DONE or M.ICON_ACTIVE
  local pri  = M.PRI_ICON[t.priority] or ""
  local due  = _short_due(t.dueDate)

  -- Tags
  local tags_str = ""
  if t.tags and type(t.tags) == "table" and #t.tags > 0 then
    local tag_parts = {}
    for _, tag in ipairs(t.tags) do
      if tag ~= vim.NIL and tag ~= "" then
        table.insert(tag_parts, "#" .. tag)
      end
    end
    if #tag_parts > 0 then
      tags_str = table.concat(tag_parts, " ")
    end
  end

  local indent = string.rep("  ", depth)
  if depth > 0 then
    indent = indent .. M.ICON_TREE .. " "
  end

  local parts = { indent .. icon .. "  " .. (t.title or "") }
  if pri ~= ""      then table.insert(parts, pri) end
  if due ~= ""      then table.insert(parts, "  " .. due) end
  if tags_str ~= "" then table.insert(parts, "  " .. tags_str) end
  return table.concat(parts)
end

-- ── Public API ───────────────────────────────────────────────────────────────

--- Render a list of task objects (decoded JSON) into buffer lines.
--- Subtasks (parentId set) are rendered indented directly below their parent.
--- Checklist items (task.items[]) are rendered as further-indented rows.
---@param tasks table[]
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
  local children = {}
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

    -- Checklist items (embedded, no own task id) — use ☐/☑ to distinguish from subtasks
    if t.items and #t.items > 0 then
      local item_indent = string.rep("  ", depth + 1) .. "  "
      for _, item in ipairs(t.items) do
        local item_icon = (item.status ~= 0) and M.ICON_CHECK_ON or M.ICON_CHECK_OFF
        table.insert(lines, item_indent .. item_icon .. "  " .. item.title)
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
--- With the new icon format, we rely on _line_tasks for ID lookup.
--- This is kept as a fallback for edge cases.
---@param  line string
---@return {done: boolean}|nil
function M.parse_line(line)
  if line:find(M.ICON_DONE, 1, true) then
    return { done = true }
  elseif line:find(M.ICON_ACTIVE, 1, true) then
    return { done = false }
  end
  return nil
end

--- Create or reuse a scratch buffer for TickTick tasks.
---@param name string   Buffer name
---@return integer      Buffer handle
function M.get_or_create_buf(name)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) and vim.api.nvim_buf_get_name(b):find(name, 1, true) then
      return b
    end
  end

  local b = vim.api.nvim_create_buf(false, true)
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

return M
