# ticktick.nvim Design Document

A three-layer system for managing TickTick tasks from Neovim: a Python API library, a CLI tool, and a Neovim plugin. This document covers every interface, ergonomic decision, and API detail needed to recreate the project from scratch.

---

## Architecture Overview

```
┌─────────────────────────────────────────────────────┐
│  Neovim Plugin  (lua/ticktick/)                     │
│  nui.nvim split panel ─ keymaps ─ highlight ─ form  │
└──────────────┬──────────────────────────────────────┘
               │  vim.system() async calls
┌──────────────▼──────────────────────────────────────┐
│  CLI  (cli/)                                        │
│  Typer app ─ Rich output ─ SQLite cache reads       │
└──────────────┬──────────────────────────────────────┘
               │  httpx HTTP calls
┌──────────────▼──────────────────────────────────────┐
│  Python Library  (ticktick/)                        │
│  Pydantic models ─ httpx client ─ OAuth2 ─ cache    │
└─────────────────────────────────────────────────────┘
```

Communication between layers is strictly one-directional:
- The **plugin** calls the **CLI** as a subprocess (JSON over stdout)
- The **CLI** uses the **library** as a Python import
- The **library** talks to the TickTick REST API

---

## Layer 1: Python Library (`ticktick/`)

### Configuration (`ticktick/config.py`)

Config file: `~/.config/ticktick/config.toml`

```toml
[auth]
client_id     = "..."
client_secret = "..."

[api]
mode = "ticktick"    # or "dida365" for China mainland

[cli]
default_project = "Work"
```

Two backends supported, selected by `mode`:
| Mode | Base URL | OAuth domain |
|------|----------|--------------|
| `ticktick` | `api.ticktick.com/open/v1` | `ticktick.com` |
| `dida365` | `api.dida365.com/open/v1` | `dida365.com` |

Environment variable overrides: `TICKTICK_MODE`, `TICKTICK_CLIENT_ID`, `TICKTICK_CLIENT_SECRET`, `TICKTICK_DEFAULT_PROJECT`.

### Data Models (`ticktick/models.py`)

All models use Pydantic v2 with `model_config = {"extra": "ignore"}` so unknown API fields don't cause errors.

**Task**
```
id, projectId, title, content, desc, priority (0/1/3/5), status (0/2),
dueDate, startDate, timeZone, isAllDay, kind ("TEXT"/"NOTE"/"CHECKLIST"),
tags[], items[ChecklistItem], parentId, childIds[],
createdTime, modifiedTime, completedTime, sortOrder, etag,
repeatFlag (RRULE string), reminders[]
```

Key design decisions:
- `content` = "Details" field for TEXT/NOTE tasks; `desc` = "Details" for CHECKLIST tasks. The API uses different fields depending on task kind.
- `priority` uses TickTick's sparse enum: 0=none, 1=low, 3=medium, 5=high.
- All datetime fields serialize to UTC with `+0000` suffix via a shared `field_serializer`. Naive datetimes are treated as local time and converted.
- `due_local` / `start_local` properties convert UTC back to the task's timezone (or system local) for display.

**ChecklistItem**
```
id, title, status (0=active, 1=done), sortOrder,
isAllDay, timeZone, startDate, completedTime
```

**Project**
```
id, name, color, closed, kind ("TASK"/"NOTE"), sortOrder,
groupId, viewMode ("list"/"kanban"/"timeline"), permission
```

### Authentication (`ticktick/auth.py`)

Standard OAuth2 Authorization Code flow:

1. Open browser to `{domain}/oauth/authorize?client_id=...&redirect_uri=http://localhost:8080/callback&scope=tasks:read tasks:write`
2. Local HTTP server on port 8080 captures the `?code=` redirect
3. Exchange code for access + refresh tokens via Basic auth POST to `/oauth/token`
4. Tokens stored in OS keychain via `keyring` library (service: `ticktick-cli`)
5. Auto-refresh: `get_valid_token()` refreshes 60 seconds before expiry

### HTTP Client (`ticktick/client.py`)

