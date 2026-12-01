"""Synthetic transition checks; no production database or vault content."""

from __future__ import annotations

import os
from uuid import uuid4

from fastapi import HTTPException, Response
from pydantic import ValidationError
import psycopg2
import pytest

from routes import memory_private_title_fence_routes as fence


class FakeCursor:
    def __init__(self, *, generation=12, older=0, private=2,
                 schema_ready=True):
        self.generation = generation
        self.older = older
        self.private = private
        self.pending = None
        self.statements = []
        self.enabled = False
        self.schema_ready = schema_ready

    def execute(self, sql, params=None):
        self.statements.append((sql, params))
        if "FROM pg_trigger" in sql:
            self.pending = {"ready": self.schema_ready}
        elif "FROM vaults WHERE vault_id" in sql:
            self.pending = {
                "memory_inventory_generation": self.generation,
                "memory_mixed_title_fence_enabled": self.enabled,
                "has_handle": True,
                "has_registration": True,
                "has_mvk": True,
            }
        elif "active_older_count" in sql:
            self.pending = {
                "active_older_count": self.older,
                "active_private_count": self.private,
            }
        elif "UPDATE vaults SET memory_mixed_title_fence_enabled" in sql:
            self.enabled = True

    def fetchone(self):
        row, self.pending = self.pending, None
        return row


class FakeConnection:
    def __init__(self, cursor):
        self.cur = cursor
        self.committed = False
        self.closed = False

    def cursor(self, **_kw):
        return self.cur

    def commit(self):
        self.committed = True

    def close(self):
        self.closed = True


def _payload(generation="12"):
    return fence.ActivatePrivateMemoryTitles(
        expected_memory_generation=generation,
        zk_proof_token="opaque-proof-only",
        client_verified_complete_inventory=True,
    )


def test_activation_disabled_and_plaintext_fields_rejected(monkeypatch):
    monkeypatch.delenv(fence.FLAG_NAME, raising=False)
    monkeypatch.setattr(fence, "get_db", lambda: pytest.fail("database opened"))
    with pytest.raises(HTTPException) as denied:
        fence.private_memory_title_fence_status(
            Response(), {"vault_id": str(uuid4())},
        )
    assert denied.value.status_code == 404
    for forbidden in ("pin", "vault_name", "memory_title", "memory_value"):
        with pytest.raises(ValidationError):
            fence.ActivatePrivateMemoryTitles.model_validate({
                **_payload().model_dump(), forbidden: "synthetic-secret",
            })


def test_activation_is_atomic_and_preserves_memory_rows(monkeypatch):
    monkeypatch.setenv(fence.FLAG_NAME, "true")
    cur = FakeCursor()
    conn = FakeConnection(cur)
    monkeypatch.setattr(fence, "get_db", lambda: conn)
    consumed = []
    monkeypatch.setattr(
        fence, "consume_recent_zk_proof_on_cursor",
        lambda token, _principal, _cursor: consumed.append(token),
    )
    response = Response()
    result = fence.activate_private_memory_titles(
        _payload(), response, {"vault_id": str(uuid4())},
    )
    assert result == {
        "enabled": True, "generation": "12", "active_older_count": 0,
        "active_private_count": 2,
    }
    assert consumed == ["opaque-proof-only"]
    assert conn.committed and conn.closed
    assert response.headers["Cache-Control"] == "no-store"
    statements = [sql for sql, _ in cur.statements]
    assert "FROM pg_trigger" in statements[0]
    assert statements[1] == "LOCK TABLE vault_ai_memory IN SHARE MODE NOWAIT"
    assert "FOR UPDATE NOWAIT" in statements[2]
    assert any("UPDATE vaults SET memory_mixed_title_fence_enabled" in sql
               for sql in statements)
    assert all("UPDATE vault_ai_memory" not in sql and
               "DELETE FROM vault_ai_memory" not in sql for sql in statements)


