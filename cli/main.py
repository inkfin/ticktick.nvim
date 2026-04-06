"""ticktick — CLI entry point.

Sub-commands:
  ticktick auth    login / logout / status
  ticktick task    add / list / done / show / edit / delete / filter / completed
  ticktick project list / create / delete
  ticktick sync    pull everything from API into local SQLite cache
  ticktick config  show current configuration
"""

from concurrent.futures import ThreadPoolExecutor, as_completed

import typer
from rich.console import Console

from cli.commands import auth, project, task
from cli.utils import make_client
from ticktick import cache
from ticktick.config import get_credentials, get_mode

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
    workers: int = typer.Option(5, "--workers", "-w", help="Max parallel project fetches"),
):
    """Pull all projects and tasks from the API into the local cache."""
    try:
        get_credentials()  # validate early — surfaces a helpful error before any work
    except RuntimeError as e:
        console.print(f"[red]{e}[/red]")
        raise typer.Exit(1)

    try:
        with cache.CacheSession() as session, make_client() as client:
            if not quiet:
                console.print("Fetching projects…")
            projects = client.get_projects()
            session.upsert_projects(projects)

            # Fetch all project tasks concurrently
            all_task_ids: set[str] = set()
            total_tasks = 0
            errors: list[str] = []

            def _fetch_project(p):
                _, tasks = client.get_project_with_tasks(p.id)
                return p, tasks

            with ThreadPoolExecutor(max_workers=min(workers, len(projects) or 1)) as pool:
                futures = {pool.submit(_fetch_project, p): p for p in projects}
                for future in as_completed(futures):
                    p = futures[future]
                    try:
                        _, tasks = future.result()
                        session.upsert_tasks(tasks)
                        for t in tasks:
                            all_task_ids.add(t.id)
                        total_tasks += len(tasks)
                        if not quiet:
                            console.print(f"  [bold]{p.name}[/bold] — {len(tasks)} tasks")
                    except Exception as e:
                        errors.append(f"{p.name}: {e}")
                        if not quiet:
                            console.print(f"  [red]{p.name}: {e}[/red]")

            # Clean up stale data deleted on the server
            stale_projects = session.remove_stale_projects({p.id for p in projects})
            stale_tasks = session.remove_stale_tasks(all_task_ids)
            session.mark_synced("global")

        if not quiet:
            parts = [
                f"[green]✓ Sync complete[/green] — "
                f"{len(projects)} projects, {total_tasks} tasks"
            ]
            if stale_projects or stale_tasks:
                parts.append(
                    f"  [dim](cleaned {stale_projects} stale projects, "
                    f"{stale_tasks} stale tasks)[/dim]"
                )
            console.print("\n" + "\n".join(parts))

            if errors:
                console.print(f"\n[yellow]⚠ {len(errors)} project(s) had errors[/yellow]")

    except Exception as e:
        console.print(f"[red]Sync failed: {e}[/red]")
        raise typer.Exit(1)


@app.command("config")
def show_config(
    json_out: bool = typer.Option(False, "--json", help="Output as JSON (for scripts/plugins)"),
):
    """Show current configuration (mode, default project, etc.)."""
    from ticktick.config import get_default_project, _CONFIG_FILE

    mode = get_mode()
    default_project = get_default_project()
    last = cache.last_synced()

    if json_out:
        import json
        import sys
        import time as _time
        data = {
            "mode": mode,
            "config_file": str(_CONFIG_FILE),
            "default_project": default_project,
            "last_synced": last,
            "last_synced_str": _time.strftime('%Y-%m-%d %H:%M:%S', _time.localtime(last)) if last else None,
        }
        sys.stdout.write(json.dumps(data) + "\n")
        return

    console.print(f"  Mode:            [bold]{mode}[/bold]")
    console.print(f"  Config file:     {_CONFIG_FILE}")
    console.print(f"  Default project: {default_project or '[dim]not set[/dim]'}")

    if last:
        import time
        console.print(f"  Last sync:       {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(last))}")
    else:
        console.print("  Last sync:       [dim]never[/dim]")


if __name__ == "__main__":
    app()
