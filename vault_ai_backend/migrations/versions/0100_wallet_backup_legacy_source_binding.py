"""Bind an owner-verified WalletBackupV2 copy to its old saved-item source.

The binding contains only the old row ID and a digest of fields the server
already stores. Existing unbound backups remain readable and cannot qualify
an old sensitive row for retirement until the owner verifies and binds one.
"""

from alembic import op


revision = "0100_wallet_backup_legacy_source_binding"
down_revision = "0099_private_inheritance_v2_destination_readback"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE wallet_backup_v2_records
          ADD COLUMN legacy_source_item_id INTEGER,
          ADD COLUMN legacy_source_digest BYTEA,
          ADD CONSTRAINT wallet_backup_v2_legacy_binding_shape_ck
            CHECK ((legacy_source_item_id IS NULL AND
                    legacy_source_digest IS NULL) OR
                   (legacy_source_item_id IS NOT NULL AND
                    legacy_source_digest IS NOT NULL AND
                    legacy_source_item_id > 0 AND
                    OCTET_LENGTH(legacy_source_digest) = 32))
    """)
    # Do not use an FK with ON DELETE CASCADE: a user's independent encrypted
    # backup must survive deletion of its old saved-item row. The bind route
    # verifies ownership and source bytes under row locks instead.
    op.execute("""
        CREATE UNIQUE INDEX wallet_backup_v2_legacy_source_uniq
          ON wallet_backup_v2_records
             (vault_id, legacy_source_item_id, legacy_source_digest)
          WHERE legacy_source_item_id IS NOT NULL
    """)


def downgrade() -> None:
    op.execute("""
        DO $$ BEGIN
          IF EXISTS (
            SELECT 1 FROM wallet_backup_v2_records
             WHERE legacy_source_item_id IS NOT NULL
          ) THEN
            RAISE EXCEPTION 'wallet_backup_v2_legacy_bindings_cannot_be_dropped';
          END IF;
        END $$
    """)
    op.execute("DROP INDEX wallet_backup_v2_legacy_source_uniq")
    op.execute("""
        ALTER TABLE wallet_backup_v2_records
          DROP CONSTRAINT wallet_backup_v2_legacy_binding_shape_ck,
          DROP COLUMN legacy_source_digest,
          DROP COLUMN legacy_source_item_id
    """)
