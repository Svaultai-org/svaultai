"""Store one-use approval for the exact file packet sent to OpenAI.

Only hashes and the owner/file binding are persisted. The provider packet and
its plaintext excerpt are never stored in this table.
"""

from alembic import op


revision = "0082_file_excerpt_approval"
down_revision = "0081_linked_inheritance_memory_copies"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        CREATE TABLE file_excerpt_approvals (
          code_sha256 CHAR(64) PRIMARY KEY,
          vault_id UUID NOT NULL REFERENCES vaults(vault_id)
            ON DELETE CASCADE,
          session_sha256 CHAR(64) NOT NULL,
          file_id TEXT NOT NULL REFERENCES uploaded_files(id)
            ON DELETE CASCADE,
          packet_sha256 CHAR(64) NOT NULL,
          expires_at TIMESTAMPTZ NOT NULL,
          consumed_at TIMESTAMPTZ
        )
    """)
    op.execute("""
        CREATE INDEX file_excerpt_approvals_expiry_idx
        ON file_excerpt_approvals(expires_at)
    """)


def downgrade() -> None:
    op.execute("DROP TABLE IF EXISTS file_excerpt_approvals")
