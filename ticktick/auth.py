"""OAuth2 authentication for the TickTick / Dida365 API.

Flow:
1. Open browser to the authorize URL (ticktick.com or dida365.com)
2. Local HTTP server captures the redirect with ?code=...
3. Exchange code for access + refresh tokens
4. Store tokens in OS keychain via `keyring`

Which backend is used is determined by config.get_mode():
  "ticktick" → ticktick.com
  "dida365"  → dida365.com
"""

from __future__ import annotations

import base64
import json
import time
import urllib.parse
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Thread

import httpx
import keyring

from ticktick.config import get_urls

# ── Constants ─────────────────────────────────────────────────────────────────

KEYRING_SERVICE = "ticktick-cli"
KEYRING_KEY = "tokens"

REDIRECT_URI = "http://localhost:8080/callback"
SCOPES = "tasks:read tasks:write"

# ── Token storage ─────────────────────────────────────────────────────────────


def _save_tokens(tokens: dict) -> None:
    keyring.set_password(KEYRING_SERVICE, KEYRING_KEY, json.dumps(tokens))


def _load_tokens() -> dict | None:
    raw = keyring.get_password(KEYRING_SERVICE, KEYRING_KEY)
    return json.loads(raw) if raw else None


def _delete_tokens() -> None:
    try:
        keyring.delete_password(KEYRING_SERVICE, KEYRING_KEY)
    except keyring.errors.PasswordDeleteError:
        pass


# ── OAuth2 local callback server ──────────────────────────────────────────────


class _CallbackHandler(BaseHTTPRequestHandler):
    """Minimal HTTP handler that captures ?code= from the OAuth redirect."""

    code: str | None = None
    error: str | None = None

    def do_GET(self):  # noqa: N802
        parsed = urllib.parse.urlparse(self.path)
        params = urllib.parse.parse_qs(parsed.query)

        if "code" in params:
            _CallbackHandler.code = params["code"][0]
            self._respond(200, "✓ Authenticated! You can close this tab.")
        elif "error" in params:
            _CallbackHandler.error = params["error"][0]
            self._respond(400, f"✗ Auth error: {params['error'][0]}")
        else:
            self._respond(400, "Unknown callback.")

    def _respond(self, status: int, body: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.end_headers()
        self.wfile.write(body.encode())

    def log_message(self, *args):  # silence default access logs
        pass


def _wait_for_code(timeout: int = 120) -> str:
    """Start local server and block until the OAuth code arrives."""
    # Reset class-level state to avoid stale data from a prior call
    _CallbackHandler.code = None
    _CallbackHandler.error = None

    server = HTTPServer(("127.0.0.1", 8080), _CallbackHandler)
    server.timeout = timeout

    def _serve():
        server.handle_request()

    t = Thread(target=_serve, daemon=True)
    t.start()
    t.join(timeout=timeout + 2)

    if _CallbackHandler.error:
        raise TickTickAuthError(f"OAuth error: {_CallbackHandler.error}")
    if not _CallbackHandler.code:
        raise TickTickAuthError("Timed out waiting for OAuth callback.")
    code = _CallbackHandler.code
    _CallbackHandler.code = None  # reset for next call
    return code


# ── Public API ────────────────────────────────────────────────────────────────


class TickTickAuthError(Exception):
    pass


def login(client_id: str, client_secret: str) -> dict:
    """Run the full OAuth2 browser flow and persist tokens. Returns token dict."""
    urls = get_urls()
    params = {
        "client_id": client_id,
        "redirect_uri": REDIRECT_URI,
        "response_type": "code",
        "scope": SCOPES,
    }
    url = urls["authorize_url"] + "?" + urllib.parse.urlencode(params)
    webbrowser.open(url)
    print(f"Opening browser for login…\n{url}\n")

    code = _wait_for_code()
    tokens = _exchange_code(client_id, client_secret, code)
    tokens["fetched_at"] = time.time()
    _save_tokens(tokens)
    return tokens


def _exchange_code(client_id: str, client_secret: str, code: str) -> dict:
    credentials = base64.b64encode(f"{client_id}:{client_secret}".encode()).decode()
    resp = httpx.post(
        get_urls()["token_url"],
        headers={"Authorization": f"Basic {credentials}"},
        data={
            "code": code,
            "grant_type": "authorization_code",
            "redirect_uri": REDIRECT_URI,
        },
    )
    resp.raise_for_status()
    return resp.json()


def refresh(client_id: str, client_secret: str, refresh_token: str) -> dict:
    """Exchange a refresh token for new tokens and persist them."""
    credentials = base64.b64encode(f"{client_id}:{client_secret}".encode()).decode()
    try:
        resp = httpx.post(
            get_urls()["token_url"],
            headers={"Authorization": f"Basic {credentials}"},
            data={
                "grant_type": "refresh_token",
                "refresh_token": refresh_token,
            },
        )
        resp.raise_for_status()
    except httpx.HTTPStatusError as e:
        raise TickTickAuthError(
            f"Token refresh failed (HTTP {e.response.status_code}). "
            "Run `ticktick auth login` to re-authenticate."
        ) from e
    except httpx.HTTPError as e:
        raise TickTickAuthError(
            f"Token refresh request failed: {e}. Check your network connection."
        ) from e
    tokens = resp.json()
    tokens["fetched_at"] = time.time()
    _save_tokens(tokens)
    return tokens


def get_valid_token(client_id: str, client_secret: str) -> str:
    """Return a valid access token, refreshing if necessary."""
    tokens = _load_tokens()
    if not tokens:
        raise TickTickAuthError("Not logged in. Run `tt auth login` first.")

    expires_in = tokens.get("expires_in", 3600)
    fetched_at = tokens.get("fetched_at", 0)
    if time.time() > fetched_at + expires_in - 60:
        # Refresh 60 s before actual expiry
        tokens = refresh(client_id, client_secret, tokens["refresh_token"])

    return tokens["access_token"]


def logout() -> None:
    _delete_tokens()


def token_info() -> dict | None:
    tokens = _load_tokens()
    if not tokens:
        return None
    expires_in = tokens.get("expires_in", 3600)
    fetched_at = tokens.get("fetched_at", 0)
    expires_at = fetched_at + expires_in
    return {
        "token_type": tokens.get("token_type"),
        "expires_at": expires_at,
        "expired": time.time() > expires_at,
        "has_refresh": bool(tokens.get("refresh_token")),
    }
