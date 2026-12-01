"""Real one-use digest ticket against isolated synthetic PostgreSQL only."""

from __future__ import annotations

import os
from uuid import uuid4

import psycopg2
import pytest

from vault_general_chat_approval import (
    consume_general_chat_approval, issue_general_chat_approval, packet_digest,
)


DSN = os.getenv("VAULTAI_TEST_DATABASE_URL", "")
pytestmark = pytest.mark.skipif(not DSN, reason="requires synthetic PostgreSQL")


def test_general_chat_ticket_is_session_bound_exact_and_single_use():
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_search_approval_qa"
    assert DSN == os.environ["DATABASE_URL"]
    vault_id = str(uuid4())
    digest = packet_digest(
        message="Synthetic question", history=[
            {"role": "user", "content": "Previous synthetic turn"},
        ],
    )
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
    try:
        code = issue_general_chat_approval(
            vault_id=vault_id, session_id="synthetic-session-1", digest=digest,
        )
        assert code and len(code) == 32
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT packet_sha256,kind,source_file_ids FROM "
                    "provider_search_approvals WHERE vault_id=%s", (vault_id,),
                )
                stored = cur.fetchone()
                assert stored == (digest, "general_chat", [])
                assert "Synthetic question" not in repr(stored)
        assert not consume_general_chat_approval(
            vault_id=vault_id, session_id="another-session", code=code,
            digest=digest,
        )
        assert not consume_general_chat_approval(
            vault_id=vault_id, session_id="synthetic-session-1", code=code,
            digest=packet_digest(message="Changed question", history=[]),
        )
        assert consume_general_chat_approval(
            vault_id=vault_id, session_id="synthetic-session-1", code=code,
            digest=digest,
        )
        assert not consume_general_chat_approval(
            vault_id=vault_id, session_id="synthetic-session-1", code=code,
            digest=digest,
        )
    finally:
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))
