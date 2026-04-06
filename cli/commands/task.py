"""ticktick task — full CRUD sub-commands.

All read commands use the local SQLite cache by default.
Pass --live to bypass the cache and hit the API directly.
Short IDs (8 chars) are resolved to full IDs via the cache.
"""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime
from typing import Optional

import typer
from rich import box
from rich.console import Console
from rich.table import Table

from cli.utils import make_client
from ticktick import cache
from ticktick.config import get_default_project
from ticktick.models import Priority, Task, TaskStatus

app = typer.Typer(help="Manage tasks.")
console = Console()

_PRIORITY_SYMBOL = {
    Priority.NONE:   "",
    Priority.LOW:    "[blue]↓[/blue]",
    Priority.MEDIUM: "[yellow]→[/yellow]",
    Priority.HIGH:   "[red]↑[/red]",
}

_PRIORITY_MAP = {
    "none":   Priority.NONE,
    "low":    Priority.LOW,
    "med":    Priority.MEDIUM,
    "medium": Priority.MEDIUM,
    "high":   Priority.HIGH,
}


# ── Helpers ───────────────────────────────────────────────────────────────────

def _resolve_id(short_or_full: str) -> str:
    """Expand short ID → full ID via cache. Exits with error if not found."""
    if len(short_or_full) > 8:
        return short_or_full  # already full
    full = cache.resolve_short_id(short_or_full)
    if not full:
        console.print(f"[red]Task '{short_or_full}' not found in cache. Run `ticktick sync` first.[/red]")
        raise typer.Exit(1)
    return full


def _resolve_project_id(project: str | None) -> str:
    """Resolve project name/ID string to a project ID.

    Falls back to the configured default project when *project* is None.
    Returns an empty string when no project is specified at all.
    Raises typer.Exit(1) if the project name/ID is not found in cache.
    """
    if not project:
        project = get_default_project()
    if not project:
        return ""
    p_obj = cache.get_project_by_name(project) or cache.get_project_by_id(project)
    if not p_obj:
        console.print(f"[red]Project '{project}' not in cache. Run `ticktick sync`.[/red]")
        raise typer.Exit(1)
    return p_obj.id


def _parse_due(due_str: str) -> datetime | None:
    """Parse natural-language or ISO due date string."""
    if not due_str:
        return None
    try:
        import dateparser
        dt = dateparser.parse(due_str, settings={"PREFER_DATES_FROM": "future"})
        if not dt:
            console.print(f"[red]Could not parse date: '{due_str}'[/red]")
            raise typer.Exit(1)
        return dt
    except ImportError:
        # Fallback: try ISO format
        try:
            return datetime.fromisoformat(due_str)
        except ValueError:
            console.print(f"[red]Cannot parse date '{due_str}' (install dateparser for natural language).[/red]")
            raise typer.Exit(1)


def _print_task_table(tasks: list[Task], show_project: bool = True) -> None:
    if not tasks:
        console.print("[dim]No tasks found.[/dim]")
        return

    # Pre-load project names from cache
    projects = {p.id: p.name for p in cache.get_projects(include_closed=True)}

    # Separate top-level tasks and subtasks, build parent→children map
    by_id = {t.id: t for t in tasks}
    subtask_ids = {t.id for t in tasks if t.parentId and t.parentId in by_id}
    top_level = [t for t in tasks if t.id not in subtask_ids]
    children: dict[str, list[Task]] = {}
    for t in tasks:
        if t.parentId and t.parentId in by_id:
            children.setdefault(t.parentId, []).append(t)

    table = Table(box=box.SIMPLE, show_header=True, header_style="bold")
    table.add_column("ID",      style="dim",    no_wrap=True, width=9)
    table.add_column("",        width=2)         # priority symbol
    table.add_column("Title",   min_width=30)
    if show_project:
        table.add_column("Project", style="dim", min_width=10)
    table.add_column("Due",     style="cyan",    width=17)

    def _due_str(t: Task) -> str:
        if not t.due_local:
            return ""
        s = t.due_local.strftime("%Y-%m-%d %H:%M")
        if t.is_overdue:
            return f"[red]{s}[/red]"
        if t.due_local.date() == datetime.now().date():
            return f"[yellow]{s}[/yellow]"
        return s

    def _add_row(t: Task, indent: str = "") -> None:
        row = [
            t.id[:8],
            _PRIORITY_SYMBOL.get(t.priority, ""),
            indent + t.title,
        ]
        if show_project:
            row.append(projects.get(t.projectId, t.projectId[:8]))
        row.append(_due_str(t))
        table.add_row(*row)

    for t in top_level:
        _add_row(t)
        for child in children.get(t.id, []):
            _add_row(child, indent="  └─ ")

    console.print(table)


