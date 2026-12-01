"""Keep active older Memory ciphertext out of verifier-retired vaults.

An owner-confirmed V2 copy preserves Memory access but leaves the old
PIN-derived source active. Verifier retirement waits for that source to be
retired, and this trigger prevents it from being reintroduced afterward.
"""

from alembic import op


revision = "0088_retired_memory_pin_oracle_guard"
down_revision = "0087_private_media_approval"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        CREATE FUNCTION guard_retired_legacy_memory_pin_oracle()
        RETURNS trigger LANGUAGE plpgsql AS $$
        BEGIN
          IF NEW.superseded_at IS NOT NULL THEN
            RETURN NEW;
          END IF;
          IF NEW.payload_ciphertext IS NOT NULL AND
             OCTET_LENGTH(NEW.payload_ciphertext)>=29 THEN
            IF GET_BYTE(NEW.payload_ciphertext,0)=1 AND
               NEW.memory_record_id IS NOT NULL AND
               NEW.memory_record_id<>'' AND
               LENGTH(NEW.memory_record_id)<=128 AND
               NEW.memory_lookup_hash IS NOT NULL AND
               OCTET_LENGTH(NEW.memory_lookup_hash)=32 AND
               NEW.memory_key IS NULL AND NEW.memory_value IS NULL AND
               NEW.memory_normalized_key IS NULL AND
               NEW.memory_language IS NULL AND NEW.memory_script IS NULL AND
               NEW.event_date IS NULL THEN
              RETURN NEW;
            END IF;
          END IF;
          IF EXISTS (
            SELECT 1 FROM vaults
             WHERE vault_id=NEW.vault_id
               AND pin_verifier_retired_at IS NOT NULL
          ) THEN
            RAISE EXCEPTION 'retired_vault_cannot_store_legacy_pin_oracle'
              USING ERRCODE = '23514';
          END IF;
          RETURN NEW;
        END;
        $$
    """)
    op.execute("""
        CREATE TRIGGER vault_ai_memory_retired_pin_oracle_guard
        BEFORE INSERT OR UPDATE ON vault_ai_memory FOR EACH ROW
        EXECUTE FUNCTION guard_retired_legacy_memory_pin_oracle()
    """)


def downgrade() -> None:
    op.execute("""
        DO $$ BEGIN
          IF EXISTS (
            SELECT 1 FROM vaults WHERE pin_verifier_retired_at IS NOT NULL
          ) THEN
            RAISE EXCEPTION 'retired_memory_pin_oracle_guard_cannot_be_removed'
              USING ERRCODE = '23514';
          END IF;
        END $$
    """)
    op.execute("""
        DROP TRIGGER vault_ai_memory_retired_pin_oracle_guard
        ON vault_ai_memory
    """)
    op.execute("DROP FUNCTION guard_retired_legacy_memory_pin_oracle()")
