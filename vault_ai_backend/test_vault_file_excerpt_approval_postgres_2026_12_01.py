"""Exercise one-use file approval against disposable PostgreSQL only."""

from __future__ import annotations

import os
from uuid import uuid4

import psycopg2
import pytest

from vault_file_excerpt_approval import (
    consume_approval,
    issue_approval,
    pending_file_id,
)


DSN = os.getenv("VAULTAI_TEST_DATABASE_URL", "")
pytestmark = pytest.mark.skipif(not DSN, reason="requires synthetic PostgreSQL")


def test_file_approval_is_bound_to_exact_packet_and_single_use():
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_file_excerpt_qa"
    assert DSN == os.environ["DATABASE_URL"]

    vault_id = str(uuid4())
    file_id = f"synthetic-excerpt-{uuid4().hex}"
    packet = {"file_name": "synthetic.txt", "excerpt": "synthetic QA text"}
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
            cur.execute(
                """INSERT INTO uploaded_files
                   (id,vault_id,file_name,saved_name,content_type,file_size,
                    encrypted_file_data,storage_mode,upload_status)
                   VALUES (%s,%s,'synthetic.txt','synthetic.txt',
                           'text/plain',1,%s,'inline','complete')""",
                (file_id, vault_id, b"x"),
            )

    try:
        code = issue_approval(
            vault_id=vault_id, session_id="synthetic-session",
            file_id=file_id, packet=packet,
        )
        assert code and len(code) == 32
        assert pending_file_id(
            vault_id=vault_id, session_id="synthetic-session", code=code,
        ) == file_id
        assert pending_file_id(
            vault_id=vault_id, session_id="wrong-session", code=code,
        ) is None
        assert not consume_approval(
            vault_id=vault_id, session_id="synthetic-session",
            file_id=file_id, code=code,
            packet={**packet, "excerpt": "changed"},
        )
        assert consume_approval(
            vault_id=vault_id, session_id="synthetic-session",
            file_id=file_id, code=code, packet=packet,
        )
        assert not consume_approval(
            vault_id=vault_id, session_id="synthetic-session",
            file_id=file_id, code=code, packet=packet,
        )
    finally:
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))
