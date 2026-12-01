"""Additive owner-device preparation of older PIN-key Memory ciphertext.

The active legacy row is never modified. A future, separately gated cutover
must verify these copies again before exposing them as active V2 Memory.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import os
import re
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response
from pydantic import BaseModel, ConfigDict, Field
from psycopg2.errors import DeadlockDetected, LockNotAvailable, UniqueViolation
from psycopg2.extras import RealDictCursor

from auth_local import PIN_FREE_MEMORY_OFFER, SessionPrincipal
from device_gate import verify_trusted_device
from legacy_source_snapshot import MEMORY_SOURCE_FIELDS, source_snapshot
from routes.auth_zk_routes import consume_recent_zk_proof_on_cursor
from routes.vault_ciphertext_write_routes import _verify_memory_inventory_generation
from strict_raw_pin_ingress_gate import (
    require_strict_private_client, strict_raw_pin_ingress_enabled,
)
from subscription_entitlement import require_content_write
from taxonomy import ALLOWED_MEMORY_TYPES
from vault_core import get_db


router = APIRouter()
MAX_MEMORY_V2_COPY_BYTES = 128 * 1024


def _require_enabled() -> None:
    if os.getenv("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=404, detail="not_found")


def _require_active_enabled() -> None:
    _require_enabled()
    if os.getenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=404, detail="not_found")


def _require_stage_confirmation_enabled() -> None:
    _require_active_enabled()
    if os.getenv("VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=404, detail="not_found")


def _require_promotion_enabled(request: Request, principal: SessionPrincipal) -> None:
    _require_stage_confirmation_enabled()
    if os.getenv("VAULTAI_ZK_LEGACY_MEMORY_PROMOTE_ENABLED", "false").strip().lower() != "true":
        raise HTTPException(status_code=404, detail="not_found")
    if not strict_raw_pin_ingress_enabled():
        raise HTTPException(status_code=409, detail="strict_pin_free_cutover_required")
    require_strict_private_client(request)
    if (principal.get("auth_method") != "opaque" or
            not (int(principal.get("pin_free_read_offers", 0)) & PIN_FREE_MEMORY_OFFER)):
        raise HTTPException(status_code=409, detail="private_memory_session_required")


def _decode_copy(value: str) -> bytes:
    try:
        raw = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=400, detail="invalid_memory_copy") from exc
    if len(raw) < 29 or len(raw) > MAX_MEMORY_V2_COPY_BYTES or raw[0] != 1:
        raise HTTPException(status_code=400, detail="invalid_memory_copy")
    return raw


class LegacyMemoryCopyStageRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_snapshot: str = Field(..., min_length=43, max_length=43)
    payload_ciphertext: str = Field(..., min_length=39, max_length=174764)
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    client_verified_source: bool = False


class LegacyMemoryCopyEditRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_snapshot: str = Field(..., min_length=43, max_length=43)
    memory_type: str = Field(..., min_length=1, max_length=64)
    legacy_payload_ciphertext: str = Field(..., min_length=40, max_length=174764)
    payload_ciphertext: str = Field(..., min_length=39, max_length=174764)
    expected_memory_generation: str = Field(
        ..., pattern=r"^(0|[1-9][0-9]{0,18})$",
    )
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    client_verified_source: bool = False


class LegacyMemoryCopyConfirmRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_snapshot: str = Field(..., pattern=r"^[A-Za-z0-9_-]{43}$")
    payload_sha256: str = Field(..., pattern=r"^[A-Za-z0-9_-]{43}$")
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    client_verified_readback: bool = False


class LegacyMemoryCopyDeleteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_snapshot: str = Field(..., min_length=43, max_length=43)
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    client_confirmed_delete: bool = False


class LegacyMemoryCopyPromoteRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_snapshot: str = Field(..., pattern=r"^[A-Za-z0-9_-]{43}$")
    payload_sha256: str = Field(..., pattern=r"^[A-Za-z0-9_-]{43}$")
    memory_lookup_hash: str = Field(..., pattern=r"^[A-Za-z0-9_-]{43}$")
    expected_memory_generation: str = Field(
        ..., pattern=r"^(0|[1-9][0-9]{0,18})$",
    )
    zk_proof_token: str = Field(min_length=1, max_length=128)
    client_verified_exact_readback: Literal[True]
    client_confirmed_cutover: Literal[True]


def _decode_legacy_copy(value: str) -> bytes:
    # The old writer stores an ASCII base64 AES-GCM envelope, not plaintext.
    if not re.fullmatch(r"[A-Za-z0-9+/]+={0,2}", value):
        raise HTTPException(status_code=400, detail="invalid_legacy_memory_copy")
    try:
        raw = base64.b64decode(value, validate=True)
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=400, detail="invalid_legacy_memory_copy") from exc
    if len(raw) < 29 or len(raw) > MAX_MEMORY_V2_COPY_BYTES:
        raise HTTPException(status_code=400, detail="invalid_legacy_memory_copy")
    return value.encode("ascii")


def _load_active_legacy_memory(cur, vault_id: str, memory_id: int) -> dict:
    cur.execute(
        "SELECT " + ",".join(MEMORY_SOURCE_FIELDS) +
        " FROM vault_ai_memory WHERE id=%s AND vault_id=%s "
        "AND superseded_at IS NULL FOR UPDATE",
        (memory_id, vault_id),
    )
    row = cur.fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="legacy_memory_not_found")
    legacy = row["payload_ciphertext"]
    if legacy is None or len(legacy) == 0 or bytes(legacy)[0] == 1:
        raise HTTPException(status_code=409, detail="memory_not_legacy")
    return row


def _locked_prepared_copy(cur, vault_id: str, memory_id: int, row: dict) -> dict:
    snapshot = source_snapshot(
        "memory", row, vault_id=vault_id, record_id=memory_id,
    )
    cur.execute(
        """SELECT source_snapshot,memory_record_id,memory_type,payload_ciphertext,
                  owner_verified_edit,owner_verified_stage
             FROM memory_v2_prepared_copies
            WHERE vault_id=%s AND legacy_memory_id=%s FOR UPDATE""",
        (vault_id, memory_id),
    )
    copy = cur.fetchone()
    if copy is None:
        raise HTTPException(status_code=404, detail="memory_copy_not_found")
    if copy["source_snapshot"] != snapshot or copy["memory_type"] != row["memory_type"]:
        raise HTTPException(status_code=409, detail="legacy_memory_changed")
    return copy


@router.post("/vault/memory/legacy-copy/{memory_id}/stage")
def stage_legacy_memory_copy(
    memory_id: int,
    payload: LegacyMemoryCopyStageRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    _require_enabled()
    require_content_write(principal)
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    if not payload.client_verified_source:
        raise HTTPException(status_code=400, detail="client_source_verification_required")
    copy = _decode_copy(payload.payload_ciphertext)
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _load_active_legacy_memory(cur, principal["vault_id"], memory_id)
        snapshot = source_snapshot(
            "memory", row, vault_id=principal["vault_id"], record_id=memory_id,
        )
        if snapshot != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        cur.execute(
            """SELECT source_snapshot,memory_type,memory_record_id,
                      owner_verified_edit,owner_verified_stage
                 FROM memory_v2_prepared_copies
                WHERE vault_id=%s AND legacy_memory_id=%s FOR UPDATE""",
            (principal["vault_id"], memory_id),
        )
        prior = cur.fetchone()
        if prior is not None and (prior["owner_verified_edit"] or
                                  prior["owner_verified_stage"]):
            if (prior["source_snapshot"] != snapshot or
                    prior["memory_type"] != row["memory_type"] or
                    prior["memory_record_id"] != f"memory-migrated-{memory_id}"):
                raise HTTPException(status_code=409, detail="legacy_memory_changed")
            # An owner edit atomically replaced both formats. A stage request
            # must never report that older, unrelated ciphertext as a safe
            # reuse of the edited copy. Confirmed initial copies may still be
            # reused after a fresh owner-side plaintext comparison.
            if prior["owner_verified_edit"]:
                raise HTTPException(status_code=409, detail="memory_copy_protected")
            conn.commit()
            return {"memory_id": memory_id, "prepared": True,
                    "active_legacy_unchanged": True,
                    "reused_verified_copy": True}
        cur.execute(
            """INSERT INTO memory_v2_prepared_copies
                 (legacy_memory_id,vault_id,source_snapshot,memory_record_id,
                  memory_type,payload_ciphertext)
               VALUES (%s,%s,%s,%s,%s,%s)
               ON CONFLICT (legacy_memory_id) DO UPDATE SET
                 source_snapshot=EXCLUDED.source_snapshot,
                 memory_type=EXCLUDED.memory_type,
                 payload_ciphertext=EXCLUDED.payload_ciphertext,
                 prepared_at=NOW()
               WHERE memory_v2_prepared_copies.vault_id=EXCLUDED.vault_id
                 AND NOT memory_v2_prepared_copies.owner_verified_edit
                 AND NOT memory_v2_prepared_copies.owner_verified_stage
               RETURNING legacy_memory_id""",
            (memory_id, principal["vault_id"], snapshot,
             f"memory-migrated-{memory_id}", row["memory_type"], copy),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="memory_copy_protected")
        conn.commit()
        return {"memory_id": memory_id, "prepared": True,
                "active_legacy_unchanged": True}
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@router.post("/vault/memory/legacy-copy/{memory_id}/confirm")
def confirm_legacy_memory_copy(
    memory_id: int,
    payload: LegacyMemoryCopyConfirmRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Bind owner-verified readback bytes to a source under one row lock.

    This opts one row into the 0072 older-write fence. Older clients retain
    read access to its legacy ciphertext but can no longer edit/delete it.
    """
    _require_stage_confirmation_enabled()
    require_content_write(principal)
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    if not payload.client_verified_readback:
        raise HTTPException(status_code=400, detail="client_readback_required")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _load_active_legacy_memory(cur, principal["vault_id"], memory_id)
        copy = _locked_prepared_copy(cur, principal["vault_id"], memory_id, row)
        if copy["source_snapshot"] != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        digest = base64.urlsafe_b64encode(
            hashlib.sha256(bytes(copy["payload_ciphertext"])).digest(),
        ).decode("ascii").rstrip("=")
        if not hmac.compare_digest(digest, payload.payload_sha256):
            raise HTTPException(status_code=409, detail="memory_copy_changed")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        if not copy["owner_verified_stage"]:
            cur.execute(
                """UPDATE memory_v2_prepared_copies
                      SET owner_verified_stage=TRUE
                    WHERE vault_id=%s AND legacy_memory_id=%s
                      AND source_snapshot=%s RETURNING legacy_memory_id""",
                (principal["vault_id"], memory_id, payload.source_snapshot),
            )
            if cur.fetchone() is None:
                raise HTTPException(status_code=409, detail="memory_copy_changed")
        conn.commit()
        return {"memory_id": memory_id, "confirmed": True,
                "source_snapshot": payload.source_snapshot,
                "payload_sha256": digest,
                "older_client_writes_blocked": True}
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@router.get("/vault/memory/legacy-copy/{memory_id}/readback")
def readback_legacy_memory_copy(
    memory_id: int,
    http_response: Response = None,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    _require_enabled()
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _load_active_legacy_memory(cur, principal["vault_id"], memory_id)
        snapshot = source_snapshot(
            "memory", row, vault_id=principal["vault_id"], record_id=memory_id,
        )
        cur.execute(
            """SELECT source_snapshot,memory_record_id,memory_type,
                      payload_ciphertext
                 FROM memory_v2_prepared_copies
                WHERE vault_id=%s AND legacy_memory_id=%s""",
            (principal["vault_id"], memory_id),
        )
        copy = cur.fetchone()
        if copy is None:
            raise HTTPException(status_code=404, detail="memory_copy_not_found")
        if copy["source_snapshot"] != snapshot or copy["memory_type"] != row["memory_type"]:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
    finally:
        conn.close()
    if http_response is not None:
        http_response.headers["Cache-Control"] = "no-store"
    return {
        "memory_id": memory_id,
        "source_snapshot": snapshot,
        "memory_record_id": copy["memory_record_id"],
        "memory_type": copy["memory_type"],
        "payload_ciphertext": base64.urlsafe_b64encode(
            bytes(copy["payload_ciphertext"]),
        ).decode("ascii").rstrip("="),
    }


@router.get("/vault/memory/legacy-copy/list")
def list_active_legacy_memory_copies(
    http_response: Response,
    after_memory_id: int = Query(default=0, ge=0),
    limit: int = Query(default=20, ge=1, le=100),
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Expose only source-bound V2 ciphertext for active old Memory rows.

    The old row remains authoritative while older clients can still write.
    A missing or changed copy is reported as unavailable, never substituted
    with the PIN-key envelope or silently treated as a deleted Memory.
    """
    _require_active_enabled()
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """SELECT m.id,m.payload_ciphertext,m.memory_type,m.memory_record_id,
                      m.memory_lookup_hash,c.source_snapshot,
                      c.memory_record_id AS copy_record_id,
                      c.memory_type AS copy_type,
                      c.payload_ciphertext AS copy_ciphertext,
                      c.owner_verified_edit,c.owner_verified_stage
                 FROM vault_ai_memory m
                 LEFT JOIN memory_v2_prepared_copies c
                   ON c.legacy_memory_id=m.id AND c.vault_id=m.vault_id
                WHERE m.vault_id=%s AND m.id>%s AND m.superseded_at IS NULL
                  AND CASE WHEN OCTET_LENGTH(m.payload_ciphertext)>=29
                    THEN GET_BYTE(m.payload_ciphertext,0)<>1
                    ELSE TRUE END
                ORDER BY m.id LIMIT %s""",
            (principal["vault_id"], after_memory_id, limit + 1),
        )
        rows = cur.fetchall()
        has_more = len(rows) > limit
        rows = rows[:limit]
        next_after_memory_id = rows[-1]["id"] if rows else after_memory_id
        copies = []
        unavailable = 0
        signed_memory = bool(
            principal.get("pin_free_read_offers", 0) & PIN_FREE_MEMORY_OFFER
        )
        for row in rows:
            copy = row["copy_ciphertext"]
            if (copy is None or len(copy) < 29 or bytes(copy)[0] != 1 or
                    (signed_memory and not (
                        row["owner_verified_edit"] or row["owner_verified_stage"]
                    ))):
                unavailable += 1
                continue
            snapshot = source_snapshot(
                "memory", row, vault_id=principal["vault_id"], record_id=row["id"],
            )
            if (row["source_snapshot"] != snapshot or
                    row["copy_type"] != row["memory_type"] or
                    row["copy_record_id"] != f"memory-migrated-{row['id']}"):
                unavailable += 1
                continue
            copies.append({
                "legacy_memory_id": row["id"],
                "source_snapshot": snapshot,
                "memory_record_id": row["copy_record_id"],
                "memory_type": row["copy_type"],
                "owner_verified": bool(row["owner_verified_edit"] or
                                       row["owner_verified_stage"]),
                "payload_ciphertext": base64.urlsafe_b64encode(
                    bytes(row["copy_ciphertext"]),
                ).decode("ascii").rstrip("="),
            })
    finally:
        conn.close()
    http_response.headers["Cache-Control"] = "no-store"
    return {"copies": copies, "unavailable_count": unavailable,
            "has_more": has_more,
            "next_after_memory_id": next_after_memory_id}


@router.get("/vault/memory/legacy-copy/generation")
def active_memory_inventory_generation(
    http_response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Return an opaque counter around a multi-request private inventory."""
    _require_active_enabled()
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT memory_inventory_generation FROM vaults WHERE vault_id=%s",
            (principal["vault_id"],),
        )
        row = cur.fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="vault_not_found")
        generation = str(row[0])
    finally:
        conn.close()
    http_response.headers["Cache-Control"] = "no-store"
    return {"generation": generation}


