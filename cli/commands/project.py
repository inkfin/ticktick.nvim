"""ticktick project — project listing commands."""

from __future__ import annotations

import typer
from rich.console import Console
from rich.table import Table

from cli.utils import make_client

app = typer.Typer(help="Manage TickTick / Dida365 projects.")
console = Console()


@app.command("list")
def list_projects():
    """List all your projects."""
    try:
        with make_client() as client:
            projects = client.get_projects()
    except Exception as e:
        console.print(f"[red]Error: {e}[/red]")
        raise typer.Exit(1)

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
