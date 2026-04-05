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
---   <Space> complete task on current line
---   a       add a new task
---   A       add a subtask under the task on the current line
---   dd      delete task on current line
---   m       move task to a different project (opens project picker)
---   o       open task in TickTick web UI
---   r       refresh (re-fetch from cache)
---   s       sync (pull latest data from API)
---   p       switch project context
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

---@type integer|nil  scratch buffer handle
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

local function _notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "Ticktick" })
end

---@return table|nil  task object (or item wrapper) under cursor, or nil
local function _task_at_cursor()
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  -- First try the parallel _line_tasks table (handles both tasks and items)
  local entry = _line_tasks[row]
  if entry then return entry end
  -- Fallback: parse the line for a top-level task id
  local line = (vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), row - 1, row, false))[1] or ""
  local parsed = buf.parse_line(line)
  if not parsed then return nil end
  for _, t in ipairs(_tasks) do
    if vim.startswith(t.id, parsed.id) then return t end
  end
  return nil
end

local function _refresh_buf()
  if not _task_buf or not vim.api.nvim_buf_is_valid(_task_buf) then return end
  local lines, line_tasks = buf.tasks_to_lines(_tasks)
  _line_tasks = line_tasks
  if #lines == 0 then
    lines = { "(no tasks — run :TickTickSync to fetch from API)" }
  end
  buf.set_lines(_task_buf, lines)
  highlight.apply(_task_buf, lines, line_tasks)
end

