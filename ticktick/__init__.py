"""ticktick — TickTick API library."""

from ticktick.client import TickTickClient
from ticktick.models import Project, Task

__all__ = ["TickTickClient", "Task", "Project"]
__version__ = "0.1.0"
