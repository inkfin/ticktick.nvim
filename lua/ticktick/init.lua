--- ticktick.nvim — Plugin entry point
---
--- Setup:
---   require("ticktick").setup({
---     cli             = "ticktick",   -- path to the CLI binary
---     default_project = nil,          -- project shown by :Ticktick
---     keymaps         = true,         -- set buffer-local keymaps in task buffer
---   })
---
--- Commands:
---   :Ticktick       open the task panel (fetches tasks automatically)
---   :TicktickSync   pull latest data from the API
---
--- Panel keymaps (when keymaps = true):
---   <CR>    show task details in a floating window
---   e       edit task under cursor in interactive form (nui.nvim)
---   <Space> toggle task/item completion
---   n       create a new task
---   a       add a checklist item under cursor task
---   A       add a subtask under cursor task
---   dd      delete task on current line
---   m       move task to a different project (opens project picker)
---   o       open task in TickTick web UI
---   r       refresh (re-fetch from cache)
---   s       sort tasks (picker: priority, due date, title, etc.)
---   S       sync (pull latest data from API)
---   p       switch project context
---   /       fuzzy filter tasks (Esc clears, CR keeps filter)
---   t       filter by tag (picker)
---   q       close the panel
---
--- Statusline integration:
---   require("ticktick").statusline()

local M = {}

local jobs      = require("ticktick.jobs")
local buf       = require("ticktick.buf")
local highlight = require("ticktick.highlight")
local picker    = require("ticktick.picker")
local form      = require("ticktick.form")
local log       = require("ticktick.log")

---@class TickTickConfig
---@field cli             string      Path to the `ticktick` binary
---@field default_project string|nil  Project shown in :TickTick
---@field keymaps         boolean     Set buffer-local keymaps (default true)

---@type TickTickConfig
M.config = {
  cli             = "ticktick",
  default_project = nil,
  keymaps         = true,
}

-- ── Internal state ────────────────────────────────────────────────────────────

---@type table|nil   nui Split component for the panel
local _panel = nil

---@type integer|nil  task list buffer handle (inside the nui split)
local _task_buf = nil

---@type table[]  last-fetched task objects (decoded JSON)
local _tasks = {}

---@type table[]  line_tasks parallel to rendered buffer lines (for highlights)
local _line_tasks = {}

---@type boolean  true while a refresh CLI call is in-flight
local _refresh_pending = false

---@type boolean  true when a new refresh was requested while one is running
local _refresh_queued = false

---@type string|nil  cached API mode ("ticktick" or "dida365")
local _api_mode = nil

---@type string  fuzzy filter text (empty = no filter)
local _filter_text = ""

---@type string|nil  active tag filter (nil = no tag filter)
local _active_tag = nil

---@type boolean  true when the filter input is active at the bottom
local _filter_active = false

---@type integer|nil  floating filter input window
local _filter_win = nil

---@type integer|nil  floating filter input buffer
local _filter_buf_handle = nil

---@type integer|nil  bottom hint line window
local _hint_win = nil

---@type integer|nil  bottom hint line buffer
local _hint_buf = nil

---@type string  active sort mode key
local _sort_mode = "none"

---@type table|nil  cached tag list (invalidated on refresh)
local _tag_cache = nil

--- Sort options: key → { label, comparator }
--- Comparator returns true when a should come before b.
local _SORT_OPTIONS = {
  { key = "none",       label = "Default (server order)" },
  { key = "priority",   label = "Priority (high → low)" },
  { key = "due_asc",    label = "Due date (earliest first)" },
  { key = "due_desc",   label = "Due date (latest first)" },
  { key = "title",      label = "Title (A → Z)" },
  { key = "created",    label = "Created (newest first)" },
}

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param opts TickTickConfig|nil
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  jobs._config = M.config
  highlight.setup()

  vim.api.nvim_create_user_command("Ticktick",     function() M.open()  end, { desc = "Open Ticktick task panel" })
  vim.api.nvim_create_user_command("TicktickSync", function() M.sync()  end, { desc = "Sync Ticktick tasks from API" })
end

-- ── Helpers ───────────────────────────────────────────────────────────────────

local _noice_route_added = false

--- Ensure our noice route exists (called lazily on first notify).
local function _ensure_noice_route()
  if _noice_route_added then return end
  _noice_route_added = true
  local ok, Router = pcall(require, "noice.message.router")
  if ok and Router.add then
    pcall(function()
      Router.add({
        filter = { event = "notify", find = "Ticktick:" },
        view   = "mini",
      }, 1)
  end)
  end
end

--- Show a short message. Errors use vim.notify normally; confirmations
--- are routed to noice mini view (like LSP progress) or cmdline.
---@param msg   string
---@param level integer|nil  nil or INFO = mini, WARN/ERROR = vim.notify
local function _notify(msg, level)
  if level and level >= vim.log.levels.WARN then
    vim.notify(msg, level, { title = "Ticktick" })
  else
    _ensure_noice_route()
    vim.notify("Ticktick: " .. msg, vim.log.levels.INFO, { title = "Ticktick" })
  end
end

