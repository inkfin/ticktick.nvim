"""Tests for ticktick/cache.py — all operations use a temp DB file."""

from __future__ import annotations

import os
import time
from datetime import datetime, timezone
from pathlib import Path

import pytest

from ticktick import cache as _cache
from ticktick.models import Priority, Project, Task, TaskStatus


# ── Fixtures ──────────────────────────────────────────────────────────────────

@pytest.fixture(autouse=True)
def tmp_cache(tmp_path, monkeypatch):
    """Redirect cache to a throwaway directory for every test."""
    monkeypatch.setattr(_cache, "_CACHE_DIR", tmp_path)
    monkeypatch.setattr(_cache, "_DB_FILE", tmp_path / "db.sqlite")
    _cache.init()
    yield


def _project(id="p1", name="Inbox") -> Project:
    return Project(id=id, name=name, kind="TASK")


def _task(id="t1", title="Buy milk", project_id="p1", priority=Priority.NONE, due=None) -> Task:
    return Task(id=id, title=title, projectId=project_id, priority=priority, dueDate=due)


# ── Project tests ─────────────────────────────────────────────────────────────

def test_upsert_and_get_project():
    p = _project()
    _cache.upsert_project(p)
    projects = _cache.get_projects()
    assert len(projects) == 1
    assert projects[0].id == "p1"
    assert projects[0].name == "Inbox"


def test_upsert_projects_bulk():
    ps = [_project("p1", "Inbox"), _project("p2", "Work"), _project("p3", "Personal")]
    _cache.upsert_projects(ps)
    assert len(_cache.get_projects()) == 3


def test_upsert_project_updates_existing():
    _cache.upsert_project(_project("p1", "Inbox"))
    _cache.upsert_project(_project("p1", "Renamed"))
    projects = _cache.get_projects()
    assert len(projects) == 1
    assert projects[0].name == "Renamed"


def test_get_project_by_name():
    _cache.upsert_project(_project("p1", "Inbox"))
    found = _cache.get_project_by_name("inbox")   # case-insensitive
    assert found is not None
    assert found.id == "p1"


def test_get_project_by_name_missing():
    assert _cache.get_project_by_name("nonexistent") is None


def test_get_project_by_id():
    _cache.upsert_project(_project("p1", "Inbox"))
    found = _cache.get_project_by_id("p1")
    assert found is not None


def test_closed_projects_excluded_by_default():
    p = Project(id="p1", name="Archive", closed=True, kind="TASK")
    _cache.upsert_project(p)
    assert len(_cache.get_projects()) == 0
    assert len(_cache.get_projects(include_closed=True)) == 1


# ── Task tests ────────────────────────────────────────────────────────────────

def test_upsert_and_get_task():
    _cache.upsert_task(_task())
    tasks = _cache.get_tasks()
    assert len(tasks) == 1
    assert tasks[0].title == "Buy milk"


def test_upsert_tasks_bulk():
    tasks = [_task("t1", "Task A"), _task("t2", "Task B"), _task("t3", "Task C")]
    _cache.upsert_tasks(tasks)
    assert len(_cache.get_tasks()) == 3


def test_upsert_task_updates_existing():
    _cache.upsert_task(_task("t1", "Original"))
    t = _task("t1", "Updated")
    _cache.upsert_task(t)
    tasks = _cache.get_tasks()
    assert len(tasks) == 1
    assert tasks[0].title == "Updated"


def test_completed_tasks_excluded_by_default():
    t = _task()
    t.status = TaskStatus.COMPLETED
    _cache.upsert_task(t)
    assert len(_cache.get_tasks()) == 0
    assert len(_cache.get_tasks(include_completed=True)) == 1


def test_get_tasks_filter_by_project():
    _cache.upsert_tasks([
        _task("t1", "Work task",     project_id="p_work"),
        _task("t2", "Personal task", project_id="p_personal"),
    ])
    work = _cache.get_tasks(project_id="p_work")
    assert len(work) == 1
    assert work[0].title == "Work task"


def test_delete_task():
    _cache.upsert_task(_task("t1"))
    _cache.delete_task("t1")
    assert len(_cache.get_tasks()) == 0


# ── Short ID resolution ───────────────────────────────────────────────────────

def test_resolve_short_id():
    _cache.upsert_task(_task("abcdef1234567890", "Long ID task"))
    full = _cache.resolve_short_id("abcdef12")
    assert full == "abcdef1234567890"


def test_resolve_short_id_not_found():
    assert _cache.resolve_short_id("xxxxxxxx") is None


def test_resolve_short_id_ambiguous():
    _cache.upsert_tasks([
        _task("abcdef1111111111", "Task A"),
        _task("abcdef2222222222", "Task B"),
    ])
    # Both start with "abcdef" — should return None (ambiguous)
    assert _cache.resolve_short_id("abcdef") is None


# ── Sync log ──────────────────────────────────────────────────────────────────

def test_last_synced_none_before_sync():
    assert _cache.last_synced() is None


def test_mark_and_check_synced():
    before = time.time()
    _cache.mark_synced("global")
    after = time.time()
    ts = _cache.last_synced("global")
    assert ts is not None
    assert before <= ts <= after


def test_mark_synced_updates():
    _cache.mark_synced("global")
    first = _cache.last_synced("global")
    time.sleep(0.01)
    _cache.mark_synced("global")
    second = _cache.last_synced("global")
    assert second >= first


# ── Clear ────────────────────────────────────────────────────────────────────

def test_clear_wipes_all_data():
    _cache.upsert_project(_project())
    _cache.upsert_task(_task())
    _cache.mark_synced()
    _cache.clear()
    assert _cache.get_projects() == []
    assert _cache.get_tasks() == []
    assert _cache.last_synced() is None
