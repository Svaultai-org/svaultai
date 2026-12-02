"""Disposable PostgreSQL coverage for FILE_V2 manifest quota accounting.

Set TEST_DATABASE_URL to a disposable database. Every case uses a unique
synthetic schema and drops it afterward; no vault contents are read.
"""

import base64
import importlib.util
import os
import uuid
from contextlib import closing
from pathlib import Path
from types import SimpleNamespace

import psycopg2
import pytest
from fastapi import HTTPException

os.environ.setdefault("DATABASE_URL", "postgresql://fixture.invalid/test")

from routes import file_v2_new_upload_routes as publishing  # noqa: E402
from routes import file_v2_routes as staging  # noqa: E402


@pytest.fixture
def database(monkeypatch):
    if not os.getenv("TEST_DATABASE_URL"):
        pytest.skip("disposable PostgreSQL TEST_DATABASE_URL required")
    schema = "manifest_quota_test_" + uuid.uuid4().hex[:12]
    account, vault, accountless, session, orphan_vault = (
        str(uuid.uuid4()) for _ in range(5)
    )

    def connect():
        return psycopg2.connect(
            os.environ["TEST_DATABASE_URL"],
            options=f"-c search_path={schema},public",
        )

    admin = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    admin.autocommit = True
    try:
        with admin.cursor() as cur:
            cur.execute(f'CREATE SCHEMA "{schema}"')
        conn = connect()
        try:
            with conn.cursor() as cur:
                cur.execute("CREATE TABLE accounts (account_id UUID PRIMARY KEY)")
                cur.execute("""CREATE TABLE vaults (
                    vault_id UUID PRIMARY KEY, account_id UUID,
                    total_bytes BIGINT NOT NULL DEFAULT 0)""")
                cur.execute("""CREATE TABLE account_storage_totals (
                    account_id UUID PRIMARY KEY, encrypted_bytes BIGINT NOT NULL,
                    last_recomputed TIMESTAMPTZ DEFAULT NOW())""")
                cur.execute("""CREATE TABLE file_v2_records (
                    file_id TEXT PRIMARY KEY, vault_id TEXT NOT NULL,
                    crypto_version TEXT NOT NULL,
                    manifest_ciphertext BYTEA NOT NULL,
                    total_bytes BIGINT NOT NULL, chunk_size INTEGER NOT NULL,
                    chunk_count INTEGER NOT NULL,
                    lifecycle_state TEXT NOT NULL DEFAULT 'file_v2_written',
                    verification_state TEXT NOT NULL DEFAULT 'not_verified',
                    migrating_legacy BOOLEAN NOT NULL DEFAULT FALSE,
                    migration_metadata_version INTEGER NOT NULL DEFAULT 1,
                    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW())""")
                cur.execute("""CREATE TABLE file_v2_chunks (
                    file_id TEXT REFERENCES file_v2_records(file_id) ON DELETE CASCADE,
                    chunk_index INTEGER NOT NULL, ciphertext BYTEA NOT NULL,
                    PRIMARY KEY (file_id,chunk_index))""")
                cur.execute("""CREATE TABLE uploaded_files (
                    id TEXT PRIMARY KEY, vault_id UUID NOT NULL,
                    file_size BIGINT NOT NULL, encrypted_file_data TEXT,
                    file_name TEXT, content_type TEXT,
                    saved_name TEXT, detected_type TEXT,
                    detected_service TEXT, asset_type TEXT,
                    relative_path TEXT, extracted_text TEXT,
                    file_name_ciphertext TEXT, saved_name_ciphertext TEXT,
                    content_type_ciphertext TEXT,
                    detected_type_ciphertext TEXT,
                    detected_service_ciphertext TEXT,
                    asset_type_ciphertext TEXT,
                    storage_mode TEXT NOT NULL DEFAULT 'inline',
                    upload_status TEXT NOT NULL DEFAULT 'complete')""")
                cur.execute("""CREATE TABLE auth_sessions (
                    token_id UUID PRIMARY KEY, vault_id UUID NOT NULL,
                    file_v2_reader_capable BOOLEAN NOT NULL,
                    revoked_at TIMESTAMPTZ, expires_at TIMESTAMPTZ NOT NULL)""")
                cur.execute("INSERT INTO accounts VALUES (%s)", (account,))
                cur.execute("INSERT INTO vaults VALUES (%s,%s,5),(%s,NULL,0)",
                            (vault, account, accountless))
                cur.execute("INSERT INTO account_storage_totals VALUES (%s,999,NOW())",
                            (account,))
                cur.execute("""INSERT INTO file_v2_records
                    (file_id,vault_id,crypto_version,manifest_ciphertext,
                     total_bytes,chunk_size,chunk_count)
                    VALUES ('existing',%s,'client_mvk_v2',%s,0,1024,0)""",
                            (vault, b"e" * 29))
                cur.execute("""INSERT INTO file_v2_records
                    (file_id,vault_id,crypto_version,manifest_ciphertext,
                     total_bytes,chunk_size,chunk_count)
                    VALUES ('orphan-existing',%s,'client_mvk_v2',%s,0,1024,0)""",
                            (orphan_vault, b"o" * 17))
                cur.execute("""INSERT INTO auth_sessions VALUES
                    (%s,%s,TRUE,NULL,NOW()+INTERVAL '1 hour')""",
                            (session, vault))
            conn.commit()
            path = Path(__file__).parent / "migrations" / "versions" / "0089_file_v2_manifest_quota.py"
            spec = importlib.util.spec_from_file_location("manifest_quota_migration", path)
            migration = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(migration)
            with conn.cursor() as cur:
                monkeypatch.setattr(migration.op, "execute", cur.execute)
                migration.upgrade()
            conn.commit()
        finally:
            conn.close()
        yield SimpleNamespace(connect=connect, account=account, vault=vault,
                              accountless=accountless, session=session,
                              orphan_vault=orphan_vault)
    finally:
        with admin.cursor() as cur:
            cur.execute(f'DROP SCHEMA IF EXISTS "{schema}" CASCADE')
        admin.close()


