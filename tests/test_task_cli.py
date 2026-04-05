"""Tests for ticktick task CLI commands — all HTTP and cache are mocked."""

from __future__ import annotations

import json
from unittest.mock import MagicMock, patch

import pytest
from typer.testing import CliRunner

from cli.main import app
from ticktick.models import Priority, Project, Task, TaskStatus

runner = CliRunner()

# ── Shared fixtures ───────────────────────────────────────────────────────────

FAKE_PROJECT = Project(id="proj123456789abc", name="Inbox", kind="TASK")
FAKE_TASK = Task(
    id="task123456789abc",
    projectId="proj123456789abc",
    title="Buy milk",
    priority=Priority.HIGH,
)


@pytest.fixture(autouse=True)
def mock_cache(tmp_path, monkeypatch):
    """Each test gets a fresh in-memory-like cache in a temp dir."""
    from ticktick import cache as _cache
    monkeypatch.setattr(_cache, "_CACHE_DIR", tmp_path)
    monkeypatch.setattr(_cache, "_DB_FILE", tmp_path / "db.sqlite")
    # Prevent real config.toml from leaking a default_project into tests
    monkeypatch.setattr("cli.commands.task.get_default_project", lambda: None)
    _cache.init()
    _cache.upsert_project(FAKE_PROJECT)
    _cache.upsert_task(FAKE_TASK)
    yield _cache


def _mock_client():
    """Return a MagicMock that works as a context manager."""
    mock = MagicMock()
    mock.__enter__ = MagicMock(return_value=mock)
    mock.__exit__ = MagicMock(return_value=False)
    return mock


# ── ticktick task list ────────────────────────────────────────────────────────

def test_task_list_reads_from_cache(mock_cache):
    result = runner.invoke(app, ["task", "list"])
    assert result.exit_code == 0
    assert "Buy milk" in result.output


def test_task_list_filter_by_project(mock_cache):
    result = runner.invoke(app, ["task", "list", "--project", "Inbox"])
    assert result.exit_code == 0
    assert "Buy milk" in result.output


def test_task_list_unknown_project(mock_cache):
    result = runner.invoke(app, ["task", "list", "--project", "Nonexistent"])
    assert result.exit_code == 1
    assert "not in cache" in result.output


def test_task_list_filter_priority(mock_cache):
    result = runner.invoke(app, ["task", "list", "--priority", "high"])
    assert result.exit_code == 0
    assert "Buy milk" in result.output


def test_task_list_filter_priority_no_match(mock_cache):
    result = runner.invoke(app, ["task", "list", "--priority", "low"])
    assert result.exit_code == 0
    assert "Buy milk" not in result.output


# ── ticktick task show ────────────────────────────────────────────────────────

def test_task_show(mock_cache):
    result = runner.invoke(app, ["task", "show", "task1234"])
    assert result.exit_code == 0
    assert "Buy milk" in result.output
    assert "high" in result.output


def test_task_show_not_found(mock_cache):
    result = runner.invoke(app, ["task", "show", "xxxxxxxx"])
    assert result.exit_code == 1


# ── ticktick task add ─────────────────────────────────────────────────────────

def test_task_add(mock_cache):
    created = Task(id="new_task_id_12345", projectId="proj123456789abc", title="New task")
    mock = _mock_client()
    mock.create_task.return_value = created

    with patch("cli.utils.TickTickClient", return_value=mock), \
         patch("cli.utils.get_credentials", return_value=("id", "secret")):
        result = runner.invoke(app, ["task", "add", "New task", "--project", "Inbox"])

    assert result.exit_code == 0
    assert "Created" in result.output
    assert "New task" in result.output


def test_task_add_unknown_project(mock_cache):
    result = runner.invoke(app, ["task", "add", "New task", "--project", "DoesNotExist"])
    assert result.exit_code == 1
    assert "not in cache" in result.output


# ── ticktick task done ────────────────────────────────────────────────────────

def test_task_done(mock_cache):
    mock = _mock_client()
    mock.complete_task.return_value = None

    with patch("cli.utils.TickTickClient", return_value=mock), \
         patch("cli.utils.get_credentials", return_value=("id", "secret")):
        result = runner.invoke(app, ["task", "done", "task1234"])

    assert result.exit_code == 0
    assert "Completed" in result.output
    mock.complete_task.assert_called_once()


def test_task_done_not_found(mock_cache):
    result = runner.invoke(app, ["task", "done", "xxxxxxxx"])
    assert result.exit_code == 1


# ── ticktick task delete ──────────────────────────────────────────────────────

def test_task_delete_with_yes(mock_cache):
    mock = _mock_client()
    mock.delete_task.return_value = None

    with patch("cli.utils.TickTickClient", return_value=mock), \
         patch("cli.utils.get_credentials", return_value=("id", "secret")):
        result = runner.invoke(app, ["task", "delete", "task1234", "--yes"])

    assert result.exit_code == 0
    assert "Deleted" in result.output
    mock.delete_task.assert_called_once()


# ── ticktick sync ─────────────────────────────────────────────────────────────

def test_sync_command(mock_cache):
    mock = _mock_client()
    mock.get_projects.return_value = [FAKE_PROJECT]
    mock.get_project_with_tasks.return_value = (FAKE_PROJECT, [FAKE_TASK])

    with patch("cli.utils.TickTickClient", return_value=mock), \
         patch("cli.utils.get_credentials", return_value=("id", "secret")):
        result = runner.invoke(app, ["sync"])

    assert result.exit_code == 0
    assert "Sync complete" in result.output


def test_sync_quiet(mock_cache):
    mock = _mock_client()
    mock.get_projects.return_value = [FAKE_PROJECT]
    mock.get_project_with_tasks.return_value = (FAKE_PROJECT, [FAKE_TASK])

    with patch("cli.utils.TickTickClient", return_value=mock), \
         patch("cli.utils.get_credentials", return_value=("id", "secret")):
        result = runner.invoke(app, ["sync", "--quiet"])

    assert result.exit_code == 0
    assert result.output.strip() == ""