--- Show a centered floating popup with a message and wait for a single keypress.
--- Returns the character pressed, or nil if interrupted.
---@param lines string[]  Lines to display in the popup
---@param opts? { title?: string, width?: integer }
---@return string|nil char  The key the user pressed
local function _popup_prompt(lines, opts)
  opts = opts or {}
  -- Calculate dimensions
  local max_w = 0
  for _, l in ipairs(lines) do
    if #l > max_w then max_w = #l end
  end
  local width  = math.max(opts.width or 0, max_w + 4, 20)
  width = math.min(width, vim.o.columns - 4)
  local height = #lines

  local pbuf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(pbuf, 0, -1, false, lines)
  vim.bo[pbuf].modifiable = false
  vim.bo[pbuf].buftype = "nofile"

  local pwin = vim.api.nvim_open_win(pbuf, false, {
    relative  = "editor",
    width     = width,
    height    = height,
    row       = math.floor((vim.o.lines - height) / 2),
    col       = math.floor((vim.o.columns - width) / 2),
    style     = "minimal",
    border    = "rounded",
    title     = opts.title and (" " .. opts.title .. " ") or nil,
    title_pos = opts.title and "center" or nil,
    zindex    = 60,
    focusable = false,
  })
  vim.wo[pwin].winhighlight = "Normal:Normal,FloatBorder:FloatBorder"

  vim.cmd("redraw")

  local ok, char = pcall(vim.fn.getcharstr)

  -- Close popup
  if vim.api.nvim_win_is_valid(pwin) then
    vim.api.nvim_win_close(pwin, true)
  end
  if vim.api.nvim_buf_is_valid(pbuf) then
    vim.api.nvim_buf_delete(pbuf, { force = true })
  end
  vim.cmd("redraw")

  if ok then return char end
  return nil
end

-- Forward declaration (defined below after filter state)
local _filtered_tasks

--- Return the title line for the panel.
--- Normal:       ☰ ProjectName (count)
--- Filtered:     ☰ ProjectName / #tagname (filtered/total)
--- Sorted:       ☰ ProjectName ↕priority (count)
local function _title(visible_tasks)
  local project = M.config.default_project or "All"
  local total = #_tasks
  local filtered = visible_tasks and #visible_tasks or #_filtered_tasks()

  local parts = {}
  if _active_tag then
    table.insert(parts, "#" .. _active_tag)
  end
  if _filter_text ~= "" then
    table.insert(parts, "\"" .. _filter_text .. "\"")
  end
  if _sort_mode ~= "none" then
    -- Short label for sort mode
    local sort_labels = {
      priority = "↕pri", due_asc = "↕due↑", due_desc = "↕due↓",
      title = "↕title", created = "↕new",
    }
    table.insert(parts, sort_labels[_sort_mode] or ("↕" .. _sort_mode))
  end

  local suffix = ""
  if #parts > 0 then
    suffix = " / " .. table.concat(parts, " + ")
  end

  if suffix ~= "" or filtered ~= total then
    return string.format(" ☰ %s%s (%d/%d) ", project, suffix, filtered, total)
  elseif total > 0 then
    return string.format(" ☰ %s (%d) ", project, total)
  end
  return string.format(" ☰ %s ", project)
end

---@return table|nil  task object (or item wrapper) under cursor, or nil
local function _task_at_cursor()
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local entry = _line_tasks[row]
  if entry and entry ~= false then return entry end
  return nil
end

-- ── Filtering ────────────────────────────────────────────────────────────────

--- Apply fuzzy text filter and tag filter to the full task list.
---@return table[]  filtered subset of _tasks
_filtered_tasks = function()
  local result = _tasks
  if _active_tag and _active_tag ~= "" then
    local filtered = {}
    for _, t in ipairs(result) do
      if t.tags and type(t.tags) == "table" then
        for _, tag in ipairs(t.tags) do
          if tag == _active_tag then
            table.insert(filtered, t)
            break
        end
      end
    end
  end
    result = filtered
  end
  if _filter_text ~= "" then
    local needle = _filter_text:lower()
    local filtered = {}
    for _, t in ipairs(result) do
      local haystack = (t.title or ""):lower()
      if t.tags and type(t.tags) == "table" then
        haystack = haystack .. " " .. table.concat(t.tags, " "):lower()
    end
      if haystack:find(needle, 1, true) then
        table.insert(filtered, t)
    end
  end
    result = filtered
  end

  -- Apply sort
  if _sort_mode == "none" then return result end
  if #result <= 1 then return result end
  
  -- Shallow copy so we don't reorder _tasks itself
  local sorted = {}
  for _, t in ipairs(result) do table.insert(sorted, t) end

  if _sort_mode == "priority" then
      table.sort(sorted, function(a, b)
        return (a.priority or 0) > (b.priority or 0)
    end)
  elseif _sort_mode == "due_asc" then
      table.sort(sorted, function(a, b)
        local da = a.dueDate or ""
        local db = b.dueDate or ""
        if da == "" and db == "" then return false end
        if da == "" then return false end  -- no due → end
        if db == "" then return true end
        return da < db
    end)
  elseif _sort_mode == "due_desc" then
      table.sort(sorted, function(a, b)
        local da = a.dueDate or ""
        local db = b.dueDate or ""
        if da == "" and db == "" then return false end
        if da == "" then return false end
        if db == "" then return true end
        return da > db
    end)
  elseif _sort_mode == "title" then
      table.sort(sorted, function(a, b)
        return (a.title or ""):lower() < (b.title or ""):lower()
    end)
  elseif _sort_mode == "created" then
      table.sort(sorted, function(a, b)
        local ca = a.createdTime or ""
        local cb = b.createdTime or ""
        if ca == "" and cb == "" then return false end
        if ca == "" then return false end
        if cb == "" then return true end
        return ca > cb  -- newest first
    end)
  end
  end

  return sorted
