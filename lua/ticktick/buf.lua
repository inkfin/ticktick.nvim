--- ticktick.buf — render tasks into a Neovim scratch buffer and parse lines back.
---
--- Buffer line format (one task per line):
---   [id8]  [ ] title  !priority  @due
---
--- Examples:
---   [a1b2c3d4]  [ ] Buy milk  !high  @2025-06-01
---   [e5f6a7b8]  [x] Already done

local M = {}

local PRIORITY_LABEL = { [0] = "", [1] = "!low", [3] = "!med", [5] = "!high" }

--- Render a list of task objects (decoded JSON) into buffer lines.
---@param tasks table[]   Each element has: id, title, priority, dueDate, status
---@return string[]       Lines ready for nvim_buf_set_lines
function M.tasks_to_lines(tasks)
  local lines = {}
  for _, t in ipairs(tasks) do
    local short_id = string.sub(t.id or "", 1, 8)
    local check    = (t.status == 2) and "x" or " "
    local pri      = PRIORITY_LABEL[t.priority] or ""
    local due      = ""
    if t.dueDate and t.dueDate ~= vim.NIL and t.dueDate ~= "" then
      -- dueDate arrives as ISO string, e.g. "2025-06-01T00:00:00"
      due = "@" .. string.sub(tostring(t.dueDate), 1, 10)
    end

    local parts = { string.format("[%s]  [%s] %s", short_id, check, t.title) }
    if pri ~= "" then table.insert(parts, "  " .. pri) end
    if due ~= "" then table.insert(parts, "  " .. due) end
    table.insert(lines, table.concat(parts))
  end
  return lines
end

--- Parse a buffer line back into {id, done}.
---@param  line string
---@return {id: string, done: boolean}|nil   nil if line doesn't match format
function M.parse_line(line)
  -- Match: [id8]  [x|space] ...
  local id, check = string.match(line, "^%[([%w]+)%]%s+%[([x ])%]")
  if not id then return nil end
  return { id = id, done = check == "x" }
end

--- Create or reuse a scratch buffer for TickTick tasks.
---@param name string   Buffer name, e.g. "TickTick Inbox"
---@return integer      Buffer handle
function M.get_or_create_buf(name)
  -- Reuse if already open
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf):find(name, 1, true) then
      return buf
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)  -- unlisted, scratch
  vim.api.nvim_buf_set_name(buf, name)
  vim.bo[buf].filetype  = "ticktick"
  vim.bo[buf].buftype   = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile  = false
  vim.bo[buf].modifiable = false
  return buf
end

--- Replace all lines in *buf* with *lines*, keeping the cursor stable.
---@param buf   integer
---@param lines string[]
function M.set_lines(buf, lines)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
end

--- Open *buf* in a split (or focus its window if already visible).
---@param buf integer
function M.open_in_split(buf)
  -- Check if already visible in any window
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buf then
      vim.api.nvim_set_current_win(win)
      return
    end
  end
  vim.cmd("botright split")
  vim.api.nvim_win_set_buf(0, buf)
end

return M
