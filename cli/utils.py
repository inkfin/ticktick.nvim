"""Shared CLI helpers used across sub-command modules."""

from __future__ import annotations

from ticktick.client import TickTickClient
from ticktick.config import get_credentials


def make_client() -> TickTickClient:
    """Instantiate a TickTickClient using credentials from config / env vars."""
    client_id, client_secret = get_credentials()
    return TickTickClient(client_id, client_secret)
