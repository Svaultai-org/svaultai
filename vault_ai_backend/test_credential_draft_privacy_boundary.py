"""Regression checks for ZK generated-login draft storage and confirmation."""

import json

import vault_credential_draft as drafts
import vault_inspection_tools as tools
from vault_chat_state_store import compose_key, get_chat_state_backend
from vault_pending_credential_confirm import save_pending_credential


class _AdoptionConnection:
    def __init__(self, row):
        self.row = row
        self.query = ""
        self.params = None

    def cursor(self):
        return self

    def execute(self, query, params):
        self.query = query
        self.params = params

    def fetchone(self):
        return self.row

    def close(self):
        pass


def test_adoption_lookup_uses_vault_row_and_fails_closed(monkeypatch):
    import vault_core

    conn = _AdoptionConnection((True,))
    monkeypatch.setattr(vault_core, "get_db", lambda: conn)
    assert tools._client_owned_credential_draft("vault-zk") is True
    assert "vault_handle IS NOT NULL" in conn.query
    assert conn.params == ("vault-zk",)

    monkeypatch.setattr(vault_core, "get_db", lambda: _AdoptionConnection(None))
    try:
        tools._client_owned_credential_draft("missing")
    except LookupError:
        pass
    else:
        raise AssertionError("missing vault selected legacy draft storage")


def test_zk_generated_draft_stores_no_credentials_and_text_save_cannot_consume(
    monkeypatch,
):
    drafts._reset_store_for_test()
    monkeypatch.setattr(tools, "_client_owned_credential_draft", lambda _: True)
    created = json.loads(tools.generate_credential_draft(
        vault_id="vault-zk", key=b"x" * 32,
        service_name="Example", username="test-user",
        password="synthetic-password",
    ))
    assert created["opaque_server_storage"] is True
    key = compose_key(
        bucket="cred_draft", vault_id="vault-zk", sub=created["draft_id"],
    )
    raw = get_chat_state_backend().get(key)
    assert raw is not None
    assert b"test-user" not in raw
    assert b"synthetic-password" not in raw

    saved = []
    result = save_pending_credential(
        vault_id="vault-zk", key=b"x" * 32, memory={},
        save_secret_tool=lambda *a, **k: saved.append((a, k)),
        selection_hint={
            "kind": "generated_login_draft", "id": created["draft_id"],
        },
    )
    assert result is not None
    assert result.action == "client_finalize_required"
    assert saved == []
    assert drafts.get_draft(
        vault_id="vault-zk", draft_id=created["draft_id"],
    ) is not None

    tool_result = json.loads(tools.save_generated_credential_after_confirmation(
        vault_id="vault-zk", key=b"x" * 32,
        draft_id=created["draft_id"], user_confirmed=True,
    ))
    assert tool_result["error"] == "client_finalize_required"
    assert drafts.get_draft(
        vault_id="vault-zk", draft_id=created["draft_id"],
    ) is not None


def test_adoption_lookup_failure_never_serializes_plaintext(monkeypatch):
    drafts._reset_store_for_test()

    def unavailable(_):
        raise RuntimeError("database unavailable")

    monkeypatch.setattr(tools, "_client_owned_credential_draft", unavailable)
    result = json.loads(tools.generate_credential_draft(
        vault_id="vault-zk", key=b"x" * 32,
        service_name="Example", username="test-user",
        password="synthetic-password",
    ))
    assert result["error"] == "unavailable"
    assert drafts.get_draft(vault_id="vault-zk") is None
