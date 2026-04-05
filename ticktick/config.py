"""Config loader — reads ~/.config/ticktick/config.toml

Mode controls which backend is used:
  "ticktick"  → api.ticktick.com   (international)
  "dida365"   → api.dida365.com    (China mainland)

Switch with:
  [api]
  mode = "dida365"

or env var:  TICKTICK_MODE=dida365
"""

from __future__ import annotations

import os
from pathlib import Path
from typing import Literal

import toml

_CONFIG_DIR = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "ticktick"
_CONFIG_FILE = _CONFIG_DIR / "config.toml"

Mode = Literal["ticktick", "dida365"]

# All URLs that differ between the two backends — single source of truth
_URLS: dict[str, dict[str, str]] = {
    "ticktick": {
        "base_url":      "https://api.ticktick.com/open/v1",
        "authorize_url": "https://ticktick.com/oauth/authorize",
        "token_url":     "https://ticktick.com/oauth/token",
    },
    "dida365": {
        "base_url":      "https://api.dida365.com/open/v1",
        "authorize_url": "https://dida365.com/oauth/authorize",
        "token_url":     "https://dida365.com/oauth/token",
    },
}

_DEFAULTS: dict = {
    "api": {
        "mode": "ticktick",
    },
    "cli": {
        "default_project": None,  # e.g. "Work" — used by `task list` and nvim plugin
    },
}


def load() -> dict:
    if not _CONFIG_FILE.exists():
        return _DEFAULTS.copy()
    data = toml.loads(_CONFIG_FILE.read_text())
    # Deep-merge: file values override defaults
    merged = {**_DEFAULTS}
    for section, values in data.items():
        merged[section] = {**merged.get(section, {}), **values}
    return merged


def get_mode() -> Mode:
    """Return the active backend mode ('ticktick' or 'dida365')."""
    env = os.environ.get("TICKTICK_MODE", "").lower()
    if env in _URLS:
        return env  # type: ignore[return-value]
    mode = load().get("api", {}).get("mode", "ticktick")
    if mode not in _URLS:
        raise RuntimeError(f"Unknown mode '{mode}'. Must be 'ticktick' or 'dida365'.")
    return mode  # type: ignore[return-value]


def get_urls() -> dict[str, str]:
    """Return the three backend URLs for the active mode."""
    return _URLS[get_mode()]


def get_credentials() -> tuple[str, str]:
    """Return (client_id, client_secret) from env vars or config file."""
    client_id = (
        os.environ.get("TICKTICK_CLIENT_ID")
        or load().get("auth", {}).get("client_id", "")
    )
    client_secret = (
        os.environ.get("TICKTICK_CLIENT_SECRET")
        or load().get("auth", {}).get("client_secret", "")
    )
    if not client_id or not client_secret:
        mode = get_mode()
        raise RuntimeError(
            f"Missing credentials (mode={mode}).\n"
            f"Set TICKTICK_CLIENT_ID and TICKTICK_CLIENT_SECRET env vars,\n"
            f"or add them to {_CONFIG_FILE}:\n\n"
            "  [auth]\n"
            '  client_id     = "your_client_id"\n'
            '  client_secret = "your_client_secret"\n\n'
            "  [api]\n"
            f'  mode = "{mode}"  # "ticktick" or "dida365"\n'
        )
    return client_id, client_secret


def get_default_project() -> str | None:
    """Return the configured default project name, or None."""
    env = os.environ.get("TICKTICK_DEFAULT_PROJECT", "").strip()
    if env:
        return env
    return load().get("cli", {}).get("default_project") or None
