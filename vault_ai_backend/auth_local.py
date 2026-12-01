

from __future__ import annotations

import base64
import hmac
import logging
import os
import secrets
import uuid
from datetime import datetime, timedelta, timezone
from typing import NotRequired, Optional, TypedDict

from fastapi import HTTPException, Request, status
from psycopg2.extras import RealDictCursor

from vault_core import KDF_LEGACY_ITERATIONS, get_db
from file_v2_client_capability import require_file_v2_reader_for_login


logger = logging.getLogger(__name__)


SESSION_TTL_HOURS_DEFAULT = 24 * 7
SESSION_TTL_HOURS_MAX = 24 * 30
SESSION_TTL_HOURS_MIN = 1


def _read_ttl_hours() -> int:

    raw = os.getenv("VAULT_SESSION_TTL_HOURS", "").strip()
    if not raw:
        return SESSION_TTL_HOURS_DEFAULT
    try:
        value = int(raw)
    except (TypeError, ValueError):
        logger.warning(
            "[AUTH] VAULT_SESSION_TTL_HOURS=%r is not an integer; using default %d",
            raw, SESSION_TTL_HOURS_DEFAULT,
        )
        return SESSION_TTL_HOURS_DEFAULT
    if value < SESSION_TTL_HOURS_MIN:
        logger.warning(
            "[AUTH] VAULT_SESSION_TTL_HOURS=%d < %d; clamping",
            value, SESSION_TTL_HOURS_MIN,
        )
        return SESSION_TTL_HOURS_MIN
    if value > SESSION_TTL_HOURS_MAX:
        logger.warning(
            "[AUTH] VAULT_SESSION_TTL_HOURS=%d > %d; clamping",
            value, SESSION_TTL_HOURS_MAX,
        )
        return SESSION_TTL_HOURS_MAX
    return value


SESSION_TTL_HOURS = _read_ttl_hours()


def _is_production() -> bool:
    env_tokens = ("prod", "production", "live")
    for var in ("VAULTAI_ENV", "ENVIRONMENT", "FLASK_ENV", "NODE_ENV"):
        if os.getenv(var, "").strip().lower() in env_tokens:
            return True
    return False


_secret_cache: Optional[bytes] = None


def _get_secret() -> bytes:


    global _secret_cache
    if _secret_cache is not None:
        return _secret_cache

    raw = os.getenv("VAULT_SESSION_SECRET", "").strip()
    if not raw:
        if _is_production():
            raise RuntimeError(
                "VAULT_SESSION_SECRET is required in production. "
                "Set it in the environment before starting the server. "
                "Generate one with: python -c "
                "\"import secrets;print(secrets.token_urlsafe(48))\"",
            )
        raise RuntimeError(
            "VAULT_SESSION_SECRET is required even in dev. "
            "There is no built-in fallback — the previous "
            "do-not-ship default was removed because it was a "
            "soft prod-bypass if the environment was ever "
            "misclassified. "
            "Add it to your .env (see dev-setup.md). Generate one "
            "with: python -c "
            "\"import secrets;print(secrets.token_urlsafe(48))\"",
        )
                                                                 
                                                                       
    if len(raw) < 32:
        raise RuntimeError(
            "VAULT_SESSION_SECRET must be at least 32 characters long. "
            "Generate one with: python -c "
            "\"import secrets;print(secrets.token_urlsafe(48))\"",
        )
    _secret_cache = raw.encode("utf-8")
    return _secret_cache


def reset_secret_for_tests() -> None:

    global _secret_cache
    _secret_cache = None


_TOKEN_ID_BYTES = 16
_HMAC_BYTES = 32                  
_SIGNED_OFFER_VERSION = b"\x03"
_SIGNED_OFFER_DOMAIN = b"svaultai/session/opaque-read-offers-v1\x00"
_SIGNED_WIDE_OFFER_VERSION = b"\x04"
_SIGNED_WIDE_OFFER_DOMAIN = b"svaultai/session/opaque-wide-offers-v1\x00"
PIN_FREE_ITEM_READ_OFFER = 1
PIN_FREE_FILE_LIST_OFFER = 2
PIN_FREE_FILE_DOWNLOAD_OFFER = 4
PIN_FREE_FILE_CREATE_OFFER = 8
PIN_FREE_PASSWORD_ANALYSIS_OFFER = 16
PIN_FREE_FILE_MUTATION_OFFER = 32
PIN_FREE_BENEFICIARY_OFFER = 64
PIN_FREE_AUTH_DEVICE_OFFER = 128
PIN_FREE_IMPORT_OFFER = 256
PIN_FREE_PRIVATE_CHAT_OFFER = 512
PIN_FREE_MEMORY_OFFER = 1024
_SIGNED_OFFER_MASK = (31 | PIN_FREE_FILE_MUTATION_OFFER |
                      PIN_FREE_BENEFICIARY_OFFER | PIN_FREE_AUTH_DEVICE_OFFER)