def _totals(db):
    with closing(db.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("SELECT total_bytes FROM vaults WHERE vault_id=%s", (db.vault,))
        vault_used = cur.fetchone()[0]
        cur.execute("SELECT encrypted_bytes FROM account_storage_totals WHERE account_id=%s",
                    (db.account,))
        account_used = cur.fetchone()[0]
        return vault_used, account_used


def _encoded(value):
    return base64.urlsafe_b64encode(value).decode().rstrip("=")


def _manifest(file_id, ciphertext=b"m" * 29, total=0):
    return staging.Manifest(
        file_id=file_id, crypto_version="client_mvk_v2",
        manifest_ciphertext=_encoded(ciphertext), total_bytes=total,
        chunk_size=1024, chunk_count=1 if total else 0,
    )


def _patch_routes(monkeypatch, db, limit):
    monkeypatch.setattr(staging, "get_db", db.connect)
    monkeypatch.setattr(staging, "_enabled", lambda _write=False: None)
    monkeypatch.setattr(staging, "_new_files_enabled", lambda: True)
    monkeypatch.setattr(staging, "require_content_write", lambda _principal: None)
    monkeypatch.setattr(publishing, "get_db", db.connect)
    monkeypatch.setattr(publishing, "_enabled", lambda _write=False: None)
    monkeypatch.setattr(publishing, "_new_upload_enabled", lambda: None)
    monkeypatch.setattr(publishing, "require_content_write", lambda _principal: None)
    monkeypatch.setattr(publishing, "is_vault_zk_adopted", lambda _vault: True)
    monkeypatch.setattr(publishing, "consume_recent_zk_proof", lambda *_: None)
    import vault_relationship_graph
    import vault_chat_active_entity
    import vault_tool_result_cache
    monkeypatch.setattr(vault_relationship_graph, "cleanup_relationships_for_file",
                        lambda *_: None)
    monkeypatch.setattr(vault_chat_active_entity,
                        "clear_active_entity_if_matches_file", lambda *_: None)
    monkeypatch.setattr(vault_tool_result_cache, "invalidate_for_event",
                        lambda **_: None)
    import billing
    monkeypatch.setattr(billing, "get_entitlement", lambda _account: SimpleNamespace(
        effective_limit_bytes=limit[0], used_bytes=0,
    ))


def test_backfill_conflict_retry_delete_and_rollback_are_exact(database):
    assert _totals(database) == (34, 34)
    conn = database.connect()
    try:
        with conn.cursor() as cur:
            cur.execute("""INSERT INTO file_v2_records
                (file_id,vault_id,crypto_version,manifest_ciphertext,
                 total_bytes,chunk_size,chunk_count)
                VALUES ('retry',%s,'client_mvk_v2',%s,0,1024,0)
                ON CONFLICT (file_id) DO NOTHING""", (database.vault, b"r" * 31))
        conn.commit()
        assert _totals(database) == (65, 65)
        with conn.cursor() as cur:
            cur.execute("""INSERT INTO file_v2_records
                (file_id,vault_id,crypto_version,manifest_ciphertext,
                 total_bytes,chunk_size,chunk_count)
                VALUES ('retry',%s,'client_mvk_v2',%s,0,1024,0)
                ON CONFLICT (file_id) DO NOTHING""", (database.vault, b"r" * 31))
        conn.commit()
        assert _totals(database) == (65, 65)
        with conn.cursor() as cur:
            cur.execute("UPDATE file_v2_records SET manifest_ciphertext=%s WHERE file_id='retry'",
                        (b"r" * 29,))
        conn.commit()
        assert _totals(database) == (63, 63)
        with conn.cursor() as cur:
            cur.execute("SAVEPOINT trial")
            cur.execute("DELETE FROM file_v2_records WHERE file_id='retry'")
            cur.execute("ROLLBACK TO SAVEPOINT trial")
        conn.commit()
        assert _totals(database) == (63, 63)
        with conn.cursor() as cur:
            cur.execute("DELETE FROM file_v2_records WHERE file_id='retry'")
        conn.commit()
        assert _totals(database) == (34, 34)
    finally:
        conn.close()


def test_historical_orphans_survive_without_charge_but_new_ones_fail(database):
    assert _totals(database) == (34, 34)
    with closing(database.connect()) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT vault_id, OCTET_LENGTH(manifest_ciphertext) "
                        "FROM file_v2_records WHERE file_id='orphan-existing'")
            assert cur.fetchone() == (database.orphan_vault, 17)
            with pytest.raises(psycopg2.errors.ForeignKeyViolation):
                cur.execute("UPDATE file_v2_records SET manifest_ciphertext=%s "
                            "WHERE file_id='orphan-existing'", (b"g" * 18,))
        conn.rollback()
        with conn.cursor() as cur:
            cur.execute("UPDATE file_v2_records SET manifest_ciphertext=%s "
                        "WHERE file_id='orphan-existing'", (b"s" * 8,))
        conn.commit()
        assert _totals(database) == (34, 34)
        for file_id, ciphertext in (("orphan-new", b"n" * 8),
                                    ("orphan-empty", b"")):
            with conn.cursor() as cur:
                with pytest.raises(psycopg2.errors.ForeignKeyViolation):
                    cur.execute("""INSERT INTO file_v2_records
                        (file_id,vault_id,crypto_version,manifest_ciphertext,
                         total_bytes,chunk_size,chunk_count)
                        VALUES (%s,%s,'client_mvk_v2',%s,0,1024,0)""",
                                (file_id, database.orphan_vault, ciphertext))
            conn.rollback()
        with conn.cursor() as cur:
            cur.execute("DELETE FROM file_v2_records WHERE file_id='orphan-existing'")
            assert cur.rowcount == 1
            cur.execute("SELECT COUNT(*) FROM file_v2_records "
                        "WHERE vault_id=%s", (database.orphan_vault,))
            assert cur.fetchone()[0] == 0
        conn.commit()
    assert _totals(database) == (34, 34)


