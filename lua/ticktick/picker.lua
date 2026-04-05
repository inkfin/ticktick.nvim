--- ticktick.picker — project / task picker using vim.ui.select (or Telescope).
---
--- Falls back gracefully: Telescope is used when available; otherwise the
--- built-in vim.ui.select picker is used.  Callers never need to know which.

local M = {}

-- ── Helpers ───────────────────────────────────────────────────────────────────

---@return boolean
local function _has_telescope()
  return pcall(require, "telescope") and true or false
end

-- ── Task picker ───────────────────────────────────────────────────────────────

--- Present a fuzzy-searchable list of tasks.
--- *on_select* is called with the chosen task table, or nil on cancel.
---@param tasks      table[]              Task objects (from JSON list)
---@param opts       {prompt?: string}|nil
---@param on_select  fun(task: table|nil)
function M.pick_task(tasks, opts, on_select)
  opts = opts or {}
  if #tasks == 0 then
    vim.notify("No tasks to pick from.", vim.log.levels.INFO, { title = "Ticktick" })
    on_select(nil)
    return
  end

  local function label(t)
    local pri = ({ [0] = "", [1] = " !low", [3] = " !med", [5] = " !high" })[t.priority] or ""
    local due = ""
    if t.dueDate and t.dueDate ~= vim.NIL and t.dueDate ~= "" then
      due = "  @" .. string.sub(tostring(t.dueDate), 1, 10)
    end
    return string.format("[%s] %s%s%s", string.sub(t.id, 1, 8), t.title, pri, due)
  end

  if _has_telescope() then
    -- Telescope picker ---------------------------------------------------
    local pickers  = require("telescope.pickers")
    local finders  = require("telescope.finders")
    local conf     = require("telescope.config").values
    local actions  = require("telescope.actions")
    local astate   = require("telescope.actions.state")

    pickers.new({}, {
      prompt_title = opts.prompt or "TickTick Tasks",
      finder = finders.new_table({
        results = tasks,
        entry_maker = function(t)
          return { value = t, display = label(t), ordinal = label(t) }
        end,
      }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(prompt_bufnr, map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local sel = astate.get_selected_entry()
          on_select(sel and sel.value or nil)
        end)
        return true
      end,
    }):find()
  else
    -- vim.ui.select fallback --------------------------------------------
    vim.ui.select(tasks, {
      prompt = opts.prompt or "TickTick Tasks",
      format_item = label,
    }, on_select)
  end
end

-- ── Project picker ────────────────────────────────────────────────────────────

--- Present a list of project names for the user to choose from.
---@param projects   table[]              Project objects (from JSON list)
---@param opts       {prompt?: string}|nil
---@param on_select  fun(project: table|nil)
function M.pick_project(projects, opts, on_select)
  opts = opts or {}
  if #projects == 0 then
    vim.notify("No projects found. Run :TicktickSync first.", vim.log.levels.WARN, { title = "Ticktick" })
    on_select(nil)
    return
  end

  if _has_telescope() then
    local pickers = require("telescope.pickers")
    local finders = require("telescope.finders")
    local conf    = require("telescope.config").values
    local actions = require("telescope.actions")
    local astate  = require("telescope.actions.state")

    pickers.new({}, {
      prompt_title = opts.prompt or "TickTick Projects",
      finder = finders.new_table({
        results = projects,
        entry_maker = function(p)
          return { value = p, display = p.name, ordinal = p.name }
        end,
      }),
      sorter = conf.generic_sorter({}),
      attach_mappings = function(prompt_bufnr, _map)
        actions.select_default:replace(function()
          actions.close(prompt_bufnr)
          local sel = astate.get_selected_entry()
          on_select(sel and sel.value or nil)
        end)
        return true
      end,
    }):find()
  else
    vim.ui.select(projects, {
      prompt = opts.prompt or "TickTick Projects",
      format_item = function(p) return p.name end,
    }, on_select)
  end
end

return M
