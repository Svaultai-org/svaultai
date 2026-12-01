"""Temporary older-web chat compatibility stays opt-in and approval-safe."""

from __future__ import annotations

from types import SimpleNamespace
from unittest import mock

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient


@pytest.fixture
def chat_harness():
    from routes import zk_general_chat_routes as chat

    app = FastAPI()
    app.include_router(chat.router)
    app.dependency_overrides[chat.verify_trusted_device] = lambda: {
        "vault_id": "11111111-1111-1111-1111-111111111111",
        "token_id": "session-1",
    }
    tickets: dict[str, tuple[str, str]] = {}

    def issue(*, vault_id, session_id, digest):
        code = "b" * 32
        tickets[code] = (session_id, digest)
        return code

    def consume(*, vault_id, session_id, code, digest):
        if tickets.get(code) != (session_id, digest):
            return False
        del tickets[code]
        return True

    with (
        mock.patch.object(chat, "enforce_chat_rate_limit") as limit,
        mock.patch.object(chat, "issue_general_chat_approval", side_effect=issue),
        mock.patch.object(chat, "consume_general_chat_approval", side_effect=consume),
        mock.patch.object(chat, "chat_complete_with_fallback",
                          new_callable=mock.AsyncMock) as provider,
    ):
        provider.return_value = SimpleNamespace(content="Synthetic answer")
        with TestClient(app, raise_server_exceptions=False) as client:
            yield chat, client, limit, provider


def test_missing_approval_denied_by_default(chat_harness, monkeypatch):
    _, client, limit, provider = chat_harness
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "true")
    monkeypatch.delenv("VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", raising=False)

    response = client.post("/chat/zk/general", json={"message": "Hello"})

    assert response.status_code == 422
    assert response.json()["detail"] == "general_chat_approval_required"
    limit.assert_called_once()
    provider.assert_not_awaited()


def test_compat_accepts_only_absent_code_and_keeps_rate_limit(
    chat_harness, monkeypatch,
):
    _, client, limit, provider = chat_harness
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", "true")

    response = client.post("/chat/zk/general", json={
        "message": "Explain encryption", "history": [
            {"role": "user", "content": "What is a key?"},
        ],
    })

    assert response.status_code == 200
    assert response.json() == {"reply": "Synthetic answer", "mode": "general"}
    assert response.headers["cache-control"] == "no-store"
    limit.assert_called_once()
    provider.assert_awaited_once()


def test_compat_rejects_supplied_invalid_and_replayed_codes(
    chat_harness, monkeypatch,
):
    chat, client, limit, provider = chat_harness
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", "true")
    body = {"message": "Explain encryption", "history": []}

    invalid = client.post("/chat/zk/general", json={
        **body, "approval_code": "a" * 32,
    })
    supplied_null = client.post("/chat/zk/general", json={
        **body, "approval_code": None,
    })
    authorization = client.post("/chat/zk/general/authorize", json={
        "digest": chat.packet_digest(**body),
    })
    assert authorization.status_code == 200
    approved_body = {**body, "approval_code": authorization.json()["code"]}
    first = client.post("/chat/zk/general", json=approved_body)
    replay = client.post("/chat/zk/general", json=approved_body)

    assert invalid.status_code == 409
    assert supplied_null.status_code == 422
    assert first.status_code == 200
    assert replay.status_code == 409
    assert provider.await_count == 1
    assert limit.call_count == 5


def test_compat_does_not_enable_disabled_route(chat_harness, monkeypatch):
    _, client, limit, provider = chat_harness
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "false")
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", "true")

    response = client.post("/chat/zk/general", json={"message": "Hello"})

    assert response.status_code == 404
    limit.assert_not_called()
    provider.assert_not_awaited()


def test_compat_still_forbids_private_extra_fields(chat_harness, monkeypatch):
    _, client, _, provider = chat_harness
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", "true")

    response = client.post("/chat/zk/general", json={
        "message": "Hello", "pin": "123456",
    })

    assert response.status_code == 422
    provider.assert_not_awaited()
