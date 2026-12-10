"""Zero-knowledge OPAQUE (RFC 9807) auth routes.

Endpoints:

* ``POST /auth/zk-register-init``      — client sends
    (vault_handle, ke1_registration_request); server replies with
    ``ke2_registration_response``.
* ``POST /auth/zk-register-finalize``  — client sends
    (vault_handle, ke3_registration_upload, wrapped_mvk,
    wrapped_sk_vault, pk_vault_public, display_name_ciphertext,
    account_type, acknowledged_irrecoverable); server writes the
    ``vaults`` row, ``account_members`` link, and empty
    ``account_subscriptions``; issues an initial session token bound
    to the newly-minted vault_id.
* ``POST /auth/zk-login-init``         — client sends
    (vault_handle, ke1_credential_request); server looks up the
    registration record, runs OPAQUE ``server_login_start``, stores
    the resulting server_state in ``vault_zk_login_slots`` under a
    fresh ``slot_id``, returns (slot_id, ke2_credential_response).
* ``POST /auth/zk-login-finalize``     — client sends
    (slot_id, ke3_credential_finalization); server finalizes,
    consumes the slot (single-use), issues a session token, returns
    wrapped MVK / wrapped_sk_vault / display_name_ciphertext for
    the client to decrypt locally.
* ``POST /auth/zk-verify-init/finalize`` — current trusted session completes
    a fresh OPAQUE exchange. Finalize returns a short-lived, one-time
    session-bound proof for a sensitive action without issuing a new session.
* ``POST /auth/zk-adopt``              — authenticated LEGACY user
    (session issued via the old ``/auth/login`` path) supplies their
    freshly-constructed ZK state (vault_handle, opaque_registration
    upload path already run, wrapped_mvk under new KEK, ...). Server
    writes the ZK columns. Legacy PIN material is retained until its
    encrypted content is migrated; adoption is disabled during the private
    PIN cutover to avoid falsely treating that material as safe.
    Idempotent: a second call for a vault that already has a
    vault_handle returns 409 Conflict.

The server sees NO plaintext PIN, NO vault master key, NO plaintext
display name in any of these paths. The plaintext vault_handle
transits the login request over TLS, is used only for row lookup, is
never logged, and is discarded end-of-request.

Nothing here contains cryptography. All OPAQUE operations are
delegated to ``opaque_server_module`` which delegates to the audited
``opaque-ke`` crate via ``vaultai_opaque_server`` pyo3 wheel.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import logging
import os
from file_v2_client_capability import request_has_file_v2_reader
from legacy_source_snapshot import source_snapshot
from zk_migration_flags import ZkMigrationFlags
from zk_raw_pin_content_gate import raw_pin_content_disabled
import secrets
import time
import uuid
from contextlib import contextmanager
from contextvars import ContextVar
from datetime import datetime, timedelta, timezone
from functools import wraps
from typing import Any, Optional

from starlette.concurrency import run_in_threadpool


_ZK_LOGIN_PHASES = ("limiter", "validation", "db", "opaque", "session", "trust", "metadata")
_zk_login_timings: ContextVar[Optional[dict[str, float]]] = ContextVar(
    "zk_login_timings", default=None,
)


def _timed_zk_login(step: str):
    def decorate(handler):
        @wraps(handler)
        def timed(*args, **kwargs):
            started = time.perf_counter()
            timings = dict.fromkeys(_ZK_LOGIN_PHASES, 0.0)
            context_token = _zk_login_timings.set(timings)
            outcome = 500
            try:
                result = handler(*args, **kwargs)
                outcome = 200
                return result
            except HTTPException as exc:
                outcome = exc.status_code
                raise
            finally:
                _zk_login_timings.reset(context_token)
                # Closed-set stage, status and durations; never identifiers,
                # PIN, OPAQUE messages, registration records or session tokens.
                logger.info(
                    "[AUTH-ZK-TIMING] step=%s status=%s limiter_ms=%.1f "
                    "validation_ms=%.1f db_ms=%.1f opaque_ms=%.1f session_ms=%.1f "
                    "trust_ms=%.1f metadata_ms=%.1f total_ms=%.1f",
                    step, outcome, *(timings[key] * 1000 for key in _ZK_LOGIN_PHASES),
                    (time.perf_counter() - started) * 1000,
                )
        return timed
    return decorate


@contextmanager
def _zk_login_phase(phase: str):
    started = time.perf_counter()
    try:
        yield
    finally:
        timings = _zk_login_timings.get()
        if timings is not None:
            timings[phase] += time.perf_counter() - started


@contextmanager
def _zk_login_connection():
    with _zk_login_phase("db"):
        conn = get_db()
    try:
        yield conn
    finally:
        with _zk_login_phase("db"):
            conn.close()


def _handle_fingerprint(handle_bytes: bytes) -> str:
    """First 4 bytes of SHA-256(handle_bytes), hex-encoded.

    Non-reversible pointer to a specific vault_handle that can be
    correlated across register + login logs without exposing the
    handle itself or the username it derives from.
    """
    return hashlib.sha256(handle_bytes).hexdigest()[:8]


def _record_fingerprint(record_bytes: bytes) -> str:
    """First 4 bytes of SHA-256(opaque_registration_record), hex.

    A stable identifier for the stored OPAQUE record that lets an
    operator confirm the same record byte-for-byte was used at
    register-finish and at every subsequent login-init without
    logging the record itself (which is registration-secret material).
    """
    return hashlib.sha256(record_bytes).hexdigest()[:8]


def _bytes_or_none(value: object) -> Optional[bytes]:
    if value is None:
        return None
    return bytes(value)


# Length of the client-derived username lookup identifier
# (SHA-256 output). See vault_handle.dart::deriveUsernameLookupV1
# and migration 0030_username_blind_index.
USERNAME_LOOKUP_V1_BYTES = 32


def _lookup_v1_fingerprint(lookup: bytes) -> str:
    """8-hex fingerprint of a username_lookup_v1 value for correlated
    logs. The full 32 bytes are already non-reversible without a
    dictionary attack on common usernames; the fingerprint truncates
    further so no log line carries the entire lookup id.
    """
    return hashlib.sha256(lookup).hexdigest()[:8]


def _decode_lookup_v1_or_400(text: str) -> bytes:
    """base64url-decode the client-supplied username_lookup and
    verify it is 32 bytes. Rejects malformed or wrong-length values
    with HTTP 400 so a stale/hostile client can't sneak past the
    UNIQUE index by supplying a truncated identifier.
    """
    raw = _b64url_decode(
        text, name="username_lookup", max_bytes=USERNAME_LOOKUP_V1_BYTES + 4,
    )
    if len(raw) != USERNAME_LOOKUP_V1_BYTES:
        raise HTTPException(
            status_code=400,
            detail=f"username_lookup must be exactly "
                   f"{USERNAME_LOOKUP_V1_BYTES} bytes",
        )
    return raw

from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel, Field, field_validator
from psycopg2 import errors as pg_errors
from psycopg2.extras import RealDictCursor

from auth_local import (
    SessionPrincipal,
    _get_secret,
    PIN_FREE_ITEM_READ_OFFER,
    PIN_FREE_FILE_LIST_OFFER,
    PIN_FREE_FILE_DOWNLOAD_OFFER,
    PIN_FREE_FILE_CREATE_OFFER,
    PIN_FREE_FILE_MUTATION_OFFER,
    PIN_FREE_PASSWORD_ANALYSIS_OFFER,
    PIN_FREE_BENEFICIARY_OFFER,
    PIN_FREE_AUTH_DEVICE_OFFER,
    PIN_FREE_IMPORT_OFFER,
    PIN_FREE_PRIVATE_CHAT_OFFER,
    PIN_FREE_MEMORY_OFFER,
    issue_session_token,
    sign_opaque_read_offer_token,
    _vault_meta_snapshot,
    normalize_client_label,
    verify_session_token,
)
from device_gate import verify_trusted_device
from inheritance_protocol import ZK_BENEFICIARY_V2_MARKER
from opaque_server_module import (
    OpaqueError,
    OpaqueProtocolError,
    OpaqueSetupMissing,
    OpaqueWheelMissing,
    login_finish as opaque_login_finish,
    login_start as opaque_login_start,
    registration_finish as opaque_registration_finish,
    registration_start as opaque_registration_start,
)
from rate_limit_auth import (
    enforce_login_finalize_rate_limit,
    enforce_login_init_rate_limits,
    enforce_login_account_rate_limit,
    enforce_login_rate_limit,
    enforce_signup_rate_limit,
)
from vault_core import KDF_LEGACY_ITERATIONS, get_db
from vault_handle import (
    InvalidVaultHandle,
    VAULT_HANDLE_BYTES,
    from_display,
    to_display,
)


logger = logging.getLogger(__name__)
router = APIRouter()


LOGIN_SLOT_TTL_SECONDS = 90
VERIFY_SLOT_VERSION = "v1"
VERIFY_SLOT_DOMAIN = b"zk-pin-reverify-slot/v1\x00"
RECENT_PROOF_VERSION = "p1"
RECENT_PROOF_DOMAIN = b"zk-recent-opaque-proof/v1\x00"
RECENT_PROOF_TTL_SECONDS = 5 * 60
REPAIR_PROOF_VERSION = "rp1"
REPAIR_PROOF_DOMAIN = b"zk-repair-opaque-proof/v1\x00"
REPAIR_TRANSCRIPT_DOMAIN = b"svaultai-zk-repair-transcript/v1\x00"
PENDING_SLOT_VERSION = "pv1"
PENDING_SLOT_DOMAIN = b"zk-pending-device-slot/v1\x00"
PENDING_PROOF_VERSION = "pp1"
PENDING_PROOF_DOMAIN = b"zk-pending-self-approval-proof/v1\x00"

MAX_OPAQUE_MESSAGE_BYTES = 8 * 1024
MAX_WRAPPED_BLOB_BYTES = 64 * 1024
ZK_REPAIR_PIN_SESSION_FRESH_SECONDS = 5 * 60


GENERIC_ZK_AUTH_ERROR = "Wrong username or PIN."
DUPLICATE_USERNAME_ERROR = (
    "That username is already taken. Please choose another."
)

ZK_REPAIR_BRANCH_PRESERVE = "preserve_existing_key"
ZK_REPAIR_BRANCH_ROTATE = "rotate_new_key"


def _verifier_free_registration_enabled() -> bool:
    """Permit a new ZK row only after the keyless client rollout is ready.

    The old client still depends on server PIN verification for chat and
    several legacy routes. Enabling this flag before those paths are migrated
    would create a vault that authenticates but cannot use those features.
    """
    return os.getenv(
        "VAULTAI_ZK_VERIFIER_FREE_REGISTRATION_ENABLED", "false",
    ).strip().lower() == "true"


def pending_device_proof_enabled() -> bool:
    return os.getenv(
        "VAULTAI_ZK_PENDING_DEVICE_PROOF_ENABLED", "true",
    ).strip().lower() == "true"


def pending_device_proof_available_for(principal: SessionPrincipal) -> bool:
    """Keep a signed session's proof path after the offer flag changes."""
    return pending_device_proof_enabled() or bool(
        principal.get("pin_free_read_offers", 0) & PIN_FREE_AUTH_DEVICE_OFFER
    )


def _b64url_decode(value: str, *, name: str, max_bytes: int) -> bytes:
    if not isinstance(value, str) or not value:
        raise HTTPException(
            status_code=400,
            detail=f"{name} is required",
        )
    if len(value) > max_bytes * 2:
        raise HTTPException(
            status_code=413,
            detail=f"{name} exceeds size limit",
        )
    try:
        decoded = base64.urlsafe_b64decode(
            value + "=" * (-len(value) % 4)
        )
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(
            status_code=400,
            detail=f"{name} is not valid base64url",
        ) from exc
    if len(decoded) > max_bytes:
        raise HTTPException(
            status_code=413,
            detail=f"{name} exceeds byte limit",
        )
    return decoded


