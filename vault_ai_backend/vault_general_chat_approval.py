"""One-use approval for the exact general-chat packet shown to the owner.

Authorization receives only a SHA-256 digest. The plaintext prompt and
history reach the server only after the owner approves their preview.
"""

from __future__ import annotations

import hashlib
import json
import secrets
from typing import Any


def packet_digest(*, message: str, history: list[dict[str, str]]) -> str:
    packet: dict[str, Any] = {"history": history, "message": message}
    raw = json.dumps(
        packet, ensure_ascii=False, sort_keys=True, separators=(",", ":"),
        allow_nan=False,
    ).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _valid_hex(value: str, length: int) -> bool:
    return isinstance(value, str) and len(value) == length and all(
        char in "0123456789abcdef" for char in value
    )


def _hash(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def issue_general_chat_approval(*, vault_id: str, session_id: str,
                                digest: str) -> str | None:
    if not vault_id or not session_id or not _valid_hex(digest, 64):
        return None
    code = secrets.token_hex(16)
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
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
                       VALUES (%s,%s,%s,%s,'general_chat',%s,
                               NOW()+INTERVAL '5 minutes')""",
                    (_hash(code), vault_id, _hash(session_id), digest, []),
                )
            conn.commit()
            return code
        finally:
            conn.close()
    except Exception:
        return None


def consume_general_chat_approval(*, vault_id: str, session_id: str,
                                  code: str, digest: str) -> bool:
    if not vault_id or not session_id or not _valid_hex(code, 32) \
            or not _valid_hex(digest, 64):
        return False
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """UPDATE provider_search_approvals
                       SET consumed_at=NOW()
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND packet_sha256=%s
                         AND kind='general_chat' AND source_file_ids='{}'
                         AND expires_at>NOW() AND consumed_at IS NULL
                       RETURNING 1""",
                    (_hash(code), vault_id, _hash(session_id), digest),
                )
                spent = cur.fetchone() is not None
            conn.commit()
            return spent
        finally:
            conn.close()
    except Exception:
        return False


__all__ = [
    "packet_digest", "issue_general_chat_approval",
    "consume_general_chat_approval",
]
