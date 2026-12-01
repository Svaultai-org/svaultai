"""Run with TEST_DATABASE_URL set to a disposable PostgreSQL database.

This exercises the migration and the actual row trigger, including the
one-time historical backfill and quota rejection. It rolls the schema back.
"""

import importlib.util
import os
import uuid
from pathlib import Path

import psycopg2
import pytest


@pytest.mark.skipif(not os.getenv("TEST_DATABASE_URL"),
                    reason="disposable PostgreSQL TEST_DATABASE_URL required")
def test_extracted_text_backfill_and_atomic_quota(monkeypatch):
    migration_path = (Path(__file__).parent / "migrations" / "versions" /
                      "0066_extracted_text_quota.py")
    spec = importlib.util.spec_from_file_location("derivative_quota_migration",
                                                  migration_path)
    migration = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(migration)

    account = str(uuid.uuid4())
    vault = str(uuid.uuid4())
    schema = "derivative_quota_test_" + uuid.uuid4().hex[:12]
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    try:
        cur = conn.cursor()
        cur.execute(f'CREATE SCHEMA "{schema}"')
        cur.execute("SELECT set_config('search_path', %s, true)",
                    (schema + ", public",))
        cur.execute("CREATE TABLE accounts (account_id UUID PRIMARY KEY)")
        cur.execute("""CREATE TABLE vaults (
            vault_id UUID PRIMARY KEY, account_id UUID,
            total_bytes BIGINT NOT NULL DEFAULT 0)""")
        cur.execute("""CREATE TABLE uploaded_files (
            id TEXT PRIMARY KEY, vault_id UUID NOT NULL REFERENCES vaults(vault_id)
                ON DELETE CASCADE,
            file_size BIGINT NOT NULL, extracted_text TEXT)""")
        cur.execute("""CREATE TABLE account_storage_totals (
            account_id UUID PRIMARY KEY, encrypted_bytes BIGINT NOT NULL,
            last_recomputed TIMESTAMPTZ DEFAULT NOW())""")
        cur.execute("CREATE TABLE storage_pricing (key TEXT PRIMARY KEY, value BIGINT)")
        cur.execute("""CREATE TABLE account_subscriptions (
            account_id UUID PRIMARY KEY, storage_bytes_grant BIGINT,
            storage_bytes_grant_expires_at TIMESTAMPTZ)""")
        cur.execute("""CREATE TABLE billing_entitlements (
            entitlement_id UUID PRIMARY KEY, account_id UUID,
            entitlement_family TEXT, provider TEXT, verification_state TEXT,
            status TEXT, current_period_end TIMESTAMPTZ,
            entitlement_bytes BIGINT, created_at TIMESTAMPTZ,
            external_purchase_id TEXT)""")
        cur.execute("""CREATE TABLE billing_provider_ownership (
            account_id UUID, entitlement_family TEXT, current_provider TEXT,
            current_entitlement_id UUID)""")
        cur.execute("INSERT INTO accounts VALUES (%s)", (account,))
        cur.execute("INSERT INTO vaults VALUES (%s, %s, 5)", (vault, account))
        cur.execute("INSERT INTO uploaded_files VALUES ('old', %s, 5, 'hello')",
                    (vault,))
        cur.execute("INSERT INTO account_storage_totals VALUES (%s, 999, NOW())",
                    (account,))
        cur.execute("INSERT INTO storage_pricing VALUES ('included_bytes', 20)")

        monkeypatch.setattr(migration.op, "execute", cur.execute)
        migration.upgrade()

        def totals():
            cur.execute("SELECT total_bytes FROM vaults WHERE vault_id=%s", (vault,))
            vault_used = cur.fetchone()[0]
            cur.execute("SELECT encrypted_bytes FROM account_storage_totals "
                        "WHERE account_id=%s", (account,))
            return vault_used, cur.fetchone()[0]

        assert totals() == (10, 10)
        cur.execute("INSERT INTO uploaded_files VALUES ('new', %s, 0, '12345')",
                    (vault,))
        assert totals() == (15, 15)
        cur.execute("UPDATE uploaded_files SET extracted_text='12345678' "
                    "WHERE id='new'")
        assert totals() == (18, 18)
        cur.execute("DELETE FROM uploaded_files WHERE id='new'")
        assert totals() == (10, 10)

        cur.execute("SAVEPOINT over_quota")
        with pytest.raises(psycopg2.Error) as exc_info:
            cur.execute("INSERT INTO uploaded_files VALUES "
                        "('too_big', %s, 0, '12345678901')", (vault,))
        assert exc_info.value.pgcode == "23514"
        cur.execute("ROLLBACK TO SAVEPOINT over_quota")
        assert totals() == (10, 10)
        cur.execute("SELECT COUNT(*) FROM uploaded_files WHERE id='too_big'")
        assert cur.fetchone()[0] == 0

        # An older write path can leave the auxiliary account counter below
        # the vault sum if its best-effort ledger bump fails. The trigger must
        # still reject a derivative that would cross the true quota.
        cur.execute("SAVEPOINT stale_counter")
        cur.execute("UPDATE account_storage_totals SET encrypted_bytes=0 "
                    "WHERE account_id=%s", (account,))
        with pytest.raises(psycopg2.Error) as stale_exc:
            cur.execute("INSERT INTO uploaded_files VALUES "
                        "('stale_counter_attempt', %s, 0, '12345678901')",
                        (vault,))
        assert stale_exc.value.pgcode == "23514"
        cur.execute("ROLLBACK TO SAVEPOINT stale_counter")
        assert totals() == (10, 10)
    finally:
        conn.rollback()
        conn.close()
