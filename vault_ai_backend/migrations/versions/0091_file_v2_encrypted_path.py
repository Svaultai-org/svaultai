"""Add client-encrypted folder-path overrides for private files."""

from alembic import op


revision = "0091_file_v2_encrypted_path"
down_revision = "0090_account_support_id"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE file_v2_records
          ADD COLUMN relative_path_override_ciphertext BYTEA,
          ADD COLUMN path_version INTEGER NOT NULL DEFAULT 0,
          ADD CONSTRAINT file_v2_path_override_consistent CHECK (
            (path_version = 0 AND relative_path_override_ciphertext IS NULL) OR
            (path_version > 0)
          )
    """)


def downgrade() -> None:
    op.execute("""
        ALTER TABLE file_v2_records
          DROP CONSTRAINT IF EXISTS file_v2_path_override_consistent,
          DROP COLUMN IF EXISTS path_version,
          DROP COLUMN IF EXISTS relative_path_override_ciphertext
    """)
