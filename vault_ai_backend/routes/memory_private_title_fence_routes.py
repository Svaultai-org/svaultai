"""Opt-in, per-vault transition to one private Memory title identity.

The 0073 and 0083 database triggers enforce the fence. This route turns it on
after a complete client inventory and an atomic server check that no active
older Memory row remains. Nothing is deleted or converted by this route.
"""

from __future__ import annotations

import os
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Response
from pydantic import BaseModel, ConfigDict, Field
from psycopg2.errors import LockNotAvailable
from psycopg2.extras import RealDictCursor

from auth_local import SessionPrincipal
from device_gate import verify_trusted_device
from routes.auth_zk_routes import consume_recent_zk_proof_on_cursor
from vault_core import get_db


router = APIRouter(tags=["memory-private-title-fence"])
FLAG_NAME = "VAULTAI_ZK_MEMORY_TITLE_FENCE_ACTIVATION_ENABLED"

# Match the native envelope shape, and count malformed records as older rows.
_NATIVE_MEMORY = """(CASE WHEN OCTET_LENGTH(payload_ciphertext) >= 29
                        THEN GET_BYTE(payload_ciphertext, 0) = 1
                        ELSE FALSE END)
                    AND memory_record_id IS NOT NULL
                    AND memory_lookup_hash IS NOT NULL
                    AND OCTET_LENGTH(memory_lookup_hash) = 32"""


def _enabled() -> None:
    if os.getenv(FLAG_NAME, "false").strip().lower() != "true":
        raise HTTPException(status_code=404, detail="not_found")


class ActivatePrivateMemoryTitles(BaseModel):
    model_config = ConfigDict(extra="forbid")
    expected_memory_generation: str = Field(
        pattern=r"^(0|[1-9][0-9]{0,18})$",
    )
    zk_proof_token: str = Field(min_length=1, max_length=128)
    client_verified_complete_inventory: Literal[True]


def _vault(cur, vault_id: str, *, locked: bool = False) -> dict:
    cur.execute(
        """SELECT memory_inventory_generation,
                  memory_mixed_title_fence_enabled,
                  vault_handle IS NOT NULL AS has_handle,
                  opaque_registration_record IS NOT NULL AS has_registration,
                  wrapped_mvk IS NOT NULL AS has_mvk
             FROM vaults WHERE vault_id=%s""" +
        (" FOR UPDATE NOWAIT" if locked else ""),
        (vault_id,),
    )
    row = cur.fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="vault_not_found")
    if not (row["has_handle"] and row["has_registration"] and row["has_mvk"]):
        raise HTTPException(status_code=409, detail="private_vault_required")
    return row


def _counts(cur, vault_id: str) -> tuple[int, int]:
    cur.execute(
        "SELECT COUNT(*) FILTER (WHERE NOT (" + _NATIVE_MEMORY +
        ")) AS active_older_count, COUNT(*) FILTER (WHERE " +
        _NATIVE_MEMORY + ") AS active_private_count "
        "FROM vault_ai_memory WHERE vault_id=%s AND superseded_at IS NULL",
        (vault_id,),
    )
    row = cur.fetchone()
    return int(row["active_older_count"]), int(row["active_private_count"])


def _body(row: dict, older: int, private: int) -> dict:
    return {
        "enabled": bool(row["memory_mixed_title_fence_enabled"]),
        "generation": str(row["memory_inventory_generation"]),
        "active_older_count": older,
        "active_private_count": private,
    }


def _require_empty_vault_fence(cur) -> None:
    """Prevent a flag-only rollout before the 0083 empty-vault trigger."""
    cur.execute(
        """SELECT EXISTS (
             SELECT 1 FROM pg_trigger
              WHERE tgrelid = 'vault_ai_memory'::regclass
                AND tgname = 'reject_fenced_older_memory_content_write'
                AND tgenabled IN ('O', 'A')
           ) AS ready""",
    )
    if not cur.fetchone()["ready"]:
        raise HTTPException(status_code=409, detail="memory_fence_schema_not_ready")


@router.get("/vault/memory/private-title-fence/status")
def private_memory_title_fence_status(
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    _enabled()
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        row = _vault(cur, principal["vault_id"])
        older, private = _counts(cur, principal["vault_id"])
        return _body(row, older, private)
    finally:
        conn.close()
        response.headers["Cache-Control"] = "no-store"


@router.post("/vault/memory/private-title-fence/activate")
def activate_private_memory_titles(
    payload: ActivatePrivateMemoryTitles,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    _enabled()
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        _require_empty_vault_fence(cur)
        # Every Memory DML obtains a table RowExclusive lock before its
        # generation trigger locks the vault row. Acquire this lock first so
        # the generation/count test and flag switch see one stable inventory.
        # NOWAIT keeps a concurrent older writer or vault-first importer from
        # waiting behind the transition or forming a lock-order cycle.
        cur.execute("LOCK TABLE vault_ai_memory IN SHARE MODE NOWAIT")
        row = _vault(cur, principal["vault_id"], locked=True)
        if int(row["memory_inventory_generation"]) != int(
            payload.expected_memory_generation
        ):
            raise HTTPException(status_code=409, detail="memory_inventory_changed")
        older, private = _counts(cur, principal["vault_id"])
        if older:
            raise HTTPException(status_code=409, detail="older_memories_need_upgrade")
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        if not row["memory_mixed_title_fence_enabled"]:
            cur.execute(
                """UPDATE vaults SET memory_mixed_title_fence_enabled=TRUE
                     WHERE vault_id=%s""",
                (principal["vault_id"],),
            )
        conn.commit()
        return _body({**row, "memory_mixed_title_fence_enabled": True},
                     older, private)
    except LockNotAvailable as exc:
        raise HTTPException(
            status_code=409, detail="memory_title_transition_busy",
        ) from exc
    finally:
        conn.close()
        response.headers["Cache-Control"] = "no-store"
