"""Vault deletion service.

Only the authenticated user deletion flow may invoke the cascade. It is
called by ``/vault/delete/confirm`` after the trusted-device, PIN, exact-phrase,
and billing gates have passed. Support/admin APIs and automatic cleanup jobs
are not allowed to delete a user account.

The service deletes the vault row; PostgreSQL cascades the delete to
every vault-owned table via the ON DELETE CASCADE FKs declared in
migration 0001. Cascade covers:

  * uploaded_files (+ uploaded_file_chunks)
  * vault_items (secure items, logins, IDs, encrypted wallet records)
  * semantic_index, vault_asset_tags, vault_password_audit,
    vault_document_metadata, vault_document_entities,
    vault_ai_memory, vault_preferences, vault_relationships,
    vault_expiry_alerts, vault_intelligence_summary
  * auth_sessions, trusted_devices, notifications
  * account_members, beneficiary_links (passer side)
  * vault_content_chunks, vault_file_understanding,
    vault_file_embeddings, vault_analysis_jobs,
    vault_agent_memories/_tasks/_audit, import_batches,
    vault_file_relationships, hermes rollup rows

A safe tombstone row is inserted into vault_deletion_tombstones:
  { deleted_at, deletion_reason, hashed_vault_id }
No vault name, no account id, no file/item names, no wallet
addresses, no encrypted secrets.

Absolute rules enforced here:
  1. NEVER broadcasts a crypto transaction. Deletion touches DB
     rows only. Store subscriptions are managed in Apple or Google Play.
  2. NEVER logs vault name, PIN, encrypted material, or wallet
     records. Log lines carry only the hashed vault id prefix and
     the deletion reason.
  3. Refuses every reason except an authenticated user request.
"""

from __future__ import annotations

import hashlib
import logging
from typing import Optional

from vault_core import get_db


logger = logging.getLogger(__name__)


REASON_USER_REQUESTED:            str = "user_requested"
REASON_UNPAID_INACTIVE_6_MONTHS:  str = "unpaid_inactive_6_months"
REASON_DEVELOPMENT_FULL_USER_WIPE: str = "development_full_user_wipe"


_ALLOWED_REASONS = frozenset({REASON_USER_REQUESTED})


CONFIRMATION_PHRASE: str = "DELETE MY VAULT"

# These V2 tables have a TEXT vault_id and no FK to vaults. Their child
# file_v2_chunks rows cascade from file_v2_records. Keep this list in sync
# with the parent-write guard in migration 0063.
_V2_TABLES_WITHOUT_VAULT_FK = (
    "file_v2_records",
    "wallet_backup_v2_records",
    "wallet_v2_records",
)


class VaultDeletionError(Exception):
    """Raised when a deletion refuses to proceed."""


class VaultNotFoundError(VaultDeletionError):
    """Vault row was already gone when we tried to delete."""


def hashed_vault_id(vault_id: str) -> str:
    """SHA-256 hex of the vault id — used in tombstones and log
    lines. Anonymized: an attacker seeing the tombstone cannot
    reverse it to a vault name."""
    if not isinstance(vault_id, str) or not vault_id:
        raise ValueError("vault_id required")
    return hashlib.sha256(vault_id.encode("utf-8")).hexdigest()


def _hashed_prefix(vault_id: str) -> str:
    try:
        return hashed_vault_id(vault_id)[:12]
    except Exception:
        return "unknown"


def _insert_tombstone(vault_id: str, reason: str) -> None:
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            INSERT INTO vault_deletion_tombstones
              (deletion_reason, hashed_vault_id)
            VALUES (%s, %s)
            """,
            (reason, hashed_vault_id(vault_id)),
        )
        conn.commit()
    except Exception:
        conn.rollback()
        logger.exception(
            "[VAULT-DELETE] tombstone insert failed hashed=%s reason=%s",
            _hashed_prefix(vault_id), reason,
        )
    finally:
        conn.close()


def _delete_vault_row(vault_id: str) -> bool:
    """Delete the vault and V2 rows in one transaction.
    Returns True if a row was deleted, False if the vault was
    already gone."""
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "DELETE FROM vaults WHERE vault_id = %s RETURNING account_id",
            (vault_id,),
        )
        deleted = cur.rowcount > 0
        deleted_vault = cur.fetchone() if deleted else None
        if deleted:
            for table in _V2_TABLES_WITHOUT_VAULT_FK:
                cur.execute(
                    f"DELETE FROM {table} WHERE vault_id = %s",
                    (vault_id,),
                )
            # Child file DELETE triggers cannot update the parent vault after
            # its cascading deletion. Reconcile the account in this same
            # transaction, before another vault can reserve new storage.
            if deleted_vault is not None and deleted_vault[0] is not None:
                from storage_quota import sync_account_storage_total
                sync_account_storage_total(cur, str(deleted_vault[0]))
        conn.commit()
        return deleted
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def _account_has_other_vaults(account_id: str) -> bool:
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT 1 FROM vaults WHERE account_id = %s LIMIT 1",
            (account_id,),
        )
        return cur.fetchone() is not None
    finally:
        conn.close()


def _delete_empty_account(account_id: str) -> None:
    """After deleting the last vault of an individual account,
    purge account-level rows too. ON DELETE CASCADE handles most of
    it; explicit deletes provide belt-and-braces cleanup."""
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "DELETE FROM accounts WHERE account_id = %s",
            (account_id,),
        )
        conn.commit()
    except Exception:
        conn.rollback()
        logger.warning(
            "[VAULT-DELETE] account purge failed account_prefix=%s",
            (account_id or "")[:8],
        )
    finally:
        conn.close()


def delete_vault_and_all_data(
    vault_id: str,
    *,
    reason: str,
) -> None:
    """Fully delete a vault's data. Enforced:

      * `reason` must be ``user_requested``. This service deliberately
        refuses support, administrator, bulk-test, and inactivity reasons.
      * Never broadcasts a crypto transaction or calls a payment provider.
        Store-subscription gates are checked in the authenticated route.
      * No sensitive data is logged.

    Raises VaultNotFoundError if the vault was already gone.
    """
    if not isinstance(vault_id, str) or not vault_id:
        raise ValueError("vault_id required")
    if reason not in _ALLOWED_REASONS:
        raise ValueError(f"invalid deletion reason: {reason!r}")

    account_id: Optional[str] = None
    try:
        from billing import get_account_id_for_vault
        account_id = get_account_id_for_vault(vault_id)
    except Exception:
        account_id = None

    deleted = _delete_vault_row(vault_id)
    if not deleted:
        raise VaultNotFoundError(
            f"vault hashed={_hashed_prefix(vault_id)} not found"
        )

    _insert_tombstone(vault_id, reason)

    if account_id and not _account_has_other_vaults(account_id):
        _delete_empty_account(account_id)

    logger.info(
        "[VAULT-DELETE] vault deleted hashed=%s reason=%s",
        _hashed_prefix(vault_id), reason,
    )


__all__ = [
    "CONFIRMATION_PHRASE",
    "REASON_USER_REQUESTED",
    "REASON_UNPAID_INACTIVE_6_MONTHS",
    "REASON_DEVELOPMENT_FULL_USER_WIPE",
    "VaultDeletionError",
    "VaultNotFoundError",
    "hashed_vault_id",
    "delete_vault_and_all_data",
]