def test_quota_reserves_manifest_and_content_then_releases_on_delete(database, monkeypatch):
    limit = [66]
    _patch_routes(monkeypatch, database, limit)
    file_id = str(uuid.uuid4())
    principal = {"vault_id": database.vault, "token_id": database.session,
                 "file_v2_reader_capable": True}
    payload = _manifest(file_id, total=3)
    assert staging.create_manifest(payload, principal)["file_id"] == file_id
    assert _totals(database) == (63, 63)  # manifest charged; content reserved
    assert staging.create_manifest(payload, principal)["file_id"] == file_id
    assert _totals(database) == (63, 63)  # idempotent retry

    with pytest.raises(HTTPException) as denied:
        staging.create_manifest(_manifest(str(uuid.uuid4())), principal)
    assert denied.value.status_code == 413
    assert _totals(database) == (63, 63)  # rejected insert rolled back

    staging.put_chunk(staging.Chunk(file_id=file_id, chunk_index=0,
                                   ciphertext=_encoded(b"c" * 32)), principal)
    assert publishing.publish_new_file(file_id, publishing.PublishNewFile(confirm=True),
                                       principal)["status"] == "published"
    assert _totals(database) == (66, 66)  # content now committed too
    assert publishing.delete_new_file(file_id, publishing.DeleteNewFile(
        confirm=True, zk_proof_token="synthetic-proof"), principal)["deleted"] is True
    assert _totals(database) == (34, 34)
    staged_id = str(uuid.uuid4())
    staging.create_manifest(_manifest(staged_id), principal)
    assert _totals(database) == (63, 63)
    assert staging.delete_file(staged_id, principal)["deleted"] is True
    assert _totals(database) == (34, 34)


