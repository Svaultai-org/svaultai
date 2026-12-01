"""Bind one-use provider search approval to an exact owner-visible packet.

The database keeps packet hashes and file IDs, never snippets or names.
"""

from alembic import op


revision = "0084_provider_search_approval"
down_revision = "0083_memory_private_title_fence_activation"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        CREATE TABLE provider_search_approvals (
          code_sha256 CHAR(64) PRIMARY KEY,
          vault_id UUID NOT NULL REFERENCES vaults(vault_id) ON DELETE CASCADE,
          session_sha256 CHAR(64) NOT NULL,
          packet_sha256 CHAR(64) NOT NULL,
          kind TEXT NOT NULL CHECK (kind IN (
            'memory_search','credential_search',
            'private_files','private_credentials','private_memory'
          )),
          source_file_ids TEXT[] NOT NULL,
          expires_at TIMESTAMPTZ NOT NULL,
          consumed_at TIMESTAMPTZ
        )
    """)
    op.execute("""
        CREATE INDEX provider_search_approvals_expiry_idx
          ON provider_search_approvals(expires_at)
    """)


def downgrade() -> None:
    op.execute("DROP TABLE IF EXISTS provider_search_approvals")
