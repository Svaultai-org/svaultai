"""One-use, session-bound approval for an exact provider file packet.

The table stores only a packet digest and random approval-code digest. The
plaintext preview is returned inside the existing encrypted chat response;
it is never persisted in the approval table or logged here.
"""

from __future__ import annotations

import base64
import hashlib
import json
import re
import secrets


_APPROVAL = re.compile(r"^Approve OpenAI excerpt ([a-f0-9]{32})$", re.I)
_MEDIA_APPROVAL = re.compile(
    r"^Approve OpenAI (?P<kind>image|PDF pages) "
    r"(?P<code>[a-f0-9]{32})(?:/(?P<pages>[1-9][0-9]?))?: "
    r"(?P<question>[^\r\n]{1,500}?)"
    r"(?: \[search=(?P<search>[A-Za-z0-9_=-]{1,6000})\])?$", re.I,
)
_TTL_SECONDS = 300


def approval_code_from_message(message: str) -> str | None:
    if not isinstance(message, str):
        return None
    match = _APPROVAL.fullmatch(message.strip())
    return match.group(1).lower() if match else None


def media_approval_from_message(
    message: str,
) -> tuple[str, str, str, int, str] | None:
    if not isinstance(message, str):
        return None
    match = _MEDIA_APPROVAL.fullmatch(message.strip())
    if not match:
        return None
    kind = "image" if match.group("kind").lower() == "image" else "pdf"
    pages = int(match.group("pages") or 0)
    if (kind == "image" and pages) or (kind == "pdf" and not pages):
        return None
    search_query = ""
    encoded = match.group("search")
    if encoded:
        try:
            search_query = base64.urlsafe_b64decode(encoded).decode("utf-8")
        except (ValueError, UnicodeDecodeError):
            return None
        if not search_query or len(search_query) > 1000 or (
            base64.urlsafe_b64encode(search_query.encode("utf-8"))
            .decode("ascii") != encoded
        ):
            return None
    return (
        kind, match.group("code").lower(), match.group("question"),
        pages, search_query,
    )


def packet_json(packet: dict) -> str:
    """Use identical serialization for preview, digest, and provider input."""
    return json.dumps(packet, ensure_ascii=False, sort_keys=True,
                      separators=(",", ":"))


def packet_digest(packet: dict) -> str:
    return hashlib.sha256(packet_json(packet).encode("utf-8")).hexdigest()


def _digest(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def issue_approval(
    *, vault_id: str, session_id: str, file_id: str, packet: dict,
) -> str | None:
    """Create a five-minute ticket; fail closed if the shared DB is unavailable."""
    if not all((vault_id, session_id, file_id)):
        return None
    code = secrets.token_hex(16)
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """DELETE FROM file_excerpt_approvals WHERE code_sha256 IN (
                         SELECT code_sha256 FROM file_excerpt_approvals
                         WHERE expires_at<NOW()
                         ORDER BY expires_at LIMIT 100
                       )""",
                )
                cur.execute(
                    """INSERT INTO file_excerpt_approvals
                       (code_sha256, vault_id, session_sha256, file_id,
                        packet_sha256, expires_at)
                       VALUES (%s, %s, %s, %s, %s,
                               NOW() + INTERVAL '5 minutes')""",
                    (_digest(code), vault_id, _digest(session_id),
                     file_id, packet_digest(packet)),
                )
            conn.commit()
            return code
        finally:
            conn.close()
    except Exception:
        return None


def pending_file_id(
    *, vault_id: str, session_id: str, code: str,
) -> str | None:
    """Resolve only a live ticket owned by this exact authenticated session."""
    if not all((vault_id, session_id)) or not approval_code_from_message(
        f"Approve OpenAI excerpt {code}",
    ):
        return None
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """SELECT file_id FROM file_excerpt_approvals
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND expires_at>NOW()
                         AND consumed_at IS NULL""",
                    (_digest(code.lower()), vault_id, _digest(session_id)),
                )
                row = cur.fetchone()
                return str(row[0]) if row else None
        finally:
            conn.close()
    except Exception:
        return None


def consume_approval(
    *, vault_id: str, session_id: str, file_id: str,
    code: str, packet: dict,
) -> bool:
    """Atomically spend a ticket only for the same exact provider packet."""
    if not all((vault_id, session_id, file_id)) or not approval_code_from_message(
        f"Approve OpenAI excerpt {code}",
    ):
        return False
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """UPDATE file_excerpt_approvals SET consumed_at=NOW()
                       WHERE code_sha256=%s AND vault_id=%s
                         AND session_sha256=%s AND file_id=%s
                         AND packet_sha256=%s AND expires_at>NOW()
                         AND consumed_at IS NULL
                       RETURNING 1""",
                    (_digest(code.lower()), vault_id, _digest(session_id),
                     file_id, packet_digest(packet)),
                )
                spent = cur.fetchone() is not None
            conn.commit()
            return spent
        finally:
            conn.close()
    except Exception:
        return False


__all__ = [
    "approval_code_from_message", "media_approval_from_message",
    "packet_json", "packet_digest",
    "issue_approval", "pending_file_id", "consume_approval",
]
