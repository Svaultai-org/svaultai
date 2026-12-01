"""One-use approval for the exact search facts shown to a vault owner.

Only packet hashes and source file IDs are stored. Search facts are returned
to the unlocked client for review and must be echoed by its Approve action.
No provider call may be made until the ticket and current per-file consent
are checked inside the same database transaction.
"""

from __future__ import annotations

import hashlib
import json
import os
import secrets
from typing import Any


MAX_PACKET_BYTES = 16_000
MAX_SOURCE_FILES = 32
KINDS = frozenset({"memory_search", "credential_search"})
PRIVATE_KINDS = frozenset({
    "private_files", "private_credentials", "private_memory",
})


def enabled() -> bool:
    return os.getenv(
        "VAULTAI_EXACT_SEARCH_EVIDENCE_APPROVAL_ENABLED", "false",
    ).strip().lower() == "true"


def packet_json(packet: dict[str, Any]) -> str:
    return json.dumps(
        packet, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
        allow_nan=False,
    )


def packet_bytes(packet: dict[str, Any]) -> bytes:
    return packet_json(packet).encode("utf-8")


def _sha256(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _file_ids(value: object) -> tuple[str, ...] | None:
    if not isinstance(value, (list, tuple, set, frozenset)):
        return None
    if not value or len(value) > MAX_SOURCE_FILES:
        return None
    if any(
        not isinstance(item, str) or not item or len(item) > 128
        for item in value
    ):
        return None
    return tuple(sorted(set(value)))


def _digest(value: object) -> bool:
    return isinstance(value, str) and len(value) == 64 and all(
        c in "0123456789abcdef" for c in value
    )


def _files_still_consented(cur: Any, vault_id: str,
                           file_ids: tuple[str, ...]) -> bool:
    # Lock the exact source rows while spending the ticket, so a concurrent
    # revocation cannot interleave with the consent check in this transaction.
    cur.execute(
        """SELECT id FROM uploaded_files
           WHERE vault_id=%s AND id=ANY(%s)
             AND upload_status='complete'
             AND cloud_ai_analysis_consent_at IS NOT NULL
             AND (encrypted_file_data IS NOT NULL OR storage_mode='chunks')
             AND NOT EXISTS (
               SELECT 1 FROM file_v2_records v2
               WHERE v2.file_id=uploaded_files.id
                 AND v2.vault_id=uploaded_files.vault_id::text
             )
           FOR SHARE""",
        (vault_id, list(file_ids)),
    )
    return {str(row[0]) for row in cur.fetchall()} == set(file_ids)


def _private_files_still_ready(cur: Any, vault_id: str,
                               file_ids: tuple[str, ...]) -> bool:
    cur.execute(
        """SELECT file_id FROM file_v2_records
           WHERE vault_id=%s AND file_id=ANY(%s)
             AND verification_state='client_verified'
             AND lifecycle_state IN
               ('client_v2_ready','legacy_migration_retired')
           FOR SHARE""",
        (vault_id, list(file_ids)),
    )
    return {str(row[0]) for row in cur.fetchall()} == set(file_ids)


def issue_private_approval(*, vault_id: str, session_id: str, kind: str,
                           digest: str, source_file_ids: object) -> str | None:
    """Mint a ticket using only a client-computed digest, never private text.

    The decrypted preview stays on the device until its owner presses Approve.
    """
    ids = _file_ids(source_file_ids)
    if kind == "private_memory" and source_file_ids == []:
        ids = ()
    if not enabled() or not vault_id or not session_id \
            or kind not in PRIVATE_KINDS or not _digest(digest) or ids is None \
            or (kind == "private_memory") != (len(ids) == 0):
        return None
    code = secrets.token_hex(16)
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                if ids and not _private_files_still_ready(cur, vault_id, ids):
                    return None
                cur.execute(
                    """DELETE FROM provider_search_approvals
                       WHERE code_sha256 IN (
                         SELECT code_sha256 FROM provider_search_approvals
                         WHERE expires_at<NOW() ORDER BY expires_at LIMIT 100
                       )""",
                )
                cur.execute(
                    """INSERT INTO provider_search_approvals
                       (code_sha256,vault_id,session_sha256,packet_sha256,
                        kind,source_file_ids,expires_at)
                       VALUES (%s,%s,%s,%s,%s,%s,NOW()+INTERVAL '5 minutes')""",
                    (
                        _sha256(code.encode()), vault_id,
                        _sha256(session_id.encode()), digest, kind, list(ids),
                    ),
                )
            conn.commit()
            return code
        finally:
            conn.close()
    except Exception:
        return None


def consume_private_approval(*, vault_id: str, session_id: str, code: str,
                             preview_json: str) -> tuple[str, str] | None:
    """Spend one ticket and return the exact owner-approved JSON string."""
    if not enabled() or not vault_id or not session_id or not isinstance(
        code, str,
    ) or len(code) != 32 or any(c not in "0123456789abcdef" for c in code) \
            or not isinstance(preview_json, str):
        return None
    serialized = preview_json.encode("utf-8")
    if not serialized or len(serialized) > MAX_PACKET_BYTES:
        return None
    try:
        packet = json.loads(preview_json)
    except (TypeError, ValueError):
        return None
    if not isinstance(packet, dict):
        return None
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """SELECT kind,source_file_ids
                       FROM provider_search_approvals
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND packet_sha256=%s
                         AND expires_at>NOW() AND consumed_at IS NULL
                       FOR UPDATE""",
                    (
                        _sha256(code.encode()), vault_id,
                        _sha256(session_id.encode()), _sha256(serialized),
                    ),
                )
                row = cur.fetchone()
                if row is None:
                    return None
                kind, raw_ids = row
                if kind not in PRIVATE_KINDS or packet.get("kind") != kind:
                    return None
                ids = () if kind == "private_memory" and raw_ids == [] \
                    else _file_ids(raw_ids)
                if ids is None or (kind == "private_memory") != (len(ids) == 0):
                    return None
                if ids and not _private_files_still_ready(cur, vault_id, ids):
                    return None
                cur.execute(
                    """UPDATE provider_search_approvals
                       SET consumed_at=NOW() WHERE code_sha256=%s
                         AND consumed_at IS NULL RETURNING 1""",
                    (_sha256(code.encode()),),
                )
                if cur.fetchone() is None:
                    return None
            conn.commit()
            return str(kind), preview_json
        finally:
            conn.close()
    except Exception:
        return None


