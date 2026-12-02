"""Transactional quota snapshots for vault uploads and V2 staging.

Callers lock the vault row before calling ``account_usage_for_update``. The
account row then serializes reservations made by different vaults in the same
account. V2 manifest ciphertext is charged at staging; only new-file content
bytes remain a separate reservation until publish.
"""

from __future__ import annotations

from fastapi import HTTPException


MAX_PENDING_V2_FILES = 256


def _number(row, key: str) -> int:
    if row is None:
        return 0
    if isinstance(row, dict):
        return int(row.get(key) or 0)
    return int(row[0] or 0)


def account_usage_for_update(cursor, account_id: str) -> tuple[int, int]:
    """Lock an account and return (limit, max(counter, committed vault sum))."""
    cursor.execute(
        "SELECT account_id FROM accounts WHERE account_id = %s FOR UPDATE",
        (account_id,),
    )
    if cursor.fetchone() is None:
        raise HTTPException(503, detail="account_quota_unavailable")
    from billing import get_entitlement

    entitlement = get_entitlement(account_id)
    cursor.execute(
        "SELECT COALESCE(SUM(total_bytes), 0) AS used "
        "FROM vaults WHERE account_id = %s",
        (account_id,),
    )
    committed = _number(cursor.fetchone(), "used")
    return int(entitlement.effective_limit_bytes), max(
        int(entitlement.used_bytes), committed,
    )


def pending_v2_staging(
    cursor, *, account_id: str | None = None,
    vault_id: str | None = None, exclude_file_id: str | None = None,
) -> tuple[int, int]:
    """Return bytes and count of uncommitted new-file V2 manifests."""
    if (account_id is None) == (vault_id is None):
        raise ValueError("exactly one account_id or vault_id is required")
    excluded = exclude_file_id or ""
    if account_id is not None:
        cursor.execute(
            "SELECT COALESCE(SUM(f.total_bytes), 0) AS staged_bytes, "
            "COUNT(*) AS staged_files FROM file_v2_records f "
            "JOIN vaults v ON v.vault_id::TEXT = f.vault_id "
            "WHERE v.account_id = %s AND f.migrating_legacy = FALSE "
            "AND f.lifecycle_state = 'file_v2_written' "
            "AND f.file_id <> %s",
            (account_id, excluded),
        )
    else:
        cursor.execute(
            "SELECT COALESCE(SUM(total_bytes), 0) AS staged_bytes, "
            "COUNT(*) AS staged_files FROM file_v2_records "
            "WHERE vault_id = %s AND migrating_legacy = FALSE "
            "AND lifecycle_state = 'file_v2_written' AND file_id <> %s",
            (vault_id, excluded),
        )
    row = cursor.fetchone()
    if isinstance(row, dict):
        return int(row.get("staged_bytes") or 0), int(row.get("staged_files") or 0)
    return int(row[0] or 0), int(row[1] or 0)


def sync_account_storage_total(cursor, account_id: str) -> None:
    """Write the vault-total counter in the caller's transaction.

    The account row must already be locked. A rollback then undoes both the
    vault change and this counter change.
    """
    cursor.execute(
        "SELECT COALESCE(SUM(total_bytes), 0) AS used "
        "FROM vaults WHERE account_id = %s",
        (account_id,),
    )
    used = _number(cursor.fetchone(), "used")
    cursor.execute(
        "INSERT INTO account_storage_totals (account_id, encrypted_bytes) "
        "VALUES (%s, %s) ON CONFLICT (account_id) DO UPDATE SET "
        "encrypted_bytes = EXCLUDED.encrypted_bytes, last_recomputed = NOW()",
        (account_id, used),
    )
