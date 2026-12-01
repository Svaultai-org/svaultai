"""One-use, session-bound approval for client-decrypted private media.

Only a digest and the opaque file ID are stored. The encrypted file is read
by the client; the server receives plaintext bytes only after the owner has
approved the exact local preview and question.
"""

from __future__ import annotations

import hashlib
import json
import secrets
from typing import Any

from fastapi import HTTPException


MEDIA_KINDS = frozenset({"image", "pdf", "audio", "video"})


def _valid_hex(value: object, size: int) -> bool:
    return isinstance(value, str) and len(value) == size and all(
        c in "0123456789abcdef" for c in value
    )


def _valid_file_id(value: object) -> bool:
    return isinstance(value, str) and 1 <= len(value) <= 128 and all(
        c.isascii() and (c.isalnum() or c in "_-.") for c in value
    )


def media_packet_digest(*, file_id: str, media_kind: str, mime_type: str,
                        question: str, byte_sha256: str,
                        size_bytes: int) -> str:
    """Digest the complete owner-approved context, excluding media bytes.

    The byte hash binds the exact plaintext media. Sorted compact JSON must
    match the client implementation; there are no hidden prompt/history fields.
    """
    packet = {
        "byte_sha256": byte_sha256,
        "file_id": file_id,
        "media_kind": media_kind,
        "mime_type": mime_type,
        "question": question,
        "size_bytes": size_bytes,
    }
    raw = json.dumps(
        packet, sort_keys=True, separators=(",", ":"), ensure_ascii=False,
        allow_nan=False,
    ).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _file_still_readable(cur: Any, vault_id: str, file_id: str,
                         *, legacy_download_offered: bool) -> bool:
    # A staged/retired V2 record must never fall back to the legacy row.
    cur.execute(
        """SELECT verification_state,lifecycle_state FROM file_v2_records
           WHERE vault_id=%s AND file_id=%s FOR SHARE""",
        (vault_id, file_id),
    )
    row = cur.fetchone()
    if row is not None:
        return row[0] == "client_verified" and row[1] in (
            "client_v2_ready", "legacy_migration_retired",
        )
    if not legacy_download_offered:
        return False
    cur.execute(
        """SELECT id FROM uploaded_files
           WHERE vault_id=%s AND id=%s AND upload_status='complete'
             AND (encrypted_file_data IS NOT NULL OR storage_mode='chunked')
           FOR SHARE""",
        (vault_id, file_id),
    )
    return cur.fetchone() is not None


def issue_media_approval(*, vault_id: str, session_id: str, file_id: str,
                         media_kind: str, packet_sha256: str,
                         zk_proof_token: str,
                         legacy_download_offered: bool) -> str | None:
    if not vault_id or not session_id or not _valid_file_id(file_id) \
            or media_kind not in MEDIA_KINDS \
            or not _valid_hex(packet_sha256, 64) \
            or not isinstance(zk_proof_token, str) \
            or not 1 <= len(zk_proof_token) <= 128:
        return None
    code = secrets.token_hex(16)
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                if not _file_still_readable(
                    cur, vault_id, file_id,
                    legacy_download_offered=legacy_download_offered,
                ):
                    return None
                # Consume fresh OPAQUE proof in the same transaction as the
                # approval ticket. A stolen bearer cannot mint a media ticket,
                # and a failed insert cannot burn the owner's proof.
                from routes.auth_zk_routes import consume_recent_zk_proof_on_cursor
                consume_recent_zk_proof_on_cursor(
                    zk_proof_token,
                    {"vault_id": vault_id, "token_id": session_id}, cur,
                )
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
                       VALUES (%s,%s,%s,%s,'private_media',%s,
                               NOW()+INTERVAL '5 minutes')""",
                    (
                        hashlib.sha256(code.encode()).hexdigest(), vault_id,
                        hashlib.sha256(session_id.encode()).hexdigest(),
                        packet_sha256, [file_id],
                    ),
                )
            conn.commit()
            return code
        finally:
            conn.close()
    except HTTPException:
        raise
    except Exception:
        return None


def consume_media_approval(*, vault_id: str, session_id: str, file_id: str,
                           media_kind: str, code: str, packet_sha256: str,
                           legacy_download_offered: bool) -> bool:
    if not vault_id or not session_id or not _valid_file_id(file_id) \
            or media_kind not in MEDIA_KINDS or not _valid_hex(code, 32) \
            or not _valid_hex(packet_sha256, 64):
        return False
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """SELECT source_file_ids FROM provider_search_approvals
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND packet_sha256=%s
                         AND kind='private_media'
                         AND expires_at>NOW() AND consumed_at IS NULL
                       FOR UPDATE""",
                    (
                        hashlib.sha256(code.encode()).hexdigest(), vault_id,
                        hashlib.sha256(session_id.encode()).hexdigest(),
                        packet_sha256,
                    ),
                )
                row = cur.fetchone()
                if row is None or row[0] != [file_id] or not \
                        _file_still_readable(
                            cur, vault_id, file_id,
                            legacy_download_offered=legacy_download_offered,
                        ):
                    return False
                cur.execute(
                    """UPDATE provider_search_approvals SET consumed_at=NOW()
                       WHERE code_sha256=%s AND consumed_at IS NULL
                       RETURNING 1""",
                    (hashlib.sha256(code.encode()).hexdigest(),),
                )
                spent = cur.fetchone() is not None
            conn.commit()
            return spent
        finally:
            conn.close()
    except Exception:
        return False


__all__ = [
    "MEDIA_KINDS", "media_packet_digest", "issue_media_approval",
    "consume_media_approval",
]