end

local function _refresh_buf()
  if not _task_buf or not vim.api.nvim_buf_is_valid(_task_buf) then return end
  local visible_tasks = _filtered_tasks()
  local task_lines, line_tasks = buf.tasks_to_lines(visible_tasks)

  -- Build final lines: title + separator + tasks
  local title_line = _title(visible_tasks)
  local sep_line = string.rep("─", 40)
  local lines = { title_line, sep_line }
  -- Prepend 2 placeholder entries so _line_tasks[row] still maps correctly
  -- (title=row1, sep=row2, first task=row3 → _line_tasks[3] = line_tasks[1])
  _line_tasks = { false, false }  -- rows 1-2 are not tasks

  if #task_lines == 0 then
    if _filter_text ~= "" or _active_tag then
      table.insert(lines, "  (no matching tasks)")
    else
      table.insert(lines, "  (no tasks — press s to sync from API)")
  end
    table.insert(_line_tasks, false)
  else
    for i, l in ipairs(task_lines) do
      table.insert(lines, l)
      table.insert(_line_tasks, line_tasks[i])
  end
  end

  buf.set_lines(_task_buf, lines)

  -- Highlight the title and separator
  local hl_ns = highlight.ns
  highlight.apply(_task_buf, lines, _line_tasks)
  vim.api.nvim_buf_add_highlight(_task_buf, hl_ns, "TickTickTitle", 0, 0, -1)
  vim.api.nvim_buf_add_highlight(_task_buf, hl_ns, "TickTickSep", 1, 0, -1)
end

-- ── Bottom bar (hints + filter) ──────────────────────────────────────────────

local function _panel_win()
  if _panel and _panel.winid and vim.api.nvim_win_is_valid(_panel.winid) then
    return _panel.winid
  end
  return nil
end

--- Show the static keymap hints at the bottom of the panel.
-- ── Hint bar ─────────────────────────────────────────────────────────────────

-- Two-row hint text, split to fit narrow panels
local _HINT_LINES = {
  "  ␣ toggle  e edit  n new  a item  A subtask  dd del",
  "  /filter  t tag  s sort  m move  p project  S sync  o web  q quit",
}

--- Update the hint bar text (can be called to show contextual hints).
---@param lines string[]|nil  Custom lines, or nil to restore defaults
local function _update_hint_text(lines)
  if not _hint_buf or not vim.api.nvim_buf_is_valid(_hint_buf) then return end
  lines = lines or _HINT_LINES
  vim.bo[_hint_buf].modifiable = true
  vim.api.nvim_buf_set_lines(_hint_buf, 0, -1, false, lines)
  vim.bo[_hint_buf].modifiable = false
end

local function _show_hints()
  local win = _panel_win()
  if not win then return end

  -- Reuse existing buffer if possible
  if _hint_buf and vim.api.nvim_buf_is_valid(_hint_buf) then
    vim.bo[_hint_buf].modifiable = true
    vim.api.nvim_buf_set_lines(_hint_buf, 0, -1, false, _HINT_LINES)
    vim.bo[_hint_buf].modifiable = false
    if _hint_win and not vim.api.nvim_win_is_valid(_hint_win) then
      -- Window was closed but buffer exists; reopen window
      _hint_win = vim.api.nvim_open_win(_hint_buf, false, {
        relative  = "win",
        win       = win,
        row       = vim.api.nvim_win_get_height(win) - 2,
        col       = 0,
        width     = vim.api.nvim_win_get_width(win),
        height    = 2,
        style     = "minimal",
        border    = "none",
        focusable = false,
        zindex    = 45,
      })
      vim.wo[_hint_win].winhighlight = "Normal:TickTickHint"
  end
    return
  end

  -- Create only if it doesn't exist
  local win_width  = vim.api.nvim_win_get_width(win)
  local win_height = vim.api.nvim_win_get_height(win)

  _hint_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(_hint_buf, 0, -1, false, _HINT_LINES)
  vim.bo[_hint_buf].modifiable = false
  vim.bo[_hint_buf].buftype = "nofile"

  _hint_win = vim.api.nvim_open_win(_hint_buf, false, {
    relative  = "win",
    win       = win,
    row       = win_height - 2,
    col       = 0,
    width     = win_width,
    height    = 2,
    style     = "minimal",
    border    = "none",
    focusable = false,
    zindex    = 45,
  })
  vim.wo[_hint_win].winhighlight = "Normal:TickTickHint"
end

--- Hide the hint bar.
local function _hide_hints()
  if _hint_win and vim.api.nvim_win_is_valid(_hint_win) then
    vim.api.nvim_win_close(_hint_win, true)
  end
  _hint_win = nil
  if _hint_buf and vim.api.nvim_buf_is_valid(_hint_buf) then
    vim.api.nvim_buf_delete(_hint_buf, { force = true })
  end
  _hint_buf = nil
end

