# ROADMAP — ticktick.nvim

> **Vision**: A fully offline-capable, keyboard-driven TickTick workflow in Neovim,
> powered by a reusable Python library and a Unix-friendly CLI.

---

## Phase 0 — Foundation ✅
**Goal**: Skeleton compiles, auth works end-to-end, one real API call succeeds.

- [x] Repo structure (`pyproject.toml`, `ticktick/`, `cli/`, `lua/`, `tests/`)
- [x] `ticktick/auth.py` — OAuth2 login flow (local HTTP callback server)
- [x] `ticktick/client.py` — base `httpx` client with token injection + refresh
- [x] `ticktick/models.py` — `Task`, `Project`, `ChecklistItem` (Pydantic v2)
- [x] `ticktick auth login` — open browser, capture code, exchange for token, store in keychain
- [x] `ticktick auth status` — print token expiry
- [x] `ticktick project list` — first real live endpoint call
- [x] Basic `pytest` suite with `respx` HTTP mocks
- [x] Dual-mode support: `ticktick` / `dida365` via `config.toml` or `TICKTICK_MODE` env var

**Exit criteria**: `ticktick auth login && ticktick project list` works on a real account.

---

## Locked Decisions (from Phase 0 → Phase 1 transition)

| Decision | Choice | Rationale |
|----------|--------|-----------|
| CLI name | `ticktick` | No conflict with other tools |
| Cache backend | SQLite (stdlib `sqlite3`) | Queryable, fast, no extra dep |
| Nvim buffer format | `[ID8] [ ] title  ↑priority  @due` | ID prefix enables actions |
| Telescope | Optional (fallback: `vim.ui.select`) | Wider audience |

---

## Phase 1 — Task CRUD CLI ✅
**Goal**: Full task management from the terminal.

- [x] `ticktick/cache.py` — SQLite cache (upsert, query, sync_log, short-ID resolver)
- [x] `ticktick task list` — table output with Rich, filter by `--project`, `--priority`, `--due`
- [x] `ticktick task add` — with due date parsing (natural language via `dateparser`)
- [x] `ticktick task done <id>` — complete via 8-char short ID
- [x] `ticktick task show <id>` — pretty-printed detail view
- [x] `ticktick task edit <id>` — opens `$EDITOR` with front-matter
- [x] `ticktick task delete <id>` — with `--yes` flag
- [x] `ticktick sync` — pull all projects + tasks into SQLite cache
- [x] Token auto-refresh on 401 (handled in `get_valid_token`)

**Exit criteria**: Full task lifecycle without touching the TickTick web app.

---

## Phase 2 — Neovim Plugin (MVP) ✅
**Goal**: Minimal but usable Neovim integration.

- [x] `lua/ticktick/init.lua` — plugin setup, user config, lazy-loading
- [x] `lua/ticktick/jobs.lua` — `vim.system()` wrapper to call `ticktick` CLI async
- [x] `:TickTickInbox` — open a scratch buffer listing Inbox tasks (read from cache)
- [x] `:TickTickAdd` — `vim.ui.input` prompt → `ticktick task add`
- [x] `:TickTickDone` — complete task on current line (parse task ID from buffer)
- [x] Buffer syntax: `[id8]  [ ] title  !priority  @due` (short-ID prefix format)
- [x] Keymaps: `<CR>` to complete, `a` to add, `dd` to delete, `r` to refresh, `q` to close
- [x] `lua/ticktick/buf.lua` — buffer rendering + line parser

**Exit criteria**: Add and complete tasks without leaving Neovim. ✓

---

## Phase 3 — Rich Neovim UI ← current
**Goal**: First-class picker and editing experience.

- [ ] Telescope extension `telescope-ticktick.nvim` (optional dep)
  - Picker: search across all tasks
  - Filter by project / tag / priority
  - Actions: complete, edit, open in browser
- [ ] `lua/ticktick/ui.lua` — fallback `vim.ui.select` picker (no Telescope required)
- [ ] `:TickTickProject` — switch active project context
- [ ] Inline checklist items (subtasks) rendered in buffer
- [ ] Due date highlights (overdue = red, today = yellow)
- [ ] Status line component (`require("ticktick").statusline()`)

**Exit criteria**: Power user can manage all tasks via Neovim with no friction.

---

## Phase 4 — Advanced Features
**Goal**: Feature parity with the TickTick mobile app for power users.

