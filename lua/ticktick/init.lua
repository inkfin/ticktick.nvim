--- ticktick.nvim — Phase 2 MVP
---
--- Setup:
---   require("ticktick").setup({
---     cli             = "ticktick",    -- path to the CLI binary
---     default_project = "Inbox",       -- project opened by :TickTickInbox
---     keymaps         = true,          -- set buffer-local keymaps
---   })
---
--- Commands:
---   :TickTickInbox   — open / refresh Inbox task list
---   :TickTickAdd     — prompt for a title → create task
---   :TickTickDone    — complete task on the current line
---   :TickTickSync    — pull latest data from the API
---
--- Buffer keymaps (when keymaps = true):
---   <CR>  complete task on current line
---   a     add a new task
---   dd    delete task on current line
---   e     edit task on current line in $EDITOR
---   r     refresh (re-list from cache)
---   q     close the buffer

local M = {}

local jobs = require("ticktick.jobs")
local buf  = require("ticktick.buf")

---@class TickTickConfig
---@field cli             string    Path to the `ticktick` binary
---@field default_project string|nil  Project to show in :TickTickInbox
---@field keymaps         boolean   Set buffer-local keymaps (default true)

---@type TickTickConfig
M.config = {
  cli             = "ticktick",
  default_project = nil,
  keymaps         = true,
}

-- ── Internal state ────────────────────────────────────────────────────────────

---@type integer|nil  handle to the task-list scratch buffer
local _task_buf = nil

---@type table[]  last fetched task objects (JSON-decoded)
local _tasks = {}

-- ── Setup ─────────────────────────────────────────────────────────────────────

---@param opts TickTickConfig|nil
function M.setup(opts)
  M.config = vim.tbl_deep_extend("force", M.config, opts or {})
  jobs._config = M.config

  -- Register user commands
  vim.api.nvim_create_user_command("TickTickInbox", function()
    M.open_inbox()
  end, { desc = "Open TickTick task list" })

  vim.api.nvim_create_user_command("TickTickAdd", function()
    M.prompt_add()
  end, { desc = "Add a new TickTick task" })

  vim.api.nvim_create_user_command("TickTickDone", function()
    M.done_current_line()
  end, { desc = "Complete the task on the current line" })

  vim.api.nvim_create_user_command("TickTickSync", function()
    M.sync()
  end, { desc = "Sync TickTick tasks from API" })
end

-- ── Helpers ───────────────────────────────────────────────────────────────────

---@return table|nil  task under cursor, or nil
local function _task_at_cursor()
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local line = vim.api.nvim_buf_get_lines(
    vim.api.nvim_win_get_buf(win), row - 1, row, false
  )[1] or ""
  local parsed = buf.parse_line(line)
  if not parsed then return nil end

  -- Find the matching task object by short ID prefix
  for _, t in ipairs(_tasks) do
    if vim.startswith(t.id, parsed.id) then
      return t
    end
  end
  return nil
end

local function _notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "TickTick" })
end

local function _refresh_buf()
  if not _task_buf or not vim.api.nvim_buf_is_valid(_task_buf) then return end
  local lines = buf.tasks_to_lines(_tasks)
  if #lines == 0 then
    lines = { "(no tasks — run :TickTickSync to fetch)" }
  end
  buf.set_lines(_task_buf, lines)
end

local function _set_buf_keymaps(b)
  if not M.config.keymaps then return end
  local opts = { buffer = b, silent = true, noremap = true }

  -- Complete task on current line
  vim.keymap.set("n", "<CR>", function() M.done_current_line() end,
    vim.tbl_extend("force", opts, { desc = "TickTick: complete task" }))

  -- Add a task
  vim.keymap.set("n", "a", function() M.prompt_add() end,
    vim.tbl_extend("force", opts, { desc = "TickTick: add task" }))

  -- Delete task on current line
  vim.keymap.set("n", "dd", function() M.delete_current_line() end,
    vim.tbl_extend("force", opts, { desc = "TickTick: delete task" }))

  -- Refresh from cache
  vim.keymap.set("n", "r", function() M.refresh() end,
    vim.tbl_extend("force", opts, { desc = "TickTick: refresh" }))

  -- Close buffer
  vim.keymap.set("n", "q", function()
    vim.api.nvim_buf_delete(b, { force = true })
  end, vim.tbl_extend("force", opts, { desc = "TickTick: close" }))
end

-- ── Public API ────────────────────────────────────────────────────────────────

--- Open (or focus) the Inbox task buffer and populate it from cache.
function M.open_inbox()
  local name = "TickTick: " .. (M.config.default_project or "Inbox")
  _task_buf = buf.get_or_create_buf(name)
  buf.open_in_split(_task_buf)
  _set_buf_keymaps(_task_buf)
  M.refresh()
end

--- Re-fetch task list from cache and re-render the buffer.
function M.refresh()
  local args = { "task", "list", "--json" }
  if M.config.default_project then
    vim.list_extend(args, { "--project", M.config.default_project })
  end

  jobs.run(args, function(ok, output)
    if not ok then
      _notify("ticktick task list failed: " .. output, vim.log.levels.ERROR)
      return
    end
    local decoded = vim.json.decode(output)
    if type(decoded) ~= "table" then
      _notify("Unexpected output from ticktick", vim.log.levels.WARN)
      return
    end
    _tasks = decoded
    _refresh_buf()
  end)
end

--- Prompt the user for a task title and create it.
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
        _notify("Failed to create task: " .. output, vim.log.levels.ERROR)
      end
    end)
  end)
end

--- Complete the task on the current buffer line.
function M.done_current_line()
  local task = _task_at_cursor()
  if not task then
    _notify("No task found on this line.", vim.log.levels.WARN)
    return
  end
  jobs.task_done(string.sub(task.id, 1, 8), function(ok, output)
    if ok then
      _notify("Completed: " .. task.title)
      M.refresh()
    else
      _notify("Failed: " .. output, vim.log.levels.ERROR)
    end
  end)
end

--- Delete the task on the current buffer line (no confirmation).
function M.delete_current_line()
  local task = _task_at_cursor()
  if not task then
    _notify("No task found on this line.", vim.log.levels.WARN)
    return
  end
  vim.ui.input({
    prompt = string.format("Delete '%s'? (y/N) ", task.title),
  }, function(answer)
    if not answer or answer:lower() ~= "y" then return end
    jobs.task_delete(string.sub(task.id, 1, 8), function(ok, output)
      if ok then
        _notify("Deleted: " .. task.title)
        M.refresh()
      else
        _notify("Failed: " .. output, vim.log.levels.ERROR)
      end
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
      _notify("Sync failed: " .. output, vim.log.levels.ERROR)
    end
  end)
end

-- ── Health check ─────────────────────────────────────────────────────────────

function M.health()
  if vim.fn.executable(M.config.cli) == 1 then
    vim.health.ok("`" .. M.config.cli .. "` CLI found")
  else
    vim.health.error(
      "`" .. M.config.cli .. "` CLI not found. Install with: pip install ticktick",
      { "Ensure the binary is on your $PATH." }
    )
  end
end

return M
