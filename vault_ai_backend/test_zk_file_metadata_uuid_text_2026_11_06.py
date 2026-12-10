"""Real-PostgreSQL regression for the UUID/text file inventory join.

Set TEST_DATABASE_URL to a disposable database. No production connection is
accepted by the test runner. Tables are temporary and disappear on close.
"""

from __future__ import annotations

import os
import uuid

import psycopg2
import pytest

from fastapi import Response

from routes import (
    auth_zk_routes, vault_metadata_migration_routes,
    zk_metadata_inventory_routes,
)
from auth_local import PIN_FREE_FILE_LIST_OFFER


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"), reason="disposable PostgreSQL required",
)
def test_late_file_label_repair_is_owner_scoped_and_compare_and_swap(monkeypatch):
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    vault_id = str(uuid.uuid4())
    other_id = str(uuid.uuid4())
    envelope = b"\x01" + b"x" * 28
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE uploaded_files (
                    id text PRIMARY KEY, vault_id uuid NOT NULL,
                    upload_status text, created_at timestamptz DEFAULT now(),
                    file_name text, saved_name text, content_type text,
                    detected_type text, detected_service text, asset_type text,
                    file_name_ciphertext bytea, saved_name_ciphertext bytea,
                    content_type_ciphertext bytea, detected_type_ciphertext bytea,
                    detected_service_ciphertext bytea, asset_type_ciphertext bytea,
                    relative_path text
                )
            """)
            cur.execute("""
                CREATE TEMP TABLE file_v2_records (
                    file_id text, vault_id text, lifecycle_state text,
                    verification_state text, migrating_legacy boolean,
                    saved_name_override_ciphertext bytea
                )
            """)
            cur.execute("""
                INSERT INTO uploaded_files
                    (id, vault_id, upload_status, file_name, saved_name,
                     saved_name_ciphertext)
                VALUES ('owner-file', %s::uuid, 'complete', 'old name',
                        'saved name', %s),
                       ('other-file', %s::uuid, 'complete', 'other name',
                        NULL, NULL)
            """, (vault_id, envelope, other_id))
            cur.execute("""
                INSERT INTO file_v2_records
                    (file_id, vault_id, lifecycle_state, verification_state,
                     migrating_legacy)
                VALUES ('owner-file', %s, 'file_v2_written',
                        'not_verified', true)
            """, (vault_id,))
        conn.commit()

        class _NonClosing:
            def cursor(self, **kwargs):
                return conn.cursor(**kwargs)

            def commit(self):
                return conn.commit()

            def rollback(self):
                return conn.rollback()

            def close(self):
                pass

        monkeypatch.setattr(vault_metadata_migration_routes, "get_db",
                            lambda: _NonClosing())
        monkeypatch.setattr(
            vault_metadata_migration_routes,
            "require_recent_zk_proof_on_cursor", lambda *_: None,
        )
        monkeypatch.setattr(
            vault_metadata_migration_routes,
            "consume_recent_zk_proof_on_cursor", lambda *_: None,
        )
        principal = {"vault_id": vault_id}
        response = Response()
        next_payload = vault_metadata_migration_routes.NextBatchRequest(
            zk_proof_token="synthetic-proof",
        )
        batch = vault_metadata_migration_routes.file_repair_next(
            next_payload, response, principal,
        )
        assert response.headers["Cache-Control"] == "no-store"
        assert len(batch["rows"]) == 1
        row = batch["rows"][0]
        assert row["row_id"] == "owner-file"
        assert row["plaintext"] == {
            "file_name": "old name", "saved_name": "saved name",
        }

        apply_row = vault_metadata_migration_routes.FileRepairRow(
            row_id=row["row_id"], row_version=row["row_version"],
            ciphertext={"file_name_ciphertext":
                        vault_metadata_migration_routes.base64.urlsafe_b64encode(
                            envelope).decode().rstrip("=")},
            existing_ciphertext=row["existing_ciphertext"],
        )
        apply_payload = vault_metadata_migration_routes.FileRepairApplyRequest(
            zk_proof_token="synthetic-proof", rows=[apply_row],
        )
        # Same field shape, different row version: old generic migration
        # could erase the newer value, while this route must skip it.
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name='new name' "
                        "WHERE id='owner-file'")
        conn.commit()
        stale = vault_metadata_migration_routes.file_repair_apply(
            apply_payload, principal,
        )
        assert (stale.applied, stale.skipped) == (0, 1)
        with conn.cursor() as cur:
            cur.execute("SELECT file_name, file_name_ciphertext FROM "
                        "uploaded_files WHERE id='owner-file'")
            assert cur.fetchone() == ("new name", None)

        current = vault_metadata_migration_routes.file_repair_next(
            next_payload, Response(), principal,
        )["rows"][0]
        apply_payload.rows[0].row_version = current["row_version"]
        applied = vault_metadata_migration_routes.file_repair_apply(
            apply_payload, principal,
        )
        assert (applied.applied, applied.skipped) == (1, 0)
        with conn.cursor() as cur:
            cur.execute("SELECT file_name, saved_name, file_name_ciphertext, "
                        "saved_name_ciphertext FROM uploaded_files "
                        "WHERE id='owner-file'")
            row = cur.fetchone()
            assert row[:2] == (None, None)
            assert tuple(bytes(value) for value in row[2:]) == (
                envelope, envelope,
            )
            cur.execute("SELECT file_name FROM uploaded_files "
                        "WHERE id='other-file'")
            assert cur.fetchone()[0] == "other name"
            cur.execute("SELECT lifecycle_state, verification_state "
                        "FROM file_v2_records WHERE file_id='owner-file'")
            assert cur.fetchone() == ("file_v2_written", "not_verified")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(conn, vault_id)
    finally:
        conn.close()


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"), reason="disposable PostgreSQL required",
)
def test_file_list_offer_and_inventory_match_schema_0056_types(monkeypatch):
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    vault_id = str(uuid.uuid4())
    with conn.cursor() as cur:
        cur.execute("""
            CREATE TEMP TABLE uploaded_files (
                id text PRIMARY KEY, vault_id uuid NOT NULL,
                file_size bigint, storage_mode text, upload_status text,
                chunk_size integer, chunk_count integer,
                needs_naming boolean, autosaved_secret boolean,
                file_name_ciphertext bytea, saved_name_ciphertext bytea,
                content_type_ciphertext bytea, detected_type_ciphertext bytea,
                detected_service_ciphertext bytea, asset_type_ciphertext bytea,
                encrypted_file_data text, created_at timestamptz,
                file_name text, saved_name text, content_type text, detected_type text,
                detected_service text, asset_type text, relative_path text,
                cloud_ai_analysis_consent_at timestamptz
            )
        """)
        cur.execute("""
            CREATE TEMP TABLE file_v2_records (
                file_id text, vault_id text,
                saved_name_override_ciphertext bytea,
                lifecycle_state text, verification_state text,
                name_version integer, migrating_legacy boolean
            )
        """)
        cur.execute("""
            INSERT INTO uploaded_files (
                id, vault_id, file_size, storage_mode, upload_status,
                needs_naming, autosaved_secret, file_name_ciphertext,
                encrypted_file_data, created_at
            ) VALUES (%s, %s::uuid, 14, 'inline', 'complete',
                      true, false, %s, 'ciphertext', NOW())
        """, ("synthetic-file", vault_id, b"synthetic-encrypted-label"))
        cur.execute("""
            INSERT INTO uploaded_files (
                id, vault_id, file_size, storage_mode, upload_status,
                needs_naming, autosaved_secret, file_name_ciphertext,
                encrypted_file_data, created_at
            ) VALUES (%s, %s::uuid, 14, 'inline', 'incomplete',
                      false, false, NULL, 'ciphertext', NOW())
        """, ("unfinished-file", vault_id))
        cur.execute("""
            INSERT INTO file_v2_records (
                file_id, vault_id, lifecycle_state, verification_state,
                migrating_legacy
            ) VALUES (%s, %s, 'file_v2_written', 'not_verified', true)
        """, ("synthetic-file", vault_id))
    conn.commit()

    try:
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is True
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id,
        ) is True
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, chunked_route_enabled=False,
        ) is True
        monkeypatch.setenv("VAULTAI_ZK_METADATA_INVENTORY_ENABLED", "true")
        monkeypatch.setattr(
            zk_metadata_inventory_routes, "is_vault_zk_adopted",
            lambda candidate: candidate == vault_id,
        )
        monkeypatch.setattr(
            zk_metadata_inventory_routes, "get_db", lambda: conn,
        )
        result = zk_metadata_inventory_routes.file_metadata_inventory(
            after_file_id="", limit=100,
            principal={"vault_id": vault_id},
        )
        assert len(result["records"]) == 1
        assert result["records"][0]["file_id"] == "synthetic-file"
        assert result["records"][0]["needs_naming"] is True
        assert result["records"][0]["lifecycle_state"] == "file_v2_written"
    finally:
        if not conn.closed:
            conn.close()


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"), reason="disposable PostgreSQL required",
)
def test_file_list_offer_rejects_missing_labels_and_new_v2(monkeypatch):
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    vault_id = str(uuid.uuid4())
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE uploaded_files (
                    id text, vault_id uuid, upload_status text, file_size bigint,
                    storage_mode text, encrypted_file_data text,
                    chunk_size integer, chunk_count integer,
                    file_name text, file_name_ciphertext bytea, saved_name text,
                    saved_name_ciphertext bytea, content_type text,
                    content_type_ciphertext bytea, detected_type text,
                    detected_type_ciphertext bytea, detected_service text,
                    detected_service_ciphertext bytea, asset_type text,
                    asset_type_ciphertext bytea, relative_path text
                )
            """)
            cur.execute("""
                CREATE TEMP TABLE file_v2_records (
                    file_id text, vault_id text, verification_state text,
                    lifecycle_state text, migrating_legacy boolean,
                    crypto_version text, total_bytes bigint,
                    chunk_size integer, chunk_count integer,
                    saved_name_override_ciphertext bytea
                )
            """)
            cur.execute("""
                INSERT INTO uploaded_files
                    (id, vault_id, upload_status, file_size, storage_mode,
                     encrypted_file_data)
                VALUES ('synthetic-file', %s::uuid, 'complete', 14, 'inline', 'ciphertext')
            """, (vault_id,))
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id,
        ) is True
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, chunked_route_enabled=False,
        ) is True
        with conn.cursor() as cur:
            cur.execute("""
                UPDATE uploaded_files
                   SET storage_mode='chunked', file_size=3,
                       chunk_size=16777216, chunk_count=1,
                       encrypted_file_data=NULL
            """)
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id,
        ) is True
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, chunked_route_enabled=False,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET chunk_size=16777217")
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("""
                UPDATE uploaded_files
                   SET storage_mode='inline', file_size=14,
                       encrypted_file_data='ciphertext'
            """)
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name_ciphertext=%s",
                        (b"synthetic-label",))
            cur.execute("UPDATE uploaded_files SET relative_path='Folder/file.txt'")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET relative_path=NULL")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is True
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET saved_name='AI name'")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET saved_name_ciphertext=%s",
                        (b"synthetic-encrypted-ai-name",))
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET saved_name=NULL")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is True
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name='old-client-name'")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name=NULL")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is True
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name_ciphertext=%s",
                        (b"x" * 4097,))
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET file_name_ciphertext=%s",
                        (b"synthetic-label",))
            cur.execute("UPDATE uploaded_files SET id=%s", ("x" * 129,))
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET id='synthetic-file'")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is True
        with conn.cursor() as cur:
            cur.execute("""
                INSERT INTO file_v2_records
                    (vault_id, verification_state, migrating_legacy)
                VALUES (%s, 'not_verified', false)
            """, (vault_id,))
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id,
        ) is False
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id,
        ) is False
    finally:
        conn.close()


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"), reason="disposable PostgreSQL required",
)
def test_signed_mixed_v2_file_offer_requires_consistent_ready_marker(monkeypatch):
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    vault_id = str(uuid.uuid4())
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE uploaded_files (
                    id text PRIMARY KEY, vault_id uuid, file_size bigint,
                    storage_mode text, upload_status text, chunk_size integer,
                    chunk_count integer, needs_naming boolean,
                    autosaved_secret boolean, encrypted_file_data text,
                    created_at timestamptz, file_name text, saved_name text,
                    content_type text, detected_type text,
                    detected_service text, asset_type text, relative_path text,
                    cloud_ai_analysis_consent_at timestamptz,
                    file_name_ciphertext bytea, saved_name_ciphertext bytea,
                    content_type_ciphertext bytea, detected_type_ciphertext bytea,
                    detected_service_ciphertext bytea, asset_type_ciphertext bytea
                )
            """)
            cur.execute("""
                CREATE TEMP TABLE file_v2_records (
                    file_id text, vault_id text, crypto_version text,
                    total_bytes bigint, chunk_size integer,
                    chunk_count integer, lifecycle_state text,
                    verification_state text, migrating_legacy boolean,
                    saved_name_override_ciphertext bytea,
                    name_version integer
                )
            """)
            cur.execute("""
                INSERT INTO uploaded_files
                    (id, vault_id, file_size, storage_mode, upload_status,
                     encrypted_file_data, file_name_ciphertext, created_at)
                VALUES ('older-file', %s::uuid, 14, 'inline', 'complete',
                        'legacy-ciphertext', %s, NOW()),
                       ('v2-file', %s::uuid, 14, 'inline', 'complete',
                        NULL, NULL, NOW())
            """, (vault_id, b"encrypted-label", vault_id))
            cur.execute("""
                INSERT INTO file_v2_records
                    (file_id, vault_id, crypto_version, total_bytes,
                     chunk_size, chunk_count, lifecycle_state,
                     verification_state, migrating_legacy, name_version)
                VALUES ('v2-file', %s, 'client_mvk_v2', 14, 14, 1,
                        'client_v2_ready', 'client_verified', false, 0)
            """, (vault_id,))
        conn.commit()

        # An older client or disabled V2 route must retain the old gate.
        assert not auth_zk_routes._pin_free_legacy_file_list_ready(conn, vault_id)
        assert not auth_zk_routes._pin_free_legacy_file_download_ready(conn, vault_id)
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, allow_ready_v2=True,
        )

        # Already-published native V2 rows may have inherited the legacy
        # constant default. Descriptive plaintext must still fail the fence.
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET asset_type='file' "
                        "WHERE id='v2-file'")
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        with conn.cursor() as cur:
            cur.execute("UPDATE uploaded_files SET asset_type='document' "
                        "WHERE id='v2-file'")
        assert not auth_zk_routes._pin_free_ready_v2_files_consistent(
            conn, vault_id,
        )
        conn.rollback()

        with conn.cursor() as cur:
            cur.execute("UPDATE file_v2_records SET total_bytes=15")
        assert not auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        assert not auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        conn.rollback()

        # An unpublished V2 upload with no legacy-visible marker must not
        # hide the owner's other files. Its staged bytes remain untouched.
        with conn.cursor() as cur:
            cur.execute("""
                INSERT INTO file_v2_records
                    (file_id, vault_id, crypto_version, total_bytes,
                     chunk_size, chunk_count, lifecycle_state,
                     verification_state, migrating_legacy, name_version)
                VALUES ('unpublished-stage', %s, 'client_mvk_v2', 14, 14, 1,
                        'file_v2_written', 'not_verified', false, 0)
            """, (vault_id,))
        assert auth_zk_routes._pin_free_ready_v2_files_consistent(conn, vault_id)
        assert auth_zk_routes._pin_free_legacy_file_list_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        assert auth_zk_routes._pin_free_legacy_file_download_ready(
            conn, vault_id, allow_ready_v2=True,
        )
        with conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM file_v2_records")
            assert cur.fetchone()[0] == 2
            cur.execute("""
                INSERT INTO uploaded_files (id, vault_id, upload_status,
                                            storage_mode, file_size)
                VALUES ('unpublished-stage', %s::uuid, 'complete', 'inline', 14)
            """, (vault_id,))
        assert not auth_zk_routes._pin_free_ready_v2_files_consistent(
            conn, vault_id,
        )
        conn.rollback()

        monkeypatch.setenv("VAULTAI_ZK_METADATA_INVENTORY_ENABLED", "true")
        monkeypatch.setattr(auth_zk_routes, "pin_free_v2_file_reader_enabled",
                            lambda: True)
        monkeypatch.setattr(zk_metadata_inventory_routes,
                            "is_vault_zk_adopted", lambda _id: True)
        class _NonClosing:
            def cursor(self, **kwargs):
                return conn.cursor(**kwargs)

            def close(self):
                pass

        monkeypatch.setattr(zk_metadata_inventory_routes,
                            "get_db", lambda: _NonClosing())
        result = zk_metadata_inventory_routes.file_metadata_inventory(
            after_file_id="", limit=100, require_legacy_complete=True,
            principal={"vault_id": vault_id,
                       "file_v2_reader_capable": True,
                       "pin_free_read_offers": PIN_FREE_FILE_LIST_OFFER},
        )
        assert {row["file_id"] for row in result["records"]} == {
            "older-file", "v2-file",
        }
        conn.rollback()
        with pytest.raises(zk_metadata_inventory_routes.HTTPException) as exc:
            zk_metadata_inventory_routes.file_metadata_inventory(
                after_file_id="", limit=100, require_legacy_complete=True,
                principal={"vault_id": vault_id,
                           "file_v2_reader_capable": False,
                           "pin_free_read_offers": PIN_FREE_FILE_LIST_OFFER},
            )
        assert exc.value.status_code == 409
    finally:
        conn.close()