def _b64url_encode(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _decode_handle_or_400(display: str) -> bytes:
    try:
        return from_display(display)
    except InvalidVaultHandle as exc:
        raise HTTPException(
            status_code=400, detail="vault_handle is malformed",
        ) from exc


def _opaque_credential_id(handle_bytes: bytes) -> bytes:
    """Return the UTF-8 bytes of ``base64url(handle_bytes)`` — the value
    passed to opaque-ke's ``credential_identifier`` on both sides.

    The Flutter web client cannot pass raw binary through
    ``@serenity-kit/opaque``'s ``userIdentifier`` (that API accepts a
    string). Both sides therefore agree to use the base64url text form
    of the 15-byte handle as the credential id. Same information
    content, cross-language wire-compatible.
    """
    return _b64url_encode(handle_bytes).encode("ascii")


class ZkRegisterInitRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke1: str = Field(..., min_length=1)
    # Client-derived 32-byte username lookup identifier (base64url,
    # no padding). See vault_handle.dart::deriveUsernameLookupV1:
    #   lookup_v1 = SHA-256(b"vaultai.username_lookup.v1|"
    #                       || nfkc_casefolded_utf8_username)
    # The raw username is NEVER sent to the server. The server sees
    # only this 32-byte one-way lookup. It is required for every new
    # registration; accepting a new row without it would create an
    # account that cannot use the private-name login protocol.
    username_lookup: str = Field(..., min_length=1, max_length=200)


class ZkRegisterInitResponse(BaseModel):
    ke2: str


@router.post("/auth/zk-register-init", response_model=ZkRegisterInitResponse)
async def zk_register_init(
    payload: ZkRegisterInitRequest,
    request: Request,
) -> ZkRegisterInitResponse:
    return await run_in_threadpool(_zk_register_init_sync, payload, request)


def _zk_register_init_sync(
    payload: ZkRegisterInitRequest, request: Request,
) -> ZkRegisterInitResponse:
    enforce_signup_rate_limit(request)
    handle_bytes = _decode_handle_or_400(payload.vault_handle)
    ke1 = _b64url_decode(payload.ke1, name="ke1",
                         max_bytes=MAX_OPAQUE_MESSAGE_BYTES)

    # Registration-init must not look up account membership. Existing and
    # unused identifiers take the same OPAQUE path and response shape. The
    # atomic UNIQUE index at finalize remains the authority for collisions.
    _decode_lookup_v1_or_400(payload.username_lookup)

    try:
        ke2 = opaque_registration_start(ke1, _opaque_credential_id(handle_bytes))
    except OpaqueWheelMissing:
        logger.exception("[ZK-REGISTER] opaque wheel missing")
        raise HTTPException(
            status_code=503, detail="zk auth not available in this build",
        )
    except OpaqueSetupMissing:
        logger.exception("[ZK-REGISTER] opaque setup env var not set")
        raise HTTPException(
            status_code=503, detail="zk auth not configured",
        )
    except OpaqueError:
        logger.warning("[ZK-REGISTER] init rejected")
        raise HTTPException(status_code=400, detail="registration rejected")
    return ZkRegisterInitResponse(ke2=_b64url_encode(ke2))


class ZkRegisterFinalizeRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke3: str = Field(..., min_length=1)
    wrapped_mvk: str = Field(..., min_length=1)
    wrapped_sk_vault: str = Field(..., min_length=1)
    pk_vault_public: str = Field(..., min_length=1)
    display_name_ciphertext: str = Field(..., min_length=1)
    acknowledged_irrecoverable: bool
    device_id: Optional[str] = Field(default=None, max_length=128)
    # Transitional compatibility only. New ZK clients omit this field once
    # the verifier-free registration rollout is enabled. Existing clients
    # that still send it are rejected then, before a partial vault is made.
    pin_salt: str = Field(..., min_length=1, max_length=200)
    pin_verifier: Optional[str] = Field(default=None, min_length=1, max_length=400)
    kdf_iterations: int = Field(..., ge=100_000, le=2_000_000)
    # Same as ZkRegisterInitRequest.username_lookup — required 32-byte
    # one-way lookup derived client-side from the canonical username.
    username_lookup: str = Field(..., min_length=1, max_length=200)

    @field_validator("acknowledged_irrecoverable")
    @classmethod
    def _must_ack(cls, v: bool) -> bool:
        if not v:
            raise ValueError(
                "acknowledged_irrecoverable must be true; the vault is "
                "irrecoverable if the PIN is lost."
            )
        return v


class ZkRegisterFinalizeResponse(BaseModel):
    vault_id: str
    vault_handle: str
    session_token: str


@router.post("/auth/zk-register-finalize", response_model=ZkRegisterFinalizeResponse)
async def zk_register_finalize(
    payload: ZkRegisterFinalizeRequest,
    request: Request,
) -> ZkRegisterFinalizeResponse:
    return await run_in_threadpool(_zk_register_finalize_sync, payload, request)


def _zk_register_finalize_sync(
    payload: ZkRegisterFinalizeRequest, request: Request,
) -> ZkRegisterFinalizeResponse:
    # In strict mode, the client must declare the complete private protocol
    # before any account row can be created. The ASGI fence rejects older
    # clients before reading their body; this is a second route-level check.
    from strict_raw_pin_ingress_gate import (
        require_strict_private_client, strict_raw_pin_ingress_enabled,
    )
    require_strict_private_client(request)
    enforce_signup_rate_limit(request)

    verifier_free = _verifier_free_registration_enabled()
    if (raw_pin_content_disabled() or strict_raw_pin_ingress_enabled()) and not verifier_free:
        # An incomplete server rollout must not create a new ZK row with a
        # reusable offline PIN verifier. Require the deliberate paired flag.
        raise HTTPException(
            status_code=503,
            detail={
                "code": "private_signup_not_ready",
                "message": "Private vault creation is temporarily unavailable.",
            },
        )
    if verifier_free and payload.pin_verifier is not None:
        raise HTTPException(
            status_code=409,
            detail={
                "code": "client_update_required",
                "message": "Update SVaultAI before creating a new vault.",
            },
        )
    if not verifier_free and payload.pin_verifier is None:
        raise HTTPException(
            status_code=503,
            detail={
                "code": "private_signup_not_ready",
                "message": "Private vault creation is temporarily unavailable.",
            },
        )
    # The schema retains a NOT NULL text column for legacy rows. An empty
    # string is deliberately not a verifier and cannot test PIN guesses.
    stored_pin_verifier = "" if verifier_free else payload.pin_verifier

    handle_bytes = _decode_handle_or_400(payload.vault_handle)
    ke3 = _b64url_decode(
        payload.ke3, name="ke3", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
    )
    wrapped_mvk = _b64url_decode(
        payload.wrapped_mvk, name="wrapped_mvk",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )
    wrapped_sk_vault = _b64url_decode(
        payload.wrapped_sk_vault, name="wrapped_sk_vault",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )
    pk_vault_public = _b64url_decode(
        payload.pk_vault_public, name="pk_vault_public",
        max_bytes=64,
    )
    if len(pk_vault_public) != 32:
        raise HTTPException(
            status_code=400,
            detail="pk_vault_public must be 32 bytes (X25519 point)",
        )
    display_name_ciphertext = _b64url_decode(
        payload.display_name_ciphertext,
        name="display_name_ciphertext",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )

    try:
        record = opaque_registration_finish(ke3)
    except OpaqueWheelMissing:
        raise HTTPException(
            status_code=503, detail="zk auth not available",
        )
    except OpaqueError:
        raise HTTPException(status_code=400, detail="registration rejected")

    # Safe diagnostic: the SAME (handle_fpr, record_fpr) pair should
    # appear later in the [ZK-LOGIN-INIT] log for this account. If a
    # subsequent login shows a DIFFERENT record_fpr for the same
    # handle_fpr, the record on disk was silently rewritten — a
    # storage-layer bug.
    logger.info(
        "[ZK-REGISTER-FINALIZE] pid=%d handle_fpr=%s record_fpr=%s "
        "stage=registration_finish",
        os.getpid(),
        _handle_fingerprint(handle_bytes),
        _record_fingerprint(record),
    )

    # Decode the client's one-way lookup once. New private-identifier
    # registrations never write a NULL lookup.
    lookup_bytes = _decode_lookup_v1_or_400(payload.username_lookup)

    # The human login name remains on the user's device.  The legacy
    # ``vault_name`` column receives only a deterministic opaque row label so
    # old internal joins keep working without storing readable usernames.
    vault_id = str(uuid.uuid4())
    opaque_vault_label = f"vault-{vault_id.replace('-', '')}"

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            INSERT INTO accounts (account_id, account_type, sales_channel)
            VALUES (gen_random_uuid(), 'individual', 'self_service')
            RETURNING account_id
            """,
        )
        account_id = cur.fetchone()["account_id"]

        try:
            cur.execute(
                """
                INSERT INTO vaults (
                  vault_id, pin_salt, pin_verifier, kdf_iterations,
                  vault_handle, opaque_registration_record,
                  wrapped_mvk, wrapped_sk_vault, pk_vault_public,
                  display_name_ciphertext,
                  account_id, acknowledged_irrecoverable,
                  vault_name,
                  username_lookup_v1
                )
                VALUES (
                  %s, %s, %s, %s,
                  %s, %s,
                  %s, %s, %s,
                  %s,
                  %s, %s,
                  %s,
                  %s
                )
                RETURNING vault_id
                """,
                (
                    vault_id,
                    payload.pin_salt, stored_pin_verifier,
                    payload.kdf_iterations,
                    handle_bytes, record,
                    wrapped_mvk, wrapped_sk_vault, pk_vault_public,
                    display_name_ciphertext,
                    account_id, payload.acknowledged_irrecoverable,
                    opaque_vault_label,
                    lookup_bytes,
                ),
            )
        except pg_errors.UniqueViolation as exc:
            # The vaults INSERT sits in the same implicit transaction
            # as the accounts INSERT above; rollback here undoes both,
            # so no orphan ``accounts`` row is left behind. Either the
            # vault_handle partial UNIQUE fired (same derivation as an
            # existing row) OR the username_lookup_v1 partial UNIQUE
            # fired (same canonical username as an existing row under
            # any derivation). Both cases surface as the same 409 to
            # the client — the difference is diagnostic only. This is
            # the ATOMIC duplicate-registration gate. Concurrent
            # registrations of the same username also collide here.
            conn.rollback()
            logger.warning(
                "[ZK-REGISTER] duplicate on finalize (handle_fpr=%s lookup_fpr=%s)",
                _handle_fingerprint(handle_bytes),
                _lookup_v1_fingerprint(lookup_bytes),
            )
            raise HTTPException(
                status_code=409,
                detail=DUPLICATE_USERNAME_ERROR,
            ) from exc
        _new_vault_row = cur.fetchone()
        vault_id = str(_new_vault_row["vault_id"])

        cur.execute(
            """
            INSERT INTO account_members (account_id, vault_id, role, status)
            VALUES (%s, %s, 'owner', 'active')
            """,
            (account_id, vault_id),
        )
        cur.execute(
            """
            INSERT INTO account_subscriptions (account_id)
            VALUES (%s)
            ON CONFLICT (account_id) DO NOTHING
            """,
            (account_id,),
        )
        conn.commit()
    finally:
        conn.close()

    token = issue_session_token(
        vault_id=vault_id,
        vault_name="",
        device_id=payload.device_id,
        client_label=normalize_client_label(request.headers.get("user-agent")),
        file_v2_reader_capable=request_has_file_v2_reader(request),
        auth_method="opaque",
    )

    # Session issuance and device takeover have already committed together.

    return ZkRegisterFinalizeResponse(
        vault_id=vault_id,
        vault_handle=to_display(handle_bytes),
        session_token=token["token"],
    )


class ZkLoginInitRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke1: str = Field(..., min_length=1)
    # Optional client-derived 32-byte username_lookup_v1 (base64url).
    # Used as a fallback lookup when the vault_handle bytes don't
    # match a row (legacy random-handle accounts, or a future
    # normalization tweak), AND to opportunistically backfill legacy
    # NULL rows so subsequent duplicate registrations collide on the
    # partial UNIQUE index. Never persisted from the request itself.
    username_lookup: Optional[str] = Field(
        default=None, min_length=1, max_length=200,
    )


class ZkLoginInitResponse(BaseModel):
    slot_id: str
    ke2: str


@router.post("/auth/zk-login-init", response_model=ZkLoginInitResponse)
async def zk_login_init(
    payload: ZkLoginInitRequest,
    request: Request,
) -> ZkLoginInitResponse:
    # Redis, psycopg2 and OPAQUE are synchronous. Keep the whole exchange off
    # the event loop so a slow dependency cannot stall unrelated requests.
    return await run_in_threadpool(_zk_login_init_sync, payload, request)


@_timed_zk_login("init")
def _zk_login_init_sync(
    payload: ZkLoginInitRequest,
    request: Request,
) -> ZkLoginInitResponse:
    try:
        with _zk_login_phase("validation"):
            handle_bytes = _decode_handle_or_400(payload.vault_handle)
            ke1 = _b64url_decode(
                payload.ke1, name="ke1", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
            )
            lookup_bytes: Optional[bytes] = None
            if payload.username_lookup is not None:
                lookup_bytes = _decode_lookup_v1_or_400(payload.username_lookup)
    except HTTPException as exc:
        # Invalid syntax still consumes the coarse source budget; an already
        # exhausted budget takes precedence over the normal validation 400.
        if exc.status_code == 400:
            with _zk_login_phase("limiter"):
                enforce_login_rate_limit(request)
        raise

    with _zk_login_phase("limiter"):
        enforce_login_init_rate_limits(
            request, handle_bytes=handle_bytes, lookup_bytes=lookup_bytes,
        )

    with _zk_login_connection() as conn:
        with _zk_login_phase("db"):
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """
                SELECT vault_id, opaque_registration_record, vault_handle,
                       username_lookup_v1
                FROM vaults
                WHERE vault_handle = %s
                  AND opaque_registration_record IS NOT NULL
                """,
                (handle_bytes,),
            )
            row = cur.fetchone()
            # Fallback: a client-supplied vault_handle that misses may
            # still name a real account if the client's derivation drifted
            # since registration (algorithm change, normalization tweak,
            # or a legacy random-handle account). Look it up by the
            # canonical-username lookup identifier instead.
            if row is None and lookup_bytes is not None:
                cur.execute(
                    """
                    SELECT vault_id, opaque_registration_record, vault_handle,
                           username_lookup_v1
                    FROM vaults
                    WHERE username_lookup_v1 = %s
                      AND opaque_registration_record IS NOT NULL
                    """,
                    (lookup_bytes,),
                )
                row = cur.fetchone()
            # Conflict-detected opportunistic backfill: if the row we
            # matched carries NULL, we would like to populate it so a
            # subsequent duplicate registration for the same canonical
            # username collides on the partial UNIQUE index. But we MUST
            # first check whether the same lookup_bytes are already
            # claimed by a DIFFERENT row (two legacy accounts that would
            # both belong to the same canonical username). In that case
            # we refuse to backfill and write an audit row for operator
            # review. Login still proceeds — refusing backfill does not
            # affect the current unlock; it only defers uniqueness
            # enforcement until the operator resolves the conflict.
            if (
                row is not None
                and lookup_bytes is not None
                and row["username_lookup_v1"] is None
            ):
                cur.execute(
                    """
                    SELECT vault_id FROM vaults
                    WHERE username_lookup_v1 = %s
                      AND vault_id <> %s
                    LIMIT 1
                    """,
                    (lookup_bytes, row["vault_id"]),
                )
                conflict = cur.fetchone()
                if conflict is None:
                    cur.execute(
                        """
                        UPDATE vaults
                           SET username_lookup_v1 = %s
                         WHERE vault_id = %s
                           AND username_lookup_v1 IS NULL
                        """,
                        (lookup_bytes, row["vault_id"]),
                    )
                    conn.commit()
                else:
                    cur.execute(
                        """
                        INSERT INTO username_lookup_conflict_events (
                          login_vault_id, other_vault_id,
                          username_lookup_v1_fpr
                        )
                        VALUES (%s, %s, %s)
                        """,
                        (
                            row["vault_id"],
                            conflict["vault_id"],
                            _lookup_v1_fingerprint(lookup_bytes),
                        ),
                    )
                    conn.commit()
                    logger.warning(
                        "[ZK-LOGIN-INIT] legacy backfill conflict pid=%d "
                        "login_vault_id=%s other_vault_id=%s lookup_fpr=%s",
                        os.getpid(),
                        row["vault_id"],
                        conflict["vault_id"],
                        _lookup_v1_fingerprint(lookup_bytes),
                    )
            # End the lookup/backfill transaction before OPAQUE, just as
            # releasing the former first lease did. Keep the checked lease.
            conn.rollback()
        if row is None or row["opaque_registration_record"] is None:
            logger.info(
                "[ZK-LOGIN-INIT] no vault for handle "
                "pid=%d handle_fpr=%s lookup_fpr=%s",
                os.getpid(),
                _handle_fingerprint(handle_bytes),
                _lookup_v1_fingerprint(lookup_bytes)
                if lookup_bytes is not None else "-",
            )
            raise HTTPException(
                status_code=401, detail=GENERIC_ZK_AUTH_ERROR,
            )

        with _zk_login_phase("limiter"):
            enforce_login_account_rate_limit(str(row["vault_id"]), phase="init")

        # Use the STORED handle bytes as the OPAQUE credential_identifier.
        # This is what was passed to registration_start when the record
        # was created; passing anything else keys the OPRF with the wrong
        # secret and the AKE would fail. Almost always this equals the
        # bytes the client sent, but for a blind-index fallback the two
        # can differ — and the stored bytes are the correct ones.
        stored_handle_bytes = bytes(row["vault_handle"])
        record_bytes = bytes(row["opaque_registration_record"])
        # Safe diagnostic: correlates register-finish and every subsequent
        # login-init for the SAME account without leaking secrets.
        # Also reveals whether two workers see the same registration
        # record (they should — the record lives in Postgres, not in a
        # per-worker cache).
        logger.info(
            "[ZK-LOGIN-INIT] pid=%d handle_fpr=%s record_fpr=%s "
            "vault_id=%s stage=login_start",
            os.getpid(),
            _handle_fingerprint(handle_bytes),
            _record_fingerprint(record_bytes),
            row["vault_id"],
        )

        try:
            with _zk_login_phase("opaque"):
                ke2, server_state = opaque_login_start(
                    record_bytes,
                    ke1,
                    _opaque_credential_id(stored_handle_bytes),
                )
        except OpaqueWheelMissing:
            raise HTTPException(
                status_code=503, detail="zk auth not available",
            )
        except OpaqueError:
            raise HTTPException(
                status_code=401, detail=GENERIC_ZK_AUTH_ERROR,
            )

        slot_id = secrets.token_urlsafe(24)
        expires_at = datetime.now(timezone.utc) + timedelta(
            seconds=LOGIN_SLOT_TTL_SECONDS,
        )

        with _zk_login_phase("db"):
            cur = conn.cursor()
            # Abandoned OPAQUE exchanges do not reach finalize. Expiry only
            # rejects their tokens; it does not remove their server state.
            # Reap a bounded, indexed batch on each new exchange so an
            # attacker cannot grow this table indefinitely through init.
            cur.execute(
                """
                DELETE FROM vault_zk_login_slots
                WHERE slot_id IN (
                    SELECT slot_id FROM vault_zk_login_slots
                    WHERE expires_at <= NOW()
                    ORDER BY expires_at
                    LIMIT 128
                )
                """,
                (),
            )
            cur.execute(
                """
                INSERT INTO vault_zk_login_slots
                  (slot_id, vault_id, server_state, expires_at)
                VALUES (%s, %s, %s, %s)
                """,
                (slot_id, row["vault_id"], server_state, expires_at),
            )
            conn.commit()
        return ZkLoginInitResponse(
            slot_id=slot_id,
            ke2=_b64url_encode(ke2),
        )


class ZkLoginFinalizeRequest(BaseModel):
    slot_id: str = Field(..., min_length=1, max_length=128)
    ke3: str = Field(..., min_length=1)
    device_id: Optional[str] = Field(default=None, max_length=128)


class ZkLoginFinalizeResponse(BaseModel):
    vault_id: str
    vault_handle: str
    session_token: str
    wrapped_mvk: str
    wrapped_sk_vault: str
    display_name_ciphertext: str
    pin_free_legacy_item_read: bool = False
    pin_free_legacy_file_list: bool = False
    pin_free_legacy_file_download: bool = False
    pin_free_v2_file_upload: bool = False
    pin_free_read_offers_signed: bool = False
    pin_free_file_create_signed: bool = False
    pin_free_file_mutation_signed: bool = False
    pin_free_password_analysis_signed: bool = False
    pin_free_beneficiary_signed: bool = False
    pin_free_auth_device_signed: bool = False
    pin_free_import_signed: bool = False
    pin_free_beneficiary_v2: bool = False
    pin_free_memory_signed: bool = False
    pin_free_memory_v2: bool = False
    pin_free_private_chat_signed: bool = False
    # Additive hints: old clients ignore these and keep their existing
    # registration + metadata fetch. False/null always requires fallback.
    device_trust_complete: bool = False
    vault_meta: Optional[dict[str, object]] = None


def pin_free_v2_file_upload_server_enabled() -> bool:
    """Mirror the live V2 read/write and new-file route gates."""
    flags = ZkMigrationFlags.from_environment(os.environ)
    try:
        flags.validate_dependencies()
    except ValueError:
        return False
    return (flags.file_read_enabled and flags.file_write_enabled and
            os.getenv("VAULTAI_ZK_NEW_FILE_V2_ENABLED", "false")
            .strip().lower() == "true")


def pin_free_v2_file_reader_enabled() -> bool:
    """Only offer mixed file reads while the V2 reader route is enabled."""
    flags = ZkMigrationFlags.from_environment(os.environ)
    try:
        flags.validate_dependencies()
    except ValueError:
        return False
    return flags.file_read_enabled


def _signed_read_offer_negotiation(request: Request) -> bool:
    header = request.headers.get("x-svaultai-pin-free-read-offers", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_read_offer_capability")
    if header != "1":
        return False
    if os.getenv("VAULTAI_SIGNED_READ_OFFERS_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=409, detail="signed_read_offers_unavailable")
    if not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="file_v2_reader_required")
    return True


def _signed_file_create_negotiation(request: Request, *, signed_reads: bool) -> bool:
    header = request.headers.get("x-svaultai-pin-free-file-create", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_file_create_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    if os.getenv("VAULTAI_SIGNED_FILE_CREATE_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=409, detail="signed_file_create_unavailable")
    if not pin_free_v2_file_upload_server_enabled():
        raise HTTPException(status_code=409, detail="file_v2_upload_unavailable")
    return True


def _signed_file_mutation_negotiation(
    request: Request, *, signed_reads: bool,
) -> bool:
    header = request.headers.get("x-svaultai-pin-free-file-mutation", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400,
                            detail="invalid_file_mutation_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409,
                            detail="signed_read_offers_required")
    for flag in ("VAULTAI_SIGNED_FILE_MUTATION_ENABLED",
                 "VAULTAI_ZK_FILE_DELETE_PROOF_ENABLED",
                 "VAULTAI_ZK_FILE_V2_RENAME_ENABLED"):
        if os.getenv(flag, "false").strip().lower() != "true":
            raise HTTPException(status_code=409,
                                detail="signed_file_mutation_unavailable")
    return True


def _signed_password_analysis_negotiation(
    request: Request, *, signed_reads: bool,
) -> bool:
    """Fence the legacy analyzer only for a client with a local replacement."""
    header = request.headers.get("x-svaultai-pin-free-password-analysis", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400,
                            detail="invalid_password_analysis_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    if (os.getenv("VAULTAI_SIGNED_PASSWORD_ANALYSIS_ENABLED", "false")
            .strip().lower() != "true"):
        raise HTTPException(status_code=409,
                            detail="signed_password_analysis_unavailable")
    return True


def _signed_private_chat_negotiation(request: Request, *, signed_reads: bool) -> bool:
    """Issue a chat offer only for an explicitly capable client and server."""
    header = request.headers.get("x-svaultai-pin-free-private-chat", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_private_chat_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    if os.getenv("VAULTAI_SIGNED_PRIVATE_CHAT_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=409, detail="signed_private_chat_unavailable")
    # These local readers are not in build 77. Keeping every dependency off
    # until its implementation is integrated prevents a partial chat cutover.
    for feature in ("VAULTAI_ZK_GENERAL_CHAT_ENABLED",
                    "VAULTAI_ZK_PRIVATE_MEDIA_ENABLED",
                    "VAULTAI_ZK_PRIVATE_LEGACY_MEDIA_ENABLED",
                    "VAULTAI_ZK_LEGACY_EXPORT_ENABLED"):
        if os.getenv(feature, "false").strip().lower() != "true":
            raise HTTPException(status_code=409,
                                detail="signed_private_chat_dependencies_unavailable")
    return True


def _signed_beneficiary_negotiation(request: Request, *, signed_reads: bool) -> bool:
    """Request proof-only V2 pairing only from a capable signed-read client."""
    header = request.headers.get("x-svaultai-pin-free-beneficiary", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_beneficiary_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    if os.getenv("VAULTAI_SIGNED_BENEFICIARY_OFFER_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=409, detail="signed_beneficiary_unavailable")
    if os.getenv("VAULTAI_ZK_BENEFICIARY_V2_PAIRING_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=409, detail="beneficiary_v2_pairing_unavailable")
    return True


def _signed_auth_device_negotiation(request: Request, *, signed_reads: bool) -> bool:
    """Fence old PIN metadata and device routes only for proof-ready clients."""
    header = request.headers.get("x-svaultai-pin-free-auth-device", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400,
                            detail="invalid_auth_device_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    if (os.getenv("VAULTAI_SIGNED_AUTH_DEVICE_OFFER_ENABLED", "false")
            .strip().lower() != "true" or not pending_device_proof_enabled() or
            os.getenv("VAULTAI_ZK_DELETE_PROOF_ENABLED", "false")
            .strip().lower() != "true"):
        raise HTTPException(status_code=409,
                            detail="signed_auth_device_unavailable")
    return True


def _signed_import_negotiation(request: Request, *, signed_reads: bool) -> bool:
    """Offer PIN-free import bookkeeping only when both peers support it."""
    header = request.headers.get("x-svaultai-pin-free-import", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_import_capability")
    if header != "1":
        return False
    if not signed_reads or not request_has_file_v2_reader(request):
        raise HTTPException(status_code=409, detail="signed_read_offers_required")
    for flag in ("VAULTAI_SIGNED_IMPORT_OFFER_ENABLED",
                 "VAULTAI_ZK_IMPORT_SESSION_ACTIONS_ENABLED"):
        if os.getenv(flag, "false").strip().lower() != "true":
            raise HTTPException(status_code=409,
                                detail="signed_import_unavailable")
    return True


def _beneficiary_v2_offer_ready(conn, vault_id: str) -> bool:
    """Avoid fencing a vault that has an older incoming or outgoing link."""
    cur = conn.cursor()
    cur.execute(
        """
        SELECT NOT EXISTS (
          SELECT 1 FROM beneficiary_links
           WHERE (passer_vault_id = %s OR beneficiary_vault_id = %s)
             AND wrapped_vault_key IS DISTINCT FROM %s
        )
        """,
        (vault_id, vault_id, ZK_BENEFICIARY_V2_MARKER),
    )
    row = cur.fetchone()
    return bool(row and row[0] is True)


def _signed_memory_negotiation(request: Request, *, signed_reads: bool) -> bool:
    """An explicit client signal is required before old Memory calls are fenced."""
    header = request.headers.get("x-svaultai-pin-free-memory", "")
    on_demand = request.headers.get("x-svaultai-memory-on-demand", "")
    if header not in ("", "1"):
        raise HTTPException(status_code=400, detail="invalid_memory_capability")
    if on_demand not in ("", "1") or (on_demand == "1" and header != "1"):
        raise HTTPException(status_code=400, detail="invalid_memory_capability")
    if header != "1":
        return False
    flags = ZkMigrationFlags.from_environment(os.environ)
    flags.validate_dependencies()
    if (not signed_reads or not flags.memory_read_enabled or
            not flags.memory_write_enabled or
            os.getenv("VAULTAI_SIGNED_MEMORY_OFFER_ENABLED", "false")
            .strip().lower() != "true"):
        raise HTTPException(status_code=409, detail="signed_memory_unavailable")
    if on_demand == "1" and not _memory_on_demand_ready():
        raise HTTPException(status_code=409, detail="memory_on_demand_unavailable")
    return True


def _memory_on_demand_ready() -> bool:
    """All server-side pieces needed for owner-only local Memory preparation."""
    required = (
        "VAULTAI_ZK_LEGACY_MEMORY_ON_DEMAND_ENABLED",
        "VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED",
        "VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED",
        "VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED",
        "VAULTAI_ZK_LEGACY_EXPORT_ENABLED",
    )
    return all(os.getenv(name, "false").strip().lower() == "true"
               for name in required)


def _memory_v2_offer_ready(
    conn, vault_id: str, *, allow_prepared: bool = False,
    allow_on_demand: bool = False,
) -> bool:
    """Offer exact copies, or owner-initiated recovery under every guard.

    Older PIN-derived rows cannot be opened by the V2 key. A missing copy is
    tolerated only when this client explicitly supports local preparation and
    every server route needed for proof-bound staging/confirmation is enabled.
    """
    can_prepare_missing = allow_prepared and allow_on_demand and (
        _memory_on_demand_ready()
    )
    if (allow_prepared and
            os.getenv("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED", "false")
            .strip().lower() == "true" and
            os.getenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "false")
            .strip().lower() == "true"):
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """SELECT m.id,m.payload_ciphertext,m.memory_type,
                      m.memory_record_id,m.memory_lookup_hash,
                      c.source_snapshot,c.memory_record_id AS copy_record_id,
                      c.memory_type AS copy_type,
                      c.payload_ciphertext AS copy_ciphertext,
                      c.owner_verified_edit,c.owner_verified_stage
                 FROM vault_ai_memory m
                 LEFT JOIN memory_v2_prepared_copies c
                   ON c.legacy_memory_id=m.id AND c.vault_id=m.vault_id
                WHERE m.vault_id=%s AND m.superseded_at IS NULL
                ORDER BY m.id LIMIT 5001""",
            (vault_id,),
        )
        rows = cur.fetchall()
        if len(rows) > 5000:
            return False
        for row in rows:
            original = row["payload_ciphertext"]
            if original is None or len(original) < 29:
                return False
            if bytes(original)[0] == 1:
                record_id = row["memory_record_id"]
                if not record_id or len(record_id) > 128:
                    return False
                continue
            copy_ct = row["copy_ciphertext"]
            owner_verified = bool(row["owner_verified_edit"] or
                                  row["owner_verified_stage"])
            if (copy_ct is None or len(copy_ct) < 29 or
                    bytes(copy_ct)[0] != 1 or
                    not owner_verified or
                    row["copy_type"] != row["memory_type"] or
                    row["copy_record_id"] != f"memory-migrated-{row['id']}" or
                    row["source_snapshot"] != source_snapshot(
                        "memory", row, vault_id=vault_id, record_id=row["id"]
                    )):
                # Stage deliberately protects owner-confirmed copies from
                # replacement. Do not offer a recovery path that cannot fix
                # an already-confirmed copy with changed source/bytes.
                if not can_prepare_missing or owner_verified:
                    return False
        return True
    cur = conn.cursor()
    cur.execute(
        """SELECT NOT EXISTS (
             SELECT 1 FROM vault_ai_memory
              WHERE vault_id = %s AND superseded_at IS NULL
                AND (memory_record_id IS NULL OR memory_record_id = ''
                  OR payload_ciphertext IS NULL
                  OR OCTET_LENGTH(payload_ciphertext) < 29
                  OR GET_BYTE(payload_ciphertext, 0) <> 1
                  OR LENGTH(memory_record_id) > 128)
           )""",
        (vault_id,),
    )
    row = cur.fetchone()
    return bool(row and row[0] is True)


def _signed_offer_token(
    token: str, *, signed_reads: bool, item_read: bool,
    file_list: bool, file_download: bool, file_create: bool,
    file_mutation: bool = False,
    private_chat: bool = False,
    password_analysis: bool = False,
    beneficiary: bool = False,
    auth_device: bool = False,
    import_session: bool = False,
    memory: bool = False,
) -> str:
    if not signed_reads:
        if (file_create or file_mutation or private_chat or
                password_analysis or beneficiary or auth_device or
                import_session or memory):
            raise ValueError("capability requires negotiated session offers")
        return token
    if file_download and not file_list:
        raise ValueError("file download cannot be offered without file list")
    if private_chat and not (item_read and file_list and file_download):
        raise ValueError("private chat requires complete read offers")
    bits = ((PIN_FREE_ITEM_READ_OFFER if item_read else 0) |
            (PIN_FREE_FILE_LIST_OFFER if file_list else 0) |
            (PIN_FREE_FILE_DOWNLOAD_OFFER if file_download else 0) |
            (PIN_FREE_FILE_CREATE_OFFER if file_create else 0) |
            (PIN_FREE_FILE_MUTATION_OFFER if file_mutation else 0) |
            (PIN_FREE_PASSWORD_ANALYSIS_OFFER if password_analysis else 0) |
            (PIN_FREE_BENEFICIARY_OFFER if beneficiary else 0) |
            (PIN_FREE_AUTH_DEVICE_OFFER if auth_device else 0) |
            (PIN_FREE_IMPORT_OFFER if import_session else 0) |
            (PIN_FREE_MEMORY_OFFER if memory else 0) |
            (PIN_FREE_PRIVATE_CHAT_OFFER if private_chat else 0))
    return sign_opaque_read_offer_token(token, bits)


def _pin_free_ready_v2_files_consistent(conn, vault_id: str) -> bool:
    """Every published V2 file must have a matching, readable file marker."""
    cur = conn.cursor()
    cur.execute(
        """
        SELECT NOT EXISTS (
            SELECT 1 FROM file_v2_records r
            LEFT JOIN uploaded_files u
              ON u.id = r.file_id AND u.vault_id::text = r.vault_id
             WHERE r.vault_id = %s
               AND (
                    (r.lifecycle_state IN
                        ('legacy_migration_retired', 'client_v2_ready')
                     AND r.verification_state = 'client_verified'
                     AND (u.id IS NULL OR u.upload_status IS DISTINCT FROM 'complete'
                          OR u.storage_mode IS DISTINCT FROM 'inline'
                          OR u.encrypted_file_data IS NOT NULL
                          OR u.file_size IS DISTINCT FROM r.total_bytes
                          OR u.file_name IS NOT NULL OR u.saved_name IS NOT NULL
                          OR u.content_type IS NOT NULL
                          OR u.detected_type IS NOT NULL
                          OR u.detected_service IS NOT NULL
                          OR (u.asset_type IS NOT NULL
                              AND NOT (
                                  r.lifecycle_state = 'client_v2_ready'
                                  AND r.migrating_legacy IS FALSE
                                  AND u.asset_type = 'file'
                              ))
                          OR u.relative_path IS NOT NULL
                          OR r.crypto_version <> 'client_mvk_v2'
                          OR LENGTH(r.file_id) > 128
                          OR r.total_bytes > 536870912
                          OR r.chunk_size > 1048576
                          OR r.chunk_count > 4096
                          OR (r.lifecycle_state = 'legacy_migration_retired')
                             IS DISTINCT FROM r.migrating_legacy))
                 OR (r.lifecycle_state IN
                        ('legacy_migration_retired', 'client_v2_ready')
                     AND r.verification_state <> 'client_verified')
                 OR (r.verification_state = 'client_verified'
                     AND r.lifecycle_state NOT IN
                         ('legacy_migration_retired', 'client_v2_ready'))
                 OR (r.migrating_legacy IS NOT TRUE
                     AND r.lifecycle_state NOT IN
                         ('legacy_migration_retired', 'client_v2_ready')
                     AND NOT (r.lifecycle_state = 'file_v2_written'
                              AND r.verification_state = 'not_verified'
                              AND u.id IS NULL))
                 OR (r.saved_name_override_ciphertext IS NOT NULL
                     AND (r.verification_state <> 'client_verified'
                          OR r.lifecycle_state NOT IN
                              ('legacy_migration_retired', 'client_v2_ready')
                          OR OCTET_LENGTH(r.saved_name_override_ciphertext) > 4096))
               )
        )
        """,
        (vault_id,),
    )
    row = cur.fetchone()
    return bool(row and row[0] is True)


def _pin_free_legacy_file_list_ready(
    conn, vault_id: str, *, allow_ready_v2: bool = False,
) -> bool:
    """Offer the metadata list only when its labels cover the old list."""
    if allow_ready_v2 and not _pin_free_ready_v2_files_consistent(conn, vault_id):
        return False
    cur = conn.cursor()
    cur.execute(
        """
        SELECT NOT EXISTS (
            SELECT 1 FROM uploaded_files u
             WHERE u.vault_id = %s::uuid AND u.upload_status = 'complete'
               AND (NOT %s OR NOT EXISTS (
                   SELECT 1 FROM file_v2_records r
                    WHERE r.file_id = u.id AND r.vault_id = u.vault_id::text
                      AND r.lifecycle_state IN
                          ('legacy_migration_retired', 'client_v2_ready')
                      AND r.verification_state = 'client_verified'
               ))
               AND (
                    u.file_name_ciphertext IS NULL
                 OR LENGTH(u.id) > 128
                 OR u.file_name IS NOT NULL
                 OR u.saved_name IS NOT NULL
                 OR u.content_type IS NOT NULL
                 OR u.detected_type IS NOT NULL
                 OR u.detected_service IS NOT NULL
                 OR u.asset_type IS NOT NULL
                 OR OCTET_LENGTH(u.file_name_ciphertext) > 4096
                 OR OCTET_LENGTH(u.saved_name_ciphertext) > 4096
                 OR OCTET_LENGTH(u.content_type_ciphertext) > 4096
                 OR OCTET_LENGTH(u.detected_type_ciphertext) > 4096
                 OR OCTET_LENGTH(u.detected_service_ciphertext) > 4096
                 OR OCTET_LENGTH(u.asset_type_ciphertext) > 4096
                 OR COALESCE(u.relative_path, '') <> ''
               )
        ) AND NOT EXISTS (
            SELECT 1 FROM file_v2_records r
             WHERE r.vault_id = %s
               AND NOT %s
               AND (r.saved_name_override_ciphertext IS NOT NULL
                    OR r.verification_state = 'client_verified'
                    OR r.migrating_legacy IS NOT TRUE)
        )
        """,
        (vault_id, allow_ready_v2, vault_id, allow_ready_v2),
    )
    row = cur.fetchone()
    return bool(row and row[0] is True)


def _pin_free_legacy_file_download_ready(
    conn, vault_id: str, *, chunked_route_enabled: bool = True,
    allow_ready_v2: bool = False,
) -> bool:
    """Offer only file shapes the owner-device reader supports."""
    if allow_ready_v2 and not _pin_free_ready_v2_files_consistent(conn, vault_id):
        return False
    cur = conn.cursor()
    cur.execute(
        """
        SELECT NOT EXISTS (
            SELECT 1 FROM uploaded_files u
             WHERE u.vault_id = %s::uuid AND u.upload_status = 'complete'
               AND (NOT %s OR NOT EXISTS (
                   SELECT 1 FROM file_v2_records r
                    WHERE r.file_id = u.id AND r.vault_id = u.vault_id::text
                      AND r.lifecycle_state IN
                          ('legacy_migration_retired', 'client_v2_ready')
                      AND r.verification_state = 'client_verified'
               ))
               AND (
                    u.file_size IS NULL OR u.file_size < 0
                 OR (COALESCE(u.storage_mode, 'inline') = 'inline' AND
                     (u.encrypted_file_data IS NULL OR
                      LENGTH(u.encrypted_file_data) > 67108864 OR
                      u.file_size > 67108864))
                 OR (u.storage_mode IN ('chunks', 'chunked') AND
                     (NOT %s OR u.file_size > 536870912 OR
                      u.chunk_size IS NULL OR u.chunk_size <= 0 OR
                      u.chunk_size > 16777216 OR
                      u.chunk_count IS NULL OR u.chunk_count <= 0 OR
                      u.chunk_count > 4096 OR
                      u.file_size > u.chunk_count * u.chunk_size OR
                      u.file_size <= (u.chunk_count - 1) * u.chunk_size))
                 OR u.storage_mode IS NULL
                 OR u.storage_mode NOT IN ('inline', 'chunks', 'chunked')
               )
        ) AND NOT EXISTS (
            SELECT 1 FROM file_v2_records r
             WHERE r.vault_id = %s
               AND NOT %s
               AND (r.saved_name_override_ciphertext IS NOT NULL
                    OR r.verification_state = 'client_verified'
                    OR r.migrating_legacy IS NOT TRUE)
        )
        """,
        (vault_id, allow_ready_v2, chunked_route_enabled,
         vault_id, allow_ready_v2),
    )
    row = cur.fetchone()
    return bool(row and row[0] is True)


def _fresh_login_metadata(
    token: dict, *, vault_id: str, device_id: str, finalized_vault: dict,
    connection=None,
) -> Optional[dict[str, object]]:
    """Check the issued session, trusted device and current KDF generation.

    Issuance's locked snapshot alone may become stale during later device
    trust work. This one joined read retains the effective freshness checks
    of GET /vault-meta, with no PIN, key or verifier in the result.
    """
    snapshot = token.get("vault_meta")
    if not isinstance(snapshot, dict) or snapshot.get("vault_id") != vault_id:
        return None
    if not token.get("token_id") or not isinstance(snapshot.get("pin_salt"), str):
        return None
    iterations = snapshot.get("kdf_iterations")
    if isinstance(iterations, bool) or not isinstance(iterations, int):
        return None
    # Wrapped keys and KDF parameters must describe the same finalized
    # generation, including a rotation that raced with session issuance.
    # Missing fields in a legacy row/caller keep the ordinary GET fallback.
    if "pin_salt" not in finalized_vault or "kdf_iterations" not in finalized_vault:
        return None
    if finalized_vault["pin_salt"] != snapshot["pin_salt"]:
        return None
    if int(finalized_vault["kdf_iterations"] or KDF_LEGACY_ITERATIONS) != iterations:
        return None

    owns_connection = connection is None
    conn = get_db() if owns_connection else connection
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT v.vault_id, v.pin_salt, v.kdf_iterations,
                   v.total_bytes, v.created_at
            FROM vaults v
            JOIN auth_sessions s ON s.vault_id = v.vault_id
            JOIN trusted_devices d ON d.vault_id = v.vault_id
            WHERE v.vault_id = %s
              AND s.token_id = %s
              AND s.device_id = %s
              AND s.revoked_at IS NULL
              AND s.expires_at > NOW()
              AND d.device_id = %s AND d.status = 'trusted'
              AND v.pin_salt = %s
              AND COALESCE(v.kdf_iterations, %s) = %s
            """,
            (vault_id, token["token_id"], device_id, device_id,
             snapshot["pin_salt"], KDF_LEGACY_ITERATIONS, iterations),
        )
        current = cur.fetchone()
        return _vault_meta_snapshot(current) if current is not None else None
    finally:
        if owns_connection:
            conn.close()


