"""Local SQLite cache for projects and tasks.

File: ~/.cache/ticktick/db.sqlite  (XDG_CACHE_HOME aware)

Design:
- stdlib sqlite3 only — no extra dependency
- projects and tasks stored as JSON blobs + key columns for fast filtering
- last_sync timestamp per "scope" (e.g. per project or global)
- all public methods are synchronous (CLI is sync; nvim calls via shell)
- CacheSession context manager keeps one connection open for batch operations
"""

from __future__ import annotations

import json
import os
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Generator

from ticktick.models import Project, Task

# ── Paths ─────────────────────────────────────────────────────────────────────

_CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "ticktick"
_DB_FILE = _CACHE_DIR / "db.sqlite"

# ── Schema ────────────────────────────────────────────────────────────────────

_SCHEMA = """
CREATE TABLE IF NOT EXISTS projects (
    id          TEXT PRIMARY KEY,
    name        TEXT NOT NULL,
    closed      INTEGER NOT NULL DEFAULT 0,
    kind        TEXT NOT NULL DEFAULT 'TASK',
    data        TEXT NOT NULL          -- full JSON blob
);

CREATE TABLE IF NOT EXISTS tasks (
    id          TEXT PRIMARY KEY,
    project_id  TEXT NOT NULL,
    title       TEXT NOT NULL,
    status      INTEGER NOT NULL DEFAULT 0,   -- 0=active, 2=completed
    priority    INTEGER NOT NULL DEFAULT 0,
    due_date    TEXT,                          -- ISO datetime string or NULL
    data        TEXT NOT NULL                 -- full JSON blob
);

CREATE INDEX IF NOT EXISTS idx_tasks_project ON tasks(project_id);
CREATE INDEX IF NOT EXISTS idx_tasks_status  ON tasks(status);

CREATE TABLE IF NOT EXISTS sync_log (
    scope       TEXT PRIMARY KEY,  -- 'global' or project_id
    synced_at   REAL NOT NULL      -- unix timestamp
);
"""

# ── Connection helper ─────────────────────────────────────────────────────────


@contextmanager
def _connect() -> Generator[sqlite3.Connection, None, None]:
    _CACHE_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(_DB_FILE)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA journal_mode=WAL")
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


# ── CacheSession — holds one connection open for batch operations ─────────────


class CacheSession:
    """Context manager that keeps a single SQLite connection open.

    Use for bulk operations (sync) to avoid per-call connection overhead.

    Usage::

        with CacheSession() as session:
            session.upsert_projects(projects)
            session.upsert_tasks(tasks)
            session.remove_stale_projects(known_ids)
            session.remove_stale_tasks(known_ids)
            session.mark_synced()
    """

    def __init__(self) -> None:
        self._conn: sqlite3.Connection | None = None

    def __enter__(self) -> "CacheSession":
        _CACHE_DIR.mkdir(parents=True, exist_ok=True)
        self._conn = sqlite3.connect(_DB_FILE)
        self._conn.row_factory = sqlite3.Row
        self._conn.execute("PRAGMA journal_mode=WAL")
        self._conn.executescript(_SCHEMA)
        return self

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        if self._conn:
            if exc_type is None:
                self._conn.commit()
            else:
                self._conn.rollback()
            self._conn.close()
            self._conn = None

    @property
    def conn(self) -> sqlite3.Connection:
        assert self._conn is not None, "CacheSession not entered"
        return self._conn

    def upsert_projects(self, projects: list[Project]) -> None:
        self.conn.executemany(
            """
            INSERT INTO projects (id, name, closed, kind, data)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name   = excluded.name,
                closed = excluded.closed,
                kind   = excluded.kind,
                data   = excluded.data
            """,
            [
                (p.id, p.name, int(p.closed), p.kind, p.model_dump_json())
                for p in projects
            ],
        )

    def upsert_tasks(self, tasks: list[Task]) -> None:
        self.conn.executemany(
            """
            INSERT INTO tasks (id, project_id, title, status, priority, due_date, data)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                project_id = excluded.project_id,
                title      = excluded.title,
                status     = excluded.status,
                priority   = excluded.priority,
                due_date   = excluded.due_date,
                data       = excluded.data
            """,
            [
                (
                    t.id,
                    t.projectId,
                    t.title,
                    int(t.status),
                    int(t.priority),
                    t.dueDate.isoformat() if t.dueDate else None,
                    t.model_dump_json(),
                )
                for t in tasks
            ],
        )

    def remove_stale_projects(self, known_ids: set[str]) -> int:
        """Delete cached projects not in *known_ids*. Returns count deleted."""
        if not known_ids:
            return 0
        placeholders = ",".join("?" for _ in known_ids)
        cursor = self.conn.execute(
            f"DELETE FROM projects WHERE id NOT IN ({placeholders})",
            list(known_ids),
        )
        return cursor.rowcount

    def remove_stale_tasks(self, known_ids: set[str]) -> int:
        """Delete cached tasks not in *known_ids*. Returns count deleted."""
        if not known_ids:
            return 0
        placeholders = ",".join("?" for _ in known_ids)
        cursor = self.conn.execute(
            f"DELETE FROM tasks WHERE id NOT IN ({placeholders})",
            list(known_ids),
        )
        return cursor.rowcount

    def mark_synced(self, scope: str = "global") -> None:
        self.conn.execute(
            """
            INSERT INTO sync_log (scope, synced_at) VALUES (?, ?)
            ON CONFLICT(scope) DO UPDATE SET synced_at = excluded.synced_at
            """,
            (scope, time.time()),
        )


