--- ticktick.form — interactive task-edit form built with nui.nvim.
---
--- Shows a floating window with labelled input fields:
---   Title       (single-line text input)
---   Priority    (dropdown menu: none / low / med / high)
---   Due date    (single-line text input, ISO or natural language)
---   Description (multi-line textarea — maps to task.content, the web "Details" field)
---
--- Usage:
---   require("ticktick.form").open_edit(task, function(values)
---     -- values = { title, priority, due, desc } or nil on cancel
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

--- Collapse a (possibly multi-line) string to a single line suitable for a
--- nui Input default_value.  Newlines are replaced with a space so the text
--- is still readable; leading/trailing whitespace is trimmed.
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

-- ── Simple fallback (vim.ui.input chain) ──────────────────────────────────────

local function _fallback_edit(task, on_done)
  local function ask_title(cb)
    vim.ui.input({ prompt = "Title: ", default = _str(task.title) }, cb)
  end
  local function ask_priority(cb)
    vim.ui.select(PRIORITIES, {
      prompt = "Priority:",
      format_item = function(p) return p end,
    }, cb)
  end
  local function ask_due(cb)
    local default_due = (task.dueDate and task.dueDate ~= vim.NIL and task.dueDate ~= "")
                        and string.sub(_str(task.dueDate), 1, 10) or ""
    vim.ui.input({ prompt = "Due (YYYY-MM-DD, empty to clear): ", default = default_due }, cb)
  end
  local function ask_note(cb)
    local _is_checklist = (task.kind == "CHECKLIST")
      or (task.kind == nil or task.kind == vim.NIL)
         and (task.items and #task.items > 0)
    local default_desc = _oneline(_is_checklist and task.desc or task.content)
    vim.ui.input({ prompt = "Description: ", default = default_desc }, cb)
  end

  ask_title(function(title)
    if title == nil then on_done(nil); return end
    ask_priority(function(pri)
      if pri == nil then on_done(nil); return end
      ask_due(function(due)
        if due == nil then on_done(nil); return end
        ask_note(function(desc)
          on_done({ title = title, priority = pri, due = due, desc = desc })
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
  -- CHECKLIST tasks store their "Details" text in `desc`; TEXT/NOTE tasks use `content`.
  -- Fall back to the items heuristic when `kind` is absent (stale cache).
  local _is_checklist = (task.kind == "CHECKLIST")
    or (task.kind == nil or task.kind == vim.NIL)
       and (task.items and #task.items > 0)
  local raw_desc = _str(_is_checklist and task.desc or task.content)

  local values = {
    title    = _oneline(task.title),
    priority = _PRI_FROM_INT[task.priority] or "none",
    due      = (task.dueDate and task.dueDate ~= vim.NIL and task.dueDate ~= "")
               and string.sub(_str(task.dueDate), 1, 10) or "",
  }

  -- ── Single-line Input popups ───────────────────────────────────────────────
  local title_input = Input(popup_opts("Title"), {
    prompt = " ",
    default_value = values.title,
    on_change = function(v) values.title = v end,
  })

  local due_input = Input(popup_opts("Due  (YYYY-MM-DD or empty)"), {
    prompt = " ",
    default_value = values.due,
    on_change = function(v) values.due = v end,
  })

  --- Read the actual current text from a nui Input buffer (strips prompt space).
  local function _input_text(input_component)
    local lines = vim.api.nvim_buf_get_lines(input_component.bufnr, 0, -1, false)
    local raw = lines[1] or ""
    return raw:match("^ (.*)$") or raw
  end

  -- ── Multi-line description Popup (plain textarea) ─────────────────────────
  -- nui.Input is single-line only; use a plain focusable Popup instead.
  local DESC_HEIGHT = 6
  local note_popup = Popup(popup_opts("Description  (i edit · <C-s> save · <Tab> next)", DESC_HEIGHT))

  --- Read the textarea content back as a single string (newline-joined).
  local function _desc_text()
    local lines = vim.api.nvim_buf_get_lines(note_popup.bufnr, 0, -1, false)
    -- trim trailing blank lines
    while #lines > 0 and lines[#lines] == "" do
      table.remove(lines)
    end
    return table.concat(lines, "\n")
  end

  -- ── Priority display popup (updated when selection changes) ───────────────
  local pri_display = Popup(vim.tbl_deep_extend("force", popup_opts("Priority"), {
    enter = false,
    focusable = false,
  }))

  -- ── Help / buttons line ───────────────────────────────────────────────────
  local help_popup = Popup({
    enter      = false,
    focusable  = false,
    border     = { style = "none" },
    buf_options = { modifiable = true },
    win_options = { winhighlight = "Normal:Comment" },
    size       = { height = 1 },
  })

  -- ── Layout ────────────────────────────────────────────────────────────────
  -- Heights: title=3, priority=3, due=3, desc=DESC_HEIGHT+2(border), help=1
  local outer_width  = math.min(60, vim.o.columns - 6)
  local outer_height = 3 + 3 + 3 + (DESC_HEIGHT + 2) + 1

  local layout = Layout(
    {
      relative  = "editor",
      position  = { row = "15%", col = "50%" },
      size      = { width = outer_width, height = outer_height },
    },
    Layout.Box({
      Layout.Box(title_input,   { size = 3 }),
      Layout.Box(pri_display,   { size = 3 }),
      Layout.Box(due_input,     { size = 3 }),
      Layout.Box(note_popup,    { size = DESC_HEIGHT + 2 }),
      Layout.Box(help_popup,    { size = 1 }),
    }, { dir = "col" })
  )

  local cancelled = false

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
      title    = _input_text(title_input),
      priority = values.priority,
      due      = _input_text(due_input),
      desc     = _desc_text(),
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
  local function attach_input_maps(component, next_win_fn, prev_win_fn)
    component:map("n", "<Esc>", do_cancel, { noremap = true })
    component:map("n", "q",     do_cancel, { noremap = true })
    component:map("n", "<CR>",  do_submit, { noremap = true })
    component:map("i", "<C-s>", do_submit, { noremap = true })
    component:map("i", "<Esc>", function() vim.cmd("stopinsert") end, { noremap = true })
    -- <CR> in insert stops insert (single-line; no newline)
    component:map("i", "<CR>", function() vim.cmd("stopinsert") end, { noremap = true })
    component:map("i", "<Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(next_win_fn())
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("n", "<Tab>", function()
      vim.api.nvim_set_current_win(next_win_fn())
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("i", "<S-Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(prev_win_fn())
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    component:map("n", "<S-Tab>", function()
      vim.api.nvim_set_current_win(prev_win_fn())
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
    -- <Esc> in insert → normal (don't cancel)
    c:map("i", "<Esc>", function() vim.cmd("stopinsert") end, { noremap = true })
    -- <CR> in normal → submit (insert mode <CR> inserts newlines freely)
    c:map("n", "<CR>",  do_submit, { noremap = true })
    -- Tab to title_input: schedule stopinsert because nui.Input auto-enters insert
    c:map("i", "<Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(title_input.winid)
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "<Tab>", function()
      vim.api.nvim_set_current_win(title_input.winid)
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("i", "<S-Tab>", function()
      vim.cmd("stopinsert")
      vim.api.nvim_set_current_win(due_input.winid)
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "<S-Tab>", function()
      vim.api.nvim_set_current_win(due_input.winid)
      vim.schedule(function() vim.cmd("stopinsert") end)
    end, { noremap = true })
    c:map("n", "p",     open_pri_menu, { noremap = true })
    c:map("i", "<C-p>", open_pri_menu, { noremap = true })
  end

  -- ── Mount everything ──────────────────────────────────────────────────────
  layout:mount()

  -- Populate the description textarea with the (potentially multi-line) content
  local desc_lines = vim.split(raw_desc, "\n", { plain = true })
  vim.api.nvim_buf_set_lines(note_popup.bufnr, 0, -1, false, desc_lines)

  -- Populate priority display, then lock
  vim.api.nvim_buf_set_lines(pri_display.bufnr, 0, -1, false,
    { "  " .. values.priority .. "  (press 'p' to change)" })
  vim.bo[pri_display.bufnr].modifiable = false

  -- Populate help line, then lock
  vim.api.nvim_buf_set_lines(help_popup.bufnr, 0, -1, false,
    { "  <C-s> save · q/<Esc> cancel · <Tab> next field · i edit · p priority" })
  vim.bo[help_popup.bufnr].modifiable = false

  attach_input_maps(title_input,
    function() return due_input.winid  end,
    function() return note_popup.winid end)

  attach_input_maps(due_input,
    function() return note_popup.winid  end,
    function() return title_input.winid end)

  attach_note_maps()

  -- Start focused on the description field in normal mode
  vim.schedule(function()
    vim.api.nvim_set_current_win(note_popup.winid)
    vim.cmd("stopinsert")
  end)
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Open the task-edit form.
--- *on_done* receives a table {title, priority, due, note} or nil on cancel.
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

return M