_SIGNED_WIDE_OFFER_MASK = (_SIGNED_OFFER_MASK | PIN_FREE_IMPORT_OFFER |
                           PIN_FREE_PRIVATE_CHAT_OFFER |
                           PIN_FREE_MEMORY_OFFER)


def _b64url_encode(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def _b64url_decode(s: str) -> bytes:
    pad = "=" * (-len(s) % 4)
    return base64.urlsafe_b64decode((s + pad).encode("ascii"))


def _sign_token_id(token_id_bytes: bytes) -> bytes:
    return hmac.new(_get_secret(), token_id_bytes, "sha256").digest()


# Domain-separated HMAC used to derive ``auth_sessions.token_id_hash``.
# A hash leaked from the DB cannot be reused as a valid wire signature
# because the two HMAC inputs cover different byte strings.
_TOKEN_ID_HASH_DOMAIN = b"session-id/v1"


def _hash_token_id(token_id_bytes: bytes) -> bytes:
    """Return a 32-byte HMAC-SHA256 of ``token_id_bytes`` domain-separated
    from the wire signature. Stored as ``auth_sessions.token_id_hash``.
    """
    return hmac.new(
        _get_secret(),
        token_id_bytes + _TOKEN_ID_HASH_DOMAIN,
        "sha256",
    ).digest()


def _format_token(token_id_bytes: bytes) -> str:
    sig = _sign_token_id(token_id_bytes)
    return _b64url_encode(token_id_bytes + sig)


def _parse_token_claims(token: str) -> Optional[tuple[bytes, int]]:


    if not token or not isinstance(token, str):
        return None
    try:
        raw = _b64url_decode(token.strip())
    except Exception:
        return None
    if len(raw) == _TOKEN_ID_BYTES + _HMAC_BYTES:
        token_id_bytes = raw[:_TOKEN_ID_BYTES]
        provided_sig = raw[_TOKEN_ID_BYTES:]
        expected_sig = _sign_token_id(token_id_bytes)
        offer_bits = 0
    elif (len(raw) == 2 + _TOKEN_ID_BYTES + _HMAC_BYTES and
          raw[:1] == _SIGNED_OFFER_VERSION and
          not (raw[1] & ~_SIGNED_OFFER_MASK)):
        payload = raw[:2 + _TOKEN_ID_BYTES]
        token_id_bytes = raw[2:2 + _TOKEN_ID_BYTES]
        provided_sig = raw[2 + _TOKEN_ID_BYTES:]
        expected_sig = hmac.new(
            _get_secret(), _SIGNED_OFFER_DOMAIN + payload, "sha256",
        ).digest()
        offer_bits = raw[1]
    elif (len(raw) == 3 + _TOKEN_ID_BYTES + _HMAC_BYTES and
          raw[:1] == _SIGNED_WIDE_OFFER_VERSION):
        offer_bits = int.from_bytes(raw[1:3], "big")
        if (offer_bits & ~_SIGNED_WIDE_OFFER_MASK or
                not (offer_bits & ~_SIGNED_OFFER_MASK) or
                (offer_bits & PIN_FREE_PRIVATE_CHAT_OFFER and
                 (offer_bits & (PIN_FREE_ITEM_READ_OFFER |
                                PIN_FREE_FILE_LIST_OFFER |
                                PIN_FREE_FILE_DOWNLOAD_OFFER)) != 7)):
            return None
        payload = raw[:3 + _TOKEN_ID_BYTES]
        token_id_bytes = raw[3:3 + _TOKEN_ID_BYTES]
        provided_sig = raw[3 + _TOKEN_ID_BYTES:]
        expected_sig = hmac.new(
            _get_secret(), _SIGNED_WIDE_OFFER_DOMAIN + payload, "sha256",
        ).digest()
    else:
        return None
    if not hmac.compare_digest(provided_sig, expected_sig):
        return None
    return token_id_bytes, offer_bits


def _parse_token(token: str) -> Optional[bytes]:
    claims = _parse_token_claims(token)
    return claims[0] if claims is not None else None


def sign_opaque_read_offer_token(token: str, offer_bits: int) -> str:
    """Re-sign the just-issued OPAQUE login bearer with exact offer bits.

    The live schema does not distinguish OPAQUE from legacy sessions. Only
    the OPAQUE finalize handler calls this after the proof succeeds; the
    version-3 MAC then proves that handler issued the returned bearer.
    """
    if (type(offer_bits) is not int or offer_bits < 0 or
            offer_bits & ~_SIGNED_WIDE_OFFER_MASK):
        raise ValueError("invalid signed offers")
    private_chat = bool(offer_bits & PIN_FREE_PRIVATE_CHAT_OFFER)
    wide_offer = offer_bits > 255
    if (private_chat and
            offer_bits & (PIN_FREE_ITEM_READ_OFFER |
                          PIN_FREE_FILE_LIST_OFFER |
                          PIN_FREE_FILE_DOWNLOAD_OFFER) != 7):
        raise ValueError("private chat requires complete read offers")
    claims = _parse_token_claims(token)
    if claims is None or len(_b64url_decode(token)) != 48:
        raise ValueError("fresh login bearer required")
    payload = (
        _SIGNED_WIDE_OFFER_VERSION + offer_bits.to_bytes(2, "big") + claims[0]
        if wide_offer else
        _SIGNED_OFFER_VERSION + bytes([offer_bits]) + claims[0]
    )
    domain = _SIGNED_WIDE_OFFER_DOMAIN if wide_offer else _SIGNED_OFFER_DOMAIN
    sig = hmac.new(_get_secret(), domain + payload, "sha256").digest()
    return _b64url_encode(payload + sig)


def upgrade_opaque_read_offer_token(token: str, offer_bits: int) -> str:
    """Add verified offers to the same live OPAQUE session after repair.

    An unsigned bearer cannot be upgraded here. The caller must first verify
    the session, trusted device, fresh OPAQUE proof, and per-vault readiness.
    This function only checks the signed token family and monotonic bits.
    """
    claims = _parse_token_claims(token)
    if claims is None:
        raise ValueError("signed OPAQUE bearer required")
    raw = _b64url_decode(token)
    if len(raw) not in (
        2 + _TOKEN_ID_BYTES + _HMAC_BYTES,
        3 + _TOKEN_ID_BYTES + _HMAC_BYTES,
    ) or not (claims[1] & PIN_FREE_ITEM_READ_OFFER):
        raise ValueError("signed OPAQUE read offer required")
    if type(offer_bits) is not int or (offer_bits & claims[1]) != claims[1]:
        raise ValueError("offer refresh must retain existing grants")
    return sign_opaque_read_offer_token(_format_token(claims[0]), offer_bits)


# ============================================================
# Client-label normalizer (Step B.1)
#
# Coarse, server-side derivation of a session-audit label from the
# HTTP User-Agent header. Chosen from a fixed allow-list; never
# trusts arbitrary client-supplied text; length-capped at 64 chars.
#
# Order matters in the probe tuples:
#   * iOS/Android must precede macOS/Linux — iPhone UAs contain
#     "like Mac OS X", Android UAs contain "Linux".
#   * Edge must precede Chrome — Edge UAs contain "Chrome/".
#   * Chrome must precede Safari — Chrome UAs contain "Safari/".
# ============================================================

_CLIENT_LABEL_MAX_LEN = 64
_UA_INSPECTION_LIMIT = 512
_UNKNOWN_CLIENT_LABEL = "Unknown device"

_OS_PROBES = (
    ("iOS",     ("iPhone", "iPad", "iPod")),
    ("Android", ("Android",)),
    ("Windows", ("Windows",)),
    ("macOS",   ("Mac OS X", "Macintosh")),
    ("Linux",   ("Linux",)),
)

_BROWSER_PROBES = (
    ("Edge",    ("Edg/", "Edge/")),
    ("Firefox", ("Firefox/",)),
    ("Chrome",  ("Chrome/", "CriOS/")),
    ("Safari",  ("Safari/",)),
)


def normalize_client_label(user_agent: Optional[str]) -> str:
    """Return a coarse, non-PII device/browser label for auditing.

    Never returns the User-Agent verbatim. Never longer than 64 chars.
    Returns ``"Unknown device"`` for None, non-str, empty, whitespace-only,
    or unrecognized inputs. Callers MUST derive this from
    ``request.headers.get("user-agent")`` at the route boundary; no
    downstream code should invent labels from other sources.
    """
    if not isinstance(user_agent, str) or not user_agent:
        return _UNKNOWN_CLIENT_LABEL
    ua = user_agent[:_UA_INSPECTION_LIMIT].strip()
    if not ua:
        return _UNKNOWN_CLIENT_LABEL

    os_name: Optional[str] = None
    for name, probes in _OS_PROBES:
        if any(p in ua for p in probes):
            os_name = name
            break

    browser: Optional[str] = None
    for name, probes in _BROWSER_PROBES:
        if any(p in ua for p in probes):
            browser = name
            break

    if browser and os_name:
        label = f"{browser} on {os_name}"
    elif browser:
        label = browser
    elif os_name:
        label = os_name
    else:
        return _UNKNOWN_CLIENT_LABEL

    return label[:_CLIENT_LABEL_MAX_LEN]


class IssuedSession(TypedDict):
    token: str
    token_id: str
    expires_at: datetime
    vault_id: str
    vault_name: str
    client_label: str
    device_id: Optional[str]
    new_device_trusted: bool
    auth_method: str
    vault_meta: NotRequired[Optional[dict[str, object]]]


def _vault_meta_snapshot(row: dict) -> Optional[dict[str, object]]:
    """Match authenticated GET /vault-meta without exposing other columns."""
    if not {"vault_id", "pin_salt", "kdf_iterations", "total_bytes", "created_at"}.issubset(row):
        return None
    return {
        "vault_name": None,
        "vault_id": str(row["vault_id"]),
        "pin_salt": row["pin_salt"],
        "kdf_iterations": int(row.get("kdf_iterations") or KDF_LEGACY_ITERATIONS),
        "total_bytes": int(row["total_bytes"] or 0),
        "created_at": row["created_at"].isoformat() if row.get("created_at") else None,
    }


class SessionPrincipal(TypedDict):
    vault_id: str
    vault_name: str
    token_id: str
    device_id: Optional[str]
    file_v2_reader_capable: NotRequired[bool]
    pin_free_read_offers: NotRequired[int]


def issue_session_token(
    *,
    vault_id: str,
    device_id: Optional[str] = None,
    client_label: str,
    file_v2_reader_capable: bool = False,
    auth_method: str = "legacy_pin",
    vault_name: str = "",
    ttl_hours: Optional[int] = None,
    include_vault_meta: bool = False,
    connection=None,
) -> IssuedSession:
    """Mint a session token atomically under the single-session policy.

    Contract (Step B.3):
      A Vault may have at most one unrevoked ``auth_sessions`` row.
      Every successful login enforces this by revoking every existing
      unrevoked session for the vault in the SAME transaction that
      inserts the new session. The token is returned to the caller
      ONLY AFTER a successful commit.

    Transaction (single Postgres transaction):
      1. ``SELECT vault_id FROM vaults WHERE vault_id = %s FOR UPDATE``
         — serializes concurrent logins for the same vault.
      2. ``UPDATE auth_sessions SET revoked_at = NOW(),
         revoked_reason='superseded-by-new-login' WHERE vault_id = %s
         AND revoked_at IS NULL RETURNING client_label, issued_at``
         — captures the previous session's coarse label for the
         audit event without ever surfacing token_id / token_id_hash.
      3. ``INSERT INTO auth_sessions (...)`` with the new token_id and
         its 32-byte token_id_hash (see :func:`_hash_token_id`).
      4. Trust the new session's device and revoke old device rows using
         this same cursor while the vault lock is still held. Any failure
         rolls back both the session and device changes.
      5. ``INSERT INTO vault_security_events`` (type
         ``'new_session_created'``).
      6. If step 2 revoked any prior row, ``INSERT INTO
         vault_security_events`` (type ``'previous_session_revoked'``)
         with the OLD row's client_label (or NULL for pre-migration
         legacy rows without a label).
      7. ``COMMIT``.

    Race semantics: two concurrent logins for the same vault queue on
    the FOR UPDATE lock. The second to commit revokes the first's
    freshly-inserted row and inserts its own. Result: last commit
    wins — matches "phone→laptop displaces phone" scenario.

    Callers MUST supply ``client_label`` via
    :func:`normalize_client_label` applied to
    ``request.headers.get("user-agent")`` at the route boundary. This
    function never trusts client-supplied labels.

    An optional already-checked caller-owned connection avoids another pool
    checkout. Its transaction must be idle on entry. This function retains
    its own commit/rollback boundary and only closes connections it borrows.
    """
    if not vault_id:
        raise ValueError("issue_session_token requires vault_id")
    if not isinstance(client_label, str) or not client_label:
        raise ValueError("issue_session_token requires client_label")
    if auth_method not in ("legacy_pin", "opaque"):
        raise ValueError("unsupported session auth method")

    token_id_bytes = secrets.token_bytes(_TOKEN_ID_BYTES)
    token_id = str(uuid.UUID(bytes=token_id_bytes))
    token_id_hash = _hash_token_id(token_id_bytes)

    hours = SESSION_TTL_HOURS if ttl_hours is None else int(ttl_hours)
    hours = max(SESSION_TTL_HOURS_MIN, min(SESSION_TTL_HOURS_MAX, hours))
    expires_at = datetime.now(timezone.utc) + timedelta(hours=hours)

    owns_connection = connection is None
    conn = get_db() if owns_connection else connection
    new_device_trusted = False
    try:
        # _PooledConnection wraps a psycopg2 connection whose default
        # autocommit is False; the pool's close() rollback keeps that
        # invariant across borrows. No autocommit toggle needed here.
        cur = conn.cursor(cursor_factory=RealDictCursor)

        # 1. Serialize per-vault. Blocks any concurrent login for this vault.
        # Optional login metadata comes from the same locked row that
        # serializes session issuance. Older callers keep their exact query
        # and return shape; no extra metadata query or token fields are added.
        lock_query = (
            "SELECT vault_id, pin_salt, kdf_iterations, total_bytes, created_at "
            "FROM vaults WHERE vault_id = %s FOR UPDATE"
            if include_vault_meta else
            "SELECT vault_id FROM vaults WHERE vault_id = %s FOR UPDATE"
        )
        cur.execute(lock_query, (vault_id,))
        locked_vault = cur.fetchone()
        if locked_vault is None:
            raise ValueError("issue_session_token: vault_id not found")
        metadata = _vault_meta_snapshot(locked_vault) if include_vault_meta else None

        # A legacy build must not revoke the active capable session and then
        # discover it cannot open a client-only V2 file. This check runs under
        # the same per-vault lock, before any session/device mutation.
        require_file_v2_reader_for_login(
            cur, vault_id, file_v2_reader_capable,
        )

        # 2. Revoke every existing unrevoked session for this vault.
        #    Return the OLD client_label / issued_at so we can name the
        #    displaced session in the audit event (never token_id / hash).
        cur.execute(
            """
            UPDATE auth_sessions
               SET revoked_at     = NOW(),
                   revoked_reason = 'superseded-by-new-login'
             WHERE vault_id       = %s
               AND revoked_at IS NULL
            RETURNING client_label, issued_at
            """,
            (vault_id,),
        )
        revoked_rows = cur.fetchall()
        previous_client_label: Optional[str] = None
        if revoked_rows:
            # Newest revoked first — used for the audit event's label.
            _epoch = datetime.min.replace(tzinfo=timezone.utc)
            newest = max(
                revoked_rows,
                key=lambda r: (r.get("issued_at") or _epoch),
            )
            previous_client_label = newest.get("client_label")

        # 3. Insert the new, single unrevoked session.
        #    client_label_source = 1 encodes "derived from HTTP User-Agent
        #    at issue time" (see :func:`normalize_client_label`).
        cur.execute(
            """
            INSERT INTO auth_sessions (
                token_id, token_id_hash, vault_id, device_id,
                client_label, client_label_source, file_v2_reader_capable,
                auth_method, expires_at
            ) VALUES (%s, %s, %s, %s, %s, 1, %s, %s, %s)
            """,
            (
                token_id, token_id_hash, vault_id, device_id,
                client_label, file_v2_reader_capable, auth_method, expires_at,
            ),
        )

        # A current session and its sole trusted device change together.
        # Never defer this to a best-effort request after returning a token:
        # concurrent login callbacks could revoke the winning device.
        if device_id:
            from device_monitor import apply_login_device_takeover
            outcome = apply_login_device_takeover(
                cur, vault_id=vault_id, device_id=device_id,
                user_agent_brand=client_label,
            )
            new_device_trusted = outcome["new_device_trusted"]
        else:
            # Old clients may register/bind their device once using the new
            # current session. Until then no prior device remains trusted.
            cur.execute(
                """
                UPDATE trusted_devices
                   SET status = 'revoked', revoked_at = NOW(), cooldown_until = NULL
                 WHERE vault_id = %s AND status <> 'revoked'
                """,
                (vault_id,),
            )

        # 5. new_session_created event.
        cur.execute(
            """
            INSERT INTO vault_security_events
                (vault_id, event_type, client_label)
            VALUES (%s, 'new_session_created', %s)
            """,
            (vault_id, client_label),
        )

        # 6. previous_session_revoked event (only when step 2 revoked something).
        if revoked_rows:
            cur.execute(
                """
                INSERT INTO vault_security_events
                    (vault_id, event_type, client_label)
                VALUES (%s, 'previous_session_revoked', %s)
                """,
                (vault_id, previous_client_label),
            )

        conn.commit()
    except Exception:
        conn.rollback()
        # Never surface the token — the wire value is not even built yet.
        raise
    finally:
        if owns_connection:
            conn.close()

    # Only after successful commit do we compute & return the wire token.
    result: IssuedSession = {
        "token":        _format_token(token_id_bytes),
        "token_id":     token_id,
        "expires_at":   expires_at,
        "vault_id":     vault_id,
        "vault_name":   vault_name,
        "client_label": client_label,
        "device_id":    device_id,
        "new_device_trusted": new_device_trusted,
        "auth_method": auth_method,
    }
    if include_vault_meta:
        result["vault_meta"] = metadata
    return result


def revoke_session_token(token_id: str, *, reason: str = "logout") -> bool:
    """Revoke a single session by ``token_id`` and stamp ``revoked_reason``.

    Default reason is ``'logout'`` because that's the only current
    non-issuance caller. Vault-delete and other bulk paths use
    :func:`revoke_all_sessions_for_vault`.
    """
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            UPDATE auth_sessions
               SET revoked_at     = NOW(),
                   revoked_reason = %s
             WHERE token_id       = %s
               AND revoked_at IS NULL
            """,
            (reason, token_id),
        )
        affected = cur.rowcount
        conn.commit()
        return bool(affected)
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def revoke_all_sessions_for_vault(
    vault_id: str, *, reason: str = "vault-delete",
) -> int:
    """Bulk-revoke every unrevoked session for a vault (vault delete path).

    Since Step B.3 the single-session invariant guarantees at most one
    unrevoked row per vault, so callers normally see ``rowcount <= 1``.
    Retained as a defensive bulk operation for the vault-delete cascade.
    """
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            UPDATE auth_sessions
               SET revoked_at     = NOW(),
                   revoked_reason = %s
             WHERE vault_id       = %s
               AND revoked_at IS NULL
            """,
            (reason, vault_id),
        )
        affected = cur.rowcount
        conn.commit()

        try:
            from vault_chat_active_entity import clear_active_entity
            clear_active_entity(vault_id)
        except Exception:
            pass
        try:
            from vault_active_context import clear_active_context
            clear_active_context(vault_id)
        except Exception:
            pass

        return int(affected)
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