@router.post("/auth/zk-login-finalize", response_model=ZkLoginFinalizeResponse)
async def zk_login_finalize(
    payload: ZkLoginFinalizeRequest,
    request: Request,
) -> ZkLoginFinalizeResponse:
    return await run_in_threadpool(_zk_login_finalize_sync, payload, request)


@_timed_zk_login("finalize")
def _zk_login_finalize_sync(
    payload: ZkLoginFinalizeRequest,
    request: Request,
) -> ZkLoginFinalizeResponse:
    # A stale OPAQUE/mobile client must not supersede a working private
    # session and only then discover that old PIN routes are unavailable.
    from strict_raw_pin_ingress_gate import require_strict_private_client
    require_strict_private_client(request)
    with _zk_login_phase("limiter"):
        enforce_login_finalize_rate_limit(request)
    with _zk_login_phase("validation"):
        signed_read_offers_requested = _signed_read_offer_negotiation(request)
        signed_file_create_requested = _signed_file_create_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_file_mutation_requested = _signed_file_mutation_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_password_analysis_requested = _signed_password_analysis_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_private_chat_requested = _signed_private_chat_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_beneficiary_requested = _signed_beneficiary_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_auth_device_requested = _signed_auth_device_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_import_requested = _signed_import_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        signed_memory_requested = _signed_memory_negotiation(
            request, signed_reads=signed_read_offers_requested,
        )
        # A re-verification slot must never be exchangeable for a fresh login
        # session through the older finalize endpoint.
        if payload.slot_id.startswith(
            (f"{VERIFY_SLOT_VERSION}.", f"{RECENT_PROOF_VERSION}.",
             f"{PENDING_SLOT_VERSION}.", f"{PENDING_PROOF_VERSION}.", "e1.")
        ):
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
        ke3 = _b64url_decode(
            payload.ke3, name="ke3", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
        )

    with _zk_login_connection() as conn:
        with _zk_login_phase("db"):
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """
                DELETE FROM vault_zk_login_slots
                WHERE slot_id = %s
                  AND expires_at > NOW()
                RETURNING vault_id, server_state
                """,
                (payload.slot_id,),
            )
            row = cur.fetchone()
            conn.commit()
        if row is None:
            logger.info("[ZK-LOGIN-FINALIZE] slot missing or expired")
            raise HTTPException(
                status_code=401, detail=GENERIC_ZK_AUTH_ERROR,
            )

        with _zk_login_phase("limiter"):
            enforce_login_account_rate_limit(str(row["vault_id"]), phase="finalize")

        try:
            with _zk_login_phase("opaque"):
                _session_key = opaque_login_finish(
                    bytes(row["server_state"]), ke3,
                )
        except OpaqueWheelMissing:
            raise HTTPException(
                status_code=503, detail="zk auth not available",
            )
        except OpaqueError:
            logger.info("[ZK-LOGIN-FINALIZE] opaque protocol reject")
            raise HTTPException(
                status_code=401, detail=GENERIC_ZK_AUTH_ERROR,
            )

        with _zk_login_phase("db"):
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """
                UPDATE vaults
                  SET last_login_at        = NOW(),
                      last_vault_unlock_at = NOW(),
                      last_any_activity_at = NOW(),
                      failed_pin_attempts  = 0
                  WHERE vault_id = %s
                  RETURNING vault_id, wrapped_mvk, wrapped_sk_vault,
                            display_name_ciphertext, vault_handle,
                            pin_salt, kdf_iterations, pin_verifier,
                            pk_vault_public
                """,
                (row["vault_id"],),
            )
            vault_row = cur.fetchone()

            conn.commit()
        if vault_row is None:
            raise HTTPException(
                status_code=401, detail=GENERIC_ZK_AUTH_ERROR,
            )

        with _zk_login_phase("session"):
            token = issue_session_token(
                vault_id=str(vault_row["vault_id"]),
                vault_name="",
                device_id=payload.device_id,
                client_label=normalize_client_label(request.headers.get("user-agent")),
                file_v2_reader_capable=request_has_file_v2_reader(request),
                auth_method="opaque",
                include_vault_meta=True,
                connection=conn,
            )

        # Session issuance and device takeover committed together under the
        # vault lock. Only the exact bound header/body device can skip the
        # compatible client-side registration path.
        device_trust_complete = bool(
            payload.device_id
            and token.get("device_id") == payload.device_id
            and request.headers.get("x-device-id") == payload.device_id
        )

        metadata = None
        if device_trust_complete:
            try:
                with _zk_login_phase("metadata"):
                    metadata = _fresh_login_metadata(
                        token, vault_id=str(vault_row["vault_id"]),
                        device_id=payload.device_id,
                        finalized_vault=vault_row,
                        connection=conn,
                    )
                # A concurrently rotated/revoked generation, or unavailable
                # freshness check, must take the existing registration/GET path.
                device_trust_complete = metadata is not None
            except Exception:
                device_trust_complete = False
                logger.exception("[ZK-LOGIN-FINALIZE] fast-path freshness check failed")

        offer_base = (
            device_trust_complete
            and vault_row["vault_handle"] is not None
            and vault_row["wrapped_mvk"] is not None
            # A verifier-free registration or a retired verifier must still
            # receive private route offers after a successful OPAQUE login.
            and os.getenv("VAULTAI_ZK_METADATA_INVENTORY_ENABLED", "false")
            .strip().lower() == "true"
            and os.getenv("VAULTAI_ZK_LEGACY_EXPORT_ENABLED", "false")
            .strip().lower() == "true"
        )
        file_list_offer = False
        file_download_offer = False
        ready_v2_reader = (
            signed_read_offers_requested
            and request_has_file_v2_reader(request)
            and pin_free_v2_file_reader_enabled()
        )
        if offer_base:
            try:
                with _zk_login_phase("metadata"):
                    file_list_offer = _pin_free_legacy_file_list_ready(
                        conn, str(vault_row["vault_id"]),
                        allow_ready_v2=ready_v2_reader,
                    )
            except Exception:
                conn.rollback()
                logger.exception("[ZK-LOGIN-FINALIZE] file-list offer check failed")
        if offer_base and file_list_offer:
            try:
                with _zk_login_phase("metadata"):
                    file_download_offer = _pin_free_legacy_file_download_ready(
                        conn, str(vault_row["vault_id"]),
                        chunked_route_enabled=(
                            os.getenv(
                                "VAULTAI_ZK_LEGACY_CHUNK_MANIFEST_ENABLED", "false",
                            ).strip().lower() == "true"
                            and bool(os.getenv("VAULTAI_UPLOAD_TOKEN_SECRET"))
                        ),
                        allow_ready_v2=ready_v2_reader,
                    )
            except Exception:
                conn.rollback()
                logger.exception("[ZK-LOGIN-FINALIZE] file-download offer check failed")

        file_create_capable = (
            device_trust_complete
            and request_has_file_v2_reader(request)
            and vault_row["vault_handle"] is not None
            and vault_row["wrapped_mvk"] is not None
            and vault_row["wrapped_sk_vault"] is not None
            and pin_free_v2_file_upload_server_enabled()
        )
        beneficiary_capable = (
            signed_beneficiary_requested
            and device_trust_complete
            and vault_row["vault_handle"] is not None
            and vault_row["wrapped_mvk"] is not None
            and vault_row["wrapped_sk_vault"] is not None
            and vault_row["pk_vault_public"] is not None
            and len(bytes(vault_row["pk_vault_public"])) == 32
        )
        if beneficiary_capable:
            try:
                with _zk_login_phase("metadata"):
                    beneficiary_capable = _beneficiary_v2_offer_ready(
                        conn, str(vault_row["vault_id"]),
                    )
            except Exception:
                conn.rollback()
                beneficiary_capable = False
                logger.exception("[ZK-LOGIN-FINALIZE] beneficiary offer check failed")
        memory_capable = (
            signed_memory_requested and device_trust_complete
            and vault_row["vault_handle"] is not None
            and vault_row["wrapped_mvk"] is not None
        )
        if memory_capable:
            try:
                with _zk_login_phase("metadata"):
                    memory_capable = _memory_v2_offer_ready(
                        conn, str(vault_row["vault_id"]),
                        allow_prepared=(
                            request.headers.get("x-svaultai-memory-active-copy") == "1"
                        ),
                        allow_on_demand=(
                            request.headers.get("x-svaultai-memory-on-demand") == "1"
                        ),
                    )
            except Exception:
                conn.rollback()
                memory_capable = False
                logger.exception("[ZK-LOGIN-FINALIZE] memory offer check failed")
        response_session_token = _signed_offer_token(
            token["token"], signed_reads=signed_read_offers_requested,
            item_read=offer_base, file_list=file_list_offer,
            file_download=file_download_offer,
            # A negotiated client must never fall back to the old PIN upload
            # if a transient trust/route check prevents its V2 write.
            file_create=signed_file_create_requested,
            file_mutation=signed_file_mutation_requested,
            password_analysis=signed_password_analysis_requested,
            beneficiary=beneficiary_capable,
            auth_device=signed_auth_device_requested,
            import_session=signed_import_requested,
            memory=memory_capable,
            private_chat=(signed_private_chat_requested and offer_base and
                          file_list_offer and file_download_offer),
        )

        return ZkLoginFinalizeResponse(
            vault_id=str(vault_row["vault_id"]),
            vault_handle=to_display(bytes(vault_row["vault_handle"])),
            session_token=response_session_token,
            wrapped_mvk=_b64url_encode(bytes(vault_row["wrapped_mvk"])),
            wrapped_sk_vault=_b64url_encode(bytes(vault_row["wrapped_sk_vault"])),
            display_name_ciphertext=_b64url_encode(
                bytes(vault_row["display_name_ciphertext"]),
            ),
            pin_free_legacy_item_read=offer_base,
            pin_free_legacy_file_list=file_list_offer,
            pin_free_legacy_file_download=file_download_offer,
            pin_free_v2_file_upload=file_create_capable,
            pin_free_read_offers_signed=signed_read_offers_requested,
            pin_free_file_create_signed=signed_file_create_requested,
            pin_free_file_mutation_signed=signed_file_mutation_requested,
            pin_free_password_analysis_signed=signed_password_analysis_requested,
            pin_free_beneficiary_signed=signed_beneficiary_requested,
            pin_free_auth_device_signed=signed_auth_device_requested,
            pin_free_import_signed=signed_import_requested,
            pin_free_beneficiary_v2=beneficiary_capable,
            pin_free_memory_signed=signed_memory_requested,
            pin_free_memory_v2=memory_capable,
            pin_free_private_chat_signed=(
                signed_private_chat_requested and offer_base and
                file_list_offer and file_download_offer
            ),
            device_trust_complete=device_trust_complete,
            vault_meta=metadata,
        )


