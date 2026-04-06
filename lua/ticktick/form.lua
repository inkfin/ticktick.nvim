--- ticktick.form — interactive task-edit form built with nui.nvim.
---
--- Shows a floating window with labelled input fields:
---   Title         (single-line text input)
---   Priority      (display + 'p' opens dropdown)
---   Tags          (single-line, comma-separated)
---   Start Date    (YYYY-MM-DD)  |  Start Time  (HH:MM)
---   Due Date      (YYYY-MM-DD)  |  Due Time    (HH:MM)
---   Description   (multi-line textarea)
---
--- Usage:
---   require("ticktick.form").open_edit(task, function(values)
---     -- values = { title, priority, tags, start_date, start_time,
---     --            due_date, due_time, desc } or nil on cancel
---   end)
---
--- Requires nui.nvim  (https://github.com/MunifTanjim/nui.nvim)

local M = {}

local PRIORITIES = { "none", "low", "med", "high" }

--- Safely coerce any value that might be vim.NIL or non-string to a string.
---@param v any
---@return string
local function _str(v)
  if v == nil or v == vim.NIL then return "" end
  if type(v) == "string" then return v end
  return tostring(v)
end

--- Collapse a (possibly multi-line) string to a single line.
---@param v any
---@return string
local function _oneline(v)
  local s = _str(v)
  s = s:gsub("\r\n", " "):gsub("\n", " "):gsub("\r", " ")
  return vim.trim(s)
end

local _PRI_FROM_INT = { [0] = "none", [1] = "low", [3] = "med", [5] = "high" }
local _PRI_TO_INT   = { none = 0, low = 1, med = 3, high = 5 }

---@return boolean
local function _has_nui()
  return pcall(require, "nui.layout") and true or false
end

--- Extract date (YYYY-MM-DD) and time (HH:MM) from an ISO-ish datetime string.
--- Handles both "2025-06-01T14:30:00" and "2025-06-01T14:30:00+0000" etc.
---@param dt_str string|nil
---@return string date, string time
local function _split_datetime(dt_str)
  local s = _str(dt_str)
  if s == "" then return "", "" end
  -- Try "YYYY-MM-DDTHH:MM..."
  local date, time = s:match("^(%d%d%d%d%-%d%d%-%d%d)T(%d%d:%d%d)")
  if date and time then return date, time end
  -- Try just "YYYY-MM-DD"
  date = s:match("^(%d%d%d%d%-%d%d%-%d%d)")
  if date then return date, "" end
  return s:sub(1, 10), ""
end

--- Join date + time into a CLI-compatible string.
---@param date string  "YYYY-MM-DD" or ""
---@param time string  "HH:MM" or ""
---@return string  "YYYY-MM-DDTHH:MM" or "YYYY-MM-DD" or ""
local function _join_datetime(date, time)
  date = vim.trim(date or "")
  time = vim.trim(time or "")
  if date == "" then return "" end
  if time == "" then return date end
  return date .. "T" .. time
end

--- Join tags list into comma-separated string.
---@param tags table|nil
---@return string
local function _tags_to_str(tags)
  if not tags or type(tags) ~= "table" then return "" end
  local parts = {}
  for _, tag in ipairs(tags) do
    if tag ~= vim.NIL and tag ~= "" then
      table.insert(parts, tag)
    end
  end
  return table.concat(parts, ", ")
end

-- ── Simple fallback (vim.ui.input chain) ──────────────────────────────────────

local function _fallback_edit(task, on_done)
  local _is_checklist = (task.kind == "CHECKLIST")
    or (task.kind == nil or task.kind == vim.NIL)
       and (task.items and #task.items > 0)

  local function ask(prompt, default, cb)
    vim.ui.input({ prompt = prompt, default = default }, cb)
  end

  local due_date, due_time = _split_datetime(task.dueDate)
  local start_date, start_time = _split_datetime(task.startDate)
  local default_desc = _oneline(_is_checklist and task.desc or task.content)

  ask("Title: ", _str(task.title), function(title)
    if title == nil then on_done(nil); return end
    vim.ui.select(PRIORITIES, { prompt = "Priority:" }, function(pri)
      if pri == nil then on_done(nil); return end
      ask("Tags (comma-separated): ", _tags_to_str(task.tags), function(tags)
        if tags == nil then on_done(nil); return end
        ask("Start date (YYYY-MM-DD): ", start_date, function(sd)
          if sd == nil then on_done(nil); return end
          ask("Start time (HH:MM): ", start_time, function(st)
            if st == nil then on_done(nil); return end
            ask("Due date (YYYY-MM-DD): ", due_date, function(dd)
              if dd == nil then on_done(nil); return end
              ask("Due time (HH:MM): ", due_time, function(dt)
                if dt == nil then on_done(nil); return end
                ask("Description: ", default_desc, function(desc)
                  on_done({
                    title      = title,
                    priority   = pri,
                    tags       = tags,
                    start_date = sd,
                    start_time = st,
                    due_date   = dd,
                    due_time   = dt,
                    desc       = desc,
                  })
                end)
              end)
            end)
          end)
        end)
      end)
    end)
  end)
end

-- ── nui.nvim-based form ───────────────────────────────────────────────────────

local function _nui_edit(task, on_done)
  local Layout   = require("nui.layout")
  local Popup    = require("nui.popup")
  local Input    = require("nui.input")
  local Menu     = require("nui.menu")

  -- ── Shared popup style ─────────────────────────────────────────────────────
  local function popup_opts(title, height)
    return {
      border = {
        style  = "rounded",
        text   = { top = " " .. title .. " ", top_align = "left" },
      },
      focusable = true,
      buf_options = { modifiable = true, readonly = false },
      win_options = { winhighlight = "Normal:Normal,FloatBorder:FloatBorder" },
      size = { height = height or 1 },
    }
  end

  -- ── State ─────────────────────────────────────────────────────────────────
  local _is_checklist = (task.kind == "CHECKLIST")
    or (task.kind == nil or task.kind == vim.NIL)
       and (task.items and #task.items > 0)
  local raw_desc = _str(_is_checklist and task.desc or task.content)

  local due_date_default, due_time_default = _split_datetime(task.dueDate)
  local start_date_default, start_time_default = _split_datetime(task.startDate)

  local values = {
    title      = _oneline(task.title),
    priority   = _PRI_FROM_INT[task.priority] or "none",
    tags       = _tags_to_str(task.tags),
    start_date = start_date_default,
    start_time = start_time_default,
    due_date   = due_date_default,
    due_time   = due_time_default,
  }

  -- ── Input components ───────────────────────────────────────────────────────
  local title_input = Input(popup_opts("Title"), {
    prompt = " ",
    default_value = values.title,
    on_change = function(v) values.title = v end,
  })

  local tags_input = Input(popup_opts("Tags  (comma-separated)"), {
    prompt = " ",
    default_value = values.tags,
    on_change = function(v) values.tags = v end,
  })

  local start_date_input = Input(popup_opts("Start Date  (empty = no start)"), {
    prompt = " ",
    default_value = values.start_date,
    on_change = function(v) values.start_date = v end,
  })

  local start_time_input = Input(popup_opts("Start Time  (HH:MM)"), {
    prompt = " ",
    default_value = values.start_time,
    on_change = function(v) values.start_time = v end,
  })

  local due_date_input = Input(popup_opts("Due Date  (empty = no due date)"), {
    prompt = " ",
    default_value = values.due_date,
    on_change = function(v) values.due_date = v end,
  })

  local due_time_input = Input(popup_opts("Due Time  (HH:MM)"), {
    prompt = " ",
    default_value = values.due_time,
    on_change = function(v) values.due_time = v end,
  })

  --- Read the actual current text from a nui Input buffer (strips prompt space).
  local function _input_text(input_component)
    local lines = vim.api.nvim_buf_get_lines(input_component.bufnr, 0, -1, false)
    local raw = lines[1] or ""
    return raw:match("^ (.*)$") or raw
  end

  -- ── Multi-line description Popup ─────────────────────────────────────────
  local DESC_HEIGHT = 5
  local note_popup = Popup(popup_opts("Description  (i edit)", DESC_HEIGHT))

  local function _desc_text()
    local lines = vim.api.nvim_buf_get_lines(note_popup.bufnr, 0, -1, false)
    while #lines > 0 and lines[#lines] == "" do
      table.remove(lines)
    end
    return table.concat(lines, "\n")
  end

  -- ── Priority display popup ───────────────────────────────────────────────
  local pri_display = Popup(vim.tbl_deep_extend("force", popup_opts("Priority"), {
    enter = false,
    focusable = false,
  }))

  -- ── Help line ────────────────────────────────────────────────────────────
  local help_popup = Popup({
    enter      = false,
    focusable  = false,
    border     = { style = "none" },
    buf_options = { modifiable = true },
    win_options = { winhighlight = "Normal:Comment" },
    size       = { height = 1 },
  })

  -- ── Layout ────────────────────────────────────────────────────────────────
  -- Heights: title=3, priority=3, tags=3, start_row=3, due_row=3,
  --          desc=DESC_HEIGHT+2, help=1
  local outer_width  = math.min(64, vim.o.columns - 6)
  local outer_height = 3 + 3 + 3 + 3 + 3 + (DESC_HEIGHT + 2) + 1

  local layout = Layout(
    {
      relative  = "editor",
      position  = { row = "10%", col = "50%" },
      size      = { width = outer_width, height = outer_height },
    },
    Layout.Box({
      Layout.Box(title_input,   { size = 3 }),
      Layout.Box(pri_display,   { size = 3 }),
      Layout.Box(tags_input,    { size = 3 }),
      -- Start Date | Start Time (side by side)
      Layout.Box({
        Layout.Box(start_date_input, { size = "60%" }),
        Layout.Box(start_time_input, { size = "40%" }),
      }, { dir = "row", size = 3 }),
      -- Due Date | Due Time (side by side)
      Layout.Box({
        Layout.Box(due_date_input, { size = "60%" }),
        Layout.Box(due_time_input, { size = "40%" }),
      }, { dir = "row", size = 3 }),
      Layout.Box(note_popup,    { size = DESC_HEIGHT + 2 }),
      Layout.Box(help_popup,    { size = 1 }),
    }, { dir = "col" })
  )

  local cancelled = false

  -- ── Ordered list of focusable components (for Tab cycling) ────────────────
  local focus_order = {
    title_input, tags_input, start_date_input, start_time_input,
    due_date_input, due_time_input, note_popup,
  }

  local function _win_of(component)
    return component.winid
  end

  local function _next_win(component)
    for i, c in ipairs(focus_order) do
      if c == component then
        local next_idx = (i % #focus_order) + 1
        return _win_of(focus_order[next_idx])
      end
    end
    return _win_of(focus_order[1])
  end

  local function _prev_win(component)
    for i, c in ipairs(focus_order) do
      if c == component then
        local prev_idx = ((i - 2) % #focus_order) + 1
        return _win_of(focus_order[prev_idx])
      end
    end
    return _win_of(focus_order[1])
  end

  -- ── Priority menu ─────────────────────────────────────────────────────────
  local function open_pri_menu()
    local items = vim.tbl_map(function(p)
      return Menu.item(p, { priority = p })
    end, PRIORITIES)

    local menu = Menu({
      relative  = "cursor",
      position  = { row = 1, col = 0 },
      size      = { width = 10, height = #PRIORITIES },
      border    = { style = "rounded", text = { top = " Priority " } },
    }, {
      lines = items,
      keymap = {
        focus_next = { "j", "<Down>" },
        focus_prev = { "k", "<Up>" },
        close      = { "<Esc>", "q" },
        submit     = { "<CR>" },
      },
      on_submit = function(item)
        values.priority = item.priority
        vim.bo[pri_display.bufnr].modifiable = true
        vim.api.nvim_buf_set_lines(pri_display.bufnr, 0, -1, false,
          { "  " .. values.priority .. "  (press 'p' to change)" })
        vim.bo[pri_display.bufnr].modifiable = false
      end,
    })
    menu:mount()
  end

  -- ── Submit / cancel helpers ───────────────────────────────────────────────
  local function do_submit()
    local snapshot = {
      title      = _input_text(title_input),
      priority   = values.priority,
      tags       = _input_text(tags_input),
      start_date = _input_text(start_date_input),
      start_time = _input_text(start_time_input),
      due_date   = _input_text(due_date_input),
      due_time   = _input_text(due_time_input),
      desc       = _desc_text(),
    }
    layout:unmount()
    if not cancelled then
      on_done(snapshot)
    end
  end

  local function do_cancel()
    cancelled = true
    layout:unmount()
    on_done(nil)
  end

  -- ── Keymaps for single-line Input components ───────────────────────────────
  local function attach_input_maps(component)
    component:map("n", "<Esc>", do_cancel, { noremap = true })
    component:map("n", "q",     do_cancel, { noremap = true })
    component:map("n", "<CR>",  do_submit, { noremap = true })
    component:map("i", "<C-s>", do_submit, { noremap = true })
    component:map("i", "<Esc>", function() vim.cmd("stopinsert") end, { noremap = true })
    component:map("i", "<CR>", function() vim.cmd("stopinsert") end, { noremap = true })
    component:map("i", "<Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(_next_win(component))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("n", "<Tab>", function()
      vim.api.nvim_set_current_win(_next_win(component))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("i", "<S-Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(_prev_win(component))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("n", "<S-Tab>", function()
      vim.api.nvim_set_current_win(_prev_win(component))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("n", "p",     open_pri_menu, { noremap = true })
    component:map("i", "<C-p>", open_pri_menu, { noremap = true })
  end

  -- ── Keymaps for the multi-line description Popup ───────────────────────────
  local function attach_note_maps()
    local c = note_popup
    c:map("n", "<Esc>", do_cancel, { noremap = true })
    c:map("n", "q",     do_cancel, { noremap = true })
    c:map("n", "<C-s>", do_submit, { noremap = true })
    c:map("i", "<C-s>", do_submit, { noremap = true })
    c:map("i", "<Esc>", function() vim.cmd("stopinsert") end, { noremap = true })
    c:map("n", "<CR>",  do_submit, { noremap = true })
    c:map("i", "<Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(_next_win(c))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "<Tab>", function()
      vim.api.nvim_set_current_win(_next_win(c))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("i", "<S-Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(_prev_win(c))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "<S-Tab>", function()
      vim.api.nvim_set_current_win(_prev_win(c))
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "p",     open_pri_menu, { noremap = true })
    c:map("i", "<C-p>", open_pri_menu, { noremap = true })
  end

  -- ── Mount everything ──────────────────────────────────────────────────────
  layout:mount()

  -- Populate the description textarea
  local desc_lines = vim.split(raw_desc, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(note_popup.bufnr, 0, -1, false, desc_lines)

  -- Populate priority display
  vim.api.nvim_buf_set_lines(pri_display.bufnr, 0, -1, false,
    { "  " .. values.priority .. "  (press 'p' to change)" })
  vim.bo[pri_display.bufnr].modifiable = false

  -- Populate help line
  vim.api.nvim_buf_set_lines(help_popup.bufnr, 0, -1, false,
    { "  <C-s> save  q cancel  <Tab> fields  i edit  p priority  (empty date = clear)" })
  vim.bo[help_popup.bufnr].modifiable = false

  -- Attach keymaps to all single-line inputs
  for _, component in ipairs({ title_input, tags_input, start_date_input, start_time_input, due_date_input, due_time_input }) do
    attach_input_maps(component)
  end
  attach_note_maps()

  -- Start focused on the title field in normal mode
  vim.schedule(function()
    vim.api.nvim_set_current_win(title_input.winid)
    vim.cmd("stopinsert")
  end)
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Open the task-edit form.
--- *on_done* receives a table of values or nil on cancel.
---@param task      table           Raw task object (decoded JSON from CLI)
---@param on_done   fun(values: table|nil)
function M.open_edit(task, on_done)
  if _has_nui() then
    _nui_edit(task, on_done)
  else
    vim.notify(
      "ticktick.nvim: nui.nvim not found — using basic prompts.\n"
        .. "Install: https://github.com/MunifTanjim/nui.nvim",
      vim.log.levels.WARN,
      { title = "Ticktick" }
    )
    _fallback_edit(task, on_done)
  end
end

--- Helper: map priority integer to label string.
---@param  n   integer
---@return string
function M.pri_to_label(n) return _PRI_FROM_INT[n] or "none" end

--- Helper: map priority label to integer.
---@param  s   string
---@return integer
function M.label_to_pri(s) return _PRI_TO_INT[s] or 0 end

--- Helper: split a datetime string into date + time parts.
M.split_datetime = _split_datetime

--- Helper: join date + time into a datetime string.
M.join_datetime = _join_datetime

return M