`TickTickClient` wraps httpx with:
- **Retry with backoff**: 3 attempts, doubles wait time (1s → 2s → 4s). Retries on 5xx, 429, timeouts, connection errors.
- **429 handling**: Respects `Retry-After` header.
- **Two update strategies**:
  - `update_task(task)`: Sends full model (`exclude_none=True`). Use for flows that modify the whole task (e.g., toggling checklist items).
  - `update_task_fields(task_id, project_id, fields)`: Sends only specified fields. `None` values become JSON null (clears the field). Use for surgical edits to avoid accidentally converting due-only tasks to start+due tasks.

**API Endpoints Used**

| Method | Endpoint | Purpose |
|--------|----------|---------|
| GET | `/project` | List all projects |
| GET | `/project/{id}` | Get single project |
| GET | `/project/{id}/data` | Get project + its tasks |
| POST | `/project` | Create project |
| POST | `/project/{id}` | Update project |
| DELETE | `/project/{id}` | Delete project |
| GET | `/project/{pid}/task/{tid}` | Get single task |
| POST | `/task` | Create task |
| POST | `/task/{id}` | Update task |
| POST | `/task/move` | Move task between projects |
| POST | `/project/{pid}/task/{tid}/complete` | Complete task |
| DELETE | `/project/{pid}/task/{tid}` | Delete task |
| POST | `/task/filter` | Advanced task filter |
| POST | `/task/completed` | List completed tasks |

### SQLite Cache (`ticktick/cache.py`)

File: `~/.cache/ticktick/db.sqlite` (XDG-aware)

**Schema**: Two tables (`projects`, `tasks`) with key columns for filtering + a `data` column storing the full JSON blob. Index on `project_id` and `status`. WAL mode enabled.

**CacheSession**: Context manager that holds one SQLite connection open for batch operations during sync. Provides `upsert_projects()`, `upsert_tasks()`, `remove_stale_projects()`, `remove_stale_tasks()`, `mark_synced()`.

The cache is the primary data source for the CLI and plugin. Sync pulls from the API and writes to cache; all reads come from cache.

---

## Layer 2: CLI (`cli/`)

Entry point: `ticktick` (defined in `pyproject.toml` as `cli.main:app`). Built with Typer + Rich.

### Commands

```
ticktick auth login          # Browser OAuth flow
ticktick auth logout         # Clear keyring tokens
ticktick auth status         # Show token info

ticktick task list           # List tasks (from cache)
  --project NAME             # Filter by project
  --json                     # JSON output for plugin
  --live                     # Bypass cache, hit API

ticktick task add TITLE      # Create task
  --project NAME             # Target project
  --due DATE                 # Due date (natural language or ISO)
  --priority none|low|med|high
  --parent ID                # Create as subtask (inherits parent's project)

ticktick task done ID        # Complete a task
ticktick task delete ID      # Delete (with --yes to skip confirmation)
ticktick task show ID        # Show task details

ticktick task update ID      # Surgical field update
  --title TEXT
  --priority none|low|med|high
  --due DATE                 # Natural language or ISO; '' to clear
  --start DATE               # '' to clear
  --tags "tag1,tag2"         # Replaces existing; '' to clear
  --desc TEXT                # Details/description
  --clear-due                # Remove due date
  --clear-start              # Remove start date
  --move-project NAME        # Move to different project

ticktick task item-done TASK_ID ITEM_ID   # Toggle checklist item
ticktick task item-add TASK_ID TITLE      # Add checklist item
ticktick task item-update TASK_ID ITEM_ID --title TEXT
ticktick task item-delete TASK_ID ITEM_ID --yes

ticktick task filter         # Advanced filter (POST /task/filter)
ticktick task completed      # List completed tasks

ticktick project list [--json] [--live]
ticktick project create NAME [--color HEX] [--kind TASK|NOTE]
ticktick project delete NAME [--yes]

ticktick sync [--quiet] [--workers N]   # Concurrent project fetch
ticktick config [--json]                # Show/export configuration
```

### Key Design Decisions

**Short IDs**: All task ID arguments accept 8-character prefixes. The CLI resolves them to full IDs via `cache.resolve_short_id()`.

**Subtask project inheritance**: When `--parent` is provided, the subtask always inherits the parent's project. The `--project` flag is ignored for subtasks — this prevents accidentally placing a subtask in a different project than its parent.