--- Show a floating detail window for a task or checklist item.
local function _show_detail(entry)
  if entry._is_item then
    -- Show item info inline (items have no dedicated API endpoint)
    local item   = entry.item
    local parent = entry.parent
    local check  = (item.status ~= 0) and "done" or "active"
    local lines  = {
      string.format("  %s  %s", check == "done" and "done" or "active", item.title),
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

  -- Regular task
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

local function _set_buf_keymaps(b)
  if not M.config.keymaps then return end
  local o = { buffer = b, silent = true, noremap = true }
  local function km(mode, lhs, fn, desc)
    vim.keymap.set(mode, lhs, fn, vim.tbl_extend("force", o, { desc = desc }))
  end

  -- <CR> -> show details
  km("n", "<CR>", function()
    local entry = _task_at_cursor()
    if entry then _show_detail(entry)
    else _notify("No task on this line.", vim.log.levels.WARN) end
  end, "TickTick: show details")

  -- <Space> -> complete
  km("n", "<Space>", function() M.done_current_line()  end, "TickTick: complete task")

  km("n", "e", function()
    local entry = _task_at_cursor()
    if not entry then _notify("No task on this line.", vim.log.levels.WARN); return end
    if entry._is_item then
      M._edit_item(entry)
    else
      M._open_edit_form(entry)
    end
  end, "TickTick: edit")

  km("n", "a", function() M.prompt_add()          end, "TickTick: add task")
  km("n", "A", function()
    local entry = _task_at_cursor()
    if not entry then _notify("No task on this line.", vim.log.levels.WARN); return end
    local task = entry._is_item and entry.parent or entry
    M.prompt_add_subtask(task)
  end, "TickTick: add subtask")

  km("n", "dd",   function() M.delete_current_line() end, "TickTick: delete task")
  km("n", "m",    function() M.move_current_line()   end, "TickTick: move task")
  km("n", "o",    function() M.open_in_browser()     end, "TickTick: open in browser")
  km("n", "r",    function() M.refresh()             end, "TickTick: refresh")
  km("n", "s",    function() M.sync()                end, "TickTick: sync")
  km("n", "p",    function() M.switch_project()      end, "TickTick: switch project")
  km("n", "q",    function()
    vim.api.nvim_buf_delete(b, { force = true })
  end, "TickTick: close")
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Open (or focus) the task panel and populate it.  Self-contained — fetches
--- tasks automatically, no prior command needed.
function M.open()
  local name = "Ticktick: " .. (M.config.default_project or "All")
  _task_buf = buf.get_or_create_buf(name)
  buf.open_in_split(_task_buf)
  _set_buf_keymaps(_task_buf)
  M.refresh()
end

--- Re-fetch task list from cache and re-render the buffer.
--- Debounced: if a refresh is already in-flight, the new request is queued
--- and a single trailing refresh runs after the current one completes.
function M.refresh()
  if _refresh_pending then
    _refresh_queued = true
    return
  end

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

    -- If a refresh was requested while we were running, do one more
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
    jobs.item_done(short_parent, item_id, function(ok, output)
      if ok then
        _notify("Completed: " .. entry.item.title)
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
function M.delete_current_line()
  local entry = _task_at_cursor()
  if not entry then
    _notify("No task found on this line.", vim.log.levels.WARN)
    return
  end
  if entry._is_item then
    local item_title   = entry.item.title
    local short_parent = string.sub(entry.parent.id, 1, 8)
    local item_id      = entry.item.id
    vim.ui.input({
      prompt = string.format("Delete item '%s'? (y/N) ", item_title),
    }, function(answer)
      if not answer or answer:lower() ~= "y" then return end
      jobs.item_delete(short_parent, item_id, function(ok, output)
        if ok then
          _notify("Deleted item: " .. item_title)
          M.refresh()
        else
          _notify("Failed:\n" .. output, vim.log.levels.ERROR)
        end
      end)
    end)
  else
    vim.ui.input({
      prompt = string.format("Delete '%s'? (y/N) ", entry.title),
    }, function(answer)
      if not answer or answer:lower() ~= "y" then return end
      jobs.task_delete(string.sub(entry.id, 1, 8), function(ok, output)
        if ok then
          _notify("Deleted: " .. entry.title)
          M.refresh()
        else
          _notify("Failed:\n" .. output, vim.log.levels.ERROR)
        end
      end)
    end)
  end
end


--- Return the window currently showing _task_buf, or nil.
local function _ticktick_win()
  if not _task_buf or not vim.api.nvim_buf_is_valid(_task_buf) then return nil end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == _task_buf then return win end
  end
  return nil
end

-- ── Mode detection ───────────────────────────────────────────────────────────

--- Get the API mode ("ticktick" or "dida365") from the CLI, cached after first call.
---@param callback fun(mode: string)
local function _get_api_mode(callback)
  if _api_mode then
    callback(_api_mode)
    return
  end
  -- Use the config command to query the mode
  jobs.run({ "config" }, function(ok, output)
    if ok then
      -- Parse "Mode: ticktick" or "Mode: dida365" from output
      local mode = output:match("Mode:%s+(%w+)")
      if mode and (mode == "ticktick" or mode == "dida365") then
        _api_mode = mode
      else
        _api_mode = "ticktick"  -- default fallback
      end
    else
      _api_mode = "ticktick"
    end
    callback(_api_mode)
  end)
end

-- ── Move & Browser ───────────────────────────────────────────────────────────

--- Open the task under cursor in the TickTick web UI.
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

--- Move the task on the current line to a different project.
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
---@param entry table  { _is_item=true, item=..., parent=... }
function M._edit_item(entry)
  local item   = entry.item
  local parent = entry.parent
  local prev_win = _ticktick_win()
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
  local prev_win = _ticktick_win()
  local function restore()
    if prev_win and vim.api.nvim_win_is_valid(prev_win) then
      vim.schedule(function() vim.api.nvim_set_current_win(prev_win) end)
    end
  end

  form.open_edit(task, function(values)
    if not values then restore(); return end   -- user cancelled

    local short_id = string.sub(task.id, 1, 8)
    local update_opts = {
      title    = (values.title ~= "" and values.title ~= task.title) and values.title or nil,
      priority = values.priority,
      due      = values.due,
      desc     = values.desc,
    }
    if values.due == "" then
      update_opts.due      = nil
      update_opts.clear_due = true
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

--- Switch the active project context (updates config and refreshes buffer).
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

      if _task_buf and vim.api.nvim_buf_is_valid(_task_buf) then
        local new_name = "Ticktick: " .. p.name
        vim.api.nvim_buf_set_name(_task_buf, new_name)
      end

      _notify("Project: " .. p.name)
      M.refresh()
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

--- Return a short statusline string showing the active project and task count.
--- Usage in lualine:  { require("ticktick").statusline }
---@return string
function M.statusline()
  local project = M.config.default_project or "All"
  local count   = #_tasks
  if count == 0 then return "" end
  return string.format(" %s (%d)", project, count)
end

-- ── Health check ─────────────────────────────────────────────────────────────

function M.health()
  local cli = M.config.cli

  -- 1. Check CLI binary exists
  if vim.fn.executable(cli) == 1 then
    vim.health.ok("`" .. cli .. "` CLI found in PATH")
  else
    vim.health.error(
      "`" .. cli .. "` not found in PATH",
      { "Install with: pip install ticktick" }
    )
    return  -- can't check further without the CLI
  end

  -- 2. Check auth status (sync call — health checks are allowed to block)
  local auth_result = vim.system({ cli, "auth", "status" }, { text = true }):wait()
  if auth_result.code == 0 then
    vim.health.ok("Authenticated")
  else
    vim.health.warn(
      "Not authenticated or token expired",
      { "Run: ticktick auth login" }
    )
  end

  -- 3. Check last sync time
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

  -- 4. Log file location
  vim.health.info("Log file: " .. log.path())
end

return M
