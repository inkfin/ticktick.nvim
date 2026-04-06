"""HTTP client for the TickTick / Dida365 Open API."""

from __future__ import annotations

import logging
import time
from datetime import datetime
from typing import Any

import httpx

from ticktick.auth import TickTickAuthError, get_valid_token
from ticktick.config import get_urls
from ticktick.models import Project, Task

logger = logging.getLogger(__name__)

# ── Retry configuration ──────────────────────────────────────────────────────

_MAX_RETRIES = 3
_RETRY_BACKOFF = 1.0  # seconds; doubles each retry
_RETRYABLE_STATUS = {500, 502, 503, 504, 429}


class TickTickAPIError(Exception):
    def __init__(self, status_code: int, message: str):
        super().__init__(f"[{status_code}] {message}")
        self.status_code = status_code


class TickTickClient:
    """Synchronous API client for TickTick or Dida365.

    The backend is selected by the active mode in config (default: ticktick).
    Override per-instance by passing base_url explicitly.

    Usage::

        client = TickTickClient(client_id="…", client_secret="…")
        projects = client.get_projects()
        _, tasks = client.get_project_with_tasks(projects[0].id)
    """

    def __init__(
        self,
        client_id: str,
        client_secret: str,
        base_url: str | None = None,
    ):
        self._client_id = client_id
        self._client_secret = client_secret
        # Fall back to mode-derived URL if not explicitly overridden
        resolved_url = (base_url or get_urls()["base_url"]).rstrip("/")
        self._http = httpx.Client(base_url=resolved_url, timeout=15.0)

    # ── Internal helpers ───────────────────────────────────────────────────────

    def _auth_headers(self) -> dict[str, str]:
        token = get_valid_token(self._client_id, self._client_secret)
        return {"Authorization": f"Bearer {token}"}

    def _request(self, method: str, path: str, **kwargs: Any) -> Any:
        headers = self._auth_headers()

        last_exc: Exception | None = None
        for attempt in range(_MAX_RETRIES):
            try:
                resp = self._http.request(method, path, headers=headers, **kwargs)
            except (httpx.TimeoutException, httpx.ConnectError) as e:
                last_exc = e
                wait = _RETRY_BACKOFF * (2**attempt)
                logger.warning(
                    "Request %s %s failed (attempt %d/%d): %s — retrying in %.1fs",
                    method, path, attempt + 1, _MAX_RETRIES, e, wait,
                )
                time.sleep(wait)
                continue

            if resp.status_code == 401:
                raise TickTickAuthError("Token rejected. Run `ticktick auth login` again.")

            if resp.status_code in _RETRYABLE_STATUS:
                wait = _RETRY_BACKOFF * (2**attempt)
                # Respect Retry-After header if present (429)
                if resp.status_code == 429:
                    retry_after = resp.headers.get("Retry-After")
                    if retry_after and retry_after.isdigit():
                        wait = max(wait, int(retry_after))
                logger.warning(
                    "Request %s %s returned %d (attempt %d/%d) — retrying in %.1fs",
                    method, path, resp.status_code, attempt + 1, _MAX_RETRIES, wait,
                )
                time.sleep(wait)
                continue

            if not resp.is_success:
                raise TickTickAPIError(resp.status_code, resp.text)

            if resp.content:
                return resp.json()
            return None

        # All retries exhausted
        if last_exc:
            raise TickTickAPIError(0, f"Request failed after {_MAX_RETRIES} retries: {last_exc}")
        raise TickTickAPIError(
            resp.status_code,  # type: ignore[possibly-undefined]
            f"Request failed after {_MAX_RETRIES} retries (last status: {resp.status_code})",  # type: ignore[possibly-undefined]
        )

    # ── Projects ───────────────────────────────────────────────────────────────

    def get_projects(self) -> list[Project]:
        data = self._request("GET", "/project")
        return [Project(**p) for p in data]

    def get_project(self, project_id: str) -> Project:
        """Get a single project by ID."""
        data = self._request("GET", f"/project/{project_id}")
        return Project(**data)

    def get_project_with_tasks(self, project_id: str) -> tuple[Project, list[Task]]:
        data = self._request("GET", f"/project/{project_id}/data")
        project = Project(**data["project"])
        tasks = [Task(**t) for t in data.get("tasks", [])]
        return project, tasks

    def create_project(
        self,
        name: str,
        *,
        color: str | None = None,
        kind: str = "TASK",
        view_mode: str = "list",
    ) -> Project:
        """Create a new project."""
        body: dict[str, Any] = {"name": name, "kind": kind, "viewMode": view_mode}
        if color:
            body["color"] = color
        data = self._request("POST", "/project", json=body)
        return Project(**data)

    def update_project(
        self,
        project_id: str,
        *,
        name: str | None = None,
        color: str | None = None,
        kind: str | None = None,
        view_mode: str | None = None,
    ) -> Project:
        """Update an existing project."""
        body: dict[str, Any] = {}
        if name is not None:
            body["name"] = name
        if color is not None:
            body["color"] = color
        if kind is not None:
            body["kind"] = kind
        if view_mode is not None:
            body["viewMode"] = view_mode
        data = self._request("POST", f"/project/{project_id}", json=body)
        return Project(**data)

    def delete_project(self, project_id: str) -> None:
        """Delete a project."""
        self._request("DELETE", f"/project/{project_id}")

    # ── Tasks ──────────────────────────────────────────────────────────────────

    def get_task(self, project_id: str, task_id: str) -> Task:
        data = self._request("GET", f"/project/{project_id}/task/{task_id}")
        return Task(**data)

    def create_task(self, task: Task) -> Task:
        # Always omit `id` on creation — the server assigns it
        payload = task.model_dump(mode="json", exclude_none=True, exclude={"id"})
        data = self._request("POST", "/task", json=payload)
        if data is None:
            return task
        return Task(**data)

    def update_task(self, task: Task) -> Task:
        """Update a task by sending the full model (use for edit-the-whole-task flows).

        For surgical updates (only specific fields), prefer update_task_fields().
        """
        if not task.id:
            raise ValueError("Task must have an id to update.")
        payload = task.model_dump(mode="json", exclude_none=True)
        data = self._request("POST", f"/task/{task.id}", json=payload)
        if data is None:
            return task
        return Task(**data)

    def update_task_fields(self, task_id: str, project_id: str, fields: dict) -> Task:
        """Update only specific fields of a task.

        *fields* is a dict of API field names to values.  A value of None means
        "clear this field" and is sent as JSON null.  Fields not present in
        *fields* are left untouched on the server.

        The API requires ``id`` and ``projectId`` in the body.
        """
        payload = {"id": task_id, "projectId": project_id}
        for key, value in fields.items():
            if isinstance(value, list):
                payload[key] = value
            else:
                payload[key] = value  # None → JSON null → clears the field
        data = self._request("POST", f"/task/{task_id}", json=payload)
        if data is None:
            # API returned empty body — refetch to stay consistent
            return Task(**payload)  # type: ignore[arg-type]
        return Task(**data)

    def move_task(self, task_id: str, from_project_id: str, to_project_id: str) -> None:
        """Move one task to a different project via the dedicated /task/move endpoint."""
        self._request("POST", "/task/move", json=[{
            "taskId":        task_id,
            "fromProjectId": from_project_id,
            "toProjectId":   to_project_id,
        }])

    def complete_task(self, project_id: str, task_id: str) -> None:
        self._request("POST", f"/project/{project_id}/task/{task_id}/complete")

    def delete_task(self, project_id: str, task_id: str) -> None:
        self._request("DELETE", f"/project/{project_id}/task/{task_id}")

    def filter_tasks(
        self,
        *,
        project_ids: list[str] | None = None,
        start_date: datetime | None = None,
        end_date: datetime | None = None,
        priority: list[int] | None = None,
        tags: list[str] | None = None,
        status: list[int] | None = None,
    ) -> list[Task]:
        """Query tasks using the advanced filter endpoint (POST /task/filter).

        All parameters are optional; pass at least one to get meaningful results.
        """
        body: dict[str, Any] = {}
        if project_ids:
            body["projectIds"] = project_ids
        if start_date:
            body["startDate"] = start_date.strftime("%Y-%m-%dT%H:%M:%S.000+0000")
        if end_date:
            body["endDate"] = end_date.strftime("%Y-%m-%dT%H:%M:%S.000+0000")
        if priority is not None:
            body["priority"] = priority
        if tags:
            body["tag"] = tags
        if status is not None:
            body["status"] = status
        data = self._request("POST", "/task/filter", json=body)
        return [Task(**t) for t in data] if data else []

    def list_completed_tasks(
        self,
        *,
        project_ids: list[str] | None = None,
        start_date: datetime | None = None,
        end_date: datetime | None = None,
    ) -> list[Task]:
        """List completed tasks within a time range (POST /task/completed)."""
        body: dict[str, Any] = {}
        if project_ids:
            body["projectIds"] = project_ids
        if start_date:
            body["startDate"] = start_date.strftime("%Y-%m-%dT%H:%M:%S.000+0000")
        if end_date:
            body["endDate"] = end_date.strftime("%Y-%m-%dT%H:%M:%S.000+0000")
        data = self._request("POST", "/task/completed", json=body)
        return [Task(**t) for t in data] if data else []

    # ── Context manager support ────────────────────────────────────────────────

    def __enter__(self) -> "TickTickClient":
        return self

    def __exit__(self, *_: Any) -> None:
        self._http.close()