# ── Init ──────────────────────────────────────────────────────────────────────


def init() -> None:
    """Create tables if they don't exist yet. Safe to call repeatedly."""
    with _connect() as conn:
        conn.executescript(_SCHEMA)


# ── Projects ──────────────────────────────────────────────────────────────────


def upsert_project(project: Project) -> None:
    with _connect() as conn:
        conn.execute(
            """
            INSERT INTO projects (id, name, closed, kind, data)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name   = excluded.name,
                closed = excluded.closed,
                kind   = excluded.kind,
                data   = excluded.data
            """,
            (
                project.id,
                project.name,
                int(project.closed),
                project.kind,
                project.model_dump_json(),
            ),
        )


def upsert_projects(projects: list[Project]) -> None:
    with _connect() as conn:
        conn.executemany(
            """
            INSERT INTO projects (id, name, closed, kind, data)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                name   = excluded.name,
                closed = excluded.closed,
                kind   = excluded.kind,
                data   = excluded.data
            """,
            [
                (p.id, p.name, int(p.closed), p.kind, p.model_dump_json())
                for p in projects
            ],
        )


def get_projects(include_closed: bool = False) -> list[Project]:
    init()
    with _connect() as conn:
        if include_closed:
            rows = conn.execute("SELECT data FROM projects ORDER BY name").fetchall()
        else:
            rows = conn.execute(
                "SELECT data FROM projects WHERE closed = 0 ORDER BY name"
            ).fetchall()
    return [Project(**json.loads(r["data"])) for r in rows]


def get_project_by_name(name: str) -> Project | None:
    init()
    with _connect() as conn:
        row = conn.execute(
            "SELECT data FROM projects WHERE lower(name) = lower(?)", (name,)
        ).fetchone()
    return Project(**json.loads(row["data"])) if row else None


def get_project_by_id(project_id: str) -> Project | None:
    init()
    with _connect() as conn:
        row = conn.execute(
            "SELECT data FROM projects WHERE id = ?", (project_id,)
        ).fetchone()
    return Project(**json.loads(row["data"])) if row else None


def delete_project(project_id: str) -> None:
    """Remove a project and all its tasks from the cache."""
    with _connect() as conn:
        conn.execute("DELETE FROM tasks WHERE project_id = ?", (project_id,))
        conn.execute("DELETE FROM projects WHERE id = ?", (project_id,))


# ── Tasks ─────────────────────────────────────────────────────────────────────


