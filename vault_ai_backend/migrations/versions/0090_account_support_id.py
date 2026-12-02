"""Add a public-safe billing support identifier to every account.

The value is deliberately independent of vault names, PINs, and login
material.  It can locate an account for support work but grants no authority.
"""

from alembic import op


revision = "0090_account_support_id"
down_revision = "0089_file_v2_manifest_quota"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE accounts ADD COLUMN support_id TEXT
    """)
    op.execute("""
        UPDATE accounts
           SET support_id = 'SV-' || UPPER(SUBSTRING(token,1,4)) || '-' ||
                            UPPER(SUBSTRING(token,5,4)) || '-' ||
                            UPPER(SUBSTRING(token,9,4)) || '-' ||
                            UPPER(SUBSTRING(token,13,4))
          FROM (
            SELECT account_id, ENCODE(GEN_RANDOM_BYTES(8),'hex') AS token
              FROM accounts
          ) generated
         WHERE accounts.account_id = generated.account_id
    """)
    op.execute("""
        ALTER TABLE accounts ALTER COLUMN support_id SET NOT NULL
    """)
    op.execute("""
        ALTER TABLE accounts ALTER COLUMN support_id SET DEFAULT
          ('SV-' || UPPER(SUBSTRING(ENCODE(GEN_RANDOM_BYTES(8),'hex'),1,4)) ||
           '-' || UPPER(SUBSTRING(ENCODE(GEN_RANDOM_BYTES(8),'hex'),1,4)) ||
           '-' || UPPER(SUBSTRING(ENCODE(GEN_RANDOM_BYTES(8),'hex'),1,4)) ||
           '-' || UPPER(SUBSTRING(ENCODE(GEN_RANDOM_BYTES(8),'hex'),1,4)))
    """)
    op.execute("""
        ALTER TABLE accounts ADD CONSTRAINT accounts_support_id_format
          CHECK (support_id ~ '^SV-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}$')
    """)
    op.execute("""
        CREATE UNIQUE INDEX accounts_support_id_uniq ON accounts(support_id)
    """)


def downgrade() -> None:
    op.execute("DROP INDEX IF EXISTS accounts_support_id_uniq")
    op.execute("ALTER TABLE accounts DROP CONSTRAINT IF EXISTS accounts_support_id_format")
    op.execute("ALTER TABLE accounts DROP COLUMN IF EXISTS support_id")
