"""Pydantic models for TickTick API objects."""

from __future__ import annotations

from datetime import datetime, timezone
from enum import IntEnum
from zoneinfo import ZoneInfo

from pydantic import BaseModel, Field, field_serializer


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
    startDate: datetime | None = None
    completedTime: datetime | None = None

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
    kind: str = "TEXT"              # "TEXT" | "NOTE" | "CHECKLIST"
    tags: list[str] = Field(default_factory=list)
    items: list[ChecklistItem] = Field(default_factory=list)
    parentId: str | None = None
    childIds: list[str] = Field(default_factory=list)
    createdTime: datetime | None = None
    modifiedTime: datetime | None = None
    completedTime: datetime | None = None
    sortOrder: int = 0
    etag: str | None = None
    repeatFlag: str | None = None   # RRULE string, e.g. "RRULE:FREQ=DAILY;INTERVAL=1"
    reminders: list[str] = Field(default_factory=list)  # e.g. ["TRIGGER:P0DT9H0M0S"]

    model_config = {"extra": "ignore"}

    @field_serializer("dueDate", "startDate", "createdTime", "modifiedTime", "completedTime")
    def _serialize_dt(self, dt: datetime | None) -> str | None:
        """Always serialize datetimes as UTC with +0000 offset.

        The TickTick API requires timezone-aware ISO strings like
        "2025-06-01T00:00:00+0000".  Naive datetimes (from dateparser when no
        tz is specified) are assumed to be local time and converted to UTC.
        """
        if dt is None:
            return None
        if dt.tzinfo is None:
            # Treat naive datetime as local, convert to UTC
            dt = dt.astimezone(timezone.utc)
        else:
            dt = dt.astimezone(timezone.utc)
        return dt.strftime("%Y-%m-%dT%H:%M:%S+0000")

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
    groupId: str | None = None
    viewMode: str | None = None     # "list" | "kanban" | "timeline"
    permission: str | None = None   # "read" | "write" | "comment"

    model_config = {"extra": "ignore"}

    @property
    def is_inbox(self) -> bool:
        return self.name.lower() == "inbox"
