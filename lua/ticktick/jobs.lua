--- ticktick.jobs — async vim.system() wrappers around the ticktick CLI.
--- All public functions are non-blocking; results arrive via callbacks.

local M = {}

local log = require("ticktick.log")

---@type TickTickConfig  (populated by init.lua at setup time)
M._config = nil

--- Run an arbitrary ticktick CLI command asynchronously.
---@param args      string[]  Sub-command + flags, e.g. {"task","list","--json"}
---@param on_done   fun(ok: boolean, output: string)  Called on completion.
---                   ok     true when exit code == 0
---                   output stdout on success, stderr on failure
function M.run(args, on_done)
  local cmd = { M._config.cli }
  vim.list_extend(cmd, args)

  log.info("run", table.concat(args, " "))

  vim.system(cmd, { text = true }, function(obj)
    local ok = obj.code == 0
    local out
    if ok then
      out = obj.stdout or ""
      log.info("run:ok", table.concat(args, " "))
    else
      -- Rich/typer prints errors to stdout; combine both so nothing is lost
      local parts = {}
      if obj.stdout and obj.stdout ~= "" then table.insert(parts, obj.stdout) end
      if obj.stderr and obj.stderr ~= "" then table.insert(parts, obj.stderr) end
      out = table.concat(parts, "\n")
      log.error("run:fail", table.concat(args, " "), out)
    end
    vim.schedule(function()
      on_done(ok, out)
    end)
  end)
end

--- Fetch task list as a JSON string (uses `ticktick task list --json`).
---@param opts      table|nil   Optional keys: project (string)
---@param on_done   fun(ok: boolean, json_str: string)
function M.task_list(opts, on_done)
  opts = opts or {}
  local args = { "task", "list", "--json" }
  if opts.project then
    vim.list_extend(args, { "--project", opts.project })
  end
  M.run(args, on_done)
end

--- Add a new task via `ticktick task add`.
---@param title     string
---@param opts      table|nil   Optional keys: project, due, priority, parent
---@param on_done   fun(ok: boolean, output: string)
function M.task_add(title, opts, on_done)
  opts = opts or {}
  log.info("task_add", title, opts)
  local args = { "task", "add", title }
  if opts.project  then vim.list_extend(args, { "--project",  opts.project })  end
  if opts.due      then vim.list_extend(args, { "--due",      opts.due })      end
  if opts.priority then vim.list_extend(args, { "--priority", opts.priority }) end
  if opts.parent   then vim.list_extend(args, { "--parent",   opts.parent })   end
  M.run(args, on_done)
end

--- Complete a task via `ticktick task done <id>`.
---@param task_id   string  8-char short ID or full ID
---@param on_done   fun(ok: boolean, output: string)
function M.task_done(task_id, on_done)
  log.info("task_done", task_id)
  M.run({ "task", "done", task_id }, on_done)
end

--- Delete a task via `ticktick task delete <id> --yes`.
---@param task_id   string
---@param on_done   fun(ok: boolean, output: string)
function M.task_delete(task_id, on_done)
  log.info("task_delete", task_id)
  M.run({ "task", "delete", task_id, "--yes" }, on_done)
end

--- Mark a single checklist item as done.
---@param task_id   string  Parent task short id
---@param item_id   string  Full checklist item id
---@param on_done   fun(ok: boolean, output: string)
function M.item_done(task_id, item_id, on_done)
  log.info("item_done", task_id, item_id)
  M.run({ "task", "item-done", task_id, item_id }, on_done)
end

--- Add a new checklist item to a task.
---@param task_id   string  Parent task short id
---@param title     string  Item title
---@param on_done   fun(ok: boolean, output: string)
function M.item_add(task_id, title, on_done)
  log.info("item_add", task_id, title)
  M.run({ "task", "item-add", task_id, title }, on_done)
end

--- Update a single checklist item's title.
---@param task_id   string
---@param item_id   string
---@param title     string
---@param on_done   fun(ok: boolean, output: string)
function M.item_update(task_id, item_id, title, on_done)
  log.info("item_update", task_id, item_id, title)
  M.run({ "task", "item-update", task_id, item_id, "--title", title }, on_done)
end

--- Delete a single checklist item from its parent task.
---@param task_id   string
---@param item_id   string
---@param on_done   fun(ok: boolean, output: string)
function M.item_delete(task_id, item_id, on_done)
  log.info("item_delete", task_id, item_id)
  M.run({ "task", "item-delete", task_id, item_id, "--yes" }, on_done)
end

--- Pull everything from the API into the cache (`ticktick sync --quiet`).
---@param on_done   fun(ok: boolean, output: string)
function M.sync(on_done)
  log.info("sync")
  M.run({ "sync", "--quiet" }, on_done)
end

--- Update task fields non-interactively.
---@param task_id   string
---@param opts      table  Optional keys: title, priority, due, start, tags, desc, clear_due, clear_start
---@param on_done   fun(ok: boolean, output: string)
function M.task_update(task_id, opts, on_done)
  opts = opts or {}
  log.info("task_update", task_id, opts)
  local args = { "task", "update", task_id }
  if opts.title       then vim.list_extend(args, { "--title",    opts.title })    end
  if opts.priority    then vim.list_extend(args, { "--priority", opts.priority }) end
  if opts.due         then vim.list_extend(args, { "--due",      opts.due })      end
  if opts.start       then vim.list_extend(args, { "--start",    opts.start })    end
  if opts.tags        then vim.list_extend(args, { "--tags",     opts.tags })     end
  if opts.desc        then vim.list_extend(args, { "--desc",     opts.desc })     end
  if opts.clear_due   then table.insert(args, "--clear-due")                      end
  if opts.clear_start then table.insert(args, "--clear-start")                    end
  M.run(args, on_done)
end

--- Move a task to a different project via `ticktick task update --move-project`.
---@param task_id   string
---@param opts      table  Key: project (string — project name or ID)
---@param on_done   fun(ok: boolean, output: string)
function M.task_move(task_id, opts, on_done)
  opts = opts or {}
  log.info("task_move", task_id, opts)
  local args = { "task", "update", task_id }
  if opts.project then vim.list_extend(args, { "--move-project", opts.project }) end
  M.run(args, on_done)
end

--- Fetch project list as JSON (`ticktick project list --json`).
---@param on_done   fun(ok: boolean, json_str: string)
function M.project_list(on_done)
  M.run({ "project", "list", "--json" }, on_done)
end

return M