def _verify_slot_tag(
    nonce: bytes, *, vault_id: str, token_id: str,
) -> bytes:
    """Bind a disposable OPAQUE slot to one authenticated session.

    Login slots already live in Postgres and are consumed once. A separate
    verifier table is unnecessary: the slot id authenticates the vault and
    session with a domain-separated HMAC under the session signing secret.
    Neither identifier nor the secret appears in the slot id or logs.
    """
    binding = (
        VERIFY_SLOT_DOMAIN
        + uuid.UUID(str(vault_id)).bytes
        + uuid.UUID(str(token_id)).bytes
        + nonce
    )
    return hmac.new(_get_secret(), binding, hashlib.sha256).digest()


def _new_verify_slot_id(principal: SessionPrincipal) -> str:
    nonce = secrets.token_bytes(24)
    tag = _verify_slot_tag(
        nonce,
        vault_id=principal["vault_id"],
        token_id=principal["token_id"],
    )
    return (
        f"{VERIFY_SLOT_VERSION}."
        f"{_b64url_encode(nonce)}.{_b64url_encode(tag)}"
    )


def _verify_slot_belongs_to_session(
    slot_id: str, principal: SessionPrincipal,
) -> bool:
    try:
        version, nonce_text, tag_text = slot_id.split(".")
        if version != VERIFY_SLOT_VERSION:
            return False
        nonce = _b64url_decode(
            nonce_text, name="slot_id", max_bytes=24,
        )
        tag = _b64url_decode(
            tag_text, name="slot_id", max_bytes=32,
        )
        if len(nonce) != 24 or len(tag) != 32:
            return False
        expected = _verify_slot_tag(
            nonce,
            vault_id=principal["vault_id"],
            token_id=principal["token_id"],
        )
        return hmac.compare_digest(tag, expected)
    except (ValueError, KeyError, HTTPException):
        return False