# ── Commands ──────────────────────────────────────────────────────────────────

@app.command("list")
def list_tasks(
    project:  Optional[str] = typer.Option(None,  "--project", "-p",   help="Filter by project name or ID"),
    priority: Optional[str] = typer.Option(None,  "--priority", "-P",  help="Filter: none|low|med|high"),
    due:      Optional[str] = typer.Option(None,  "--due",     "-d",   help="Filter: today|overdue"),
    live:     bool          = typer.Option(False,  "--live",            help="Bypass cache, hit API directly"),
    json_out: bool          = typer.Option(False,  "--json",            help="Output raw JSON array (for scripts/plugins)"),
):
    """List active tasks (reads from cache by default)."""
    if live:
        try:
            with make_client() as client:
                if project:
                    # Resolve project for --live mode
                    cache.init()
                    pid = _resolve_project_id(project)
                    if pid:
                        _, all_tasks = client.get_project_with_tasks(pid)
                    else:
                        # No project found — fetch everything
                        api_projects = client.get_projects()
                        all_tasks: list[Task] = []
                        for p in api_projects:
                            _, tasks = client.get_project_with_tasks(p.id)
                            all_tasks.extend(tasks)
                else:
                    api_projects = client.get_projects()
                    all_tasks: list[Task] = []
                    for p in api_projects:
                        _, tasks = client.get_project_with_tasks(p.id)
                        all_tasks.extend(tasks)
        except Exception as e:
            console.print(f"[red]{e}[/red]")
            raise typer.Exit(1)
    else:
        cache.init()
        project_id = _resolve_project_id(project)
        all_tasks = cache.get_tasks(project_id=project_id or None)

    # Filter by priority
    if priority:
        pri = _PRIORITY_MAP.get(priority.lower())
        if pri is None:
            console.print(f"[red]Unknown priority '{priority}'. Use: none|low|med|high[/red]")
            raise typer.Exit(1)
        all_tasks = [t for t in all_tasks if t.priority == pri]

    # Filter by due — use due_local for correct timezone comparison
    if due == "today":
        today = datetime.now().date()
        all_tasks = [t for t in all_tasks if t.due_local and t.due_local.date() == today]
    elif due == "overdue":
        all_tasks = [t for t in all_tasks if t.is_overdue]

    if json_out:
        out = []
        for t in all_tasks:
            d = t.model_dump(mode="json")
            # Replace UTC dates with local datetime so the plugin displays
            # the same date the TickTick web UI shows (local timezone).
            if t.due_local:
                d["dueDate"] = t.due_local.strftime("%Y-%m-%dT%H:%M:%S")
            if t.start_local:
                d["startDate"] = t.start_local.strftime("%Y-%m-%dT%H:%M:%S")
            out.append(d)
        sys.stdout.write(json.dumps(out, default=str) + "\n")
    else:
        _print_task_table(all_tasks, show_project=(not project))


