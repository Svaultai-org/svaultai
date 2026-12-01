"""Bind signed Solana wire messages to ciphertext-first and legacy drafts.

Only a domain-separated HMAC is stored, so the draft still does not persist
readable sender, recipient, or lamport values in ciphertext-first mode.
"""

from alembic import op


revision = "0064_solana_draft_message_commitment"
down_revision = "0063_v2_vault_parent_write_guard"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE crypto_solana_drafts
          ADD COLUMN IF NOT EXISTS message_commitment BYTEA
    """)
    op.execute("""
        ALTER TABLE crypto_solana_drafts
          ADD CONSTRAINT crypto_solana_drafts_message_commitment_length
          CHECK (message_commitment IS NULL OR octet_length(message_commitment) = 32)
    """)


def downgrade() -> None:
    op.execute("""
        ALTER TABLE crypto_solana_drafts
          DROP CONSTRAINT IF EXISTS crypto_solana_drafts_message_commitment_length
    """)
    op.execute("""
        ALTER TABLE crypto_solana_drafts
          DROP COLUMN IF EXISTS message_commitment
    """)
