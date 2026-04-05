"""tt auth — login / logout / status commands."""

from __future__ import annotations

import time

import typer
from rich.console import Console
from rich.table import Table

from ticktick import auth as _auth
from ticktick.config import get_credentials

app = typer.Typer(help="Manage TickTick authentication.")
console = Console()


@app.command()
def login():
    """Authenticate with TickTick via OAuth2 (opens browser)."""
    try:
        client_id, client_secret = get_credentials()
    except RuntimeError as e:
        console.print(f"[red]{e}[/red]")
        raise typer.Exit(1)

    try:
        tokens = _auth.login(client_id, client_secret)
        console.print("[green]✓ Logged in successfully![/green]")
        console.print(f"  Token expires in: {tokens.get('expires_in', '?')} seconds")
    except _auth.TickTickAuthError as e:
        console.print(f"[red]Auth failed: {e}[/red]")
        raise typer.Exit(1)


@app.command()
def logout():
    """Remove stored tokens."""
    _auth.logout()
    console.print("[yellow]Logged out.[/yellow]")


@app.command()
def status():
    """Show current authentication status."""
    info = _auth.token_info()
    if not info:
        console.print("[red]Not logged in.[/red]  Run [bold]tt auth login[/bold] to authenticate.")
        raise typer.Exit(1)

    table = Table(show_header=False, box=None)
    table.add_row("Status", "[green]Logged in[/green]" if not info["expired"] else "[red]Token expired[/red]")
    table.add_row("Expires at", time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(info["expires_at"])))
    table.add_row("Has refresh token", "Yes" if info["has_refresh"] else "No")
    console.print(table)
