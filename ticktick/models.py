"""Pydantic models for TickTick API objects."""

from __future__ import annotations

from datetime import datetime, timezone
from enum import IntEnum
from zoneinfo import ZoneInfo

from pydantic import BaseModel, Field


class Priority(IntEnum):
    NONE = 0
    LOW = 1
    MEDIUM = 3
    HIGH = 5


class TaskStatus(IntEnum):
    ACTIVE = 0
    COMPLETED = 2


class ChecklistItem(BaseModel):
    id: str
    title: str
    status: int = 0
    sortOrder: int = 0
    isAllDay: bool = False
    timeZone: str | None = None

    model_config = {"extra": "ignore"}


class Task(BaseModel):
    id: str = ""
    projectId: str = ""
    title: str
    content: str | None = None
    desc: str | None = None
    priority: Priority = Priority.NONE
    status: TaskStatus = TaskStatus.ACTIVE
    dueDate: datetime | None = None
    startDate: datetime | None = None
    timeZone: str | None = None
    isAllDay: bool = False
    tags: list[str] = Field(default_factory=list)
    items: list[ChecklistItem] = Field(default_factory=list)
    parentId: str | None = None
    childIds: list[str] = Field(default_factory=list)
    createdTime: datetime | None = None
    modifiedTime: datetime | None = None

    model_config = {"extra": "ignore"}

    def _local_dt(self, dt: datetime) -> datetime:
        """Convert a UTC datetime to the task's timeZone (or system local)."""
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        if self.timeZone:
            return dt.astimezone(ZoneInfo(self.timeZone))
        return dt.astimezone()

    @property
    def due_local(self) -> datetime | None:
        return self._local_dt(self.dueDate) if self.dueDate else None

    @property
    def start_local(self) -> datetime | None:
        return self._local_dt(self.startDate) if self.startDate else None

    @property
    def is_completed(self) -> bool:
        return self.status == TaskStatus.COMPLETED

    @property
    def is_overdue(self) -> bool:
        if self.dueDate is None:
            return False
        return self.dueDate < datetime.now(tz=timezone.utc)


class Project(BaseModel):
    id: str
    name: str
    color: str | None = None
    closed: bool = False
    kind: str = "TASK"  # "TASK" | "NOTE"
    sortOrder: int = 0

    model_config = {"extra": "ignore"}

    @property
    def is_inbox(self) -> bool:
        return self.name.lower() == "inbox"
