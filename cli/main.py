"""ticktick — CLI entry point.

Sub-commands:
  ticktick auth    login / logout / status
  ticktick task    add / list / done / show / edit / delete
  ticktick project list
  ticktick sync    pull everything from API into local SQLite cache
"""

import typer
from rich.console import Console

from cli.commands import auth, project, task
from cli.utils import make_client
from ticktick import cache
from ticktick.config import get_credentials

app = typer.Typer(
    name="ticktick",
    help="TickTick / Dida365 CLI — manage your tasks from the terminal.",
    no_args_is_help=True,
)

app.add_typer(auth.app,    name="auth")
app.add_typer(task.app,    name="task")
app.add_typer(project.app, name="project")

console = Console()


@app.command("sync")
def sync(
    quiet: bool = typer.Option(False, "--quiet", "-q", help="Suppress progress output"),
):
    """Pull all projects and tasks from the API into the local cache."""
    try:
        get_credentials()  # validate early — surfaces a helpful error before any work
    except RuntimeError as e:
        console.print(f"[red]{e}[/red]")
        raise typer.Exit(1)

    cache.init()

    try:
        with make_client() as client:
            if not quiet:
                console.print("Fetching projects…")
            projects = client.get_projects()
            cache.upsert_projects(projects)

            total_tasks = 0
            for p in projects:
                if not quiet:
                    console.print(f"  Syncing [bold]{p.name}[/bold]…")
                _, tasks = client.get_project_with_tasks(p.id)
                cache.upsert_tasks(tasks)
                total_tasks += len(tasks)

        cache.mark_synced("global")

        if not quiet:
            console.print(
                f"\n[green]✓ Sync complete[/green] — "
                f"{len(projects)} projects, {total_tasks} tasks"
            )
    except Exception as e:
        console.print(f"[red]Sync failed: {e}[/red]")
        raise typer.Exit(1)


if __name__ == "__main__":
    app()
