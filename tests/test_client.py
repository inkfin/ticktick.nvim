"""Tests for TickTickClient — all HTTP mocked via respx."""

from __future__ import annotations

import json
import time
from unittest.mock import patch

import pytest
import respx
from httpx import Response

from ticktick.client import TickTickClient, TickTickAPIError
from ticktick.models import Project, Task


FAKE_TOKEN = "test_token_abc"
BASE = "https://api.ticktick.com/open/v1"


@pytest.fixture
def client(monkeypatch):
    # Patch where it's *used* (ticktick.client), not where it's defined
    monkeypatch.setattr("ticktick.client.get_valid_token", lambda cid, csec: FAKE_TOKEN)
    return TickTickClient("fake_id", "fake_secret")


@respx.mock
def test_get_projects(client):
    respx.get(f"{BASE}/project").mock(
        return_value=Response(
            200,
            json=[
                {"id": "p1", "name": "Inbox", "kind": "TASK", "closed": False, "sortOrder": 0}
            ],
        )
    )
    projects = client.get_projects()
    assert len(projects) == 1
    assert isinstance(projects[0], Project)
    assert projects[0].name == "Inbox"


@respx.mock
def test_get_project_with_tasks(client):
    respx.get(f"{BASE}/project/p1/data").mock(
        return_value=Response(
            200,
            json={
                "project": {"id": "p1", "name": "Inbox", "kind": "TASK", "closed": False, "sortOrder": 0},
                "tasks": [
                    {"id": "t1", "projectId": "p1", "title": "Buy milk", "status": 0, "priority": 0, "tags": []}
                ],
            },
        )
    )
    project, tasks = client.get_project_with_tasks("p1")
    assert project.id == "p1"
    assert len(tasks) == 1
    assert tasks[0].title == "Buy milk"


@respx.mock
def test_api_error_raises(client):
    respx.get(f"{BASE}/project").mock(return_value=Response(500, text="Internal Server Error"))
    with pytest.raises(TickTickAPIError) as exc_info:
        client.get_projects()
    assert "500" in str(exc_info.value)


@respx.mock
def test_complete_task(client):
    respx.post(f"{BASE}/project/p1/task/t1/complete").mock(return_value=Response(200))
    client.complete_task("p1", "t1")  # should not raise
