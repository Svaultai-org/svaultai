"""Prevent V2 writes from leaving records after a vault is deleted.

The V2 tables use TEXT vault IDs and cannot rely on the UUID vault foreign
key. This additive trigger serializes writes with the final-vault delete.
Existing ciphertext and records are not changed by this migration.
"""

from alembic import op


revision = "0063_v2_vault_parent_write_guard"
down_revision = "0062_beneficiary_pending_upgrade_binding"
branch_labels = None
depends_on = None


_TABLES = (
    "file_v2_records",
    "wallet_backup_v2_records",
    "wallet_v2_records",
)


def upgrade() -> None:
    op.execute("""
        CREATE FUNCTION v2_vault_require_parent()
        RETURNS TRIGGER LANGUAGE plpgsql AS $$
        BEGIN
          PERFORM 1 FROM vaults
            WHERE vault_id = NEW.vault_id::UUID FOR KEY SHARE;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'vault_parent_missing'
              USING ERRCODE = '23503';
          END IF;
          RETURN NEW;
        END $$
    """)
    for table in _TABLES:
        op.execute(f"""
            CREATE TRIGGER v2_vault_parent_write_guard
              BEFORE INSERT OR UPDATE ON {table}
              FOR EACH ROW
              EXECUTE FUNCTION v2_vault_require_parent()
        """)


def downgrade() -> None:
    # Dropping the guard would reopen the orphan-write race.
    raise RuntimeError("v2_vault_parent_write_guard cannot be downgraded safely")
