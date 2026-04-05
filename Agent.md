# Agent.md — ticktick.nvim Project Context

## Project Overview

A three-layer project:

1. **`ticktick` Python library** — thin, typed wrapper around the TickTick Open API (OAuth2)
2. **`tt` CLI** — terminal interface built on top of the library using Typer
3. **`ticktick.nvim` Lua plugin** — Neovim plugin that calls the CLI (or uses a persistent Python daemon via RPC)

The end goal is a first-class Neovim todo workflow powered by TickTick as the backend.

---

## Repository Layout

```
ticktick.nvim/
├── Agent.md              ← this file
├── ROADMAP.md
├── pyproject.toml        ← Python lib + CLI packaged together
├── ticktick/             ← Python library (importable)
│   ├── __init__.py
│   ├── auth.py           ← OAuth2 + token storage
│   ├── client.py         ← HTTP client (httpx, async-capable)
│   ├── models.py         ← Pydantic models: Task, Project, Tag
│   └── api/
│       ├── tasks.py
│       ├── projects.py
│       └── tags.py
├── cli/                  ← Typer CLI (`tt` command)
│   ├── __init__.py
│   ├── main.py
│   └── formatters.py     ← Rich-based terminal output
├── lua/
│   └── ticktick/
│       ├── init.lua      ← Neovim plugin entry point
│       ├── ui.lua        ← Telescope / vim.ui pickers
│       ├── jobs.lua      ← async CLI job runner
│       └── config.lua
├── tests/
│   ├── test_auth.py
│   ├── test_tasks.py
│   └── test_cli.py
└── docs/
```

---

## Tech Stack

| Layer | Technology | Reason |
|-------|-----------|--------|
| Python lib | `httpx` (sync + async), `pydantic v2` | typed models, async-ready |
| CLI | `typer` + `rich` | beautiful output, auto-complete |
| Auth storage | `keyring` (OS keychain) | secure token storage |
| Config | `~/.config/ticktick/config.toml` | XDG-compliant |
| Neovim plugin | Lua + `vim.system()` / `plenary.job` | no Python runtime required in nvim |
| Tests | `pytest` + `respx` (mock httpx) | fast, no live API needed |

---

## TickTick / Dida365 API Basics

The library supports both backends via a single `mode` setting. All three
differing URLs live in `ticktick/config.py::_URLS` — nowhere else.

| Setting | TickTick (international) | Dida365 (China mainland) |
|---------|--------------------------|--------------------------|
| Base URL | `https://api.ticktick.com/open/v1` | `https://api.dida365.com/open/v1` |
| Authorize URL | `https://ticktick.com/oauth/authorize` | `https://dida365.com/oauth/authorize` |
| Token URL | `https://ticktick.com/oauth/token` | `https://dida365.com/oauth/token` |

**Switch mode** in `~/.config/ticktick/config.toml`:
```toml
[api]
mode = "dida365"   # or "ticktick" (default)
```
Or via env var: `TICKTICK_MODE=dida365`

| Method | Path | Description |
|--------|------|-------------|
| GET | `/project` | List all projects |
| GET | `/project/{projectId}/data` | Get project with tasks |
| GET | `/task/{taskId}` | Get single task |
| POST | `/task` | Create task |
| POST | `/task/{taskId}` | Update task |
| POST | `/project/{projectId}/task/{taskId}/complete` | Complete task |
| DELETE | `/task/{taskId}` | Delete task |

- **Rate limits**: not publicly documented; treat as ~100 req/min per token
- Access tokens expire; store refresh token in keychain

---

## Data Models (Minimal)

### Task
```python
class Task(BaseModel):
    id: str
    projectId: str
    title: str
    content: str | None = None
    priority: int = 0          # 0=none, 1=low, 3=medium, 5=high
    status: int = 0            # 0=active, 2=completed
    dueDate: datetime | None = None
    tags: list[str] = []
    items: list[ChecklistItem] = []  # subtasks
```

### Project
```python
class Project(BaseModel):
    id: str
    name: str
    color: str | None = None
    closed: bool = False
    kind: str  # "TASK" | "NOTE"
```

---

## CLI Commands (Target)

```
tt auth login          # OAuth2 browser flow → store token
tt auth status         # show token validity

tt task list           # list tasks (inbox by default)
tt task list --project <name>
tt task add "Buy milk" --due tomorrow --priority high
tt task done <id>
tt task edit <id>      # open $EDITOR
tt task show <id>

tt project list
tt project switch <name>

tt sync                # force pull from API
```

---

## Neovim Plugin Commands (Target)

```
:TickTick             → floating picker (Telescope) of all tasks
:TickTickInbox        → show Inbox tasks in a split buffer
:TickTickAdd          → create task from current line / visual selection
:TickTickDone         → complete task under cursor
:TickTickProject      → switch active project
```

Buffer format (markdown-like):
```
[ ] Buy milk  (due: tomorrow, !high)
[x] Write tests
[ ] Review PR #42
```

---

## Development Phases

See `ROADMAP.md` for the full phased plan.

---

## Key Decisions to Confirm Before Coding

See the **Open Questions** section at the bottom of `ROADMAP.md`.

---

## Coding Conventions

- Python: `ruff` for linting/formatting, type hints everywhere, no bare `except`
- Async: keep library methods `async`; CLI wraps with `asyncio.run()`
- Errors: raise typed exceptions (`TickTickAuthError`, `TickTickAPIError`)
- Lua: follow [nvim-lua-guide](https://github.com/nanotee/nvim-lua-guide) conventions
- Commits: conventional commits (`feat:`, `fix:`, `chore:`)
- Tests: mock all HTTP; no live API calls in CI
