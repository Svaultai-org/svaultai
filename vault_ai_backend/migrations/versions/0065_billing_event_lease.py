"""Add expiring, fenced claims for verified provider notifications.

Existing event rows and outcomes remain intact. Older processing rows without
a claim expiry become retryable after five minutes from their received time.
"""

from alembic import op


revision = "0065_billing_event_lease"
down_revision = "0064_solana_draft_message_commitment"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE provider_event_log
          ADD COLUMN claim_token TEXT,
          ADD COLUMN claimed_at TIMESTAMPTZ,
          ADD COLUMN claim_expires_at TIMESTAMPTZ,
          ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0
    """)
    op.execute("""
        CREATE INDEX provider_event_log_processing_lease_idx
          ON provider_event_log(claim_expires_at)
          WHERE outcome = 'processing'
    """)


def downgrade() -> None:
    # Removing the fence would let crashed claims stay stuck indefinitely.
    raise RuntimeError("billing event lease cannot be downgraded safely")