# ============================================================
# Session-error codes (Step B.3)
# ============================================================
#
# Every 401 produced by verify_session_token carries a
# machine-readable ``code`` in the response body's ``detail`` object.
# Client-side code (frontend Step B.4) will branch on the code to
# render the correct user message and — for ``session_superseded`` —
# wipe local ZK state before routing back to the auth screen.
#
# Wire shape:
#   { "detail": { "code": "<one-of-below>", "message": "<human text>" } }
#
_SESSION_ERROR_MESSAGES = {
    "invalid_session":
        "Session is invalid or missing. Please sign in again.",
    "session_expired":
        "Your session has expired. Please sign in again.",
    "session_revoked":
        "Your session has been revoked. Please sign in again.",
    "session_superseded":
        "Your Vault was signed in on another device. This session has been closed.",
}


def _auth_401(code: str) -> HTTPException:
    """Build an HTTPException with a machine-readable code + human message."""
    message = _SESSION_ERROR_MESSAGES.get(code, _SESSION_ERROR_MESSAGES["invalid_session"])
    return HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail={"code": code, "message": message},
    )


# Bumping ``last_used_at`` on every request creates a hot-write path.
# We only bump if the current value is NULL or older than this many
# seconds. 60 s matches the design doc and gives the frontend enough
# resolution for the "last activity" display.
_LAST_USED_AT_THROTTLE_SECONDS = 60


