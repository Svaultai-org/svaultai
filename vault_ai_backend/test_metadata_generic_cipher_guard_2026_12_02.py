"""Generic metadata migration must never replace an encrypted target.

Run only with VAULTAI_TEST_DATABASE_URL pointing at a disposable PostgreSQL
database. Every table here is temporary and disappears with the connection.
"""

from __future__ import annotations

import base64
import os
import unittest
from unittest.mock import patch
from uuid import uuid4

import psycopg2
from fastapi import Response

from routes import vault_metadata_migration_routes as migration


ENVELOPE = b"\x01" + b"n" * 12 + b"t" * 16
ENCODED = base64.urlsafe_b64encode(ENVELOPE).decode().rstrip("=")


class _BorrowedConnection:
    def __init__(self, conn):
        self.conn = conn

    def cursor(self, **kwargs):
        return self.conn.cursor(**kwargs)

    def commit(self):
        self.conn.commit()

    def rollback(self):
        self.conn.rollback()

    def close(self):
        pass


@unittest.skipUnless(
    os.getenv("VAULTAI_TEST_DATABASE_URL"), "disposable PostgreSQL required",
)
class GenericMetadataCipherGuardTest(unittest.TestCase):
    def setUp(self):
        self.conn = psycopg2.connect(os.environ["VAULTAI_TEST_DATABASE_URL"])
        self.vault_id = str(uuid4())
        self.principal = {"vault_id": self.vault_id}
        self.patches = [
            patch.object(migration, "get_db", lambda: _BorrowedConnection(self.conn)),
            patch.object(migration, "require_recent_zk_proof_on_cursor",
                         lambda *_args: None),
            patch.object(migration, "consume_recent_zk_proof_on_cursor",
                         lambda *_args: None),
        ]
        for item in self.patches:
            item.start()
        with self.conn.cursor() as cur:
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
                CREATE TEMP TABLE uploaded_files (
                    id text PRIMARY KEY, vault_id uuid NOT NULL,
                    upload_status text, created_at timestamptz DEFAULT now(),
                    file_name text, saved_name text, content_type text,
                    detected_type text, detected_service text, asset_type text,
                    file_name_ciphertext bytea, saved_name_ciphertext bytea,
                    content_type_ciphertext bytea, detected_type_ciphertext bytea,
                    detected_service_ciphertext bytea, asset_type_ciphertext bytea)
            """)
            cur.execute("""
                CREATE TEMP TABLE file_v2_records (
                    file_id text, vault_id text, verification_state text,
                    lifecycle_state text, migrating_legacy boolean)
            """)
            cur.execute("""
                CREATE TEMP TABLE vault_items (
                    id integer PRIMARY KEY, vault_id uuid,
                    item_type text, service text,
                    item_type_ciphertext bytea, service_ciphertext bytea,
                    encrypted_data text, payload_ciphertext bytea)
            """)
            cur.execute("""
                CREATE TEMP TABLE notifications (
                    id integer PRIMARY KEY, vault_id uuid,
                    title text, body text, metadata text,
                    title_ciphertext bytea, body_ciphertext bytea,
                    metadata_ciphertext bytea)
            """)
            cur.execute("""
                CREATE TEMP TABLE vault_ai_memory (
                    id integer PRIMARY KEY, vault_id uuid,
                    memory_key text, memory_value text,
                    memory_normalized_key text, payload_ciphertext bytea,
                    memory_record_id text)
            """)
        self.conn.commit()

    def tearDown(self):
        for item in reversed(self.patches):
            item.stop()
        self.conn.close()

    def _version(self, table, record_id):
        with self.conn.cursor() as cur:
            cur.execute(
                f"SELECT xmin::text FROM {table} WHERE id=%s", (record_id,),
            )
            return cur.fetchone()[0]

    def _apply(self, table, record_id, version, ciphertext):
        return migration.apply_batch(
            migration.ApplyBatchRequest(
                table=table, zk_proof_token="synthetic-proof",
                rows=[migration.ApplyBatchRow(
                    row_id=record_id, row_version=version,
                    ciphertext=ciphertext,
                )],
            ), self.principal,
        )

    def test_file_batch_selects_only_clean_complete_unstaged_rows(self):
        with self.conn.cursor() as cur:
            cur.execute("""
                INSERT INTO uploaded_files
                    (id,vault_id,upload_status,file_name,file_name_ciphertext)
                VALUES
                    ('clean',%s,'complete','clean name',NULL),
                    ('mismatch',%s,'complete','new name',%s),
                    ('verified',%s,'complete','v2 name',NULL),
                    ('staged',%s,'complete','staged name',NULL),
                    ('pending',%s,'uploading','pending name',NULL),
                    ('other',%s,'complete','other name',NULL)
            """, (self.vault_id, self.vault_id, ENVELOPE,
                  self.vault_id, self.vault_id, self.vault_id, str(uuid4())))
            cur.execute("""
                INSERT INTO file_v2_records
                    (file_id,vault_id,verification_state,lifecycle_state)
                VALUES ('verified',%s,'client_verified','client_v2_ready'),
                       ('staged',%s,'not_verified','file_v2_written')
            """, (self.vault_id, self.vault_id))
        self.conn.commit()
        batch = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), self.principal,
        )
        self.assertEqual(batch.table, "uploaded_files")
        self.assertEqual([row["row_id"] for row in batch.rows], ["clean"])

    def test_generic_file_apply_preserves_existing_and_v2_stages(self):
        with self.conn.cursor() as cur:
            cur.execute("""
                INSERT INTO uploaded_files
                    (id,vault_id,upload_status,file_name,file_name_ciphertext)
                VALUES ('mismatch',%s,'complete','new name',%s),
                       ('verified',%s,'complete','v2 name',NULL),
                       ('staged',%s,'complete','staged name',NULL),
                       ('clean',%s,'complete','clean name',NULL),
                       ('race',%s,'complete','race name',NULL)
            """, (self.vault_id, ENVELOPE, self.vault_id,
                  self.vault_id, self.vault_id, self.vault_id))
            cur.execute("""
                INSERT INTO file_v2_records
                    (file_id,vault_id,verification_state,lifecycle_state)
                VALUES ('verified',%s,'client_verified','client_v2_ready'),
                       ('staged',%s,'not_verified','file_v2_written')
            """, (self.vault_id, self.vault_id))
        self.conn.commit()
        mismatch_version = self._version("uploaded_files", "mismatch")
        verified_version = self._version("uploaded_files", "verified")
        staged_version = self._version("uploaded_files", "staged")
        clean_version = self._version("uploaded_files", "clean")
        race_version = self._version("uploaded_files", "race")
        for record_id, version in (
            ("mismatch", mismatch_version), ("verified", verified_version),
            ("staged", staged_version),
        ):
            result = self._apply(
                "uploaded_files", record_id, version,
                {"file_name_ciphertext": ENCODED},
            )
            self.assertEqual((result.applied, result.skipped), (0, 1))
        with self.conn.cursor() as cur:
            cur.execute("""
                UPDATE uploaded_files SET file_name_ciphertext=%s
                 WHERE id='race'
            """, (ENVELOPE,))
        self.conn.commit()
        raced = self._apply(
            "uploaded_files", "race", race_version,
            {"file_name_ciphertext": ENCODED},
        )
        self.assertEqual((raced.applied, raced.skipped), (0, 1))
        clean = self._apply(
            "uploaded_files", "clean", clean_version,
            {"file_name_ciphertext": ENCODED},
        )
        self.assertEqual((clean.applied, clean.skipped), (1, 0))
        with self.conn.cursor() as cur:
            cur.execute("""
                SELECT id,file_name,file_name_ciphertext
                  FROM uploaded_files ORDER BY id
            """)
            states = {name: (plain, bytes(cipher) if cipher else None)
                      for name, plain, cipher in cur.fetchall()}
        self.assertEqual(states["mismatch"], ("new name", ENVELOPE))
        self.assertEqual(states["verified"], ("v2 name", None))
        self.assertEqual(states["staged"], ("staged name", None))
        self.assertEqual(states["race"], ("race name", ENVELOPE))
        self.assertEqual(states["clean"], (None, ENVELOPE))
        with self.conn.cursor() as cur:
            cur.execute("SELECT file_id FROM file_v2_records "
                        "WHERE file_id='staged' AND vault_id=%s",
                        (self.vault_id,))
            self.assertEqual(cur.fetchone(), ("staged",))

    def test_generic_item_and_notification_targets_are_immutable(self):
        with self.conn.cursor() as cur:
            cur.execute("""
                INSERT INTO vault_items
                    (id,vault_id,item_type,item_type_ciphertext)
                VALUES (1,%s,'login',%s), (2,%s,'note',NULL)
            """, (self.vault_id, ENVELOPE, self.vault_id))
            cur.execute("""
                INSERT INTO notifications
                    (id,vault_id,title,title_ciphertext)
                VALUES (1,%s,'new title',%s), (2,%s,'clean title',NULL)
            """, (self.vault_id, ENVELOPE, self.vault_id))
        self.conn.commit()
        for table, cipher_col in (
            ("vault_items", "item_type_ciphertext"),
            ("notifications", "title_ciphertext"),
        ):
            protected = self._apply(
                table, 1, self._version(table, 1), {cipher_col: ENCODED},
            )
            self.assertEqual((protected.applied, protected.skipped), (0, 1))
            clean = self._apply(
                table, 2, self._version(table, 2), {cipher_col: ENCODED},
            )
            self.assertEqual((clean.applied, clean.skipped), (1, 0))
            with self.conn.cursor() as cur:
                cur.execute(
                    f"SELECT {('item_type' if table == 'vault_items' else 'title')},"
                    f"{cipher_col} FROM {table} WHERE id=1",
                )
                plain, cipher = cur.fetchone()
            self.assertIsNotNone(plain)
            self.assertEqual(bytes(cipher), ENVELOPE)

    def test_inconsistent_file_and_item_do_not_stall_clean_notification(self):
        with self.conn.cursor() as cur:
            cur.execute("""
                INSERT INTO uploaded_files
                    (id,vault_id,upload_status,file_name,file_name_ciphertext)
                VALUES ('mismatch',%s,'complete','new name',%s)
            """, (self.vault_id, ENVELOPE))
            cur.execute("""
                INSERT INTO vault_items
                    (id,vault_id,item_type,item_type_ciphertext)
                VALUES (1,%s,'login',%s)
            """, (self.vault_id, ENVELOPE))
            cur.execute("""
                INSERT INTO notifications (id,vault_id,title)
                VALUES (1,%s,'synthetic notice')
            """, (self.vault_id,))
        self.conn.commit()
        batch = migration.next_batch(
            migration.NextBatchRequest(zk_proof_token="synthetic-proof"),
            Response(), self.principal,
        )
        self.assertEqual(batch.table, "notifications")
        self.assertEqual([row["row_id"] for row in batch.rows], [1])
        with self.conn.cursor() as cur:
            cur.execute("SELECT file_name,file_name_ciphertext "
                        "FROM uploaded_files WHERE id='mismatch'")
            plain, cipher = cur.fetchone()
        self.assertEqual(plain, "new name")
        self.assertEqual(bytes(cipher), ENVELOPE)


if __name__ == "__main__":
    unittest.main()
