"""Charge stored FILE_V2 manifest ciphertext to vault and account quota.

The file's total_bytes reserves its content while staging and is charged when
published. The separate manifest BYTEA was never charged. Backfill existing
manifests once, then keep their actual stored byte length in the authoritative
vault total. An AFTER trigger ensures ON CONFLICT DO NOTHING retries do not
charge twice and DELETE/rollback release the same bytes transactionally.
"""

from alembic import op


revision = "0089_file_v2_manifest_quota"
down_revision = "0088_retired_memory_pin_oracle_guard"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # The backfill and trigger installation must see one stable set of rows.
    op.execute("LOCK TABLE file_v2_records IN SHARE ROW EXCLUSIVE MODE")
    op.execute("LOCK TABLE vaults IN SHARE ROW EXCLUSIVE MODE")
    op.execute("LOCK TABLE account_storage_totals IN SHARE ROW EXCLUSIVE MODE")
    op.execute("""
        DO $$ BEGIN
          IF EXISTS (
            SELECT 1 FROM file_v2_records f
            LEFT JOIN vaults v ON v.vault_id::TEXT = f.vault_id
            WHERE v.vault_id IS NULL
          ) THEN
            RAISE EXCEPTION 'file_v2_manifest_orphan_requires_review'
              USING ERRCODE = '23503';
          END IF;
        END $$
    """)
    op.execute("""
        WITH manifest_bytes AS (
          SELECT vault_id, SUM(OCTET_LENGTH(manifest_ciphertext))::BIGINT AS bytes
          FROM file_v2_records GROUP BY vault_id
        )
        UPDATE vaults v SET total_bytes = v.total_bytes + m.bytes
        FROM manifest_bytes m WHERE v.vault_id::TEXT = m.vault_id
    """)
    op.execute("""
        INSERT INTO account_storage_totals
            (account_id, encrypted_bytes, last_recomputed)
        SELECT a.account_id, COALESCE(SUM(v.total_bytes), 0)::BIGINT, NOW()
        FROM accounts a LEFT JOIN vaults v ON v.account_id = a.account_id
        GROUP BY a.account_id
        ON CONFLICT (account_id) DO UPDATE
        SET encrypted_bytes = EXCLUDED.encrypted_bytes,
            last_recomputed = NOW()
    """)
    op.execute("""
        CREATE FUNCTION charge_file_v2_manifest_ciphertext()
        RETURNS TRIGGER LANGUAGE plpgsql AS $$
        DECLARE
          old_bytes BIGINT := 0;
          new_bytes BIGINT := 0;
          byte_delta BIGINT;
          owner_vault TEXT;
          owner_account UUID;
        BEGIN
          IF TG_OP <> 'INSERT' THEN
            old_bytes := OCTET_LENGTH(OLD.manifest_ciphertext);
          END IF;
          IF TG_OP <> 'DELETE' THEN
            new_bytes := OCTET_LENGTH(NEW.manifest_ciphertext);
          END IF;
          IF TG_OP = 'UPDATE' AND NEW.vault_id <> OLD.vault_id THEN
            RAISE EXCEPTION 'file_v2_manifest_vault_move_forbidden'
              USING ERRCODE = '23514';
          END IF;
          byte_delta := new_bytes - old_bytes;
          IF byte_delta = 0 THEN
            IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
            RETURN NEW;
          END IF;
          owner_vault := CASE WHEN TG_OP = 'DELETE'
                              THEN OLD.vault_id ELSE NEW.vault_id END;
          UPDATE vaults SET total_bytes = GREATEST(total_bytes + byte_delta, 0)
          WHERE vault_id::TEXT = owner_vault
          RETURNING account_id INTO owner_account;
          IF NOT FOUND THEN
            IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
            RAISE EXCEPTION 'file_v2_manifest_vault_missing'
              USING ERRCODE = '23503';
          END IF;
          IF owner_account IS NOT NULL THEN
            PERFORM 1 FROM accounts WHERE account_id = owner_account FOR UPDATE;
            IF NOT FOUND THEN
              IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
              RAISE EXCEPTION 'file_v2_manifest_account_missing'
                USING ERRCODE = '23503';
            END IF;
            INSERT INTO account_storage_totals
                (account_id, encrypted_bytes, last_recomputed)
            SELECT owner_account, COALESCE(SUM(total_bytes), 0)::BIGINT, NOW()
            FROM vaults WHERE account_id = owner_account
            ON CONFLICT (account_id) DO UPDATE
            SET encrypted_bytes = EXCLUDED.encrypted_bytes,
                last_recomputed = NOW();
          END IF;
          IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
          RETURN NEW;
        END;
        $$
    """)
    op.execute("""
        CREATE TRIGGER file_v2_charge_manifest_ciphertext
        AFTER INSERT OR UPDATE OF manifest_ciphertext, vault_id OR DELETE
        ON file_v2_records FOR EACH ROW
        EXECUTE FUNCTION charge_file_v2_manifest_ciphertext()
    """)


def downgrade() -> None:
    # Without a row-by-row history, reversing a backfill after edits could
    # subtract bytes already removed. Preserve the accurate quota counters.
    raise RuntimeError("FILE_V2 manifest quota cannot be downgraded safely")
