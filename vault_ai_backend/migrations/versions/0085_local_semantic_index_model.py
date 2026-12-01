"""Isolate vault-keyed local semantic vectors from earlier provider vectors.

Existing rows remain intact with NULL model and are ignored by local queries.
They are gradually replaced while the owner has an active legacy vault key.
"""

from alembic import op


revision = "0085_local_semantic_index_model"
down_revision = "0084_provider_search_approval"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("ALTER TABLE semantic_index ADD COLUMN embedding_model TEXT")
    op.execute(
        "CREATE INDEX semantic_index_vault_model_idx "
        "ON semantic_index(vault_id, embedding_model)"
    )


def downgrade() -> None:
    op.execute("DROP INDEX IF EXISTS semantic_index_vault_model_idx")
    op.execute("ALTER TABLE semantic_index DROP COLUMN IF EXISTS embedding_model")