def _pending_device_bytes(device_id: str) -> bytes:
    raw = device_id.encode("ascii")
    if not 16 <= len(raw) <= 128 or not all(
        chr(char).isalnum() or char in (45, 95) for char in raw
    ):
        raise ValueError("invalid pending device id")
    return len(raw).to_bytes(2, "big") + raw


def _require_pending_session_device(
    request: Request, principal: SessionPrincipal,
) -> str:
    if not pending_device_proof_available_for(principal):
        raise HTTPException(status_code=404, detail="not_found")
    device_id = (request.headers.get("x-device-id") or "").strip()
    try:
        _pending_device_bytes(device_id)
    except (UnicodeEncodeError, ValueError):
        raise HTTPException(status_code=403, detail="pending_device_required")
    if principal.get("device_id") != device_id:
        raise HTTPException(status_code=403, detail="session_device_mismatch")
    with _zk_login_connection() as conn:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            "SELECT status FROM trusted_devices "
            "WHERE vault_id = %s AND device_id = %s",
            (principal["vault_id"], device_id),
        )
        row = cur.fetchone()
    if row is None or row["status"] != "pending":
        raise HTTPException(status_code=403, detail="pending_device_required")
    return device_id


def _pending_slot_tag(
    nonce: bytes, principal: SessionPrincipal, device_id: str,
) -> bytes:
    binding = (
        PENDING_SLOT_DOMAIN
        + uuid.UUID(str(principal["vault_id"])).bytes
        + uuid.UUID(str(principal["token_id"])).bytes
        + _pending_device_bytes(device_id)
        + nonce
    )
    return hmac.new(_get_secret(), binding, hashlib.sha256).digest()