def test_zero_byte_manifest_cannot_bypass_account_or_accountless_quota(database, monkeypatch):
    limit = [34 + 65_535]
    _patch_routes(monkeypatch, database, limit)
    oversized = _manifest(str(uuid.uuid4()), ciphertext=b"x" * 65_536)
    with pytest.raises(HTTPException) as denied:
        staging.create_manifest(oversized, {"vault_id": database.vault})
    assert denied.value.status_code == 413
    assert _totals(database) == (34, 34)
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("SELECT COUNT(*) FROM file_v2_records WHERE vault_id=%s",
                    (database.vault,))
        assert cur.fetchone()[0] == 1  # only the backfilled historical record

    monkeypatch.setattr(staging, "MAX_VAULT_BYTES", 28)
    with pytest.raises(HTTPException) as denied:
        staging.create_manifest(_manifest(str(uuid.uuid4())),
                                {"vault_id": database.accountless})
    assert denied.value.status_code == 413
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("SELECT total_bytes FROM vaults WHERE vault_id=%s",
                    (database.accountless,))
        assert cur.fetchone()[0] == 0


def test_legacy_manifest_must_respect_pending_new_file_reservation(database, monkeypatch):
    limit = [75]
    _patch_routes(monkeypatch, database, limit)
    principal = {"vault_id": database.vault}
    staged_id = str(uuid.uuid4())
    staging.create_manifest(_manifest(staged_id, total=10), principal)
    assert _totals(database) == (63, 63)

    legacy_id = str(uuid.uuid4())
    source = {field: None for field in staging.FILE_SOURCE_FIELDS}
    source.update(encrypted_file_data="synthetic-legacy-ciphertext", file_size=0)
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("""INSERT INTO uploaded_files
            (id,vault_id,file_size,encrypted_file_data) VALUES (%s,%s,0,%s)""",
                    (legacy_id, database.vault, source["encrypted_file_data"]))
    payload = staging.Manifest(
        file_id=legacy_id, crypto_version="client_mvk_v2",
        manifest_ciphertext=_encoded(b"l" * 8), total_bytes=0,
        chunk_size=1024, chunk_count=0, migrating_legacy=True,
        source_snapshot=staging.legacy_source_snapshot(
            "file", source, vault_id=database.vault, record_id=legacy_id,
        ),
    )
    with pytest.raises(HTTPException) as denied:
        staging.create_manifest(payload, principal)
    assert denied.value.status_code == 413
    assert _totals(database) == (63, 63)
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("SELECT COUNT(*) FROM file_v2_records WHERE file_id=%s",
                    (legacy_id,))
        assert cur.fetchone()[0] == 0


def test_account_reservation_spans_vaults(database, monkeypatch):
    limit = [74]
    _patch_routes(monkeypatch, database, limit)
    other_vault = str(uuid.uuid4())
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("INSERT INTO vaults VALUES (%s,%s,0)",
                    (other_vault, database.account))
    staging.create_manifest(_manifest(str(uuid.uuid4()), total=10),
                            {"vault_id": database.vault})
    assert _totals(database) == (63, 63)
    with pytest.raises(HTTPException) as denied:
        staging.create_manifest(_manifest(str(uuid.uuid4()), ciphertext=b"ab"),
                                {"vault_id": other_vault})
    assert denied.value.status_code == 413
    assert _totals(database) == (63, 63)
    with closing(database.connect()) as conn, conn, conn.cursor() as cur:
        cur.execute("SELECT total_bytes FROM vaults WHERE vault_id=%s",
                    (other_vault,))
        assert cur.fetchone()[0] == 0
