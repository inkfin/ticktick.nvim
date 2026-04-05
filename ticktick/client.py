"""HTTP client for the TickTick / Dida365 Open API."""

from __future__ import annotations

from typing import Any

import httpx

from ticktick.auth import TickTickAuthError, get_valid_token
from ticktick.config import get_urls
from ticktick.models import Project, Task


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
        resp = self._http.request(method, path, headers=headers, **kwargs)
        if resp.status_code == 401:
            raise TickTickAuthError("Token rejected. Run `tt auth login` again.")
        if not resp.is_success:
            raise TickTickAPIError(resp.status_code, resp.text)
        if resp.content:
            return resp.json()
        return None

    # ── Projects ───────────────────────────────────────────────────────────────

    def get_projects(self) -> list[Project]:
        data = self._request("GET", "/project")
        return [Project(**p) for p in data]

    def get_project_with_tasks(self, project_id: str) -> tuple[Project, list[Task]]:
        data = self._request("GET", f"/project/{project_id}/data")
        project = Project(**data["project"])
        tasks = [Task(**t) for t in data.get("tasks", [])]
        return project, tasks

    # ── Tasks ──────────────────────────────────────────────────────────────────

    def get_task(self, project_id: str, task_id: str) -> Task:
        data = self._request("GET", f"/project/{project_id}/task/{task_id}")
        return Task(**data)

    def create_task(self, task: Task) -> Task:
        # Always omit `id` on creation — the server assigns it
        data = self._request("POST", "/task", json=task.model_dump(mode="json", exclude_none=True, exclude={"id"}))
        return Task(**data)

    def update_task(self, task: Task) -> Task:
        if not task.id:
            raise ValueError("Task must have an id to update.")
        data = self._request("POST", f"/task/{task.id}", json=task.model_dump(mode="json", exclude_none=True))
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

    # ── Context manager support ────────────────────────────────────────────────

    def __enter__(self) -> "TickTickClient":
        return self

    def __exit__(self, *_: Any) -> None:
        self._http.close()