@app.command("add")
def add_task(
    title:    str            = typer.Argument(...,              help="Task title"),
    project:  Optional[str] = typer.Option(None,  "--project", "-p", help="Project name or ID (default: Inbox)"),
    due:      Optional[str] = typer.Option(None,  "--due",     "-d", help="Due date, e.g. 'tomorrow', '2025-06-01'"),
    priority: Optional[str] = typer.Option(None,  "--priority","-P", help="none|low|med|high"),
    content:  Optional[str] = typer.Option(None,  "--desc",    "-n", help="Details/description (web UI 'Details' field)"),
    parent:   Optional[str] = typer.Option(None,  "--parent",        help="Parent task ID (full or 8-char prefix) to create a subtask"),
):
    """Create a new task."""
    cache.init()

    parent_id: str | None = None
    if parent:
        parent_id = _resolve_id(parent)

    # Subtasks always inherit the parent's project.
    if parent_id:
        parent_tasks = cache.get_tasks(include_completed=False)
        parent_task = next((t for t in parent_tasks if t.id == parent_id), None)
        project_id = parent_task.projectId if parent_task else ""
    else:
        project_id = _resolve_project_id(project)

    task = Task(
        title=title,
        projectId=project_id,
        dueDate=_parse_due(due) if due else None,
        priority=_PRIORITY_MAP.get((priority or "none").lower(), Priority.NONE),
        content=content,
        parentId=parent_id,
    )

    try:
        with make_client() as client:
            created = client.create_task(task)
        cache.upsert_task(created)
        console.print(f"[green]✓[/green] Created: [bold]{created.title}[/bold]  [dim]({created.id[:8]})[/dim]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("done")
def complete_task(
    task_id: str = typer.Argument(..., help="Task ID (full or 8-char prefix)"),
):
    """Mark a task as completed."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found.[/red]")
        raise typer.Exit(1)

    try:
        with make_client() as client:
            client.complete_task(task.projectId, full_id)
        # Update local cache status
        task.status = TaskStatus.COMPLETED
        cache.upsert_task(task)
        console.print(f"[green]✓[/green] Completed: [bold]{task.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("show")
def show_task(
    task_id: str = typer.Argument(..., help="Task ID (full or 8-char prefix)"),
):
    """Show full details of a task."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=True)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    projects = {p.id: p.name for p in cache.get_projects(include_closed=True)}

    console.print(f"\n[bold]{task.title}[/bold]")
    console.print(f"  ID:       [dim]{task.id}[/dim]")
    console.print(f"  Project:  {projects.get(task.projectId, task.projectId)}")
    console.print(f"  Priority: {task.priority.name.lower()}")
    console.print(f"  Status:   {'completed' if task.is_completed else 'active'}")
    if task.due_local:
        console.print(f"  Due:      {task.due_local.strftime('%Y-%m-%d %H:%M %Z')}")
    if task.start_local:
        console.print(f"  Start:    {task.start_local.strftime('%Y-%m-%d %H:%M %Z')}")
    if task.tags:
        console.print(f"  Tags:     {', '.join(task.tags)}")
    if task.repeatFlag:
        console.print(f"  Repeat:   {task.repeatFlag}")
    if task.etag:
        console.print(f"  ETag:     [dim]{task.etag}[/dim]")
    if task.desc:
        console.print(f"\n  [dim]{task.desc}[/dim]")
    if task.content:
        console.print(f"\n  [dim]{task.content}[/dim]")
    if task.items:
        console.print("\n  Checklist:")
        for item in task.items:
            mark = "x" if item.status else " "
            console.print(f"    [{mark}] {item.title}")
    if task.childIds:
        all_tasks = cache.get_tasks(include_completed=True)
        subtasks = [t for t in all_tasks if t.parentId == task.id]
        if subtasks:
            console.print("\n  Subtasks:")
            for sub in subtasks:
                mark = "x" if sub.is_completed else " "
                pri = f" {_PRIORITY_SYMBOL[sub.priority]}" if sub.priority != Priority.NONE else ""
                due = f"  [cyan]{sub.due_local.strftime('%Y-%m-%d %H:%M')}[/cyan]" if sub.due_local else ""
                console.print(f"    [{mark}] [dim]{sub.id[:8]}[/dim]  {sub.title}{pri}{due}")
    console.print()


@app.command("edit")
def edit_task(
    task_id: str = typer.Argument(..., help="Task ID (full or 8-char prefix)"),
):
    """Edit a task's title and notes in $EDITOR."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    # Write YAML-like front-matter to a temp file
    front_matter = (
        f"title: {task.title}\n"
        f"priority: {task.priority.name.lower()}\n"
        f"due: {task.dueDate.strftime('%Y-%m-%d') if task.dueDate else ''}\n"
        f"---\n"
        f"{task.desc or ''}\n"
    )

    editor = os.environ.get("EDITOR", "vi")
    tmp_path: str | None = None
    try:
        with tempfile.NamedTemporaryFile(suffix=".md", mode="w", delete=False) as f:
            f.write(front_matter)
            tmp_path = f.name

        subprocess.call([editor, tmp_path])

        with open(tmp_path) as f:
            text = f.read()
    finally:
        if tmp_path and os.path.exists(tmp_path):
            os.unlink(tmp_path)

    lines = text.splitlines()
    sep = next((i for i, line in enumerate(lines) if line.strip() == "---"), None)
    header_lines = lines[:sep] if sep is not None else []
    body = "\n".join(lines[sep + 1:]).strip() if sep is not None else ""

    new_title = task.title
    new_priority = task.priority
    new_due = task.dueDate

    for line in header_lines:
        if line.startswith("title:"):
            new_title = line.split(":", 1)[1].strip()
        elif line.startswith("priority:"):
            val = line.split(":", 1)[1].strip()
            new_priority = _PRIORITY_MAP.get(val, task.priority)
        elif line.startswith("due:"):
            val = line.split(":", 1)[1].strip()
            new_due = _parse_due(val) if val else None

    task.title = new_title
    task.priority = new_priority
    task.dueDate = new_due
    task.desc = body or None

    try:
        with make_client() as client:
            updated = client.update_task(task)
        cache.upsert_task(updated)
        console.print(f"[green]✓[/green] Updated: [bold]{updated.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("update")
def update_task(
    task_id:      str            = typer.Argument(...,                   help="Task ID (full or 8-char prefix)"),
    title:        Optional[str] = typer.Option(None,  "--title",   "-t", help="New title"),
    priority:     Optional[str] = typer.Option(None,  "--priority","-P", help="none|low|med|high"),
    due:          Optional[str] = typer.Option(None,  "--due",     "-d", help="Due date, e.g. 'tomorrow', '2025-06-01', '' to clear"),
    start:        Optional[str] = typer.Option(None,  "--start",   "-S", help="Start date, e.g. 'tomorrow', '2025-06-01T14:30', '' to clear"),
    tags:         Optional[str] = typer.Option(None,  "--tags",          help="Comma-separated tags (replaces existing), '' to clear"),
    desc:         Optional[str] = typer.Option(None,  "--desc",    "-n", help="Details/description (web UI 'Details' field, replaces existing)"),
    clear_due:    bool          = typer.Option(False, "--clear-due",      help="Remove due date"),
    clear_start:  bool          = typer.Option(False, "--clear-start",    help="Remove start date"),
    move_project: Optional[str] = typer.Option(None,  "--move-project",  help="Move task to a different project (name or ID)"),
):
    """Update task fields non-interactively (title, priority, due, start, tags, notes, move)."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    original_project_id = task.projectId

    # Build a patch dict of only the fields the user wants to change.
    # This avoids sending null for fields that should stay untouched
    # (e.g. startDate on a due-date-only task).
    fields: dict = {}

    if title is not None:
        fields["title"] = title
    if priority is not None:
        pri = _PRIORITY_MAP.get(priority.lower())
        if pri is None:
            console.print(f"[red]Unknown priority '{priority}'. Use: none|low|med|high[/red]")
            raise typer.Exit(1)
        fields["priority"] = int(pri)
    if clear_due:
        fields["dueDate"] = None
    elif due is not None:
        dt = _parse_due(due) if due.strip() else None
        if dt is None:
            fields["dueDate"] = None
        else:
            # Serialize to the format the API expects
            if dt.tzinfo is None:
                from datetime import timezone
                dt = dt.astimezone(timezone.utc)
            else:
                from datetime import timezone
                dt = dt.astimezone(timezone.utc)
            fields["dueDate"] = dt.strftime("%Y-%m-%dT%H:%M:%S+0000")
    if clear_start:
        fields["startDate"] = None
    elif start is not None:
        dt = _parse_due(start) if start.strip() else None
        if dt is None:
            fields["startDate"] = None
        else:
            from datetime import timezone
            if dt.tzinfo is None:
                dt = dt.astimezone(timezone.utc)
            else:
                dt = dt.astimezone(timezone.utc)
            fields["startDate"] = dt.strftime("%Y-%m-%dT%H:%M:%S+0000")
    if tags is not None:
        if tags.strip() == "":
            fields["tags"] = []
        else:
            fields["tags"] = [t.strip() for t in tags.split(",") if t.strip()]
    if desc is not None:
        if task.kind == "CHECKLIST":
            fields["desc"] = desc or None
        else:
            fields["content"] = desc or None

    # Resolve move target up front
    new_project_id: str | None = None
    if move_project is not None:
        new_project_id = _resolve_project_id(move_project)
        if not new_project_id:
            console.print(f"[red]Project '{move_project}' not found in cache.[/red]")
            raise typer.Exit(1)

    if not fields and new_project_id is None:
        console.print("[dim]Nothing to update.[/dim]")
        return

    try:
        with make_client() as client:
            # 1. Surgical field update — only sends changed fields
            if fields:
                task = client.update_task_fields(full_id, task.projectId, fields)

            # 2. Project move — requires the dedicated /task/move endpoint;
            #    simply changing projectId in an update call is silently ignored.
            if new_project_id:
                client.move_task(task.id, original_project_id, new_project_id)
                task.projectId = new_project_id

        cache.upsert_task(task)
        console.print(f"[green]✓[/green] Updated: [bold]{task.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("item-done")
def item_done(
    task_id: str = typer.Argument(..., help="Parent task ID (full or 8-char prefix)"),
    item_id: str = typer.Argument(..., help="Checklist item ID"),
):
    """Toggle a checklist item between completed and active."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    item = next((i for i in task.items if i.id == item_id), None)
    if not item:
        console.print(f"[red]Item {item_id!r} not found on task {task_id!r}.[/red]")
        raise typer.Exit(1)

    item.status = 0 if item.status != 0 else 1
    verb = "Completed" if item.status == 1 else "Reopened"
    try:
        with make_client() as client:
            updated = client.update_task(task)
        cache.upsert_task(updated)
        console.print(f"[green]✓[/green] {verb} item: [bold]{item.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("item-add")
def item_add(
    task_id: str = typer.Argument(..., help="Parent task ID (full or 8-char prefix)"),
    title:   str = typer.Argument(..., help="Checklist item title"),
):
    """Add a new checklist item to a task."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    from ticktick.models import ChecklistItem
    new_item = ChecklistItem(id="", title=title, status=0, sortOrder=0)
    task.items.append(new_item)

    try:
        with make_client() as client:
            updated = client.update_task(task)
        cache.upsert_task(updated)
        console.print(f"[green]✓[/green] Added item: [bold]{title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("item-update")
def item_update(
    task_id: str            = typer.Argument(..., help="Parent task ID (full or 8-char prefix)"),
    item_id: str            = typer.Argument(..., help="Checklist item ID"),
    title:   Optional[str] = typer.Option(None, "--title", "-t", help="New title for the item"),
):
    """Update a checklist item's title."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    item = next((i for i in task.items if i.id == item_id), None)
    if not item:
        console.print(f"[red]Item {item_id!r} not found on task {task_id!r}.[/red]")
        raise typer.Exit(1)

    if not title:
        console.print("[dim]Nothing to update.[/dim]")
        return

    item.title = title
    try:
        with make_client() as client:
            updated = client.update_task(task)
        cache.upsert_task(updated)
        console.print(f"[green]✓[/green] Updated item: [bold]{item.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("item-delete")
def item_delete(
    task_id: str  = typer.Argument(..., help="Parent task ID (full or 8-char prefix)"),
    item_id: str  = typer.Argument(..., help="Checklist item ID"),
    yes:     bool = typer.Option(False, "--yes", "-y", help="Skip confirmation"),
):
    """Remove a checklist item from its parent task."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=False)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    item = next((i for i in task.items if i.id == item_id), None)
    if not item:
        console.print(f"[red]Item {item_id!r} not found on task {task_id!r}.[/red]")
        raise typer.Exit(1)

    if not yes:
        confirmed = typer.confirm(f"Delete item '{item.title}'?")
        if not confirmed:
            console.print("[dim]Aborted.[/dim]")
            raise typer.Exit(0)

    task.items = [i for i in task.items if i.id != item_id]
    try:
        with make_client() as client:
            updated = client.update_task(task)
        cache.upsert_task(updated)
        console.print(f"[green]✓[/green] Deleted item: [bold]{item.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("delete")
def delete_task(
    task_id: str = typer.Argument(..., help="Task ID (full or 8-char prefix)"),
    yes:     bool = typer.Option(False, "--yes", "-y", help="Skip confirmation"),
):
    """Delete a task permanently."""
    cache.init()
    full_id = _resolve_id(task_id)
    tasks = cache.get_tasks(include_completed=True)
    task = next((t for t in tasks if t.id == full_id), None)
    if not task:
        console.print(f"[red]Task {task_id!r} not found in cache.[/red]")
        raise typer.Exit(1)

    if not yes:
        confirmed = typer.confirm(f"Delete '{task.title}'?")
        if not confirmed:
            console.print("[dim]Aborted.[/dim]")
            raise typer.Exit(0)

    try:
        with make_client() as client:
            client.delete_task(task.projectId, full_id)
        cache.delete_task(full_id)
        console.print(f"[green]✓[/green] Deleted: [bold]{task.title}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


# ── New filter / completed commands ───────────────────────────────────────────


@app.command("filter")
def filter_tasks(
    project:  Optional[str]  = typer.Option(None,  "--project",  "-p", help="Filter by project name or ID"),
    priority: Optional[str]  = typer.Option(None,  "--priority", "-P", help="Filter: none|low|med|high (repeatable via comma)"),
    tag:      Optional[str]  = typer.Option(None,  "--tag",      "-T", help="Filter by tag (comma-separated for multiple)"),
    status:   Optional[str]  = typer.Option(None,  "--status",   "-s", help="Filter: active|completed (default: active)"),
    start:    Optional[str]  = typer.Option(None,  "--start",          help="Start date (inclusive), e.g. '2025-01-01'"),
    end:      Optional[str]  = typer.Option(None,  "--end",            help="End date (inclusive), e.g. '2025-12-31'"),
    json_out: bool           = typer.Option(False, "--json",           help="Output raw JSON array"),
):
    """Query tasks using the TickTick filter API (hits API directly)."""
    cache.init()

    # Resolve project
    project_ids: list[str] | None = None
    if project:
        pid = _resolve_project_id(project)
        if pid:
            project_ids = [pid]

    # Resolve priority list
    pri_list: list[int] | None = None
    if priority:
        pri_list = []
        for p in priority.split(","):
            mapped = _PRIORITY_MAP.get(p.strip().lower())
            if mapped is None:
                console.print(f"[red]Unknown priority '{p.strip()}'. Use: none|low|med|high[/red]")
                raise typer.Exit(1)
            pri_list.append(int(mapped))

    # Resolve tags
    tag_list: list[str] | None = None
    if tag:
        tag_list = [t.strip() for t in tag.split(",") if t.strip()]

    # Resolve status
    status_list: list[int] | None = None
    if status:
        status_map = {"active": 0, "completed": 2}
        status_list = []
        for s in status.split(","):
            mapped = status_map.get(s.strip().lower())
            if mapped is None:
                console.print(f"[red]Unknown status '{s.strip()}'. Use: active|completed[/red]")
                raise typer.Exit(1)
            status_list.append(mapped)

    start_dt = _parse_due(start) if start else None
    end_dt = _parse_due(end) if end else None

    try:
        with make_client() as client:
            tasks = client.filter_tasks(
                project_ids=project_ids,
                start_date=start_dt,
                end_date=end_dt,
                priority=pri_list,
                tags=tag_list,
                status=status_list,
            )
    except Exception as e:
        console.print(f"[red]Filter failed: {e}[/red]")
        raise typer.Exit(1)

    if json_out:
        out = [t.model_dump(mode="json") for t in tasks]
        sys.stdout.write(json.dumps(out, default=str) + "\n")
    else:
        _print_task_table(tasks, show_project=True)


@app.command("completed")
def completed_tasks(
    project:  Optional[str] = typer.Option(None,  "--project", "-p", help="Filter by project name or ID"),
    start:    Optional[str] = typer.Option(None,  "--start",         help="Start date (inclusive), e.g. '2025-01-01'"),
    end:      Optional[str] = typer.Option(None,  "--end",           help="End date (inclusive), e.g. '2025-12-31'"),
    json_out: bool          = typer.Option(False, "--json",          help="Output raw JSON array"),
):
    """List completed tasks within a date range (hits API directly)."""
    cache.init()

    project_ids: list[str] | None = None
    if project:
        pid = _resolve_project_id(project)
        if pid:
            project_ids = [pid]

    start_dt = _parse_due(start) if start else None
    end_dt = _parse_due(end) if end else None

    try:
        with make_client() as client:
            tasks = client.list_completed_tasks(
                project_ids=project_ids,
                start_date=start_dt,
                end_date=end_dt,
            )
    except Exception as e:
        console.print(f"[red]Failed: {e}[/red]")
        raise typer.Exit(1)

    if json_out:
        out = [t.model_dump(mode="json") for t in tasks]
        sys.stdout.write(json.dumps(out, default=str) + "\n")
    else:
        _print_task_table(tasks, show_project=True)