**Surgical updates**: `task update` builds a `fields` dict of only the changed fields and calls `client.update_task_fields()`. This avoids the bug where sending `startDate: null` for a due-only task would be ignored, but sending the full model with `exclude_none=True` would omit fields that should be explicitly cleared.

**JSON output for plugin**: `--json` flags on `task list`, `project list`, and `config` emit structured JSON to stdout. Date fields are converted from UTC to local time in JSON output so the plugin displays the same date the web UI shows.

**Concurrent sync**: `sync` uses `ThreadPoolExecutor` (default 5 workers) to fetch all projects in parallel, then cleans up stale data that was deleted on the server.

---

## Layer 3: Neovim Plugin (`lua/ticktick/`)

### Module Structure

| File | Purpose |
|------|---------|
| `init.lua` | Main entry point: panel lifecycle, keymaps, filtering, sorting, state |
| `buf.lua` | Render tasks to buffer lines and parse them back |
| `form.lua` | nui.nvim-based edit form (7 fields) |
| `highlight.lua` | Highlight groups and extmark-based syntax coloring |
| `jobs.lua` | Async wrappers around CLI commands via `vim.system()` |
| `log.lua` | File-based logging to `vim.fn.stdpath("data")/ticktick.log` |
| `picker.lua` | Optional Telescope integration |

### Setup

```lua
require("ticktick").setup({
  cli = "ticktick",         -- CLI binary name/path
  default_project = "Work", -- or nil to auto-detect from config.toml
  keymaps = true,           -- set panel keymaps
})
```

Commands: `:Ticktick` (open panel), `:TicktickSync` (sync from API).

If `default_project` is not set in `setup()`, the plugin fetches it from `ticktick config --json` on first panel open.

### Panel Design

The panel uses **nui.split** (right side, 35% width) with these buffer regions:

```
┌──────────────────────────────────┐
│ ☰ ProjectName (42)               │  ← Title line (TickTickTitle hl)
│──────────────────────────────────│  ← Separator (TickTickSep hl)
│ ○  Buy groceries  !!!  @04-06   │  ← Active task, high priority, due today
│ ○  Write report  !!  @04-10     │  ← Medium priority
│   └─ ○  Draft outline           │  ← Subtask (depth 1)
│       ☐  Introduction           │  ← Checklist item (unchecked)
│       ☑  Research               │  ← Checklist item (checked, dimmed)
│ ✓  Old task  !  @03-15  #done   │  ← Completed (dimmed + strikethrough)
│                                  │
│                                  │
│ ␣ toggle  e edit  n new ...      │  ← Floating hint bar (2 lines)
│ /filter  t tag  s sort ...       │
└──────────────────────────────────┘
```

**Title format** adapts to active filters:
- Normal: `☰ ProjectName (count)`
- With tag filter: `☰ ProjectName / #tagname (filtered/total)`
- With text filter + sort: `☰ ProjectName / "query" + ↕pri (filtered/total)`

### Line Format (`buf.lua`)

Each task renders as a single line:
```
{indent}{icon}  {title}{priority}{due}{tags}
```

| Element | Format | Example |
|---------|--------|---------|
| Icon (active) | `○` (U+25CB) | `○` |
| Icon (done) | `✓` (U+2713) | `✓` |
| Checklist (unchecked) | `☐` (U+2610) | `☐` |
| Checklist (checked) | `☑` (U+2611) | `☑` |
| Priority high | ` !!!` | ` !!!` |
| Priority medium | ` !!` | ` !!` |
| Priority low | ` !` | ` !` |
| Due date (this year) | ` @MM-DD` | ` @04-06` |
| Due date (other year) | ` @YYYY-MM-DD` | ` @2027-01-15` |
| Tags | ` #tag1 #tag2` | ` #work #urgent` |
| Subtask indent | `  └─ ` per depth | `  └─ ○  Sub` |
| Checklist indent | `    ` (plain) | `    ☐  Item` |

The 8-char task ID is **not displayed**. All cursor operations use a `_line_tasks` parallel array that maps each buffer row to its task/item object.

### Highlight Groups (`highlight.lua`)