def upsert_task(task: Task) -> None:
    with _connect() as conn:
        conn.execute(
            """
            INSERT INTO tasks (id, project_id, title, status, priority, due_date, data)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                project_id = excluded.project_id,
                title      = excluded.title,
                status     = excluded.status,
                priority   = excluded.priority,
                due_date   = excluded.due_date,
                data       = excluded.data
            """,
            (
                task.id,
                task.projectId,
                task.title,
                int(task.status),
                int(task.priority),
                task.dueDate.isoformat() if task.dueDate else None,
                task.model_dump_json(),
            ),
        )


def upsert_tasks(tasks: list[Task]) -> None:
    with _connect() as conn:
        conn.executemany(
            """
            INSERT INTO tasks (id, project_id, title, status, priority, due_date, data)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                project_id = excluded.project_id,
                title      = excluded.title,
                status     = excluded.status,
                priority   = excluded.priority,
                due_date   = excluded.due_date,
                data       = excluded.data
            """,
            [
                (
                    t.id,
                    t.projectId,
                    t.title,
                    int(t.status),
                    int(t.priority),
                    t.dueDate.isoformat() if t.dueDate else None,
                    t.model_dump_json(),
                )
                for t in tasks
            ],
        )


def get_tasks(
    project_id: str | None = None,
    include_completed: bool = False,
) -> list[Task]:
    init()
    clauses: list[str] = []
    params: list = []

    if project_id:
        clauses.append("project_id = ?")
        params.append(project_id)
    if not include_completed:
        clauses.append("status = 0")

    where = ("WHERE " + " AND ".join(clauses)) if clauses else ""
    sql = f"SELECT data FROM tasks {where} ORDER BY priority DESC, due_date ASC NULLS LAST"

    with _connect() as conn:
        rows = conn.execute(sql, params).fetchall()
    return [Task(**json.loads(r["data"])) for r in rows]


def resolve_short_id(short_id: str) -> str | None:
    """Expand an 8-char prefix to the full task ID. Returns None if not found or ambiguous."""
    init()
    with _connect() as conn:
        rows = conn.execute(
            "SELECT id FROM tasks WHERE id LIKE ?", (short_id + "%",)
        ).fetchall()
    if len(rows) == 1:
        return rows[0]["id"]
    return None


def delete_task(task_id: str) -> None:
    with _connect() as conn:
        conn.execute("DELETE FROM tasks WHERE id = ?", (task_id,))


def remove_stale_projects(known_ids: set[str]) -> int:
    """Delete cached projects whose IDs are not in *known_ids*. Returns count deleted."""
    if not known_ids:
        return 0
    with _connect() as conn:
        placeholders = ",".join("?" for _ in known_ids)
        cursor = conn.execute(
            f"DELETE FROM projects WHERE id NOT IN ({placeholders})",
            list(known_ids),
        )
        return cursor.rowcount


def remove_stale_tasks(known_ids: set[str]) -> int:
    """Delete cached tasks whose IDs are not in *known_ids*. Returns count deleted."""
    if not known_ids:
        return 0
    with _connect() as conn:
        placeholders = ",".join("?" for _ in known_ids)
        cursor = conn.execute(
            f"DELETE FROM tasks WHERE id NOT IN ({placeholders})",
            list(known_ids),
        )
        return cursor.rowcount


# ── Sync log ──────────────────────────────────────────────────────────────────


def mark_synced(scope: str = "global") -> None:
    with _connect() as conn:
        conn.execute(
            """
            INSERT INTO sync_log (scope, synced_at) VALUES (?, ?)
            ON CONFLICT(scope) DO UPDATE SET synced_at = excluded.synced_at
            """,
            (scope, time.time()),
        )


def last_synced(scope: str = "global") -> float | None:
    """Return unix timestamp of last sync, or None if never synced."""
    init()
    with _connect() as conn:
        row = conn.execute(
            "SELECT synced_at FROM sync_log WHERE scope = ?", (scope,)
        ).fetchone()
    return row["synced_at"] if row else None


def clear() -> None:
    """Wipe all cached data (keeps schema)."""
    with _connect() as conn:
        conn.execute("DELETE FROM projects")
        conn.execute("DELETE FROM tasks")
        conn.execute("DELETE FROM sync_log")
