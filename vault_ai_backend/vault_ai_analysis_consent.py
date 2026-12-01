"""Explicit, per-action consent for sending private vault evidence to OpenAI.

General user-authored chat has a separate product contract. This gate is only
for decrypted file/search/image evidence that the backend would otherwise add
to an OpenAI request without a separate instruction from the vault owner.
"""

from __future__ import annotations

import re
from contextlib import contextmanager
from contextvars import ContextVar


_TRUSTED_TURN_CONSENT: ContextVar[str | None] = ContextVar(
    "svaultai_private_cloud_analysis_consent", default=None,
)
_TRUSTED_SESSION_ID: ContextVar[str | None] = ContextVar(
    "svaultai_private_cloud_analysis_session", default=None,
)


_COMMAND = re.compile(
    r"^send\s+(?:this|the|my|these)\s+"
    r"(?P<target>file|document|photo|photos|image|images|pdf\s+pages|"
    r"video|recording|vault\s+content|"
    r"vault\s+search\s+results|search\s+results|files|service)\s+"
    r"to\s+openai\b(?:\s+(?:to\s+analy[sz]e(?:\s+(?:it|them))?|"
    r"for\s+analysis|to\s+summari[sz]e(?:\s+(?:it|them))?|"
    r"for\s+summari[sz]ation|to\s+inspect(?:\s+(?:it|them))?))?"
    r"(?:\s*:\s*[^.\r\n\"“”]{1,180})?\.?$",
    re.IGNORECASE,
)


def cloud_analysis_consent_target(user_message: str) -> str | None:
    """Parse a single affirmative command authored in this chat turn."""
    if not isinstance(user_message, str):
        return None
    message = user_message.strip()
    if len(message) > 500 or re.search(
        r"\b(?:not|never|don't|do\s+not|without)\b",
        message, re.IGNORECASE,
    ):
        return None
    match = _COMMAND.fullmatch(message)
    if match is None:
        return None
    target = " ".join(match.group("target").lower().split())
    if target in {"photo", "photos", "image", "images"}:
        return "image"
    if target == "pdf pages":
        return "pdf"
    if target in {"file", "files", "document"}:
        return "file"
    if target in {"video", "recording"}:
        return "media"
    if target in {"vault search results", "search results"}:
        return "search"
    if target == "service":
        return "service"
    return "vault"


def explicit_cloud_analysis_consent(user_message: str) -> bool:
    return cloud_analysis_consent_target(user_message) is not None


@contextmanager
def trusted_cloud_analysis_turn(user_message: str, *, session_id: str = ""):
    """Set consent only from the authenticated user's current chat text.

    Tool arguments and retrieved document text must never set this context.
    ``asyncio.to_thread`` copies the context into the tool worker.
    """
    token = _TRUSTED_TURN_CONSENT.set(
        cloud_analysis_consent_target(user_message),
    )
    session_token = _TRUSTED_SESSION_ID.set(session_id or None)
    try:
        yield
    finally:
        _TRUSTED_TURN_CONSENT.reset(token)
        _TRUSTED_SESSION_ID.reset(session_token)


def trusted_cloud_session_id() -> str:
    """Return only the authenticated chat route's session binding."""
    return _TRUSTED_SESSION_ID.get() or ""


def trusted_cloud_analysis_consented(*targets: str) -> bool:
    target = _TRUSTED_TURN_CONSENT.get()
    return target is not None and (not targets or target in targets)


def file_cloud_analysis_allowed(vault_id: str, file_id: str) -> bool:
    """Fail closed unless this exact legacy file belongs to the vault."""
    if not vault_id or not file_id:
        return False
    try:
        from vault_core import get_db
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """SELECT 1 FROM uploaded_files
                       WHERE vault_id=%s AND id=%s
                         AND upload_status='complete'
                         AND cloud_ai_analysis_consent_at IS NOT NULL
                         AND (encrypted_file_data IS NOT NULL
                              OR storage_mode = 'chunks')
                         AND NOT EXISTS (
                           SELECT 1 FROM file_v2_records v2
                           WHERE v2.file_id = uploaded_files.id
                             AND v2.vault_id = uploaded_files.vault_id::text
                         )
                       LIMIT 1""",
                    (vault_id, file_id),
                )
                return cur.fetchone() is not None
        finally:
            conn.close()
    except Exception:
        return False


def all_files_cloud_analysis_allowed(
    vault_id: str, file_ids: object,
) -> bool:
    """Require a separate owner-bound opt-in for every referenced file.

    Search results may name many files. A single affirmative chat command
    must not turn one approved file into consent for the whole vault.
    """
    if not isinstance(file_ids, (tuple, list, set, frozenset)):
        return False
    if len(file_ids) > 32 or any(
        not isinstance(file_id, str) or not file_id or len(file_id) > 128
        for file_id in file_ids
    ):
        return False
    ids = set(file_ids)
    return all(file_cloud_analysis_allowed(vault_id, file_id) for file_id in ids)


@contextmanager
def trusted_file_cloud_analysis_turn(
    vault_id: str, file_id: str, target: str,
):
    """Authorize a queued file job only from its owner-bound DB row."""
    if target not in {"file", "media", "search"} or not file_cloud_analysis_allowed(
        vault_id, file_id,
    ):
        yield False
        return
    token = _TRUSTED_TURN_CONSENT.set(target)
    try:
        yield True
    finally:
        _TRUSTED_TURN_CONSENT.reset(token)


def cloud_analysis_instruction(
    item: str, *, command: str = "Send this file to OpenAI to analyze it."
) -> str:
    return (
        f"To have OpenAI analyze {item}, enable OpenAI analysis in "
        "each selected file's options, then ask: "
        f"“{command}” "
        "That sends the selected data to OpenAI for this request."
    )
