"""ticktick project — project listing commands."""

from __future__ import annotations

import json
import sys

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
    table.add_column("Closed")

    for p in projects:
        table.add_row(
            p.id,
            p.name,
            p.kind,
            "✓" if p.closed else "",
        )

    console.print(table)