def issue_approval(*, vault_id: str, session_id: str, kind: str,
                   packet: dict[str, Any], source_file_ids: object) -> str | None:
    """Issue a five-minute review ticket; fail closed on any DB error."""
    ids = _file_ids(source_file_ids)
    if not enabled() or not vault_id or not session_id or kind not in KINDS \
            or ids is None or not isinstance(packet, dict):
        return None
    try:
        serialized = packet_bytes(packet)
    except (TypeError, ValueError, OverflowError):
        return None
    if not serialized or len(serialized) > MAX_PACKET_BYTES:
        return None
    code = secrets.token_hex(16)
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                if not _files_still_consented(cur, vault_id, ids):
                    return None
                cur.execute(
                    """DELETE FROM provider_search_approvals
                       WHERE code_sha256 IN (
                         SELECT code_sha256 FROM provider_search_approvals
                         WHERE expires_at<NOW() ORDER BY expires_at LIMIT 100
                       )""",
                )
                cur.execute(
                    """INSERT INTO provider_search_approvals
                       (code_sha256,vault_id,session_sha256,packet_sha256,
                        kind,source_file_ids,expires_at)
                       VALUES (%s,%s,%s,%s,%s,%s,NOW()+INTERVAL '5 minutes')""",
                    (
                        _sha256(code.encode()), vault_id,
                        _sha256(session_id.encode()), _sha256(serialized),
                        kind, list(ids),
                    ),
                )
            conn.commit()
            return code
        finally:
            conn.close()
    except Exception:
        return None


def consume_approval(*, vault_id: str, session_id: str, code: str,
                     packet: dict[str, Any]) -> str | None:
    """Return the server-minted kind only after a matching atomic spend."""
    if not enabled() or not vault_id or not session_id or not isinstance(
        code, str,
    ) or len(code) != 32 or any(c not in "0123456789abcdef" for c in code) \
            or not isinstance(packet, dict):
        return None
    try:
        serialized = packet_bytes(packet)
    except (TypeError, ValueError, OverflowError):
        return None
    if not serialized or len(serialized) > MAX_PACKET_BYTES:
        return None
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """SELECT kind,source_file_ids
                       FROM provider_search_approvals
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND packet_sha256=%s
                         AND expires_at>NOW() AND consumed_at IS NULL
                       FOR UPDATE""",
                    (
                        _sha256(code.encode()), vault_id,
                        _sha256(session_id.encode()), _sha256(serialized),
                    ),
                )
                row = cur.fetchone()
                if row is None:
                    return None
                kind, raw_ids = row
                ids = _file_ids(raw_ids)
                if kind not in KINDS or ids is None or not _files_still_consented(
                    cur, vault_id, ids,
                ):
                    return None
                cur.execute(
                    """UPDATE provider_search_approvals
                       SET consumed_at=NOW() WHERE code_sha256=%s
                         AND consumed_at IS NULL RETURNING 1""",
                    (_sha256(code.encode()),),
                )
                if cur.fetchone() is None:
                    return None
            conn.commit()
            return str(kind)
        finally:
            conn.close()
    except Exception:
        return None


__all__ = [
    "MAX_PACKET_BYTES", "enabled", "packet_json", "issue_approval",
    "consume_approval", "issue_private_approval", "consume_private_approval",
]
