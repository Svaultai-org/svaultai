"""New legacy rows remain migratable after an old completion cursor.

Uses only temporary PostgreSQL tables in a disposable QA database.
"""

import base64
import os
from uuid import uuid4

import psycopg2
import pytest
from fastapi import Response

from routes import vault_metadata_migration_routes as migration


@pytest.mark.skipif(
    not os.getenv("VAULTAI_TEST_DATABASE_URL"),
    reason="disposable PostgreSQL required",
)
def test_new_saved_item_after_completed_cursor_gets_encrypted(monkeypatch):
    conn = psycopg2.connect(os.environ["VAULTAI_TEST_DATABASE_URL"])
    vault_id = str(uuid4())

    class BorrowedConnection:
        def cursor(self, **kwargs):
            return conn.cursor(**kwargs)

        def commit(self):
            conn.commit()

        def rollback(self):
            conn.rollback()

        def close(self):
            pass

    monkeypatch.setattr(migration, "get_db", lambda: BorrowedConnection())
    monkeypatch.setattr(migration, "require_recent_zk_proof_on_cursor",
                        lambda *_args: None)
    monkeypatch.setattr(migration, "consume_recent_zk_proof_on_cursor",
                        lambda *_args: None)
    principal = {"vault_id": vault_id}
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE vault_metadata_migration_state (
                    vault_id uuid PRIMARY KEY,
                    uploaded_files_done_upto timestamptz,
                    vault_items_done_upto timestamptz,
                    notifications_done_upto timestamptz,
                    vault_ai_memory_done_upto timestamptz,
                    completed_at timestamptz,
                    updated_at timestamptz)
            """)
            cur.execute("""
                CREATE TEMP TABLE vault_items (
                    id integer PRIMARY KEY, vault_id uuid,
                    item_type text, service text,
                    item_type_ciphertext bytea, service_ciphertext bytea,
                    encrypted_data text, payload_ciphertext bytea)
            """)
            cur.execute("""
                CREATE TEMP TABLE uploaded_files (
                    id text, vault_id uuid, file_name text, saved_name text,
                    content_type text, detected_type text,
                    detected_service text, asset_type text)
            """)
            cur.execute("""
                CREATE TEMP TABLE notifications (
                    id integer, vault_id uuid, title text, body text,
                    metadata text, title_ciphertext bytea,
                    body_ciphertext bytea, metadata_ciphertext bytea)
            """)
            cur.execute("""
                CREATE TEMP TABLE vault_ai_memory (
                    id integer, vault_id uuid, memory_key text,
                    memory_value text, memory_normalized_key text,
                    payload_ciphertext bytea, memory_record_id text)
            """)
            cur.execute("""
                INSERT INTO vault_metadata_migration_state
                  (vault_id,uploaded_files_done_upto,vault_items_done_upto,
                   notifications_done_upto,vault_ai_memory_done_upto,
                   completed_at)
                VALUES (%s,NOW()-INTERVAL '1 day',NOW()-INTERVAL '1 day',
                        NOW()-INTERVAL '1 day',NOW()-INTERVAL '1 day',
                        NOW()-INTERVAL '1 day')
            """, (vault_id,))
            cur.execute("""
                INSERT INTO vault_items (id,vault_id,item_type,service,
                                         encrypted_data)
                VALUES (1,%s,'login','synthetic title','legacy-ciphertext')
            """, (vault_id,))
            cur.execute("""
                INSERT INTO vault_ai_memory
                  (id,vault_id,memory_key,memory_value,memory_normalized_key)
                VALUES (1,%s,'synthetic key','synthetic old','synthetic key')
            """, (vault_id,))
        conn.commit()

        batch = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), principal,
        )
        assert batch.table == "vault_items"
        assert len(batch.rows) == 1
        assert batch.rows[0]["row_id"] == 1
        assert batch.rows[0]["plaintext"] == {
            "item_type": "login", "service": "synthetic title",
        }
        assert batch.rows[0]["row_version"].isdigit()
        assert "vault_items" not in batch.completed_tables

        before = migration.status(principal)
        assert "vault_items" in before.pending_tables
        assert before.completed_at is None

        envelope = base64.urlsafe_b64encode(
            b"\x01" + b"n" * 12 + b"t" * 16,
        ).decode().rstrip("=")
        with conn.cursor() as cur:
            cur.execute(
                "UPDATE vault_items SET service='new synthetic title' WHERE id=1"
            )
        conn.commit()
        stale = migration.apply_batch(
            migration.ApplyBatchRequest(
                table="vault_items", zk_proof_token="synthetic-proof",
                rows=[migration.ApplyBatchRow(
                    row_id=1, row_version=batch.rows[0]["row_version"],
                    ciphertext={
                        "item_type_ciphertext": envelope,
                        "service_ciphertext": envelope,
                    },
                )],
            ), principal,
        )
        assert (stale.applied, stale.skipped) == (0, 1)
        with conn.cursor() as cur:
            cur.execute(
                "SELECT item_type,service,item_type_ciphertext,"
                "service_ciphertext FROM vault_items WHERE id=1"
            )
            assert cur.fetchone() == (
                "login", "new synthetic title", None, None,
            )

        fresh = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), principal,
        )
        assert fresh.rows[0]["row_version"] != batch.rows[0]["row_version"]
        assert fresh.rows[0]["plaintext"]["service"] == "new synthetic title"
        applied = migration.apply_batch(
            migration.ApplyBatchRequest(
                table="vault_items", zk_proof_token="synthetic-proof",
                rows=[migration.ApplyBatchRow(row_id=1, row_version=fresh.rows[0]["row_version"], ciphertext={
                    "item_type_ciphertext": envelope,
                    "service_ciphertext": envelope,
                })],
            ), principal,
        )
        assert (applied.applied, applied.skipped) == (1, 0)
        with conn.cursor() as cur:
            cur.execute("""SELECT item_type,service,item_type_ciphertext,
                                  service_ciphertext,encrypted_data
                             FROM vault_items WHERE id=1""")
            row = cur.fetchone()
        assert row[0:2] == (None, None)
        assert tuple(bytes(value) for value in row[2:4]) == (
            b"\x01" + b"n" * 12 + b"t" * 16,
        ) * 2
        assert row[4] == "legacy-ciphertext"

        memory_batch = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), principal,
        )
        assert memory_batch.table == "vault_ai_memory"
        old_memory_version = memory_batch.rows[0]["row_version"]
        with conn.cursor() as cur:
            cur.execute("""
                UPDATE vault_ai_memory SET memory_value='synthetic new'
                 WHERE id=1
            """)
        conn.commit()
        stale_memory = migration.apply_batch(
            migration.ApplyBatchRequest(
                table="vault_ai_memory", zk_proof_token="synthetic-proof",
                memory_payload_format=migration.MEMORY_PAYLOAD_FORMAT,
                rows=[migration.ApplyBatchRow(
                    row_id=1, row_version=old_memory_version,
                    ciphertext={"payload_ciphertext": envelope},
                )],
            ), principal,
        )
        assert (stale_memory.applied, stale_memory.skipped) == (0, 1)
        with conn.cursor() as cur:
            cur.execute("""
                SELECT memory_value,payload_ciphertext FROM vault_ai_memory
                 WHERE id=1
            """)
            assert cur.fetchone() == ("synthetic new", None)
        fresh_memory = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), principal,
        )
        assert fresh_memory.rows[0]["row_version"] != old_memory_version
        assert fresh_memory.rows[0]["plaintext"]["memory_value"] == "synthetic new"
        applied_memory = migration.apply_batch(
            migration.ApplyBatchRequest(
                table="vault_ai_memory", zk_proof_token="synthetic-proof",
                memory_payload_format=migration.MEMORY_PAYLOAD_FORMAT,
                rows=[migration.ApplyBatchRow(
                    row_id=1,
                    row_version=fresh_memory.rows[0]["row_version"],
                    ciphertext={"payload_ciphertext": envelope},
                )],
            ), principal,
        )
        assert (applied_memory.applied, applied_memory.skipped) == (1, 0)
        with conn.cursor() as cur:
            cur.execute("""
                SELECT memory_value,payload_ciphertext FROM vault_ai_memory
                 WHERE id=1
            """)
            preserved_value, copied_ciphertext = cur.fetchone()
        assert preserved_value == "synthetic new"
        assert bytes(copied_ciphertext) == b"\x01" + b"n" * 12 + b"t" * 16

        done = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), principal,
        )
        assert done.table == ""
        after = migration.status(principal)
        assert "vault_items" in after.completed_tables
        assert after.completed_at is not None
    finally:
        conn.close()
