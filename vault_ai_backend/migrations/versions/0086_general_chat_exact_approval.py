"""Allow digest-only, single-use owner approval for general AI chat."""

from alembic import op


revision = "0086_general_chat_exact_approval"
down_revision = "0085_local_semantic_index_model"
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
          'general_chat'
        ))
    """)


def downgrade() -> None:
    op.execute("""
        DELETE FROM provider_search_approvals WHERE kind='general_chat'
    """)
    op.execute("""
        ALTER TABLE provider_search_approvals
        DROP CONSTRAINT provider_search_approvals_kind_check
    """)
    op.execute("""
        ALTER TABLE provider_search_approvals
        ADD CONSTRAINT provider_search_approvals_kind_check CHECK (kind IN (
          'memory_search','credential_search',
          'private_files','private_credentials','private_memory'
        ))
    """)
