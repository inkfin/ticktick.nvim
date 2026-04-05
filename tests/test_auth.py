"""Tests for auth module — all HTTP is mocked via respx."""

from __future__ import annotations

import json
import time
from unittest.mock import patch

import pytest

from ticktick import auth as _auth


FAKE_TOKENS = {
    "access_token": "fake_access",
    "refresh_token": "fake_refresh",
    "expires_in": 3600,
    "token_type": "Bearer",
    "fetched_at": time.time(),
}


def test_save_and_load_tokens(tmp_path, monkeypatch):
    """Tokens round-trip through keyring."""
    store: dict = {}

    monkeypatch.setattr(_auth.keyring, "set_password", lambda s, k, v: store.update({k: v}))
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: store.get(k))

    _auth._save_tokens(FAKE_TOKENS)
    loaded = _auth._load_tokens()
    assert loaded is not None
    assert loaded["access_token"] == "fake_access"


def test_load_tokens_none_when_empty(monkeypatch):
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: None)
    assert _auth._load_tokens() is None


def test_token_info_expired(monkeypatch):
    old_tokens = {**FAKE_TOKENS, "fetched_at": time.time() - 7200, "expires_in": 3600}
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: json.dumps(old_tokens))
    info = _auth.token_info()
    assert info is not None
    assert info["expired"] is True


def test_token_info_valid(monkeypatch):
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: json.dumps(FAKE_TOKENS))
    info = _auth.token_info()
    assert info is not None
    assert info["expired"] is False


def test_get_valid_token_raises_when_not_logged_in(monkeypatch):
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: None)
    with pytest.raises(_auth.TickTickAuthError, match="Not logged in"):
        _auth.get_valid_token("id", "secret")


def test_get_valid_token_returns_token(monkeypatch):
    monkeypatch.setattr(_auth.keyring, "get_password", lambda s, k: json.dumps(FAKE_TOKENS))
    token = _auth.get_valid_token("id", "secret")
    assert token == "fake_access"