| Group | Appearance | Applied to |
|-------|-----------|-----------|
| `TickTickIcon` | Blue, bold | `○` / `✓` icons |
| `TickTickCheckbox` | Green | `☐` / `☑` icons |
| `TickTickTitle` | Bold (links to `Title`) | Panel title line |
| `TickTickSep` | Dim (links to `Comment`) | Separator line |
| `TickTickDone` | Dim + strikethrough | Entire completed line |
| `TickTickOverdue` | Red (links to `DiagnosticError`) | `@date` when past |
| `TickTickToday` | Yellow (links to `DiagnosticWarn`) | `@date` when today |
| `TickTickPriorityHigh` | Red | `!!!` |
| `TickTickPriorityMed` | Yellow | `!!` |
| `TickTickPriorityLow` | Blue | `!` |
| `TickTickTag` | Links to `Identifier` | `#tagname` |
| `TickTickTree` | Dim | `└─` connectors |
| `TickTickHint` | Dim | Bottom hint bar |

All groups use `default = true` so user colorschemes can override them.

### Keymaps

All keymaps are buffer-local to the panel. `which-key.nvim` is disabled per-buffer (v2: `vim.b.which_key_disable`, v3: `wk.add({ hidden = true })`).

| Key | Action |
|-----|--------|
| `<CR>` | Show task details in floating window |
| `e` | Edit task (opens nui form) / rename checklist item |
| `<Space>` | Toggle completion (task or checklist item) |
| `n` | Create new task in current project |
| `a` | Add checklist item to task under cursor |
| `A` | Add subtask under task at cursor |
| `d` then `d` | Delete (two-stroke: first `d` shows popup, second `d` confirms) |
| `m` | Move task to different project (picker) |
| `o` | Open task in TickTick web UI |
| `r` | Refresh from cache |
| `s` | Sort picker (none / priority / due asc/desc / title / created) |
| `S` | Sync from API |
| `p` | Switch project (picker) |
| `/` | Open fuzzy filter bar at bottom |
| `t` | Tag filter picker |
| `q` | Close panel |

**Cursor context rules** for checklist items:
- `e`, `<Space>`, `d` → operate on the item itself
- `m`, `a`, `A` → operate on the parent task

### Filter System

**Text filter** (`/`): Opens a 1-line floating input at the bottom of the panel. Filters by title and tags using case-insensitive substring match. Updates live on each keystroke via `TextChangedI` autocmd. `<CR>`, `<Esc>`, `q` all keep the current filter text (clear by reopening and deleting text).

**Tag filter** (`t`): Opens `vim.ui.select` with all tags from current tasks. Shows count per tag. Selecting a tag filters to tasks containing that tag. "(clear tag filter)" option removes the filter.

**Sort** (`s`): Opens `vim.ui.select` with options: Default / Priority (high→low) / Due date (asc/desc) / Title (A→Z) / Created (newest first). Sort applies client-side via `table.sort()` on a shallow copy.

All three (text filter, tag filter, sort) compose: tag filter → text filter → sort.

### Edit Form (`form.lua`)

Built with nui.nvim Layout, Input, Popup, and Menu components. Falls back to `vim.ui.input` chain if nui.nvim is not installed.

```
┌─ Title ──────────────────────────────┐
│  Buy groceries                       │
├─ Priority ───────────────────────────┤
│  high  (press 'p' to change)         │
├─ Tags (comma-separated) ────────────┤
│  shopping, food                      │
├─ Start Date ───────┬─ Start Time ───┤
│  2026-04-06        │  09:00         │
├─ Due Date ─────────┴─ Due Time ─────┤
│  2026-04-07        │  17:00         │
├─ Description ────────────────────────┤
│  Get milk, eggs, and bread           │
│                                      │
├──────────────────────────────────────┤
│  <C-s> save  q cancel  <Tab> fields │
└──────────────────────────────────────┘
```

7 focusable fields: Title → Tags → Start Date → Start Time → Due Date → Due Time → Description. `<Tab>`/`<S-Tab>` cycles through them. `p` opens priority dropdown from any field.

**Date handling**: Start and due dates are split into date (`YYYY-MM-DD`) and time (`HH:MM`) fields. Empty date = clear. The form diffs against original values and only sends changed fields to the CLI, preventing accidental overwrites.

### Confirmation UX

Deletions use a two-step popup prompt:
1. First `d` keypress → centered floating popup: "Press d to delete, any other key to cancel"
2. Second `d` → another popup: "Delete 'task name'? y confirm any other key cancel"