--- Close the filter input bar.
---@param skip_hints? boolean  If true, don't restore the hint bar (used during panel teardown)
local function _close_filter_bar(skip_hints)
  _filter_active = false
  if _filter_win and vim.api.nvim_win_is_valid(_filter_win) then
    vim.api.nvim_win_close(_filter_win, true)
  end
  _filter_win = nil
  if _filter_buf_handle and vim.api.nvim_buf_is_valid(_filter_buf_handle) then
    vim.api.nvim_buf_delete(_filter_buf_handle, { force = true })
  end
  _filter_buf_handle = nil
  if not skip_hints then
    _show_hints()
  end
end

--- Open the filter input bar at the bottom of the panel.
local function _open_filter_bar()
  local win = _panel_win()
  if not win then return end

  -- Hide hints to make room
  _hide_hints()
  _close_filter_bar()  -- clean up any previous
  _filter_active = true

  local win_width  = vim.api.nvim_win_get_width(win)
  local win_height = vim.api.nvim_win_get_height(win)

  local fb = vim.api.nvim_create_buf(false, true)
  _filter_buf_handle = fb

  local initial = _filter_text ~= "" and ("/ " .. _filter_text) or "/ "
  vim.api.nvim_buf_set_lines(fb, 0, -1, false, { initial })

  _filter_win = vim.api.nvim_open_win(fb, true, {
    relative  = "win",
    win       = win,
    row       = win_height - 1,
    col       = 0,
    width     = win_width,
    height    = 1,
    style     = "minimal",
    border    = "none",
    zindex    = 50,
  })

  vim.wo[_filter_win].winhighlight = "Normal:Search"
  vim.bo[fb].buftype = "nofile"

  vim.api.nvim_win_set_cursor(_filter_win, { 1, #initial })
  vim.cmd("startinsert!")

  vim.api.nvim_create_autocmd("TextChangedI", {
    buffer = fb,
    callback = function()
      local line = (vim.api.nvim_buf_get_lines(fb, 0, 1, false))[1] or ""
      local text = line:match("^/%s*(.*)$") or line
      _filter_text = vim.trim(text)
      _refresh_buf()
  end,
  })

  local function close_keep()
    vim.cmd("stopinsert")
    _close_filter_bar()
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_set_current_win(win)
  end
  end

  vim.keymap.set("i", "<CR>",  close_keep, { buffer = fb, noremap = true, silent = true })
  vim.keymap.set("i", "<Esc>", close_keep, { buffer = fb, noremap = true, silent = true })
  vim.keymap.set("n", "<Esc>", close_keep, { buffer = fb, noremap = true, silent = true })
  vim.keymap.set("n", "q",     close_keep, { buffer = fb, noremap = true, silent = true })
end

-- ── Tag filter ───────────────────────────────────────────────────────────────

local function _collect_tags()
  if _tag_cache then return _tag_cache[1], _tag_cache[2] end
  local seen = {}
  local result = {}
  for _, t in ipairs(_tasks) do
    if t.tags and type(t.tags) == "table" then
      for _, tag in ipairs(t.tags) do
        if tag ~= vim.NIL and tag ~= "" and not seen[tag] then
          seen[tag] = true
          table.insert(result, tag)
      end
    end
  end
  end
  table.sort(result)
  
  -- Also compute tag counts while we're iterating
  local tag_counts = {}
  for _, t in ipairs(_tasks) do
    if t.tags and type(t.tags) == "table" then
      for _, tag in ipairs(t.tags) do
        tag_counts[tag] = (tag_counts[tag] or 0) + 1
    end
  end
  end
  
  _tag_cache = { result, tag_counts }
  return result, tag_counts
end


local function _open_tag_picker()
  local all_tags, tag_counts = _collect_tags()
  if #all_tags == 0 then
    _notify("No tags found in current tasks.", vim.log.levels.INFO)
    return
  end

  local items = {}
  if _active_tag then
    table.insert(items, "(clear tag filter)")
  end
  for _, tag in ipairs(all_tags) do
    table.insert(items, tag)
  end

  vim.ui.select(items, {
    prompt = "Filter by tag:",
    format_item = function(item)
      if item == "(clear tag filter)" then return item end
      local count = tag_counts[item] or 0
      return string.format("#%s  (%d tasks)", item, count)
  end,
  }, function(choice)
    if not choice then
      -- Cancelled — refocus panel
      local win = _panel_win()
      if win then vim.api.nvim_set_current_win(win) end
      return
  end
    if choice == "(clear tag filter)" then
      _active_tag = nil
    else
      _active_tag = choice
  end
    _refresh_buf()
    -- Refocus the panel window
    local win = _panel_win()
    if win then vim.api.nvim_set_current_win(win) end
  end)
end

-- ── Sort picker ──────────────────────────────────────────────────────────────

local function _open_sort_picker()
  local items = {}
  for _, opt in ipairs(_SORT_OPTIONS) do
    local prefix = (_sort_mode == opt.key) and "● " or "  "
    table.insert(items, { key = opt.key, display = prefix .. opt.label })
  end

  vim.ui.select(items, {
    prompt = "Sort by:",
    format_item = function(item) return item.display end,
  }, function(choice)
    local win = _panel_win()
    if not choice then
      if win then vim.api.nvim_set_current_win(win) end
      return
  end
    _sort_mode = choice.key
    _refresh_buf()
    if win then vim.api.nvim_set_current_win(win) end
  end)
end

-- ── Detail windows ───────────────────────────────────────────────────────────

local function _show_detail(entry)
  if entry._is_item then
    local item   = entry.item
    local parent = entry.parent
    local check  = (item.status ~= 0) and buf.ICON_CHECK_ON or buf.ICON_CHECK_OFF
    local lines  = {
      string.format("  %s  %s", check, item.title),
      "",
      string.format("  Parent: %s", parent.title),
      string.format("  Item ID: %s", item.id),
    }
    local width  = math.min(60, vim.o.columns - 4)
    local height = #lines + 2
    local fbuf   = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, lines)
    vim.bo[fbuf].modifiable = false
    vim.api.nvim_open_win(fbuf, true, {
      relative  = "editor",
      width     = width,
      height    = height,
      row       = math.floor((vim.o.lines - height) / 2),
      col       = math.floor((vim.o.columns - width) / 2),
      style     = "minimal",
      border    = "rounded",
      title     = " " .. item.title .. " ",
      title_pos = "center",
    })
    vim.keymap.set("n", "q",     "<cmd>close<CR>", { buffer = fbuf, silent = true })
    vim.keymap.set("n", "<Esc>", "<cmd>close<CR>", { buffer = fbuf, silent = true })
    vim.keymap.set("n", "e", function()
      vim.cmd("close")
      M._edit_item(entry)
  end, { buffer = fbuf, silent = true, desc = "TickTick: edit item" })
    return
  end

  jobs.run({ "task", "show", string.sub(entry.id, 1, 8) }, function(ok, output)
    if not ok then
      _notify("Failed to load details:\n" .. output, vim.log.levels.ERROR)
      return
  end
    local lines  = vim.split(output, "\n", { plain = true })
    local width  = math.min(70, vim.o.columns - 4)
    local height = math.min(#lines + 2, vim.o.lines - 4)
    local fbuf   = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, lines)
    vim.bo[fbuf].modifiable = false
    vim.api.nvim_open_win(fbuf, true, {
      relative  = "editor",
      width     = width,
      height    = height,
      row       = math.floor((vim.o.lines - height) / 2),
      col       = math.floor((vim.o.columns - width) / 2),
      style     = "minimal",
      border    = "rounded",
      title     = " " .. entry.title .. " ",
      title_pos = "center",
    })
    vim.keymap.set("n", "q",     "<cmd>close<CR>", { buffer = fbuf, silent = true })
    vim.keymap.set("n", "<Esc>", "<cmd>close<CR>", { buffer = fbuf, silent = true })
    vim.keymap.set("n", "e", function()
      vim.cmd("close")
      M._open_edit_form(entry)
  end, { buffer = fbuf, silent = true, desc = "TickTick: edit task" })
  end)
end

-- ── Keymaps ──────────────────────────────────────────────────────────────────

local function _set_buf_keymaps(b)
  if not M.config.keymaps then return end

  -- Disable which-key for this buffer
  pcall(function()
    local wk = require("which-key")
    -- which-key v3+
    if wk.add then
      wk.add({ { "<leader>", buffer = b, group = false, hidden = true } })
  end
  end)
  vim.b[b].which_key_disable = true  -- which-key v2

  local o = { buffer = b, silent = true, noremap = true }
  local function km(mode, lhs, fn, desc)
    vim.keymap.set(mode, lhs, fn, vim.tbl_extend("force", o, { desc = desc }))
  end

  km("n", "<CR>", function()
    local entry = _task_at_cursor()
    if entry then _show_detail(entry)
    else _notify("No task on this line.", vim.log.levels.WARN) end
  end, "TickTick: show details")

  km("n", "<Space>", function() M.done_current_line()  end, "TickTick: toggle")

  km("n", "e", function()
    local entry = _task_at_cursor()
    if not entry then _notify("No task on this line.", vim.log.levels.WARN); return end
    if entry._is_item then
      M._edit_item(entry)
    else
      M._open_edit_form(entry)
  end
  end, "TickTick: edit")

  km("n", "n", function() M.prompt_add()        end, "TickTick: new task")
  km("n", "a", function()
    local entry = _task_at_cursor()
    if not entry then _notify("No task on this line.", vim.log.levels.WARN); return end
    local task = entry._is_item and entry.parent or entry
    M.prompt_add_item(task)
  end, "TickTick: add checklist item")
  km("n", "A", function()
    local entry = _task_at_cursor()
    if not entry then _notify("No task on this line.", vim.log.levels.WARN); return end
    local task = entry._is_item and entry.parent or entry
    M.prompt_add_subtask(task)
  end, "TickTick: add subtask")

  -- "d" first stroke: show popup and wait for second key
  km("n", "d", function()
    local char = _popup_prompt({
      "  Press d to delete, any other key to cancel  ",
    }, { title = "Delete" })
    if char == "d" then
      M.delete_current_line()
  end
  end, "TickTick: delete…")

  km("n", "m",    function() M.move_current_line()   end, "TickTick: move task")
  km("n", "o",    function() M.open_in_browser()   end, "TickTick: open in browser")
  km("n", "r",    function() M.refresh()           end, "TickTick: refresh")
  km("n", "s",    function() _open_sort_picker()  end, "TickTick: sort")
  km("n", "S",    function() M.sync()             end, "TickTick: sync")
  km("n", "p",    function() M.switch_project()    end, "TickTick: switch project")
  km("n", "/",    function() _open_filter_bar()    end, "TickTick: fuzzy filter")
  km("n", "t",    function() _open_tag_picker()    end, "TickTick: filter by tag")
  km("n", "q",    function() M.close()             end, "TickTick: close")
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Close the panel and clean up all state.
function M.close()
  _close_filter_bar(true)  -- skip hints — we're tearing down
  _hide_hints()
  _filter_text = ""
  _active_tag = nil
  _sort_mode = "none"
  if _panel then
    _panel:unmount()
    _panel = nil
  end
  _task_buf = nil
end

--- Open (or focus) the task panel and populate it.
function M.open()
  -- If already open, just focus it
  if _panel and _panel.winid and vim.api.nvim_win_is_valid(_panel.winid) then
    vim.api.nvim_set_current_win(_panel.winid)
    M.refresh()
    return
  end

  -- If no default_project set via setup(), fetch from CLI config
  if not M.config.default_project then
    jobs.run({ "config", "--json" }, function(ok, output)
      if ok then
        local ok2, cfg = pcall(vim.json.decode, output)
        if ok2 and type(cfg) == "table" and cfg.default_project then
          M.config.default_project = cfg.default_project
      end
        -- Also cache the API mode
        if ok2 and type(cfg) == "table" and cfg.mode then
          _api_mode = cfg.mode
      end
    end
      M._open_panel()
  end)
  else
    M._open_panel()
  end
end

--- Internal: actually create and mount the panel (called after config is resolved).
function M._open_panel()

  local has_nui, Split = pcall(require, "nui.split")
  if not has_nui then
    -- Fallback to plain split if nui is missing
    local name = "Ticktick: " .. (M.config.default_project or "All")
    _task_buf = buf.get_or_create_buf(name)
    vim.cmd("botright vsplit")
    vim.api.nvim_win_set_buf(0, _task_buf)
    _set_buf_keymaps(_task_buf)
    M.refresh()
    return
  end

  _panel = Split({
    relative = "editor",
    position = "right",
    size     = "35%",
    buf_options = {
      filetype   = "ticktick",
      buftype    = "nofile",
      bufhidden  = "wipe",
      swapfile   = false,
      modifiable = false,
    },
    win_options = {
      number         = false,
      relativenumber = false,
      cursorline     = true,
      signcolumn     = "no",
      wrap           = false,
      winhighlight   = "Normal:Normal,CursorLine:Visual",
    },
  })

  _panel:mount()
  _task_buf = _panel.bufnr

  -- Render initial title + loading message immediately (before async data arrives)
  local title_line = _title()
  local sep_line = string.rep("─", 40)
  buf.set_lines(_task_buf, { title_line, sep_line, "  Loading…" })
  highlight.apply(_task_buf, { title_line, sep_line }, {})
  vim.api.nvim_buf_add_highlight(_task_buf, highlight.ns, "TickTickTitle", 0, 0, -1)
  vim.api.nvim_buf_add_highlight(_task_buf, highlight.ns, "TickTickSep", 1, 0, -1)

  _set_buf_keymaps(_task_buf)

  -- Show keymap hints at the bottom
  vim.schedule(function()
    _show_hints()
  end)

  -- Clean up state when the panel is closed externally (e.g. :q)
  _panel:on("BufWipeout", function()
    _close_filter_bar(true)  -- skip hints — buffer is being destroyed
    _hide_hints()
    _filter_text = ""
    _active_tag = nil
    _sort_mode = "none"
    _panel = nil
    _task_buf = nil
  end)

  M.refresh()
end

--- Re-fetch task list from cache and re-render the buffer.
function M.refresh()
  if _refresh_pending then
    _refresh_queued = true
    return
  end

  _tag_cache = nil  -- Invalidate tag cache on refresh
  _refresh_pending = true
  _refresh_queued = false

  local args = { "task", "list", "--json" }
  if M.config.default_project then
    vim.list_extend(args, { "--project", M.config.default_project })
  end

  jobs.run(args, function(ok, output)
    _refresh_pending = false

    if ok then
      local ok2, decoded = pcall(vim.json.decode, output)
      if ok2 and type(decoded) == "table" then
        _tasks = decoded
        _refresh_buf()
      else
        _notify("Unexpected output from ticktick", vim.log.levels.WARN)
    end
    else
      _notify("ticktick task list failed:\n" .. output, vim.log.levels.ERROR)
  end

    if _refresh_queued then
      _refresh_queued = false
      vim.schedule(function() M.refresh() end)
  end
  end)
end


--- Prompt for a title and create a task in the current project.
function M.prompt_add()
  vim.ui.input({ prompt = "New task: " }, function(input)
    if not input or input == "" then return end
    local add_opts = {}
    if M.config.default_project then
      add_opts.project = M.config.default_project
  end
    jobs.task_add(input, add_opts, function(ok, output)
      if ok then
        _notify("Created: " .. input)
        M.refresh()
      else
        _notify("Failed to create task:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end)
end

--- Prompt for a title and create a subtask under *parent_task*.
---@param parent_task table
function M.prompt_add_subtask(parent_task)
  vim.ui.input({
    prompt = string.format("Subtask of '%s': ", parent_task.title),
  }, function(input)
    if not input or input == "" then return end
    local add_opts = { parent = string.sub(parent_task.id, 1, 8) }
    jobs.task_add(input, add_opts, function(ok, output)
      if ok then
        _notify("Created subtask: " .. input)
        M.refresh()
      else
        _notify("Failed to create subtask:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end)
end

--- Prompt for a title and add a checklist item to *parent_task*.
---@param parent_task table
function M.prompt_add_item(parent_task)
  vim.ui.input({
    prompt = string.format("New item in '%s': ", parent_task.title),
  }, function(input)
    if not input or input == "" then return end
    local short_id = string.sub(parent_task.id, 1, 8)
    jobs.item_add(short_id, input, function(ok, output)
      if ok then
        _notify("Added item: " .. input)
        M.refresh()
      else
        _notify("Failed to add item:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end)
end

--- Complete the task or checklist item on the current buffer line.
function M.done_current_line()
  local entry = _task_at_cursor()
  if not entry then
    _notify("No task found on this line.", vim.log.levels.WARN)
    return
  end
  if entry._is_item then
    local short_parent = string.sub(entry.parent.id, 1, 8)
    local item_id      = entry.item.id
    local item_title   = entry.item.title
    local was_done     = (entry.item.status ~= 0)
    jobs.item_done(short_parent, item_id, function(ok, output)
      if ok then
        _notify((was_done and "Reopened: " or "Completed: ") .. item_title)
        M.refresh()
      else
        _notify("Failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  else
    jobs.task_done(string.sub(entry.id, 1, 8), function(ok, output)
      if ok then
        _notify("Completed: " .. entry.title)
        M.refresh()
      else
        _notify("Failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end
end

--- Delete the task or checklist item on the current buffer line.
--- Confirmation is instant — single keypress y/n, no Enter needed.
function M.delete_current_line()
  local entry = _task_at_cursor()
  if not entry then
    _notify("No task found on this line.", vim.log.levels.WARN)
    return
  end

  local label = entry._is_item and entry.item.title or entry.title
  local char = _popup_prompt({
    string.format("  Delete '%s'?  ", label),
    "",
    "  y confirm   any other key cancel  ",
  }, { title = "Confirm Delete" })

  if char ~= "y" then return end

  if entry._is_item then
    local short_parent = string.sub(entry.parent.id, 1, 8)
    local item_id      = entry.item.id
    local item_title   = entry.item.title
    jobs.item_delete(short_parent, item_id, function(ok2, output)
      if ok2 then
        _notify("Deleted item: " .. item_title)
        M.refresh()
      else
        _notify("Failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  else
    jobs.task_delete(string.sub(entry.id, 1, 8), function(ok2, output)
      if ok2 then
        _notify("Deleted: " .. entry.title)
        M.refresh()
      else
        _notify("Failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end
end

-- ── Mode detection ───────────────────────────────────────────────────────────

local function _get_api_mode(callback)
  if _api_mode then
    callback(_api_mode)
    return
  end
  jobs.run({ "config" }, function(ok, output)
    if ok then
      local mode = output:match("Mode:%s+(%w+)")
      if mode and (mode == "ticktick" or mode == "dida365") then
        _api_mode = mode
      else
        _api_mode = "ticktick"
    end
    else
      _api_mode = "ticktick"
  end
    callback(_api_mode)
  end)
end

-- ── Move & Browser ───────────────────────────────────────────────────────────

function M.open_in_browser()
  local entry = _task_at_cursor()
  if not entry then
    _notify("No task on this line.", vim.log.levels.WARN)
    return
  end
  local task = entry._is_item and entry.parent or entry

  _get_api_mode(function(mode)
    local domain = (mode == "dida365") and "dida365.com" or "ticktick.com"
    local url = string.format(
      "https://%s/webapp/#p/%s/tasks/%s",
      domain, task.projectId, task.id
    )
    vim.schedule(function()
      local ok, err = pcall(vim.ui.open, url)
      if not ok then
        _notify("Could not open browser: " .. tostring(err), vim.log.levels.ERROR)
    end
  end)
  end)
end

function M.move_current_line()
  local entry = _task_at_cursor()
  if not entry then
    _notify("No task on this line.", vim.log.levels.WARN)
    return
  end
  local task = entry._is_item and entry.parent or entry
  local short_id = string.sub(task.id, 1, 8)

  jobs.project_list(function(pok, output)
    if not pok then _notify("Could not fetch projects:\n" .. output, vim.log.levels.ERROR); return end
    local ok2, projects = pcall(vim.json.decode, output)
    if not ok2 or type(projects) ~= "table" then
      _notify("Unexpected project list output", vim.log.levels.WARN); return
  end
    picker.pick_project(projects, { prompt = "Move to project" }, function(p)
      if not p then return end
      jobs.task_move(short_id, { project = p.name }, function(mok, mout)
        if mok then
          _notify("Moved to project: " .. p.name)
          M.refresh()
        else
          _notify("Move failed:\n" .. mout, vim.log.levels.ERROR)
      end
    end)
  end)
  end)
end

--- Internal: prompt to rename a checklist item.
function M._edit_item(entry)
  local item   = entry.item
  local parent = entry.parent
  local prev_win = _panel_win()
  vim.ui.input({ prompt = "Item title: ", default = item.title }, function(input)
    if prev_win and vim.api.nvim_win_is_valid(prev_win) then
      vim.api.nvim_set_current_win(prev_win)
  end
    if not input or input == "" or input == item.title then return end
    local short_parent = string.sub(parent.id, 1, 8)
    jobs.item_update(short_parent, item.id, input, function(ok, output)
      if ok then
        _notify("Updated item: " .. input)
        M.refresh()
      else
        _notify("Update failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end)
end


--- Internal: open the nui.nvim form for *task* and persist changes via CLI.
---@param task table
function M._open_edit_form(task)
  local prev_win = _panel_win()
  local function restore()
    if prev_win and vim.api.nvim_win_is_valid(prev_win) then
      vim.schedule(function() vim.api.nvim_set_current_win(prev_win) end)
  end
  end

  local orig_due_date, orig_due_time = form.split_datetime(task.dueDate)
  local orig_start_date, orig_start_time = form.split_datetime(task.startDate)
  local orig_tags = ""
  if task.tags and type(task.tags) == "table" then
    orig_tags = table.concat(task.tags, ", ")
  end

  form.open_edit(task, function(values)
    if not values then restore(); return end

    local short_id = string.sub(task.id, 1, 8)
    local update_opts = {}

    if values.title ~= "" and values.title ~= task.title then
      update_opts.title = values.title
  end
    if values.priority then
      update_opts.priority = values.priority
  end
    if values.desc ~= nil then
      update_opts.desc = values.desc
  end

    if values.tags ~= orig_tags then
      update_opts.tags = values.tags
  end

    local new_due_date = vim.trim(values.due_date or "")
    local new_due_time = vim.trim(values.due_time or "")
    if new_due_date ~= orig_due_date or new_due_time ~= orig_due_time then
      local due_combined = form.join_datetime(new_due_date, new_due_time)
      if due_combined == "" then
        update_opts.clear_due = true
      else
        update_opts.due = due_combined
    end
  end

    local new_start_date = vim.trim(values.start_date or "")
    local new_start_time = vim.trim(values.start_time or "")
    if new_start_date ~= orig_start_date or new_start_time ~= orig_start_time then
      local start_combined = form.join_datetime(new_start_date, new_start_time)
      if start_combined == "" then
        update_opts.clear_start = true
      else
        update_opts.start = start_combined
    end
  end

    if not next(update_opts) then
      restore()
      _notify("No changes.", vim.log.levels.INFO)
      return
  end

    jobs.task_update(short_id, update_opts, function(ok, output)
      restore()
      if ok then
        _notify("Updated: " .. (values.title ~= "" and values.title or task.title))
        M.refresh()
      else
        _notify("Update failed:\n" .. output, vim.log.levels.ERROR)
    end
  end)
  end)
end

--- Switch the active project context.
function M.switch_project()
  jobs.project_list(function(ok, output)
    if not ok then
      _notify("Could not fetch projects:\n" .. output, vim.log.levels.ERROR)
      return
  end
    local ok2, projects = pcall(vim.json.decode, output)
    if not ok2 or type(projects) ~= "table" then
      _notify("Unexpected project list output", vim.log.levels.WARN)
      return
  end

    picker.pick_project(projects, { prompt = "Switch project" }, function(p)
      if not p then return end
      M.config.default_project = p.name

      _notify("Project: " .. p.name)
      M.refresh()  -- refresh will update the title line
  end)
  end)
end

--- Pull latest data from the API, then refresh the buffer.
function M.sync()
  _notify("Syncing…")
  jobs.sync(function(ok, output)
    if ok then
      _notify("Sync complete.")
      M.refresh()
    else
      _notify("Sync failed:\n" .. output, vim.log.levels.ERROR)
  end
  end)
end

-- ── Statusline ────────────────────────────────────────────────────────────────

function M.statusline()
  local project = M.config.default_project or "All"
  local count   = #_tasks
  if count == 0 then return "" end
  return string.format(" %s (%d)", project, count)
end

-- ── Health check ─────────────────────────────────────────────────────────────

function M.health()
  local cli = M.config.cli

  if vim.fn.executable(cli) == 1 then
    vim.health.ok("`" .. cli .. "` CLI found in PATH")
  else
    vim.health.error(
      "`" .. cli .. "` not found in PATH",
      { "Install with: pip install ticktick" }
    )
    return
  end

  local auth_result = vim.system({ cli, "auth", "status" }, { text = true }):wait()
  if auth_result.code == 0 then
    vim.health.ok("Authenticated")
  else
    vim.health.warn(
      "Not authenticated or token expired",
      { "Run: ticktick auth login" }
    )
  end

  local config_result = vim.system({ cli, "config" }, { text = true }):wait()
  if config_result.code == 0 and config_result.stdout then
    local last_sync = config_result.stdout:match("Last sync:%s+(.+)")
    if last_sync and not last_sync:match("never") then
      vim.health.ok("Last sync: " .. vim.trim(last_sync))
    else
      vim.health.warn("Never synced", { "Run: ticktick sync" })
  end

    local mode = config_result.stdout:match("Mode:%s+(%w+)")
    if mode then
      vim.health.info("API mode: " .. mode)
  end
  end

  vim.health.info("Log file: " .. log.path())
end

return M