def _new_pending_slot_id(
    principal: SessionPrincipal, device_id: str,
) -> str:
    nonce = secrets.token_bytes(24)
    tag = _pending_slot_tag(nonce, principal, device_id)
    return (
        f"{PENDING_SLOT_VERSION}."
        f"{_b64url_encode(nonce)}.{_b64url_encode(tag)}"
    )


def _pending_slot_belongs_to_session_device(
    slot_id: str, principal: SessionPrincipal, device_id: str,
) -> bool:
    try:
        version, nonce_text, tag_text = slot_id.split(".")
        if version != PENDING_SLOT_VERSION:
            return False
        nonce = _b64url_decode(
            nonce_text, name="slot_id", max_bytes=24,
        )
        tag = _b64url_decode(
            tag_text, name="slot_id", max_bytes=32,
        )
        if len(nonce) != 24 or len(tag) != 32:
            return False
        expected = _pending_slot_tag(nonce, principal, device_id)
        return hmac.compare_digest(tag, expected)
    except (ValueError, KeyError, HTTPException, UnicodeEncodeError):
        return False


class ZkVerifyInitRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke1: str = Field(..., min_length=1)


class ZkVerifyInitResponse(BaseModel):
    slot_id: str
    ke2: str


async def _reject_raw_pin_in_opaque_recheck(request: Request) -> None:
    # Pydantic ignores unknown fields in these transitional request models.
    # Reject an accidentally attached legacy PIN or verifier before OPAQUE
    # work, without echoing either value in a validation error response.
    body = await request.json()
    if isinstance(body, dict) and (
        "pin" in body or "pin_verifier" in body
    ):
        raise HTTPException(status_code=409, detail="zk_client_update_required")


@router.post("/auth/zk-verify-init", response_model=ZkVerifyInitResponse)
async def zk_verify_init(
    payload: ZkVerifyInitRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkVerifyInitResponse:
    """Start an OPAQUE recheck for the currently trusted ZK session."""
    await _reject_raw_pin_in_opaque_recheck(request)
    return await run_in_threadpool(
        _zk_verify_init_sync, payload, request, principal,
    )


@_timed_zk_login("verify_init")
def _zk_verify_init_sync(
    payload: ZkVerifyInitRequest,
    request: Request,
    principal: SessionPrincipal,
    pending_device_id: Optional[str] = None,
) -> ZkVerifyInitResponse:
    try:
        with _zk_login_phase("validation"):
            handle_bytes = _decode_handle_or_400(payload.vault_handle)
            ke1 = _b64url_decode(
                payload.ke1, name="ke1", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
            )
    except HTTPException as exc:
        if exc.status_code in (400, 413):
            with _zk_login_phase("limiter"):
                enforce_login_rate_limit(request)
        raise
    with _zk_login_phase("limiter"):
        enforce_login_init_rate_limits(
            request, handle_bytes=handle_bytes, lookup_bytes=None,
        )
    with _zk_login_connection() as conn:
        with _zk_login_phase("db"):
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """
                SELECT vault_handle, opaque_registration_record
                FROM vaults
                WHERE vault_id = %s AND vault_handle = %s
                  AND opaque_registration_record IS NOT NULL
                """,
                (principal["vault_id"], handle_bytes),
            )
            row = cur.fetchone()
        if row is None:
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
        try:
            with _zk_login_phase("opaque"):
                ke2, server_state = opaque_login_start(
                    bytes(row["opaque_registration_record"]),
                    ke1,
                    _opaque_credential_id(bytes(row["vault_handle"])),
                )
        except OpaqueWheelMissing:
            raise HTTPException(status_code=503, detail="zk auth not available")
        except OpaqueError:
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)

        slot_id = (
            _new_pending_slot_id(principal, pending_device_id)
            if pending_device_id is not None
            else _new_verify_slot_id(principal)
        )
        expires_at = datetime.now(timezone.utc) + timedelta(
            seconds=LOGIN_SLOT_TTL_SECONDS,
        )
        with _zk_login_phase("db"):
            cur = conn.cursor()
            cur.execute(
                """
                INSERT INTO vault_zk_login_slots
                  (slot_id, vault_id, server_state, expires_at)
                VALUES (%s, %s, %s, %s)
                """,
                (slot_id, principal["vault_id"], server_state, expires_at),
            )
            conn.commit()
        return ZkVerifyInitResponse(slot_id=slot_id, ke2=_b64url_encode(ke2))


class ZkVerifyFinalizeRequest(BaseModel):
    slot_id: str = Field(..., min_length=1, max_length=128)
    ke3: str = Field(..., min_length=1)
    repair_transcript_sha256: Optional[str] = Field(
        default=None, min_length=43, max_length=43,
    )


class ZkVerifyFinalizeResponse(BaseModel):
    verified: bool
    proof_token: str
    proof_expires_at: datetime


def _recent_proof_tag(
    nonce: bytes, expires_at_ts: int, *, vault_id: str, token_id: str,
) -> bytes:
    binding = (
        RECENT_PROOF_DOMAIN
        + uuid.UUID(str(vault_id)).bytes
        + uuid.UUID(str(token_id)).bytes
        + expires_at_ts.to_bytes(8, "big")
        + nonce
    )
    return hmac.new(_get_secret(), binding, hashlib.sha256).digest()


def _new_recent_proof(
    principal: SessionPrincipal,
) -> tuple[str, datetime]:
    expires_at = datetime.now(timezone.utc) + timedelta(
        seconds=RECENT_PROOF_TTL_SECONDS,
    )
    expires_at_ts = int(expires_at.timestamp())
    nonce = secrets.token_bytes(24)
    tag = _recent_proof_tag(
        nonce, expires_at_ts,
        vault_id=principal["vault_id"],
        token_id=principal["token_id"],
    )
    return (
        f"{RECENT_PROOF_VERSION}.{expires_at_ts}."
        f"{_b64url_encode(nonce)}.{_b64url_encode(tag)}",
        expires_at,
    )