Both use `vim.fn.getcharstr()` for instant single-keypress response (no Enter needed). A `vim.cmd("redraw")` is called before `getcharstr()` to ensure the popup is visible.

### Notification Integration

For users with **noice.nvim**, a route is lazily injected on first notification:
```lua
Router.add({
  filter = { event = "notify", find = "Ticktick:" },
  view   = "mini",
}, 1)
```

This routes TickTick success messages to the mini view (bottom-right, like LSP progress) instead of the default full-screen notification that obscures the UI. Errors still use the normal notification path.

### Async Communication (`jobs.lua`)

All CLI calls go through `jobs.run(args, callback)` which uses `vim.system()` (non-blocking). The callback receives `(ok: boolean, output: string)` and is always scheduled back to the main thread via `vim.schedule()`.

Refresh is debounced: if a refresh is already in-flight, new requests are queued and a single trailing refresh runs after completion.

---

## Data Flow Examples

### Opening the Panel

```
1. M.open()
2. If no default_project: jobs.run({"config", "--json"}, ...) → parse JSON → set config
3. Create nui.split (right, 35%)
4. Set buffer options, keymaps, show hints
5. M.refresh() → jobs.task_list({project=X, json=true}, ...) → CLI reads cache → JSON → parse → _tasks
6. _filtered_tasks() → buf.tasks_to_lines() → buf.set_lines() → highlight.apply()
```

### Editing a Task

```
1. User presses 'e' on a task line
2. _task_at_cursor() → looks up _line_tasks[row]
3. form.open_edit(task, callback)
4. User edits fields, presses <C-s>
5. Form diffs: only changed fields included
6. jobs.task_update(id, {title=..., due=...}, callback)
7. CLI: ticktick task update ID --title "..." --due "..."
8. CLI builds fields dict → client.update_task_fields(id, projectId, fields)
9. API: POST /task/{id} with surgical payload
10. CLI updates cache → prints success
11. Plugin: callback → M.refresh()
```

### Sync Flow

```
1. CLI: ticktick sync
2. Validate credentials
3. Open CacheSession (single SQLite connection)
4. Fetch projects → upsert to cache
5. ThreadPoolExecutor(5 workers): fetch each project's tasks concurrently
6. Upsert tasks → remove stale projects/tasks → mark_synced
7. Plugin: on sync completion → M.refresh()
```

---

## Dependencies

### Python (in `pyproject.toml`)
| Package | Purpose |
|---------|---------|
| `httpx` | HTTP client with connection pooling |
| `pydantic` | Data validation and serialization |
| `keyring` | OS keychain token storage |
| `typer` | CLI framework |
| `rich` | Terminal formatting |
| `toml` | Config file parsing |
| `dateparser` | Natural language date parsing |

### Neovim (optional)
| Plugin | Purpose |
|--------|---------|
| `nui.nvim` | Split panel, edit form, popup menus |
| `noice.nvim` | Mini-view notification routing (optional) |
| `which-key.nvim` | Disabled per-buffer to avoid conflicts (optional) |

---

## File Summary

```
ticktick/
  __init__.py
  models.py       # Task, Project, ChecklistItem, Priority, TaskStatus
  auth.py         # OAuth2 flow, keyring storage, token refresh
  client.py       # TickTickClient — all API calls with retry
  cache.py        # SQLite cache with WAL, CacheSession for batch ops
  config.py       # TOML config, mode/URL resolution, credentials

cli/
  __init__.py
  main.py         # Typer app: sync, config commands
  utils.py        # make_client() helper
  commands/
    auth.py       # login, logout, status
    task.py       # Full task CRUD + checklist items + filter + completed
    project.py    # list, create, delete

lua/ticktick/
  init.lua        # Plugin entry: panel, keymaps, filter, sort, state
  buf.lua         # Task → buffer line rendering, icon constants
  form.lua        # nui.nvim edit form (7 fields, Tab cycling)
  highlight.lua   # Highlight groups, extmark application
  jobs.lua        # Async CLI subprocess wrappers
  log.lua         # File-based debug logging
  picker.lua      # Optional Telescope integration

tests/
  test_auth.py
  test_client.py
  test_cache.py
  test_task_cli.py
```
