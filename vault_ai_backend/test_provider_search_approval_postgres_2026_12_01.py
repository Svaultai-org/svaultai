"""Exercise packet binding and consent revocation on disposable PostgreSQL."""

from __future__ import annotations

import os
from uuid import uuid4

import psycopg2
import pytest

from vault_provider_search_approval import (
    consume_approval, issue_approval, issue_private_approval,
    consume_private_approval,
)


DSN = os.getenv("VAULTAI_TEST_DATABASE_URL", "")
pytestmark = pytest.mark.skipif(not DSN, reason="requires synthetic PostgreSQL")


def test_search_approval_requires_exact_packet_and_current_file_opt_in(monkeypatch):
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_search_approval_qa"
    assert DSN == os.environ["DATABASE_URL"]
    monkeypatch.setenv("VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED", "true")
    vault_id = str(uuid4())
    file_id = f"synthetic-search-{uuid4().hex}"
    packet = {"file_name": "qa.txt", "snippet": "synthetic reviewed text"}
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
                    encrypted_file_data,storage_mode,upload_status,
                    cloud_ai_analysis_consent_at)
                   VALUES (%s,%s,'qa.txt','qa.txt','text/plain',1,%s,
                           'inline','complete',NOW())""",
                (file_id, vault_id, b"x"),
            )
    try:
        code = issue_approval(
            vault_id=vault_id, session_id="session-a",
            kind="memory_search", packet=packet,
            source_file_ids=[file_id],
        )
        assert code and len(code) == 32
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT packet_sha256,source_file_ids "
                    "FROM provider_search_approvals WHERE vault_id=%s",
                    (vault_id,),
                )
                stored = cur.fetchone()
                assert stored and file_id in stored[1]
                assert "synthetic reviewed text" not in repr(stored)
        assert consume_approval(
            vault_id=vault_id, session_id="wrong-session", code=code,
            packet=packet,
        ) is None
        assert consume_approval(
            vault_id=vault_id, session_id="session-a", code=code,
            packet={**packet, "snippet": "changed"},
        ) is None
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE uploaded_files SET cloud_ai_analysis_consent_at=NULL "
                    "WHERE id=%s", (file_id,),
                )
        assert consume_approval(
            vault_id=vault_id, session_id="session-a", code=code,
            packet=packet,
        ) is None
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE uploaded_files SET cloud_ai_analysis_consent_at=NOW() "
                    "WHERE id=%s", (file_id,),
                )
        assert consume_approval(
            vault_id=vault_id, session_id="session-a", code=code,
            packet=packet,
        ) == "memory_search"
        assert consume_approval(
            vault_id=vault_id, session_id="session-a", code=code,
            packet=packet,
        ) is None
    finally:
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))


def test_private_ticket_sees_only_digest_until_exact_approval(monkeypatch):
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_search_approval_qa"
    assert DSN == os.environ["DATABASE_URL"]
    monkeypatch.setenv("VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED", "true")
    vault_id = str(uuid4())
    file_id = f"private-file-{uuid4().hex}"
    preview = '{"kind":"private_files","excerpt":"synthetic private text"}'
    import hashlib
    digest = hashlib.sha256(preview.encode()).hexdigest()
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
            cur.execute(
                """INSERT INTO file_v2_records
                   (file_id,vault_id,crypto_version,manifest_ciphertext,
                    total_bytes,chunk_size,chunk_count,lifecycle_state,
                    verification_state)
                   VALUES (%s,%s,'client_mvk_v2',%s,1,1,1,
                           'client_v2_ready','client_verified')""",
                (file_id, vault_id, b"synthetic-ciphertext"),
            )
    try:
        assert issue_private_approval(
            vault_id=vault_id, session_id="session-private",
            kind="private_files", digest=digest,
            source_file_ids=["another-vault-file"],
        ) is None
        code = issue_private_approval(
            vault_id=vault_id, session_id="session-private",
            kind="private_files", digest=digest,
            source_file_ids=[file_id],
        )
        assert code and len(code) == 32
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "SELECT packet_sha256,source_file_ids FROM "
                    "provider_search_approvals WHERE vault_id=%s",
                    (vault_id,),
                )
                stored = cur.fetchone()
                assert stored[0] == digest
                assert "synthetic private text" not in repr(stored)
        assert consume_private_approval(
            vault_id=vault_id, session_id="wrong-session", code=code,
            preview_json=preview,
        ) is None
        assert consume_private_approval(
            vault_id=vault_id, session_id="session-private", code=code,
            preview_json=preview.replace("private text", "changed"),
        ) is None
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE file_v2_records SET verification_state='not_verified' "
                    "WHERE file_id=%s", (file_id,),
                )
        assert consume_private_approval(
            vault_id=vault_id, session_id="session-private", code=code,
            preview_json=preview,
        ) is None
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute(
                    "UPDATE file_v2_records SET verification_state='client_verified' "
                    "WHERE file_id=%s", (file_id,),
                )
        assert consume_private_approval(
            vault_id=vault_id, session_id="session-private", code=code,
            preview_json=preview,
        ) == ("private_files", preview)
        assert consume_private_approval(
            vault_id=vault_id, session_id="session-private", code=code,
            preview_json=preview,
        ) is None
    finally:
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))
                cur.execute("DELETE FROM file_v2_records WHERE file_id=%s", (file_id,))


def test_private_memory_ticket_allows_no_file_ids_but_only_one_spend(monkeypatch):
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_search_approval_qa"
    assert DSN == os.environ["DATABASE_URL"]
    monkeypatch.setenv("VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED", "true")
    vault_id = str(uuid4())
    preview = '{"kind":"private_memory","local_result":"synthetic memory"}'
    import hashlib
    digest = hashlib.sha256(preview.encode()).hexdigest()
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
    try:
        code = issue_private_approval(
            vault_id=vault_id, session_id="memory-session",
            kind="private_memory", digest=digest,
            source_file_ids=[],
        )
        assert code
        assert consume_private_approval(
            vault_id=vault_id, session_id="memory-session", code=code,
            preview_json=preview,
        ) == ("private_memory", preview)
        assert consume_private_approval(
            vault_id=vault_id, session_id="memory-session", code=code,
            preview_json=preview,
        ) is None
    finally:
        with psycopg2.connect(DSN) as conn:
            with conn.cursor() as cur:
                cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))
