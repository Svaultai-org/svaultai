"""Keep an explicitly fenced empty Memory vault free of older title writes.

The 0073 trigger rejects older writes only after a native row exists. A
recipient with no Memory rows could activate that fence, then receive an
older-client write before the first private import. This additive trigger
closes that gap without changing default-off vaults or old reads/deletes.
"""

from alembic import op


revision = "0083_memory_private_title_fence_activation"
down_revision = "0082_file_excerpt_approval"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        CREATE FUNCTION reject_fenced_older_memory_content_write()
        RETURNS trigger LANGUAGE plpgsql VOLATILE AS $$
        DECLARE fence_enabled BOOLEAN;
        BEGIN
          -- Timestamp-only updates and soft deletes do not introduce a title.
          IF TG_OP = 'UPDATE' THEN
            IF ROW(NEW.payload_ciphertext, NEW.memory_key,
                   NEW.memory_value, NEW.memory_normalized_key,
                   NEW.memory_lookup_hash, NEW.memory_record_id,
                   NEW.memory_type)
               IS NOT DISTINCT FROM
               ROW(OLD.payload_ciphertext, OLD.memory_key,
                   OLD.memory_value, OLD.memory_normalized_key,
                   OLD.memory_lookup_hash, OLD.memory_record_id,
                   OLD.memory_type) THEN
              RETURN NEW;
            END IF;
          END IF;
          IF NEW.superseded_at IS NOT NULL THEN RETURN NEW; END IF;
          -- Native V2 writes use their own generation and keyed-title check.
          IF (CASE WHEN OCTET_LENGTH(NEW.payload_ciphertext) >= 29
                  THEN GET_BYTE(NEW.payload_ciphertext, 0) = 1
                  ELSE FALSE END)
             AND NEW.memory_record_id IS NOT NULL
             AND NEW.memory_lookup_hash IS NOT NULL
             AND OCTET_LENGTH(NEW.memory_lookup_hash) = 32 THEN
            RETURN NEW;
          END IF;
          SELECT memory_mixed_title_fence_enabled INTO fence_enabled
            FROM vaults WHERE vault_id = NEW.vault_id FOR UPDATE;
          IF COALESCE(fence_enabled, FALSE) THEN
            RAISE EXCEPTION USING
              ERRCODE = '23514',
              CONSTRAINT = 'memory_mixed_title_fence',
              MESSAGE = 'memory_client_update_required';
          END IF;
          RETURN NEW;
        END;
        $$
    """)
    op.execute("""
        CREATE TRIGGER reject_fenced_older_memory_content_write
        BEFORE INSERT OR UPDATE ON vault_ai_memory
        FOR EACH ROW EXECUTE FUNCTION reject_fenced_older_memory_content_write()
    """)


def downgrade() -> None:
    # 0073 itself refuses downgrade while any vault has opted in. Avoid
    # silently reopening old writes during a partial schema rollback.
    op.execute("""
        DO $$ BEGIN
          IF EXISTS (SELECT 1 FROM vaults
                      WHERE memory_mixed_title_fence_enabled) THEN
            RAISE EXCEPTION 'fenced_memory_vaults_cannot_be_unprotected';
          END IF;
        END $$
    """)
    op.execute("DROP TRIGGER reject_fenced_older_memory_content_write ON vault_ai_memory")
    op.execute("DROP FUNCTION reject_fenced_older_memory_content_write()")