def _repair_proof_tag(
    nonce: bytes, expires_at_ts: int, principal: SessionPrincipal,
) -> bytes:
    binding = (
        REPAIR_PROOF_DOMAIN
        + uuid.UUID(str(principal["vault_id"])).bytes
        + uuid.UUID(str(principal["token_id"])).bytes
        + expires_at_ts.to_bytes(8, "big")
        + nonce
    )
    return hmac.new(_get_secret(), binding, hashlib.sha256).digest()


def _new_repair_proof(principal: SessionPrincipal) -> tuple[str, datetime]:
    expires_at = datetime.now(timezone.utc) + timedelta(
        seconds=RECENT_PROOF_TTL_SECONDS,
    )
    expires_at_ts = int(expires_at.timestamp())
    nonce = secrets.token_bytes(24)
    tag = _repair_proof_tag(nonce, expires_at_ts, principal)
    return (
        f"{REPAIR_PROOF_VERSION}.{expires_at_ts}."
        f"{_b64url_encode(nonce)}.{_b64url_encode(tag)}",
        expires_at,
    )


def _repair_proof_belongs_to_session(
    proof_token: str, principal: SessionPrincipal,
    *, now_ts: Optional[int] = None,
) -> bool:
    try:
        version, expiry_text, nonce_text, tag_text = proof_token.split(".")
        if version != REPAIR_PROOF_VERSION:
            return False
        expiry = int(expiry_text)
        now = int(time.time()) if now_ts is None else now_ts
        if expiry <= now or expiry > now + RECENT_PROOF_TTL_SECONDS:
            return False
        nonce = _b64url_decode(
            nonce_text, name="proof_token", max_bytes=24,
        )
        tag = _b64url_decode(
            tag_text, name="proof_token", max_bytes=32,
        )
        if len(nonce) != 24 or len(tag) != 32:
            return False
        return hmac.compare_digest(
            tag, _repair_proof_tag(nonce, expiry, principal),
        )
    except (ValueError, OverflowError, KeyError, HTTPException):
        return False


def _consume_repair_proof_on_cursor(
    proof_token: str, principal: SessionPrincipal,
    transcript_digest: bytes, cur: Any,
) -> None:
    """Consume a scoped OPAQUE proof bound to this exact repair in one TX."""
    if not _repair_proof_belongs_to_session(proof_token, principal):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    cur.execute(
        """
        DELETE FROM vault_zk_login_slots
        WHERE slot_id = %s AND vault_id = %s
          AND expires_at > NOW() AND server_state = %s
        RETURNING slot_id
        """,
        (proof_token, principal["vault_id"], transcript_digest),
    )
    if cur.fetchone() is None:
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)


def _pending_proof_tag(
    nonce: bytes, expires_at_ts: int,
    principal: SessionPrincipal, device_id: str,
) -> bytes:
    binding = (
        PENDING_PROOF_DOMAIN
        + uuid.UUID(str(principal["vault_id"])).bytes
        + uuid.UUID(str(principal["token_id"])).bytes
        + _pending_device_bytes(device_id)
        + expires_at_ts.to_bytes(8, "big")
        + nonce
    )
    return hmac.new(_get_secret(), binding, hashlib.sha256).digest()


def _new_pending_proof(
    principal: SessionPrincipal, device_id: str,
) -> tuple[str, datetime]:
    expires_at = datetime.now(timezone.utc) + timedelta(
        seconds=RECENT_PROOF_TTL_SECONDS,
    )
    expires_at_ts = int(expires_at.timestamp())
    nonce = secrets.token_bytes(24)
    tag = _pending_proof_tag(
        nonce, expires_at_ts, principal, device_id,
    )
    return (
        f"{PENDING_PROOF_VERSION}.{expires_at_ts}."
        f"{_b64url_encode(nonce)}.{_b64url_encode(tag)}",
        expires_at,
    )


def _pending_proof_belongs_to_session_device(
    proof_token: str, principal: SessionPrincipal, device_id: str,
    *, now_ts: Optional[int] = None,
) -> bool:
    try:
        if principal.get("device_id") != device_id:
            return False
        version, expiry_text, nonce_text, tag_text = proof_token.split(".")
        if version != PENDING_PROOF_VERSION:
            return False
        expiry = int(expiry_text)
        now = int(time.time()) if now_ts is None else now_ts
        if expiry <= now or expiry > now + RECENT_PROOF_TTL_SECONDS:
            return False
        nonce = _b64url_decode(
            nonce_text, name="proof_token", max_bytes=24,
        )
        tag = _b64url_decode(
            tag_text, name="proof_token", max_bytes=32,
        )
        if len(nonce) != 24 or len(tag) != 32:
            return False
        expected = _pending_proof_tag(
            nonce, expiry, principal, device_id,
        )
        return hmac.compare_digest(tag, expected)
    except (ValueError, OverflowError, KeyError, HTTPException,
            UnicodeEncodeError):
        return False


def _recent_proof_belongs_to_session(
    proof_token: str,
    principal: SessionPrincipal,
    *,
    now_ts: Optional[int] = None,
) -> bool:
    try:
        version, expiry_text, nonce_text, tag_text = proof_token.split(".")
        if version != RECENT_PROOF_VERSION:
            return False
        expires_at_ts = int(expiry_text)
        now = int(time.time()) if now_ts is None else now_ts
        if expires_at_ts <= now or expires_at_ts > now + RECENT_PROOF_TTL_SECONDS:
            return False
        nonce = _b64url_decode(
            nonce_text, name="proof_token", max_bytes=24,
        )
        tag = _b64url_decode(
            tag_text, name="proof_token", max_bytes=32,
        )
        if len(nonce) != 24 or len(tag) != 32:
            return False
        expected = _recent_proof_tag(
            nonce, expires_at_ts,
            vault_id=principal["vault_id"],
            token_id=principal["token_id"],
        )
        return hmac.compare_digest(tag, expected)
    except (ValueError, OverflowError, KeyError, HTTPException):
        return False


def require_recent_zk_proof_on_cursor(
    proof_token: str,
    principal: SessionPrincipal,
    cur: Any,
) -> None:
    """Authorize a read with an unconsumed, session-bound OPAQUE proof."""
    if not _recent_proof_belongs_to_session(proof_token, principal):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    cur.execute(
        "SELECT 1 FROM vault_zk_login_slots WHERE slot_id=%s "
        "AND vault_id=%s AND expires_at>NOW()",
        (proof_token, principal["vault_id"]),
    )
    if cur.fetchone() is None:
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)


def consume_recent_zk_proof(
    proof_token: str,
    principal: SessionPrincipal,
) -> None:
    """Atomically consume one recent OPAQUE proof for a sensitive action.

    The caller must first enforce a trusted session. A copied proof cannot be
    used from another session or vault, and DELETE ... RETURNING makes replay
    fail even when two workers race. This is a credential check, not an
    authorization decision for the requested action.
    """
    if not _recent_proof_belongs_to_session(proof_token, principal):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    with _zk_login_connection() as conn:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            DELETE FROM vault_zk_login_slots
            WHERE slot_id = %s AND vault_id = %s
              AND expires_at > NOW()
            RETURNING slot_id
            """,
            (proof_token, principal["vault_id"]),
        )
        consumed = cur.fetchone()
        conn.commit()
    if consumed is None:
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)


def consume_recent_zk_proof_on_cursor(
    proof_token: str,
    principal: SessionPrincipal,
    cur: Any,
) -> None:
    """Consume a session-bound OPAQUE proof in the caller's transaction."""
    if not _recent_proof_belongs_to_session(proof_token, principal):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    cur.execute(
        """
        DELETE FROM vault_zk_login_slots
        WHERE slot_id = %s AND vault_id = %s
          AND expires_at > NOW()
        RETURNING slot_id
        """,
        (proof_token, principal["vault_id"]),
    )
    if cur.fetchone() is None:
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)


def consume_pending_self_approval_proof(
    proof_token: str,
    principal: SessionPrincipal,
    device_id: str,
) -> None:
    """Consume an OPAQUE proof scoped only to the current pending device."""
    if not _pending_proof_belongs_to_session_device(
        proof_token, principal, device_id,
    ):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    with _zk_login_connection() as conn:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            DELETE FROM vault_zk_login_slots
            WHERE slot_id = %s AND vault_id = %s
              AND expires_at > NOW()
            RETURNING slot_id
            """,
            (proof_token, principal["vault_id"]),
        )
        consumed = cur.fetchone()
        conn.commit()
    if consumed is None:
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)


@router.post("/auth/zk-verify-finalize", response_model=ZkVerifyFinalizeResponse)
async def zk_verify_finalize(
    payload: ZkVerifyFinalizeRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkVerifyFinalizeResponse:
    """Consume a session-bound OPAQUE slot without issuing a new session."""
    await _reject_raw_pin_in_opaque_recheck(request)
    return await run_in_threadpool(
        _zk_verify_finalize_sync, payload, request, principal,
    )


@_timed_zk_login("verify_finalize")
def _zk_verify_finalize_sync(
    payload: ZkVerifyFinalizeRequest,
    request: Request,
    principal: SessionPrincipal,
    pending_device_id: Optional[str] = None,
) -> ZkVerifyFinalizeResponse:
    with _zk_login_phase("limiter"):
        enforce_login_finalize_rate_limit(request)
    with _zk_login_phase("validation"):
        ke3 = _b64url_decode(
            payload.ke3, name="ke3", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
        )
        slot_valid = (
            _pending_slot_belongs_to_session_device(
                payload.slot_id, principal, pending_device_id,
            ) if pending_device_id is not None
            else _verify_slot_belongs_to_session(payload.slot_id, principal)
        )
        if not slot_valid:
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
        repair_digest = None
        if payload.repair_transcript_sha256 is not None:
            if pending_device_id is not None:
                raise HTTPException(status_code=400, detail="invalid proof scope")
            repair_digest = _b64url_decode(
                payload.repair_transcript_sha256,
                name="repair_transcript_sha256", max_bytes=32,
            )
            if len(repair_digest) != 32:
                raise HTTPException(status_code=400, detail="invalid repair digest")
    with _zk_login_connection() as conn:
        with _zk_login_phase("db"):
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """
                DELETE FROM vault_zk_login_slots
                WHERE slot_id = %s AND vault_id = %s
                  AND expires_at > NOW()
                RETURNING server_state
                """,
                (payload.slot_id, principal["vault_id"]),
            )
            row = cur.fetchone()
            conn.commit()
        if row is None:
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
        try:
            with _zk_login_phase("opaque"):
                opaque_login_finish(bytes(row["server_state"]), ke3)
        except OpaqueWheelMissing:
            raise HTTPException(status_code=503, detail="zk auth not available")
        except OpaqueError:
            raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
        if repair_digest is not None:
            proof_token, proof_expires_at = _new_repair_proof(principal)
        elif pending_device_id is not None:
            proof_token, proof_expires_at = _new_pending_proof(
                principal, pending_device_id,
            )
        else:
            proof_token, proof_expires_at = _new_recent_proof(principal)
        with _zk_login_phase("db"):
            cur = conn.cursor()
            cur.execute(
                """
                INSERT INTO vault_zk_login_slots
                  (slot_id, vault_id, server_state, expires_at)
                VALUES (%s, %s, %s, %s)
                """,
                (proof_token, principal["vault_id"],
                 repair_digest if repair_digest is not None else b"",
                 proof_expires_at),
            )
            conn.commit()
    return ZkVerifyFinalizeResponse(
        verified=True,
        proof_token=proof_token,
        proof_expires_at=proof_expires_at,
    )


@router.post(
    "/auth/zk-pending-verify-init", response_model=ZkVerifyInitResponse,
)
async def zk_pending_verify_init(
    payload: ZkVerifyInitRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_session_token),
) -> ZkVerifyInitResponse:
    """OPAQUE recheck for the session's own pending device only."""
    await _reject_raw_pin_in_opaque_recheck(request)
    device_id = await run_in_threadpool(
        _require_pending_session_device, request, principal,
    )
    return await run_in_threadpool(
        _zk_verify_init_sync, payload, request, principal, device_id,
    )


@router.post(
    "/auth/zk-pending-verify-finalize",
    response_model=ZkVerifyFinalizeResponse,
)
async def zk_pending_verify_finalize(
    payload: ZkVerifyFinalizeRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_session_token),
) -> ZkVerifyFinalizeResponse:
    await _reject_raw_pin_in_opaque_recheck(request)
    device_id = await run_in_threadpool(
        _require_pending_session_device, request, principal,
    )
    return await run_in_threadpool(
        _zk_verify_finalize_sync, payload, request, principal, device_id,
    )


class ZkRepairInitRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke1: str = Field(..., min_length=1)


class ZkRepairInitResponse(BaseModel):
    ke2: str


class ZkRepairFinalizeRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    ke3: str = Field(..., min_length=1)
    wrapped_mvk: str = Field(..., min_length=1)
    wrapped_sk_vault: str = Field(..., min_length=1)
    pk_vault_public: str = Field(..., min_length=1)
    display_name_ciphertext: str = Field(..., min_length=1)
    repair_branch: str = Field(..., min_length=1, max_length=64)
    zk_proof_token: Optional[str] = Field(default=None, max_length=256)

    @field_validator("repair_branch")
    @classmethod
    def _valid_branch(cls, value: str) -> str:
        if value not in {ZK_REPAIR_BRANCH_PRESERVE, ZK_REPAIR_BRANCH_ROTATE}:
            raise ValueError("unknown repair branch")
        return value


class ZkRepairFinalizeResponse(BaseModel):
    repaired: bool
    vault_id: str
    vault_handle: str
    branch: str
    pk_rotated: bool
    requires_owner_reencryption: bool
    reencryption_required_count: int


def _decode_zk_repair_payload(payload: ZkRepairFinalizeRequest) -> dict:
    record_upload = _b64url_decode(
        payload.ke3, name="ke3", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
    )
    wrapped_mvk = _b64url_decode(
        payload.wrapped_mvk, name="wrapped_mvk",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )
    wrapped_sk_vault = _b64url_decode(
        payload.wrapped_sk_vault, name="wrapped_sk_vault",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )
    pk_vault_public = _b64url_decode(
        payload.pk_vault_public, name="pk_vault_public", max_bytes=64,
    )
    if len(pk_vault_public) != 32:
        raise HTTPException(
            status_code=400, detail="pk_vault_public must be 32 bytes",
        )
    display_name_ciphertext = _b64url_decode(
        payload.display_name_ciphertext,
        name="display_name_ciphertext",
        max_bytes=MAX_WRAPPED_BLOB_BYTES,
    )
    return {
        "record_upload": record_upload,
        "wrapped_mvk": wrapped_mvk,
        "wrapped_sk_vault": wrapped_sk_vault,
        "pk_vault_public": pk_vault_public,
        "display_name_ciphertext": display_name_ciphertext,
    }


def _repair_transcript_digest(payload: ZkRepairFinalizeRequest) -> bytes:
    """Hash the exact bounded wire fields that replace vault credentials."""
    digest = hashlib.sha256(REPAIR_TRANSCRIPT_DOMAIN)
    for value in (
        payload.vault_handle, payload.ke3, payload.wrapped_mvk,
        payload.wrapped_sk_vault, payload.pk_vault_public,
        payload.display_name_ciphertext, payload.repair_branch,
    ):
        encoded = value.encode("utf-8")
        digest.update(len(encoded).to_bytes(4, "big"))
        digest.update(encoded)
    return digest.digest()


def _require_recent_repair_session(
    *,
    principal: SessionPrincipal,
    request: Request,
) -> None:
    """Require a recent device-bound session; OPAQUE proof is checked later."""
    device_id = (request.headers.get("x-device-id") or "").strip()
    if not device_id or principal.get("device_id") != device_id:
        raise HTTPException(
            status_code=403,
            detail="fresh device-bound PIN verification required",
        )

    cutoff = datetime.now(timezone.utc) - timedelta(
        seconds=ZK_REPAIR_PIN_SESSION_FRESH_SECONDS,
    )
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT 1
              FROM auth_sessions
             WHERE token_id = %s
               AND vault_id = %s
               AND device_id = %s
               AND revoked_at IS NULL
               AND expires_at > NOW()
               AND issued_at >= %s
             LIMIT 1
            """,
            (
                principal["token_id"],
                principal["vault_id"],
                device_id,
                cutoff,
            ),
        )
        if cur.fetchone() is None:
            raise HTTPException(
                status_code=401,
                detail="fresh PIN verification required for repair",
            )
    finally:
        conn.close()


def _mark_inherited_packages_need_reencryption(
    cur, *, beneficiary_vault_id: str,
) -> int:
    """Preserve active packages but mark them stale after key rotation."""
    cur.execute(
        """
        WITH affected AS (
            SELECT bl.id
              FROM beneficiary_links bl
              JOIN inheritance_credentials ic
                ON ic.beneficiary_link_id = bl.id
               AND ic.deleted_at IS NULL
             WHERE bl.beneficiary_vault_id = %s
               AND COALESCE(bl.pairing_state, 'paired_no_credentials')
                   <> 'revoked'
        ),
        updated_links AS (
            UPDATE beneficiary_links bl
               SET pairing_state = 'needs_reencryption',
                   access_requested_at = NULL,
                   cooldown_ends_at = NULL,
                   decision_at = NULL
              FROM affected a
             WHERE bl.id = a.id
            RETURNING bl.id
        ),
        updated_credentials AS (
            UPDATE inheritance_credentials ic
               SET state = 'needs_reencryption',
                   updated_at = NOW(),
                   released_at = NULL,
                   revoked_at = NULL
              FROM updated_links ul
             WHERE ic.beneficiary_link_id = ul.id
               AND ic.deleted_at IS NULL
            RETURNING ic.beneficiary_link_id
        )
        UPDATE inheritance_device_authorizations ida
           SET revoked_at = NOW()
         WHERE ida.beneficiary_link_id IN (
               SELECT beneficiary_link_id FROM updated_credentials
         )
           AND ida.consumed_at IS NULL
           AND ida.revoked_at IS NULL
        """,
        (beneficiary_vault_id,),
    )
    cur.execute(
        """
        SELECT COUNT(*) AS c
          FROM inheritance_credentials ic
          JOIN beneficiary_links bl ON bl.id = ic.beneficiary_link_id
         WHERE bl.beneficiary_vault_id = %s
           AND ic.deleted_at IS NULL
           AND ic.state = 'needs_reencryption'
        """,
        (beneficiary_vault_id,),
    )
    row = cur.fetchone() or {}
    return int(row.get("c") or 0)


@router.post(
    "/auth/zk-repair-init",
    response_model=ZkRepairInitResponse,
)
async def zk_repair_init(
    payload: ZkRepairInitRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkRepairInitResponse:
    return await run_in_threadpool(_zk_repair_init_sync, payload, request, principal)


def _zk_repair_init_sync(
    payload: ZkRepairInitRequest, request: Request, principal: SessionPrincipal,
) -> ZkRepairInitResponse:
    _require_recent_repair_session(principal=principal, request=request)
    handle_bytes = _decode_handle_or_400(payload.vault_handle)
    ke1 = _b64url_decode(
        payload.ke1, name="ke1", max_bytes=MAX_OPAQUE_MESSAGE_BYTES,
    )

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            "SELECT vault_handle FROM vaults WHERE vault_id = %s",
            (principal["vault_id"],),
        )
        row = cur.fetchone()
    finally:
        conn.close()

    stored_handle = _bytes_or_none(row.get("vault_handle") if row else None)
    if stored_handle is None or stored_handle != handle_bytes:
        raise HTTPException(status_code=403, detail="vault handle mismatch")

    try:
        ke2 = opaque_registration_start(
            ke1, _opaque_credential_id(stored_handle),
        )
    except OpaqueWheelMissing:
        raise HTTPException(
            status_code=503, detail="zk auth not available",
        )
    except OpaqueError:
        raise HTTPException(
            status_code=400, detail="invalid repair registration request",
        )
    return ZkRepairInitResponse(ke2=_b64url_encode(ke2))


@router.post(
    "/auth/zk-repair-finalize",
    response_model=ZkRepairFinalizeResponse,
)
async def zk_repair_finalize(
    payload: ZkRepairFinalizeRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkRepairFinalizeResponse:
    return await run_in_threadpool(_zk_repair_finalize_sync, payload, request, principal)


def _zk_repair_finalize_sync(
    payload: ZkRepairFinalizeRequest, request: Request, principal: SessionPrincipal,
) -> ZkRepairFinalizeResponse:
    _require_recent_repair_session(principal=principal, request=request)
    handle_bytes = _decode_handle_or_400(payload.vault_handle)
    decoded = _decode_zk_repair_payload(payload)
    if not payload.zk_proof_token:
        raise HTTPException(status_code=409, detail="zk_client_update_required")
    if not _repair_proof_belongs_to_session(payload.zk_proof_token, principal):
        raise HTTPException(status_code=401, detail=GENERIC_ZK_AUTH_ERROR)
    transcript_digest = _repair_transcript_digest(payload)
    try:
        record = opaque_registration_finish(decoded["record_upload"])
    except OpaqueWheelMissing:
        raise HTTPException(
            status_code=503, detail="zk auth not available",
        )
    except OpaqueError:
        raise HTTPException(
            status_code=400, detail="invalid repair registration upload",
        )

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT vault_id, vault_handle, pk_vault_public
              FROM vaults
             WHERE vault_id = %s
            FOR UPDATE
            """,
            (principal["vault_id"],),
        )
        row = cur.fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="vault not found")

        stored_handle = _bytes_or_none(row.get("vault_handle"))
        if stored_handle is None or stored_handle != handle_bytes:
            raise HTTPException(status_code=403, detail="vault handle mismatch")

        existing_pk = _bytes_or_none(row.get("pk_vault_public"))
        new_pk = decoded["pk_vault_public"]
        if payload.repair_branch == ZK_REPAIR_BRANCH_PRESERVE:
            if existing_pk is not None and existing_pk != new_pk:
                raise HTTPException(
                    status_code=409,
                    detail="preserve repair public key mismatch",
                )
            pk_rotated = False
        else:
            pk_rotated = existing_pk != new_pk

        _consume_repair_proof_on_cursor(
            payload.zk_proof_token, principal, transcript_digest, cur,
        )

        cur.execute(
            """
            UPDATE vaults
               SET opaque_registration_record = %s,
                   wrapped_mvk = %s,
                   wrapped_sk_vault = %s,
                   pk_vault_public = %s,
                   display_name_ciphertext = %s,
                   last_vault_unlock_at = NOW(),
                   last_any_activity_at = NOW()
             WHERE vault_id = %s
            """,
            (
                record,
                decoded["wrapped_mvk"],
                decoded["wrapped_sk_vault"],
                new_pk,
                decoded["display_name_ciphertext"],
                principal["vault_id"],
            ),
        )
        reencryption_count = 0
        if payload.repair_branch == ZK_REPAIR_BRANCH_ROTATE:
            reencryption_count = _mark_inherited_packages_need_reencryption(
                cur, beneficiary_vault_id=principal["vault_id"],
            )
        conn.commit()
    except HTTPException:
        conn.rollback()
        raise
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

    return ZkRepairFinalizeResponse(
        repaired=True,
        vault_id=principal["vault_id"],
        vault_handle=to_display(handle_bytes),
        branch=payload.repair_branch,
        pk_rotated=pk_rotated,
        requires_owner_reencryption=(
            payload.repair_branch == ZK_REPAIR_BRANCH_ROTATE
        ),
        reencryption_required_count=reencryption_count,
    )


class ZkAdoptRequest(BaseModel):
    vault_handle: str = Field(..., min_length=1, max_length=200)
    opaque_registration_record: str = Field(..., min_length=1)
    wrapped_mvk: str = Field(..., min_length=1)
    wrapped_sk_vault: str = Field(..., min_length=1)
    pk_vault_public: str = Field(..., min_length=1)
    display_name_ciphertext: str = Field(..., min_length=1)


class ZkAdoptResponse(BaseModel):
    adopted: bool
    vault_handle: str


@router.post("/auth/zk-adopt", response_model=ZkAdoptResponse)
async def zk_adopt(
    payload: ZkAdoptRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkAdoptResponse:
    return await run_in_threadpool(_zk_adopt_sync, payload, principal)


def _zk_adopt_sync(
    payload: ZkAdoptRequest, principal: SessionPrincipal,
) -> ZkAdoptResponse:
    # A pre-adoption vault has no OPAQUE credential with which to prove the
    # owner's presence. A legacy bearer is insufficient to install a new
    # credential, even when its device binding passes. Retire this route until
    # an owner-verified recovery protocol can replace it. Existing OPAQUE
    # vaults do not use adoption.
    raise HTTPException(
        status_code=410,
        detail={
            "code": "legacy_adoption_retired",
            "message": "Legacy vault adoption is unavailable.",
        },
    )


__all__ = ["router"]
