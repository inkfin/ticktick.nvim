"""ticktick project — project listing and management commands."""

from __future__ import annotations

import json
import sys
from typing import Optional

import typer
from rich.console import Console
from rich.table import Table

from cli.utils import make_client
from ticktick import cache

app = typer.Typer(help="Manage TickTick / Dida365 projects.")
console = Console()


@app.command("list")
def list_projects(
    json_out: bool = typer.Option(False, "--json", help="Output raw JSON array (for scripts/plugins)"),
    live:     bool = typer.Option(False, "--live", help="Bypass cache, hit API directly"),
):
    """List all your projects."""
    if live:
        try:
            with make_client() as client:
                projects = client.get_projects()
        except Exception as e:
            console.print(f"[red]Error: {e}[/red]")
            raise typer.Exit(1)
    else:
        cache.init()
        projects = cache.get_projects(include_closed=False)

    if json_out:
        data = [p.model_dump(mode="json") for p in projects]
        sys.stdout.write(json.dumps(data, default=str) + "\n")
        return

    table = Table(title="Projects", show_lines=False)
    table.add_column("ID", style="dim", no_wrap=True)
    table.add_column("Name", style="bold")
    table.add_column("Kind")
    table.add_column("View")
    table.add_column("Closed")

    for p in projects:
        table.add_row(
            p.id,
            p.name,
            p.kind,
            p.viewMode or "",
            "yes" if p.closed else "",
        )

    console.print(table)


@app.command("create")
def create_project(
    name:      str            = typer.Argument(..., help="Project name"),
    color:     Optional[str]  = typer.Option(None,   "--color",  "-c", help='Color hex, e.g. "#F18181"'),
    kind:      str            = typer.Option("TASK", "--kind",   "-k", help="TASK or NOTE"),
    view_mode: str            = typer.Option("list", "--view",   "-v", help="list, kanban, or timeline"),
):
    """Create a new project."""
    try:
        with make_client() as client:
            project = client.create_project(name, color=color, kind=kind.upper(), view_mode=view_mode)
        cache.init()
        cache.upsert_project(project)
        console.print(f"[green]✓[/green] Created: [bold]{project.name}[/bold]  [dim]({project.id})[/dim]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)


@app.command("delete")
def delete_project(
    project: str  = typer.Argument(..., help="Project name or ID"),
    yes:     bool = typer.Option(False, "--yes", "-y", help="Skip confirmation"),
):
    """Delete a project permanently."""
    cache.init()
    p_obj = cache.get_project_by_name(project) or cache.get_project_by_id(project)
    if not p_obj:
        console.print(f"[red]Project '{project}' not found in cache. Run `ticktick sync`.[/red]")
        raise typer.Exit(1)

    if not yes:
        confirmed = typer.confirm(f"Delete project '{p_obj.name}' and all its tasks?")
        if not confirmed:
            console.print("[dim]Aborted.[/dim]")
            raise typer.Exit(0)

    try:
        with make_client() as client:
            client.delete_project(p_obj.id)
        cache.delete_project(p_obj.id)
        console.print(f"[green]✓[/green] Deleted project: [bold]{p_obj.name}[/bold]")
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)
