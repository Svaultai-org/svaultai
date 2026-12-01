"""Allow exact one-use approval for client-decrypted private media."""

from alembic import op


revision = "0087_private_media_approval"
down_revision = "0086_general_chat_exact_approval"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE provider_search_approvals
        DROP CONSTRAINT provider_search_approvals_kind_check
    """)
    op.execute("""
        ALTER TABLE provider_search_approvals
        ADD CONSTRAINT provider_search_approvals_kind_check CHECK (kind IN (
          'memory_search','credential_search',
          'private_files','private_credentials','private_memory',
          'general_chat','private_media'
        ))
    """)


def downgrade() -> None:
    op.execute("DELETE FROM provider_search_approvals WHERE kind='private_media'")
    op.execute("""
        ALTER TABLE provider_search_approvals
        DROP CONSTRAINT provider_search_approvals_kind_check
    """)
    op.execute("""
        ALTER TABLE provider_search_approvals
        ADD CONSTRAINT provider_search_approvals_kind_check CHECK (kind IN (
          'memory_search','credential_search',
          'private_files','private_credentials','private_memory',
          'general_chat'
        ))
    """)