@pytest.mark.parametrize("generation,older,detail", [
    (13, 0, "memory_inventory_changed"),
    (12, 1, "older_memories_need_upgrade"),
])
def test_activation_refuses_stale_or_older_inventory_before_proof(
    monkeypatch, generation, older, detail,
):
    monkeypatch.setenv(fence.FLAG_NAME, "true")
    cur = FakeCursor(generation=generation, older=older)
    conn = FakeConnection(cur)
    monkeypatch.setattr(fence, "get_db", lambda: conn)
    monkeypatch.setattr(
        fence, "consume_recent_zk_proof_on_cursor",
        lambda *_args: pytest.fail("proof consumed before preflight"),
    )
    with pytest.raises(HTTPException) as blocked:
        fence.activate_private_memory_titles(
            _payload(), Response(), {"vault_id": str(uuid4())},
        )
    assert blocked.value.status_code == 409
    assert blocked.value.detail == detail
    assert conn.closed and not conn.committed
    assert not cur.enabled


def test_activation_refuses_missing_empty_vault_trigger(monkeypatch):
    monkeypatch.setenv(fence.FLAG_NAME, "true")
    cur = FakeCursor(schema_ready=False)
    conn = FakeConnection(cur)
    monkeypatch.setattr(fence, "get_db", lambda: conn)
    with pytest.raises(HTTPException) as blocked:
        fence.activate_private_memory_titles(
            _payload(), Response(), {"vault_id": str(uuid4())},
        )
    assert blocked.value.detail == "memory_fence_schema_not_ready"
    assert conn.closed and not conn.committed
    assert len(cur.statements) == 1


@pytest.mark.skipif(
    not os.getenv("VAULTAI_TEST_DATABASE_URL"),
    reason="requires explicit disposable PostgreSQL",
)
def test_empty_fenced_vault_rejects_older_memory_insert_on_postgres():
    dsn = os.environ["VAULTAI_TEST_DATABASE_URL"]
    parsed = psycopg2.extensions.parse_dsn(dsn)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_memory_fence_qa"
    assert dsn == os.environ["DATABASE_URL"]
    vault_id = str(uuid4())
    conn = psycopg2.connect(dsn)
    try:
        with conn.cursor() as cur:
            cur.execute("SELECT version_num FROM alembic_version")
            assert cur.fetchone()[0] == "0083_memory_private_title_fence_activation"
            cur.execute(
                """INSERT INTO vaults
                   (vault_id,vault_name,pin_salt,pin_verifier,
                    memory_mixed_title_fence_enabled)
                   VALUES (%s,%s,'synthetic','synthetic',TRUE)""",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
            cur.execute("SAVEPOINT before_old_insert")
            with pytest.raises(psycopg2.Error) as denied:
                cur.execute(
                    """INSERT INTO vault_ai_memory
                       (vault_id,memory_type,payload_ciphertext,
                        memory_lookup_hash)
                       VALUES (%s,'note',%s,%s)""",
                    (vault_id, b"synthetic-old-ciphertext", b"h" * 32),
                )
            assert denied.value.pgcode == "23514"
            assert denied.value.diag.constraint_name == "memory_mixed_title_fence"
            cur.execute("ROLLBACK TO SAVEPOINT before_old_insert")
            cur.execute("SELECT COUNT(*) FROM vault_ai_memory WHERE vault_id=%s",
                        (vault_id,))
            assert cur.fetchone()[0] == 0
            cur.execute(
                """INSERT INTO vault_ai_memory
                   (vault_id,memory_type,payload_ciphertext,
                    memory_lookup_hash,memory_record_id)
                   VALUES (%s,'note',%s,%s,%s)""",
                (vault_id, b"\x01" + b"n" * 40, b"h" * 32,
                 f"synthetic-{uuid4()}"),
            )
            cur.execute("SELECT COUNT(*) FROM vault_ai_memory WHERE vault_id=%s",
                        (vault_id,))
            assert cur.fetchone()[0] == 1
    finally:
        conn.rollback()
        conn.close()