- [ ] **Two-way sync daemon** — background Python process, notify Neovim on changes
- [ ] **Offline-first write queue** — queue mutations when offline, flush on reconnect
- [ ] **Tags/Labels** CRUD
- [ ] **Recurring tasks** display and creation
- [ ] **Subtasks** (checklist items) full support in Neovim buffer
- [ ] **Priority sorting** and custom sort orders
- [ ] **Natural language input** (`tt task add "call doctor next tuesday at 3pm !high"`)
- [ ] **`tt` shell completions** (fish, zsh, bash via Typer)
- [ ] **`:TickTickCapture`** — floating window for quick capture from anywhere in nvim

---

## Phase 5 — Polish & Distribution
**Goal**: Easy installation for other users.

- [ ] Publish `ticktick` Python lib to PyPI
- [ ] Publish `ticktick.nvim` to GitHub + submit to `lazy.nvim` / `vim-plug` registries
- [ ] `lazy.nvim` spec with auto-install of Python CLI via `pip`
- [ ] Health check (`:checkhealth ticktick`) — verify CLI, auth, cache
- [ ] Documentation site (mini.doc or panvimdoc)
- [ ] CI: GitHub Actions (pytest + luacheck + stylua)

---

## Open Questions

Before writing Phase 0 code, the following decisions need to be made:

### 🔐 Authentication
1. **Do you have TickTick developer credentials?**
   You need `client_id` + `client_secret` from https://developer.ticktick.com/manage.
   The OAuth flow cannot be tested without them.

2. **Preferred token storage backend?**
   - `keyring` (OS keychain — secure, no plaintext) ← recommended
   - `~/.config/ticktick/tokens.json` (simple, portable but less secure)
   - Let user choose at login time

### 🌐 API Access
3. **Which API base URL?**
   - `https://api.ticktick.com/open/v1` (international)
   - `https://api.dida365.com/open/v1` (China mainland)
   - Should the library auto-detect or let user configure?

4. **Unofficial endpoints?**
   The Open API is limited. Some features (tags, habits, filters) require
   undocumented endpoints reverse-engineered from the web app.
   - Stick 100% to official endpoints (safer, may break less)?
   - Include unofficial endpoints behind a `use_unofficial_api=True` flag?

### 🗄️ Local Cache
5. **Cache strategy?**
   - SQLite (queryable, good for Telescope fuzzy search) ← recommended
   - JSON files (simpler, no dependency)
   - No cache at all for v1 (always live)?

6. **Cache invalidation?**
   - TTL-based (e.g., 5-minute stale window)?
   - Manual `tt sync` only?
   - Webhook / polling daemon?

### 🖥️ CLI Design
7. **CLI name?**
   - `tt` (short, memorable, possible conflict with `tt` the terminal emulator)
   - `tick` (clear, no known conflict)
   - `ticktick` (verbose but unambiguous)

8. **Output format?**
   - Rich-formatted tables by default with `--json` flag for machine use?
   - Plain text by default (more Unix-friendly) with `--rich` flag?

### 🔌 Neovim Integration
9. **How should the Neovim plugin call the CLI?**
   - Pure `vim.system()` calls (simple, no extra deps)
   - Persistent Python daemon via `stdio` RPC (faster, more complex)
   - `pynvim` remote plugin (full Python in nvim, heavier setup)

10. **Telescope as hard dependency or optional?**
    - Optional (fallback to `vim.ui.select`) ← recommended
    - Required (simplifies code, limits audience)

11. **Buffer format for task lists?**
    - Markdown checkboxes `- [ ] task title` (familiar, parseable)
    - Custom `[ID] [ ] task` format (unambiguous ID for actions)
    - Org-mode style `TODO task` (for org users)

### 📦 Python Packaging
12. **Single package or two separate packages?**
    - `ticktick` (lib) + `ticktick-cli` (CLI) separate on PyPI
    - `ticktick` on PyPI with `[cli]` extras that pulls in Typer/Rich

---

## Milestone Summary

| Milestone | Deliverable | Est. Effort |
|-----------|-------------|-------------|
| Phase 0 | Auth + first API call | 1–2 days |
| Phase 1 | Full CLI task manager | 3–5 days |
| Phase 2 | Working nvim MVP | 2–3 days |
| Phase 3 | Rich nvim UI | 3–4 days |
| Phase 4 | Advanced features | 1–2 weeks |
| Phase 5 | Distribution | 2–3 days |