@router.post("/vault/memory/legacy-copy/{memory_id}/edit")
def edit_active_legacy_memory_copy(
    memory_id: int,
    payload: LegacyMemoryCopyEditRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Atomically update old-client ciphertext and its private V2 mirror."""
    _require_active_enabled()
    require_content_write(principal)
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    if not payload.client_verified_source:
        raise HTTPException(status_code=400, detail="client_source_verification_required")
    if payload.memory_type not in ALLOWED_MEMORY_TYPES:
        raise HTTPException(status_code=400, detail="unsupported_memory_type")
    legacy_ct = _decode_legacy_copy(payload.legacy_payload_ciphertext)
    new_ct = _decode_copy(payload.payload_ciphertext)
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _load_active_legacy_memory(cur, principal["vault_id"], memory_id)
        old_copy = _locked_prepared_copy(cur, principal["vault_id"], memory_id, row)
        if old_copy["source_snapshot"] != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        # Hold the source-row lock while replacing its copy. Removing the old
        # copy first permits this owner-verified dual write through the 0071
        # guard; rollback restores it if either ciphertext write fails.
        cur.execute(
            """DELETE FROM memory_v2_prepared_copies
                WHERE vault_id=%s AND legacy_memory_id=%s
                  AND source_snapshot=%s RETURNING legacy_memory_id""",
            (principal["vault_id"], memory_id, payload.source_snapshot),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        cur.execute(
            """UPDATE vault_ai_memory
                  SET payload_ciphertext=%s,memory_type=%s,updated_at=NOW()
                WHERE id=%s AND vault_id=%s AND superseded_at IS NULL
                RETURNING payload_ciphertext,memory_type,memory_record_id,
                          memory_lookup_hash""",
            (legacy_ct, payload.memory_type, memory_id, principal["vault_id"]),
        )
        changed = cur.fetchone()
        if changed is None:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        snapshot = source_snapshot(
            "memory", changed, vault_id=principal["vault_id"], record_id=memory_id,
        )
        cur.execute(
            """INSERT INTO memory_v2_prepared_copies
                 (legacy_memory_id,vault_id,source_snapshot,memory_record_id,
                  memory_type,payload_ciphertext,owner_verified_edit)
               VALUES (%s,%s,%s,%s,%s,%s,TRUE)""",
            (memory_id, principal["vault_id"], snapshot,
             f"memory-migrated-{memory_id}", payload.memory_type, new_ct),
        )
        # The prior copy DELETE, source UPDATE, and replacement copy INSERT
        # each advance generation once. A concurrent older write to
        # any other Memory makes this comparison fail and rolls back both
        # ciphertext formats plus the consumed proof.
        _verify_memory_inventory_generation(
            cur, principal["vault_id"], payload.expected_memory_generation,
            own_advances=3, signed_memory=True,
        )
        conn.commit()
        return {"memory_id": memory_id, "source_snapshot": snapshot,
                "active_legacy_updated": True, "prepared_copy_updated": True}
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@router.post("/vault/memory/legacy-copy/{memory_id}/delete")
def delete_active_legacy_memory_copy(
    memory_id: int,
    payload: LegacyMemoryCopyDeleteRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Retain original ciphertext while hiding this Memory from old clients."""
    _require_active_enabled()
    require_content_write(principal)
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    if not payload.client_confirmed_delete:
        raise HTTPException(status_code=400, detail="client_delete_confirmation_required")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _load_active_legacy_memory(cur, principal["vault_id"], memory_id)
        old_copy = _locked_prepared_copy(cur, principal["vault_id"], memory_id, row)
        if old_copy["source_snapshot"] != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        cur.execute(
            """DELETE FROM memory_v2_prepared_copies
                WHERE vault_id=%s AND legacy_memory_id=%s
                  AND source_snapshot=%s RETURNING legacy_memory_id""",
            (principal["vault_id"], memory_id, payload.source_snapshot),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        cur.execute(
            """UPDATE vault_ai_memory SET superseded_at=NOW(),updated_at=NOW()
                WHERE id=%s AND vault_id=%s AND superseded_at IS NULL""",
            (memory_id, principal["vault_id"]),
        )
        if cur.rowcount != 1:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        # The copy was removed in this same transaction. Check before commit.
        cur.execute(
            "SELECT 1 FROM memory_v2_prepared_copies WHERE legacy_memory_id=%s",
            (memory_id,),
        )
        if cur.fetchone() is not None:
            raise HTTPException(status_code=500, detail="memory_copy_invalidation_failed")
        conn.commit()
        return {"memory_id": memory_id, "hidden_from_old_clients": True,
                "original_ciphertext_preserved": True}
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@router.post("/vault/memory/legacy-copy/{memory_id}/promote")
def promote_confirmed_legacy_memory_copy(
    memory_id: int,
    payload: LegacyMemoryCopyPromoteRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Atomically switch one owner-confirmed copy to native V2 Memory.

    The old ciphertext remains stored, superseded and linked to the new row.
    Copy removal, old-row supersession and V2 insertion share one transaction;
    a rollback restores every source and no concurrent reader sees a gap.
    """
    _require_promotion_enabled(request, principal)
    # This safety cutover replaces a prepared copy with the same ciphertext
    # bytes in the active table. It adds no user content; expired plans must
    # still be able to retire the older PIN-derived active record.
    if memory_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_memory_id")
    try:
        lookup_hash = base64.urlsafe_b64decode(
            payload.memory_lookup_hash + "=" * (-len(payload.memory_lookup_hash) % 4),
        )
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=400, detail="invalid_memory_lookup_hash") from exc
    if (len(lookup_hash) != 32 or
            base64.urlsafe_b64encode(lookup_hash).decode("ascii").rstrip("=") !=
            payload.memory_lookup_hash):
        raise HTTPException(status_code=400, detail="invalid_memory_lookup_hash")

    vault_id = principal["vault_id"]
    prepared_record_id = f"memory-migrated-{memory_id}"
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        # Other Memory writers advance this generation under the same vault
        # row lock. NOWAIT turns an in-progress owner edit into a safe retry.
        cur.execute(
            """SELECT memory_inventory_generation FROM vaults
                WHERE vault_id=%s FOR UPDATE NOWAIT""", (vault_id,),
        )
        vault = cur.fetchone()
        if vault is None:
            raise HTTPException(status_code=404, detail="vault_not_found")
        cur.execute(
            "SELECT " + ",".join(MEMORY_SOURCE_FIELDS) +
            ",superseded_at,superseded_by_id FROM vault_ai_memory "
            "WHERE id=%s AND vault_id=%s FOR UPDATE NOWAIT",
            (memory_id, vault_id),
        )
        old = cur.fetchone()
        if old is None:
            raise HTTPException(status_code=404, detail="legacy_memory_not_found")
        # A prior metadata backfill may already have assigned the prepared
        # identity to the still-PIN-encrypted source row. The unique index
        # covers superseded rows too, so use one deterministic native suffix
        # while retaining the source identity and ciphertext unchanged.
        native_record_id = (
            f"{prepared_record_id}-v2"
            if old["memory_record_id"] == prepared_record_id
            else prepared_record_id
        )
        if source_snapshot(
            "memory", old, vault_id=vault_id, record_id=memory_id,
        ) != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        cur.execute(
            """SELECT id,memory_type,memory_lookup_hash,payload_ciphertext
                 FROM vault_ai_memory WHERE vault_id=%s AND
                   memory_record_id=%s AND superseded_at IS NULL
                 FOR UPDATE NOWAIT""",
            (vault_id, native_record_id),
        )
        promoted = cur.fetchone()
        if old["superseded_at"] is not None:
            # A lost HTTP response can be retried with a fresh owner proof.
            # An edited or replaced target is never mistaken for that retry.
            if (promoted is None or old["superseded_by_id"] != promoted["id"] or
                    promoted["memory_lookup_hash"] is None or
                    promoted["payload_ciphertext"] is None or
                    bytes(promoted["memory_lookup_hash"]) != lookup_hash or
                    promoted["memory_type"] != old["memory_type"] or
                    not hmac.compare_digest(
                        base64.urlsafe_b64encode(hashlib.sha256(
                            bytes(promoted["payload_ciphertext"]),
                        ).digest()).decode("ascii").rstrip("="),
                        payload.payload_sha256,
                    )):
                raise HTTPException(status_code=409, detail="memory_promotion_changed")
            consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
            conn.commit()
            return {"memory_id": memory_id, "native_memory_id": promoted["id"],
                    "memory_record_id": native_record_id, "promoted": True,
                    "already_promoted": True, "old_ciphertext_preserved": True}

        legacy = old["payload_ciphertext"]
        if legacy is None or len(legacy) == 0 or bytes(legacy)[0] == 1:
            raise HTTPException(status_code=409, detail="memory_not_legacy")
        try:
            _decode_legacy_copy(bytes(legacy).decode("ascii"))
        except (UnicodeDecodeError, HTTPException) as exc:
            raise HTTPException(status_code=409, detail="memory_not_legacy") from exc
        if promoted is not None:
            raise HTTPException(status_code=409, detail="memory_record_conflict")
        if int(vault["memory_inventory_generation"]) != int(
                payload.expected_memory_generation):
            raise HTTPException(status_code=409, detail="memory_inventory_changed")
        copy = _locked_prepared_copy(cur, vault_id, memory_id, old)
        if (copy["source_snapshot"] != payload.source_snapshot or
                copy["memory_record_id"] != prepared_record_id or
                not (copy["owner_verified_stage"] or
                     copy["owner_verified_edit"])):
            raise HTTPException(status_code=409, detail="memory_copy_not_confirmed")
        digest = base64.urlsafe_b64encode(
            hashlib.sha256(bytes(copy["payload_ciphertext"])).digest(),
        ).decode("ascii").rstrip("=")
        if not hmac.compare_digest(digest, payload.payload_sha256):
            raise HTTPException(status_code=409, detail="memory_copy_changed")
        cur.execute(
            """SELECT 1 FROM vault_ai_memory WHERE vault_id=%s AND
                   memory_lookup_hash=%s AND superseded_at IS NULL AND
                   id<>%s LIMIT 1""",
            (vault_id, lookup_hash, memory_id),
        )
        if cur.fetchone() is not None:
            raise HTTPException(status_code=409, detail="memory_title_conflict")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        # The confirmed-copy guard rejects old-row changes until its copy is
        # gone. The active-title index may also contain this old row's hash.
        # Hold all locks while replacing the copy and superseding the source;
        # rollback restores both if the subsequent V2 insert fails.
        cur.execute(
            """DELETE FROM memory_v2_prepared_copies
                WHERE vault_id=%s AND legacy_memory_id=%s AND
                  source_snapshot=%s AND
                  (owner_verified_stage OR owner_verified_edit)
                RETURNING legacy_memory_id""",
            (vault_id, memory_id, payload.source_snapshot),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="memory_copy_changed")
        cur.execute(
            """UPDATE vault_ai_memory
                  SET superseded_at=NOW(),updated_at=NOW()
                WHERE id=%s AND vault_id=%s AND superseded_at IS NULL
                RETURNING id""",
            (memory_id, vault_id),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        cur.execute(
            """INSERT INTO vault_ai_memory
                 (vault_id,memory_record_id,memory_type,memory_key,
                  memory_value,payload_ciphertext,memory_lookup_hash)
               VALUES (%s,%s,%s,NULL,NULL,%s,%s) RETURNING id""",
            (vault_id, native_record_id, copy["memory_type"],
             copy["payload_ciphertext"], lookup_hash),
        )
        native_id = cur.fetchone()["id"]
        cur.execute(
            """UPDATE vault_ai_memory SET superseded_by_id=%s
                WHERE id=%s AND vault_id=%s AND superseded_at IS NOT NULL
                RETURNING id""",
            (native_id, memory_id, vault_id),
        )
        if cur.fetchone() is None:
            raise HTTPException(status_code=409, detail="legacy_memory_changed")
        _verify_memory_inventory_generation(
            cur, vault_id, payload.expected_memory_generation,
            own_advances=4, signed_memory=True,
        )
        conn.commit()
        return {"memory_id": memory_id, "native_memory_id": native_id,
                "memory_record_id": native_record_id, "promoted": True,
                "already_promoted": False, "old_ciphertext_preserved": True}
    except (LockNotAvailable, DeadlockDetected) as exc:
        conn.rollback()
        raise HTTPException(status_code=409, detail="memory_promotion_busy") from exc
    except UniqueViolation as exc:
        conn.rollback()
        raise HTTPException(status_code=409, detail="memory_title_conflict") from exc
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
