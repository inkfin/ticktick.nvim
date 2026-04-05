--- ticktick.jobs — async vim.system() wrappers around the ticktick CLI.
--- All public functions are non-blocking; results arrive via callbacks.

local M = {}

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

  vim.system(cmd, { text = true }, function(obj)
    local ok = obj.code == 0
    local out = ok and (obj.stdout or "") or (obj.stderr or "")
    -- Schedule back onto the main loop so callers can safely call vim APIs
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
---@param opts      table|nil   Optional keys: project, due, priority
---@param on_done   fun(ok: boolean, output: string)
function M.task_add(title, opts, on_done)
  opts = opts or {}
  local args = { "task", "add", title }
  if opts.project  then vim.list_extend(args, { "--project",  opts.project })  end
  if opts.due      then vim.list_extend(args, { "--due",      opts.due })      end
  if opts.priority then vim.list_extend(args, { "--priority", opts.priority }) end
  M.run(args, on_done)
end

--- Complete a task via `ticktick task done <id>`.
---@param task_id   string  8-char short ID or full ID
---@param on_done   fun(ok: boolean, output: string)
function M.task_done(task_id, on_done)
  M.run({ "task", "done", task_id }, on_done)
end

--- Delete a task via `ticktick task delete <id> --yes`.
---@param task_id   string
---@param on_done   fun(ok: boolean, output: string)
function M.task_delete(task_id, on_done)
  M.run({ "task", "delete", task_id, "--yes" }, on_done)
end

--- Pull everything from the API into the cache (`ticktick sync --quiet`).
---@param on_done   fun(ok: boolean, output: string)
function M.sync(on_done)
  M.run({ "sync", "--quiet" }, on_done)
end

return M
