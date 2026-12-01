"""Synthetic tests for default-deny, exact packet and one-use general chat."""

from __future__ import annotations

from types import SimpleNamespace
from unittest import mock

from fastapi import FastAPI
from fastapi.testclient import TestClient


def test_general_chat_requires_exact_one_use_approval_for_followups(monkeypatch):
    from routes import zk_general_chat_routes as chat

    monkeypatch.setenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "true")
    app = FastAPI()
    app.include_router(chat.router)
    app.dependency_overrides[chat.verify_trusted_device] = lambda: {
        "vault_id": "11111111-1111-1111-1111-111111111111",
        "token_id": "session-1",
    }
    tickets: dict[str, tuple[str, str]] = {}

    def issue(*, vault_id, session_id, digest):
        code = f"{len(tickets) + 1:032x}"
        tickets[code] = (session_id, digest)
        return code

    def consume(*, vault_id, session_id, code, digest):
        if tickets.get(code) != (session_id, digest):
            return False
        del tickets[code]
        return True

    with (
        mock.patch.object(chat, "enforce_chat_rate_limit"),
        mock.patch.object(chat, "issue_general_chat_approval", side_effect=issue),
        mock.patch.object(chat, "consume_general_chat_approval", side_effect=consume),
        mock.patch.object(chat, "chat_complete_with_fallback",
                          new_callable=mock.AsyncMock) as provider,
    ):
        provider.return_value = SimpleNamespace(content="Synthetic answer")
        with TestClient(app, raise_server_exceptions=False) as client:
            first = {"message": "What is encryption?", "history": []}
            assert client.post("/chat/zk/general", json=first).status_code == 422
            provider.assert_not_awaited()

            code = client.post("/chat/zk/general/authorize", json={
                "digest": chat.packet_digest(**first),
            }).json()["code"]
            changed = {**first, "message": "What is my secret PIN?",
                       "approval_code": code}
            assert client.post("/chat/zk/general", json=changed).status_code == 409
            provider.assert_not_awaited()
            assert client.post("/chat/zk/general", json={
                **first, "approval_code": code,
            }).status_code == 200
            assert client.post("/chat/zk/general", json={
                **first, "approval_code": code,
            }).status_code == 409
            assert provider.await_count == 1

            followup = {
                "message": "Explain that more.",
                "history": [
                    {"role": "user", "content": "What is encryption?"},
                    {"role": "assistant", "content": "Synthetic answer"},
                ],
            }
            next_code = client.post("/chat/zk/general/authorize", json={
                "digest": chat.packet_digest(**followup),
            }).json()["code"]
            incomplete = {**followup, "history": followup["history"][:1],
                          "approval_code": next_code}
            assert client.post("/chat/zk/general", json=incomplete).status_code == 409
            assert client.post("/chat/zk/general", json={
                **followup, "approval_code": next_code,
            }).status_code == 200
            messages = provider.await_args.kwargs["messages"]
            assert [turn["role"] for turn in messages] == [
                "system", "user", "assistant", "user",
            ]
            assert messages[-1]["content"] == "Explain that more."


def test_general_chat_packet_digest_is_order_stable_and_history_bound():
    from vault_general_chat_approval import packet_digest

    one = packet_digest(message="Hi 🌍", history=[
        {"role": "user", "content": "Explain encryption."},
    ])
    same = packet_digest(message="Hi 🌍", history=[
        {"content": "Explain encryption.", "role": "user"},
    ])
    changed = packet_digest(message="Hi 🌍", history=[])
    assert one == same
    assert one != changed
    assert one == "5eb3cca63c4a6803d4e55928b9a69abcf2bbe16bc14509e85754b5de5e974661"