def _load_principal(
    token_id: str,
    token_id_hash: bytes,
) -> tuple[Optional[SessionPrincipal], Optional[str]]:
    """Look up the session row and classify the outcome.

    Returns ``(principal, None)`` on success or ``(None, code)`` where
    ``code`` is one of the ``_SESSION_ERROR_MESSAGES`` keys.

    Pre-0025 compatibility: legacy rows have ``token_id_hash IS NULL``.
    We look up by ``token_id`` (the primary key, always present) so the
    lookup is O(1) with no scan. When the DB row has a non-NULL hash we
    additionally compare it constant-time against the caller-provided
    hash as belt-and-braces protection against a DB whose ``token_id``
    was leaked without the HMAC secret. The wire signature check in
    :func:`_parse_token` is the primary defense.

    Never logs raw ``token_id`` or ``token_id_hash``.
    """
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT s.token_id, s.vault_id, s.device_id, s.expires_at,
                   s.revoked_at, s.revoked_reason, s.token_id_hash,
                   s.last_used_at, s.file_v2_reader_capable
              FROM auth_sessions s
              JOIN vaults v ON v.vault_id = s.vault_id
             WHERE s.token_id = %s
            """,
            (token_id,),
        )
        row = cur.fetchone()
        if row is None:
            return None, "invalid_session"

        row_hash = row["token_id_hash"]
        if row_hash is not None:
            # Constant-time compare; row_hash comes back as memoryview
            # under psycopg2 — coerce to bytes for compare_digest.
            if not hmac.compare_digest(bytes(row_hash), token_id_hash):
                return None, "invalid_session"

        if row["revoked_at"] is not None:
            reason = (row["revoked_reason"] or "").strip()
            if reason == "superseded-by-new-login":
                return None, "session_superseded"
            return None, "session_revoked"

        if row["expires_at"] <= datetime.now(timezone.utc):
            return None, "session_expired"

        # Throttled last_used_at bump — only fires when the current
        # value is NULL or > 60 s stale. Failure is best-effort:
        # authentication has already succeeded.
        try:
            cur.execute(
                """
                UPDATE auth_sessions
                   SET last_used_at = NOW()
                 WHERE token_id = %s
                   AND (last_used_at IS NULL
                        OR last_used_at < NOW() - INTERVAL '%s seconds')
                """,
                (token_id, _LAST_USED_AT_THROTTLE_SECONDS),
            )
            conn.commit()
        except Exception:
            conn.rollback()
            # No token_id or hash in the log message.
            logger.exception("[AUTH] last_used_at bump failed")

        principal: SessionPrincipal = {
            "vault_id":   str(row["vault_id"]),
            # The account's human login name is client-private.  Keep the
            # legacy principal key as an empty compatibility value so older
            # authenticated handlers cannot accidentally receive it.
            "vault_name": "",
            "token_id":   str(row["token_id"]),
            "device_id":  row["device_id"],
            "file_v2_reader_capable": bool(row.get("file_v2_reader_capable", False)),
        }
        return principal, None
    finally:
        conn.close()


def require_signed_offer_route(principal: SessionPrincipal, *, path: str) -> None:
    """Keep offered routes PIN-free for the lifetime of the signed bearer."""
    offers = principal.get("pin_free_read_offers", 0)
    if (type(offers) is not int or offers < 0 or
            offers & ~_SIGNED_WIDE_OFFER_MASK):
        raise _auth_401("invalid_session")
    path = path.rstrip("/")
    if offers & PIN_FREE_ITEM_READ_OFFER and path in (
            "/delete-login", "/manage/login", "/manage/login/delete",
            "/crypto/save-wallet-profile", "/crypto/save-sensitive-backup",
            "/crypto/reveal-sensitive-backup", "/crypto/save-note",
            "/vault-analysis/coverage",
            "/vault-analysis/drain-text-extraction",
            "/vault-analysis/backfill-chunked-text-extraction",
            "/vault-analysis/backfill-archive-signals"):
        # Signed-read clients have no caller for these older compatibility
        # contracts. Preserve them for unoffered clients during cutover.
        raise HTTPException(status_code=409,
                            detail="pin_free_client_required")
    if (offers & PIN_FREE_ITEM_READ_OFFER and
            path.startswith("/vault/file/") and path.endswith("/text") and
            path.count("/") == 4):
        raise HTTPException(status_code=409,
                            detail="pin_free_client_required")
    if (offers & PIN_FREE_AUTH_DEVICE_OFFER and path in (
            "/get-or-create-vault-meta", "/verify-pin",
            "/rotate-vault-kdf", "/vault-stats",
            "/devices/request-self-approval",
            "/devices/finalize-self-approval",
            "/vault/delete/confirm")):
        raise HTTPException(status_code=409,
                            detail="pin_free_auth_device_required")
    if offers & PIN_FREE_IMPORT_OFFER and (
            path == "/imports/start" or
            (path.startswith("/imports/") and
             path.rsplit("/", 1)[-1] in ("cancel", "complete") and
             path.count("/") == 3)):
        raise HTTPException(status_code=409,
                            detail="pin_free_import_required")
    if (path == "/security-center/analyze-passwords" and
            offers & PIN_FREE_PASSWORD_ANALYSIS_OFFER):
        raise HTTPException(status_code=409,
                            detail="pin_free_password_analysis_required")
    if (path in ("/memory/list", "/memory/create", "/memory/update",
                "/memory/delete") and offers & PIN_FREE_MEMORY_OFFER):
        raise HTTPException(status_code=409,
                            detail="pin_free_memory_required")
    if (path in ("/beneficiary/create", "/beneficiary/link",
                "/beneficiary/list-mine", "/beneficiary/list-inheritances",
                "/beneficiary/request-transfer",
                "/beneficiary/cancel-transfer", "/beneficiary/claim-transfer",
                "/beneficiary/delete") and
            offers & PIN_FREE_BENEFICIARY_OFFER):
        raise HTTPException(status_code=409,
                            detail="pin_free_beneficiary_required")
    if offers & PIN_FREE_PRIVATE_CHAT_OFFER and (
            path == "/chat" or path == "/vault-analysis/deep-answer" or
            (path.startswith("/vault-analysis/deep-answer/") and
             path.rsplit("/", 1)[-1] in ("poll", "debug")) or
            (path.startswith("/files/") and path.endswith("/related") and
             path.count("/") == 3)):
        raise HTTPException(status_code=409,
                            detail="pin_free_private_chat_required")
    if offers & PIN_FREE_FILE_MUTATION_OFFER and path in (
            "/name-file", "/manage/file", "/manage/file/delete",
            "/delete-file"):
        raise HTTPException(status_code=409,
                            detail="pin_free_file_mutation_required")
    if (path in ("/upload-file", "/upload-file/init",
                 "/upload-file/finalize", "/upload-file/abort") and
            offers & PIN_FREE_FILE_CREATE_OFFER):
        raise HTTPException(status_code=409, detail="pin_free_file_create_required")
    blocked_read = (
        (path in ("/list-secure-items", "/get-secure-item",
                  "/list-login-names", "/get-login", "/login-count",
                  "/manage/list-login-names", "/manage/list-secure-items",
                  "/manage/logins-full") and
         bool(offers & PIN_FREE_ITEM_READ_OFFER))
        or (path == "/list-files" and
            bool(offers & PIN_FREE_FILE_LIST_OFFER))
        or (path in ("/download-file", "/download-file/manifest") and
            bool(offers & PIN_FREE_FILE_DOWNLOAD_OFFER))
        or (path.startswith("/files/") and path.endswith("/related") and
            path.count("/") == 3 and
            bool(offers & (PIN_FREE_FILE_LIST_OFFER |
                           PIN_FREE_FILE_DOWNLOAD_OFFER)))
    )
    if blocked_read:
        raise HTTPException(status_code=409, detail="pin_free_read_required")


async def verify_session_token(request: Request) -> SessionPrincipal:
    """FastAPI dependency: authenticate a request or raise a coded 401.

    Never logs the raw token, token_id, or token_id_hash. All error
    paths raise a 401 with ``detail={"code": ..., "message": ...}``.
    """
    auth_header = request.headers.get("authorization") or ""
    if not auth_header.lower().startswith("bearer "):
        raise _auth_401("invalid_session")

    token = auth_header.split(" ", 1)[1].strip()
    claims = _parse_token_claims(token)
    if claims is None:
        raise _auth_401("invalid_session")
    token_id_bytes, signed_offers = claims

    token_id = str(uuid.UUID(bytes=token_id_bytes))
    token_id_hash = _hash_token_id(token_id_bytes)

    principal, error_code = _load_principal(token_id, token_id_hash)
    if principal is None:
        raise _auth_401(error_code or "invalid_session")
    principal["pin_free_read_offers"] = signed_offers
    require_signed_offer_route(principal, path=request.url.path)

    # Best-effort device presence signal; never blocks or logs the token.
    try:
        from device_monitor import monitor_best_effort
        monitor_best_effort(request, principal)
    except Exception:
        logger.exception("[AUTH] device monitor swallowed exception")

    return principal


__all__ = [
    "IssuedSession",
    "SessionPrincipal",
    "SESSION_TTL_HOURS",
    "issue_session_token",
    "normalize_client_label",
    "revoke_session_token",
    "revoke_all_sessions_for_vault",
    "verify_session_token",
    "reset_secret_for_tests",
]
