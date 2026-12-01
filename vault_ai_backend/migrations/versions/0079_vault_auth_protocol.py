"""Record vault authentication mode from the committed OPAQUE credential.

The generated value cannot be supplied by a client or an older writer. Once
an OPAQUE credential exists, a row cannot be downgraded to legacy PIN auth.
No verifier or vault content is changed by this migration.
"""

from alembic import op


revision = "0079_vault_auth_protocol"
down_revision = "0078_linked_inheritance_item_copies"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE vaults
          ADD COLUMN auth_protocol TEXT GENERATED ALWAYS AS (
            CASE WHEN opaque_registration_record IS NOT NULL
              THEN 'opaque_v1' ELSE 'legacy_pin_v1' END
          ) STORED
    """)
    op.execute("""
        CREATE FUNCTION prevent_opaque_auth_downgrade()
        RETURNS TRIGGER LANGUAGE plpgsql AS $$
        BEGIN
          IF OLD.opaque_registration_record IS NOT NULL
             AND NEW.opaque_registration_record IS NULL THEN
            RAISE EXCEPTION 'opaque_auth_downgrade_forbidden'
              USING ERRCODE = '23514';
          END IF;
          RETURN NEW;
        END $$
    """)
    op.execute("""
        CREATE TRIGGER vaults_prevent_opaque_auth_downgrade
          BEFORE UPDATE OF opaque_registration_record ON vaults
          FOR EACH ROW
          EXECUTE FUNCTION prevent_opaque_auth_downgrade()
    """)


def downgrade() -> None:
    raise RuntimeError("auth protocol downgrade is not safe")
