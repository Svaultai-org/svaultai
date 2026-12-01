"""Persist an explicit provider-analysis choice on each legacy file.

Existing rows remain private. The consent column is scoped to the uploaded
file row, whose vault_id is checked before any background provider call.
"""

from alembic import op


revision = "0067_file_cloud_analysis_consent"
down_revision = "0066_extracted_text_quota"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.execute("""
        ALTER TABLE uploaded_files
          ADD COLUMN cloud_ai_analysis_consent_at TIMESTAMPTZ
    """)


def downgrade() -> None:
    op.execute("""
        ALTER TABLE uploaded_files
          DROP COLUMN IF EXISTS cloud_ai_analysis_consent_at
    """)
