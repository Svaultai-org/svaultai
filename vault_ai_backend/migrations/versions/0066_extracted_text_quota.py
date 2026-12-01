"""Charge stored file text to the same quota as its source file.

The legacy upload charged file_size but did not charge extracted_text.  Text
can be written by the request, four analysis workers, key rotation, and the
legacy-to-V2 retirement path, so the invariant belongs at the database row.
Existing text is charged once before the trigger starts accepting writes.
"""

from alembic import op


revision = "0066_extracted_text_quota"
down_revision = "0065_billing_event_lease"
branch_labels = None
depends_on = None


def upgrade() -> None:
    # Keep the one-time backfill and trigger installation in the same Alembic
    # transaction. These locks exclude writes that could otherwise be counted
    # by neither the backfill nor the trigger.
    op.execute("LOCK TABLE uploaded_files IN SHARE ROW EXCLUSIVE MODE")
    op.execute("LOCK TABLE vaults IN SHARE ROW EXCLUSIVE MODE")
    op.execute("LOCK TABLE account_storage_totals IN SHARE ROW EXCLUSIVE MODE")
    op.execute("""
        WITH text_bytes AS (
            SELECT vault_id, SUM(OCTET_LENGTH(extracted_text))::BIGINT AS bytes
              FROM uploaded_files
             WHERE extracted_text IS NOT NULL
             GROUP BY vault_id
        )
        UPDATE vaults v
           SET total_bytes = v.total_bytes + t.bytes
          FROM text_bytes t
         WHERE v.vault_id = t.vault_id
    """)
    # Also correct historical drift in the auxiliary account ledger. The
    # vault total is the authoritative counter for all existing record kinds.
    op.execute("""
        INSERT INTO account_storage_totals
            (account_id, encrypted_bytes, last_recomputed)
        SELECT a.account_id, COALESCE(SUM(v.total_bytes), 0)::BIGINT, NOW()
          FROM accounts a
          LEFT JOIN vaults v ON v.account_id = a.account_id
         GROUP BY a.account_id
        ON CONFLICT (account_id) DO UPDATE
            SET encrypted_bytes = EXCLUDED.encrypted_bytes,
                last_recomputed = NOW()
    """)
    op.execute("""
        CREATE FUNCTION charge_uploaded_file_extracted_text()
        RETURNS trigger LANGUAGE plpgsql AS $$
        DECLARE
            old_bytes BIGINT := 0;
            new_bytes BIGINT := 0;
            byte_delta BIGINT;
            applied_delta BIGINT;
            owner_vault UUID;
            owner_account UUID;
            old_total BIGINT;
            new_total BIGINT;
            account_used BIGINT;
            committed_used BIGINT;
            included_limit BIGINT;
            storage_grant BIGINT := 0;
            paid_limit BIGINT;
            effective_limit BIGINT;
        BEGIN
            IF TG_OP <> 'INSERT' THEN
                old_bytes := COALESCE(OCTET_LENGTH(OLD.extracted_text), 0);
            END IF;
            IF TG_OP <> 'DELETE' THEN
                new_bytes := COALESCE(OCTET_LENGTH(NEW.extracted_text), 0);
            END IF;
            IF TG_OP = 'UPDATE' AND NEW.vault_id <> OLD.vault_id
               AND (old_bytes <> 0 OR new_bytes <> 0) THEN
                RAISE EXCEPTION USING ERRCODE = '23514',
                    MESSAGE = 'extracted_text_vault_move_forbidden';
            END IF;
            byte_delta := new_bytes - old_bytes;
            IF byte_delta = 0 THEN
                IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
                RETURN NEW;
            END IF;

            -- A single row cannot put an unbounded text value into Postgres.
            -- Existing larger values may be rewritten at the same size or
            -- shrunk, so the migration never makes old data undeletable.
            IF byte_delta > 0 AND new_bytes > 16777216 THEN
                RAISE EXCEPTION USING ERRCODE = '23514',
                    MESSAGE = 'extracted_text_too_large';
            END IF;

            IF TG_OP = 'DELETE' THEN
                owner_vault := OLD.vault_id;
            ELSE
                owner_vault := NEW.vault_id;
            END IF;
            SELECT total_bytes, account_id INTO old_total, owner_account
              FROM vaults WHERE vault_id = owner_vault FOR UPDATE;
            IF NOT FOUND THEN
                -- A cascading vault delete has already removed its parent.
                -- The account ledger is reconciled after that deletion.
                IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
                RAISE EXCEPTION USING ERRCODE = '23503',
                    MESSAGE = 'extracted_text_vault_missing';
            END IF;
            new_total := GREATEST(old_total + byte_delta, 0);
            applied_delta := new_total - old_total;
            UPDATE vaults SET total_bytes = new_total
             WHERE vault_id = owner_vault;

            SELECT COALESCE((SELECT value FROM storage_pricing
                              WHERE key = 'included_bytes'), 1073741824)
              INTO included_limit;
            IF owner_account IS NULL THEN
                effective_limit := included_limit;
                account_used := new_total;
            ELSE
                -- This row update serializes concurrent text additions in
                -- different vaults of the same account. The preceding
                -- migration brings the ledger into line with vault totals.
                INSERT INTO account_storage_totals
                    (account_id, encrypted_bytes, last_recomputed)
                VALUES (owner_account, GREATEST(applied_delta, 0), NOW())
                ON CONFLICT (account_id) DO UPDATE
                    SET encrypted_bytes = GREATEST(
                        account_storage_totals.encrypted_bytes + applied_delta,
                        0),
                        last_recomputed = NOW()
                RETURNING encrypted_bytes INTO account_used;

                -- Other older write paths may have committed vault bytes
                -- while their best-effort account-ledger bump failed. Do
                -- not let that stale auxiliary counter admit new text past
                -- the true committed vault total. This separate statement
                -- runs after the ledger row lock has been acquired.
                SELECT COALESCE(SUM(total_bytes), 0) INTO committed_used
                  FROM vaults WHERE account_id = owner_account;
                IF committed_used > account_used THEN
                    UPDATE account_storage_totals
                       SET encrypted_bytes = committed_used,
                           last_recomputed = NOW()
                     WHERE account_id = owner_account
                    RETURNING encrypted_bytes INTO account_used;
                END IF;

                SELECT CASE
                         WHEN storage_bytes_grant_expires_at IS NULL
                           OR storage_bytes_grant_expires_at > NOW()
                         THEN storage_bytes_grant ELSE 0 END
                  INTO storage_grant
                  FROM account_subscriptions
                 WHERE account_id = owner_account;
                storage_grant := COALESCE(storage_grant, 0);
                SELECT e.entitlement_bytes INTO paid_limit
                  FROM billing_entitlements e
                  LEFT JOIN billing_provider_ownership o
                    ON o.account_id = e.account_id
                   AND o.entitlement_family = 'storage'
                   AND o.current_provider IN ('apple', 'google_play')
                 WHERE e.account_id = owner_account
                   AND e.entitlement_family = 'storage'
                   AND e.provider IN ('apple', 'google_play')
                   AND e.verification_state = 'verified'
                   AND e.status IN ('active', 'reactivated', 'grace_period')
                   AND e.current_period_end > NOW()
                 ORDER BY CASE
                            WHEN e.entitlement_id = o.current_entitlement_id
                            THEN 0
                            WHEN e.provider = o.current_provider THEN 1
                            ELSE 2 END,
                          e.created_at, e.provider, e.external_purchase_id
                 LIMIT 1;
                effective_limit := CASE WHEN COALESCE(paid_limit, 0) > 0
                    THEN paid_limit ELSE included_limit + storage_grant END;
            END IF;
            IF byte_delta > 0 AND account_used > effective_limit THEN
                RAISE EXCEPTION USING ERRCODE = '23514',
                    MESSAGE = 'extracted_text_storage_limit_exceeded';
            END IF;
            IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
            RETURN NEW;
        END;
        $$
    """)
    op.execute("""
        CREATE TRIGGER uploaded_files_charge_extracted_text
        BEFORE INSERT OR UPDATE OF extracted_text, vault_id OR DELETE
        ON uploaded_files FOR EACH ROW
        EXECUTE FUNCTION charge_uploaded_file_extracted_text()
    """)


def downgrade() -> None:
    # The old schema cannot represent how much text has already been charged;
    # subtracting a backfill would corrupt quotas after any intervening edits.
    raise RuntimeError("extracted text quota cannot be downgraded safely")
