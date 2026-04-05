--- ticktick.log — simple append-only operation log.
---
--- Log file location:  <plugin_dir>/ticktick.log
--- Each line is:  [ISO-datetime]  LEVEL  message
---
--- Usage:
---   local log = require("ticktick.log")
---   log.info("task_add", "Buy milk", { project = "Inbox" })
---   log.error("task_done", "a1b2c3d4", "exit 1: not found")

local M = {}

-- Resolve the plugin root: two levels up from this file (lua/ticktick/log.lua)
local _src  = debug.getinfo(1, "S").source:sub(2)          -- strip leading "@"
local _root = vim.fn.fnamemodify(_src, ":h:h:h")           -- lua/ticktick → lua → plugin root
local _path = _root .. "/ticktick.log"

---@param level  string   "INFO" | "WARN" | "ERROR"
---@param op     string   operation name, e.g. "task_add"
---@param ...    any      extra values appended as tab-separated strings
local function _write(level, op, ...)
  local ts    = os.date("%Y-%m-%dT%H:%M:%S")
  local parts = { string.format("[%s]  %-5s  %s", ts, level, op) }
  for _, v in ipairs({ ... }) do
    if type(v) == "table" then
      table.insert(parts, vim.inspect(v))
    else
      table.insert(parts, tostring(v))
    end
  end
  local line = table.concat(parts, "  ") .. "\n"
  local fh   = io.open(_path, "a")
  if fh then
    fh:write(line)
    fh:close()
  end
end

function M.info(op, ...)  _write("INFO",  op, ...) end
function M.warn(op, ...)  _write("WARN",  op, ...) end
function M.error(op, ...) _write("ERROR", op, ...) end

--- Return the path of the log file (for :checkhealth / user reference).
function M.path() return _path end

return M
