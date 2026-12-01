"""Ciphertext-first write endpoints for the ZK metadata surface.

These endpoints are the *only* API path new writes should use after
migration 0024 is deployed. They accept opaque ciphertext blobs
(BYTEA, base64url on the wire) for every human-readable metadata
field. The corresponding legacy plaintext columns are set NULL or
never touched.

Rules enforced here:

  * Each endpoint accepts ONLY the ciphertext form of a metadata
    field. If a caller sends the legacy plaintext-named field, the
    request is rejected with 400 to prevent accidental plaintext
    leaks on the new write path.
  * Every SELECT / UPDATE is scoped to the authenticated caller's
    vault_id. There is no admin path, no cross-vault visibility, no
    other-vault write.
  * No plaintext is logged; no ciphertext body is logged. Only row
    counts, table names, and error codes.
  * These endpoints coexist with the existing legacy routes. The
    lazy backfill loop (routes/vault_metadata_migration_routes.py)
    continues to migrate un-adopted rows on future unlocks.

Coverage:

  * POST /vault/ciphertext/vault-items         create / update
  * POST /vault/ciphertext/uploaded-files      metadata-only update
  * POST /vault/ciphertext/notifications       create
  * POST /vault/ciphertext/vault-ai-memory     upsert-with-lookup-hash
  * POST /vault/ciphertext/beneficiary-links   update passer_label
  * POST /vault/ciphertext/semantic-index      write keyed hash

Wallet-account records use vault_items with item_type_ciphertext
representing an opaque ``wallet_account`` marker — no separate
endpoint. Crypto drafts, wallet locks, and outgoing history use
draft_payload_ciphertext / sender_address_lookup_hash /
signature_lookup_hash on their respective per-network write paths
(``crypto_wallet_routes.py``) — extended in a follow-up turn.
"""

from __future__ import annotations

import base64
import binascii
import logging
import os
import re
from typing import Any, Literal, Optional

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from pydantic import BaseModel, ConfigDict, Field, field_validator
from psycopg2.errors import UniqueViolation
from psycopg2.extras import RealDictCursor

from auth_local import (
    PIN_FREE_MEMORY_OFFER,
    SessionPrincipal,
)
from device_gate import verify_trusted_device
from vault_core import get_db
from zk_migration_flags import ZkMigrationFlags
from subscription_entitlement import require_content_write
from taxonomy import ALLOWED_MEMORY_TYPES
from vault_credential_draft import consume_draft, get_draft
from saved_item_mutation_policy import saved_item_mutation_intent_required


logger = logging.getLogger(__name__)
router = APIRouter()


MAX_CIPHERTEXT_BYTES = 128 * 1024


def _memory_v2_route_enabled(principal: SessionPrincipal, *, write: bool) -> bool:
    # A signed Memory offer is a session promise. Turning off the rollout
    # flag after login must not strand that session behind fenced old routes.
    if principal.get("pin_free_read_offers", 0) & PIN_FREE_MEMORY_OFFER:
        return True
    flags = ZkMigrationFlags.from_environment(os.environ)
    flags.validate_dependencies()
    return flags.memory_write_enabled if write else flags.memory_read_enabled


TITLE_LOOKUP_BYTES = 32
TITLE_LOOKUP_INDEX_NAME = "vault_items_title_lookup_uniq"


def _saved_item_title_unique_required() -> bool:
    # Enable only after current web/iOS/Android clients can index existing V2
    # rows and send a keyed identity plus edit revision. Legacy mode is intact.
    return os.getenv(
        "VAULTAI_ZK_SAVED_ITEM_TITLE_UNIQUE_ENABLED", "false",
    ).strip().lower() in {"1", "true", "yes", "on"}


def _title_lookup_bytes(value: Optional[str]) -> Optional[bytes]:
    if value is None:
        return None
    raw = _b64url_decode(value, name="title_lookup_hash", max_bytes=TITLE_LOOKUP_BYTES)
    if len(raw) != TITLE_LOOKUP_BYTES:
        raise HTTPException(status_code=400, detail="title_lookup_hash has invalid length")
    return raw


def _raise_title_unique_conflict(conn: Any, exc: UniqueViolation) -> None:
    conn.rollback()
    if getattr(getattr(exc, "diag", None), "constraint_name", None) == TITLE_LOOKUP_INDEX_NAME:
        raise HTTPException(status_code=409, detail={
            "code": "saved_item_title_conflict",
            "message": "A saved item already uses this title.",
        }) from exc
    raise exc


def _b64url_decode(text: str, *, name: str, max_bytes: int) -> bytes:
    if not isinstance(text, str) or not text:
        raise HTTPException(
            status_code=400, detail=f"{name} is required",
        )
    try:
        raw = base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(
            status_code=400,
            detail=f"{name} is not valid base64url",
        ) from exc
    if len(raw) > max_bytes:
        raise HTTPException(
            status_code=413,
            detail=f"{name} exceeds size limit",
        )
    return raw


def _b64url_decode_opt(text: Optional[str], *, name: str,
                       max_bytes: int = MAX_CIPHERTEXT_BYTES) -> Optional[bytes]:
    if text is None:
        return None
    return _b64url_decode(text, name=name, max_bytes=max_bytes)


def _reject_plaintext_leak(payload_model: BaseModel,
                           forbidden_fields: tuple[str, ...]) -> None:
    """Refuse the request if any legacy plaintext field is set on a
    ciphertext-first write. The client is expected to send only the
    ``*_ciphertext`` variant."""
    data = payload_model.model_dump(exclude_none=True)
    for f in forbidden_fields:
        if f in data:
            raise HTTPException(
                status_code=400,
                detail=(
                    f"{f} must not be sent on the ciphertext-first "
                    "write path; supply the *_ciphertext field only"
                ),
            )


class VaultItemUpsertRequest(BaseModel):
    # Omitted intent is safe create semantics for older no-ID writers.
    # Updating an existing ID requires a current client explicitly marking it.
    mutation_intent: Literal["create", "edit"] = "create"
    item_id: Optional[int] = Field(
        default=None,
        gt=0,
        description=(
            "Present plus explicit edit intent -> update. Absent -> create with only "
            "ciphertext columns populated."
        ),
    )
    item_type_ciphertext: str = Field(..., min_length=1)
    service_ciphertext: str = Field(..., min_length=1)
    payload_ciphertext: str = Field(..., min_length=1)
    title_lookup_hash: Optional[str] = None
    expected_title_revision: Optional[int] = Field(default=None, ge=0)
    # Guardrail: refuse if the caller accidentally sends plaintext.
    item_type: Optional[str] = None
    service: Optional[str] = None
    encrypted_data: Optional[str] = None


class VaultItemUpsertResponse(BaseModel):
    item_id: int
    created: bool


class VaultItemCiphertextResponse(BaseModel):
    item_id: int
    item_type_ciphertext: str
    service_ciphertext: str
    payload_ciphertext: str
    created_at: str
    title_indexed: bool = False
    title_revision: int = 0


class VaultItemTitleIndexRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    title_lookup_hash: str = Field(..., min_length=1)
    expected_title_revision: int = Field(..., ge=0)
    expected_service_ciphertext: str = Field(..., min_length=1)


class GeneratedDraftCiphertextFinalizeRequest(BaseModel):
    """Link an already-written opaque vault item to its transient draft.

    The endpoint never receives the credential values.  It only consumes the
    server-side draft after proving that the authenticated vault owns a fully
    ciphertext-backed item.
    """

    item_id: int = Field(..., gt=0)
    draft_id: str = Field(..., min_length=1, max_length=128)

    @field_validator("draft_id")
    @classmethod
    def validate_draft_id(cls, value: str) -> str:
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:-]{0,127}", value):
            raise ValueError("draft_id has invalid format")
        return value


@router.post(
    "/vault/ciphertext/vault-items",
    response_model=VaultItemUpsertResponse,
)
def vault_item_upsert_ciphertext(
    payload: VaultItemUpsertRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> VaultItemUpsertResponse:
    require_content_write(principal)
    _reject_plaintext_leak(
        payload, ("item_type", "service", "encrypted_data"),
    )
    explicit_intent = "mutation_intent" in payload.model_fields_set
    if payload.item_id is not None and payload.mutation_intent != "edit" and (
        explicit_intent or saved_item_mutation_intent_required()
    ):
        raise HTTPException(status_code=409, detail={
            "code": "update_app_required",
            "message": "Update SVaultAI before editing saved items. Your saved data remains available.",
        })
    if payload.item_id is None and payload.mutation_intent != "create":
        raise HTTPException(status_code=400, detail={
            "code": "saved_item_edit_requires_id",
            "message": "An edit must select an existing saved item.",
        })

    item_type_ct = _b64url_decode(
        payload.item_type_ciphertext, name="item_type_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    service_ct = _b64url_decode(
        payload.service_ciphertext, name="service_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    payload_ct = _b64url_decode(
        payload.payload_ciphertext, name="payload_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    title_hash = _title_lookup_bytes(payload.title_lookup_hash)
    if ((payload.item_id is None and payload.expected_title_revision is not None)
            or (title_hash is None and payload.expected_title_revision is not None)
            or (payload.item_id is not None and title_hash is not None
                and payload.expected_title_revision is None)):
        raise HTTPException(status_code=400, detail="invalid_title_revision")
    strict_titles = _saved_item_title_unique_required()
    if strict_titles and title_hash is None:
        raise HTTPException(status_code=409, detail={
            "code": "update_app_required",
            "message": "Update SVaultAI before editing saved items. Your saved data remains available.",
        })

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        if strict_titles:
            # A preexisting unindexed V2 title could equal the new one, and
            # the server cannot derive its HMAC from encrypted labels. The
            # unlocked client indexes all other V2 rows first. An edit may
            # repair its own unindexed/duplicate title in the same mutation.
            cur.execute(
                """SELECT id FROM vault_items
                    WHERE vault_id = %s AND id <> %s
                      AND encrypted_data IS NULL
                      AND item_type_ciphertext IS NOT NULL
                      AND service_ciphertext IS NOT NULL
                      AND payload_ciphertext IS NOT NULL
                      AND title_lookup_hash IS NULL
                    LIMIT 1""",
                (principal["vault_id"], payload.item_id or 0),
            )
            if cur.fetchone():
                conn.rollback()
                raise HTTPException(status_code=409, detail={
                    "code": "saved_item_title_index_required",
                    "message": "Saved items need a private index before editing.",
                })
        if payload.item_id is None:
            cur.execute(
                """INSERT INTO vault_items (
                    vault_id, item_type, service, encrypted_data,
                    item_type_ciphertext, service_ciphertext,
                    payload_ciphertext, title_lookup_hash
                ) VALUES (%s, NULL, NULL, NULL, %s, %s, %s, %s)
                RETURNING id""",
                (principal["vault_id"], item_type_ct, service_ct,
                 payload_ct, title_hash),
            )
            new_id = int(cur.fetchone()["id"])
            conn.commit()
            return VaultItemUpsertResponse(item_id=new_id, created=True)

        if title_hash is not None:
            cur.execute(
                """UPDATE vault_items
                   SET item_type_ciphertext = %s,
                       service_ciphertext = %s,
                       payload_ciphertext = %s,
                       item_type = NULL, service = NULL,
                       encrypted_data = NULL,
                       title_lookup_hash = %s,
                       title_revision = title_revision + 1
                 WHERE id = %s AND vault_id = %s
                   AND encrypted_data IS NULL
                   AND title_revision = %s""",
                (item_type_ct, service_ct, payload_ct, title_hash,
                 payload.item_id, principal["vault_id"],
                 payload.expected_title_revision),
            )
        else:
            # Compatibility mode: an old client may still edit a V2 row.
            # Clear any previously claimed hash so it never describes stale
            # ciphertext; the modern client must reindex before strict writes.
            cur.execute(
                """UPDATE vault_items
                   SET item_type_ciphertext = %s,
                       service_ciphertext = %s,
                       payload_ciphertext = %s,
                       item_type = NULL, service = NULL,
                       encrypted_data = NULL,
                       title_lookup_hash = NULL,
                       title_revision = title_revision + 1
                 WHERE id = %s AND vault_id = %s
                   AND encrypted_data IS NULL""",
                (item_type_ct, service_ct, payload_ct,
                 payload.item_id, principal["vault_id"]),
            )
        if cur.rowcount != 1:
            # A legacy row may have staged V2 ciphertext while retaining its
            # only PIN-encrypted copy. The generic edit path must not clear
            # that copy without verified readback and recent OPAQUE proof.
            cur.execute(
                "SELECT encrypted_data IS NOT NULL AS has_legacy "
                "FROM vault_items WHERE id = %s AND vault_id = %s",
                (payload.item_id, principal["vault_id"]),
            )
            existing = cur.fetchone()
            conn.rollback()
            if existing and existing["has_legacy"]:
                raise HTTPException(
                    status_code=409, detail="legacy_item_migration_required",
                )
            if existing:
                raise HTTPException(status_code=409, detail={
                    "code": "saved_item_revision_stale",
                    "message": "This saved item changed. Refresh and try again.",
                })
            raise HTTPException(status_code=404, detail="item not found")
        conn.commit()
        return VaultItemUpsertResponse(item_id=payload.item_id, created=False)
    except UniqueViolation as exc:
        _raise_title_unique_conflict(conn, exc)
    finally:
        conn.close()


@router.post("/vault/ciphertext/vault-items/{item_id}/title-index", response_model=dict)
def claim_vault_item_title_index(
    item_id: int,
    payload: VaultItemTitleIndexRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Claim a keyed identity for one existing V2 row without changing it.

    The client supplies the exact encrypted service it just decrypted and the
    current revision. A unique index serializes competing claims on different
    rows that represent the same private title.
    """
    require_content_write(principal)
    if item_id <= 0:
        raise HTTPException(status_code=400, detail="invalid_item_id")
    title_hash = _title_lookup_bytes(payload.title_lookup_hash)
    service_ct = _b64url_decode(
        payload.expected_service_ciphertext,
        name="expected_service_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """SELECT service_ciphertext, item_type_ciphertext,
                      payload_ciphertext, title_lookup_hash,
                      title_revision, encrypted_data
                 FROM vault_items WHERE id = %s AND vault_id = %s
                 FOR UPDATE""",
            (item_id, principal["vault_id"]),
        )
        row = cur.fetchone()
        if row is None:
            conn.rollback()
            raise HTTPException(status_code=404, detail="item not found")
        if row["encrypted_data"] is not None:
            conn.rollback()
            raise HTTPException(status_code=409, detail="legacy_item_migration_required")
        if (row["item_type_ciphertext"] is None or
                row["payload_ciphertext"] is None or
                row["service_ciphertext"] is None or
                bytes(row["service_ciphertext"]) != service_ct):
            conn.rollback()
            raise HTTPException(status_code=409, detail="saved_item_revision_stale")
        current_revision = int(row["title_revision"])
        existing_hash = row["title_lookup_hash"]
        if existing_hash is not None:
            if bytes(existing_hash) != title_hash:
                conn.rollback()
                raise HTTPException(status_code=409, detail="saved_item_title_index_changed")
            conn.commit()
            return {"item_id": item_id, "indexed": True,
                    "title_revision": current_revision}
        if current_revision != payload.expected_title_revision:
            conn.rollback()
            raise HTTPException(status_code=409, detail="saved_item_revision_stale")
        cur.execute(
            """UPDATE vault_items
                  SET title_lookup_hash = %s,
                      title_revision = title_revision + 1
                WHERE id = %s AND vault_id = %s
                  AND title_lookup_hash IS NULL
                  AND encrypted_data IS NULL
                  AND title_revision = %s""",
            (title_hash, item_id, principal["vault_id"], current_revision),
        )
        if cur.rowcount != 1:
            conn.rollback()
            raise HTTPException(status_code=409, detail="saved_item_revision_stale")
        conn.commit()
        return {"item_id": item_id, "indexed": True,
                "title_revision": current_revision + 1}
    except UniqueViolation as exc:
        _raise_title_unique_conflict(conn, exc)
    finally:
        conn.close()


@router.post(
    "/vault/ciphertext/vault-items/generated-drafts/finalize",
    response_model=dict,
)
def finalize_generated_draft_ciphertext(
    payload: GeneratedDraftCiphertextFinalizeRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Consume a login draft only after its opaque item is durable.

    This keeps chat-created logins on the same client-encrypted storage path
    used by the Logins dashboard and makes retries idempotent.
    """

    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            SELECT 1
              FROM vault_items
             WHERE id = %s
               AND vault_id = %s
               AND item_type_ciphertext IS NOT NULL
               AND service_ciphertext IS NOT NULL
               AND payload_ciphertext IS NOT NULL
            """,
            (payload.item_id, principal["vault_id"]),
        )
        if cur.fetchone() is None:
            raise HTTPException(
                status_code=409,
                detail="opaque vault item must exist before draft finalize",
            )
    finally:
        conn.close()

    current = get_draft(
        vault_id=str(principal["vault_id"]),
        draft_id=payload.draft_id,
    )
    if current is None:
        return {
            "status": "already_finalized",
            "item_id": payload.item_id,
            "draft_id": payload.draft_id,
        }
    consumed = consume_draft(
        vault_id=str(principal["vault_id"]),
        draft_id=payload.draft_id,
    )
    return {
        "status": "finalized" if consumed is not None else "already_finalized",
        "item_id": payload.item_id,
        "draft_id": payload.draft_id,
    }


@router.get(
    "/vault/ciphertext/vault-items",
    response_model=list[VaultItemCiphertextResponse],
)
def list_vault_item_ciphertexts(
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> list[VaultItemCiphertextResponse]:
    """Return only opaque, vault-scoped rows for client-side MVK hydration."""
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT id, item_type_ciphertext, service_ciphertext,
                   payload_ciphertext, created_at,
                   title_lookup_hash IS NOT NULL AS title_indexed,
                   title_revision
              FROM vault_items
             WHERE vault_id = %s
               AND encrypted_data IS NULL
               AND item_type_ciphertext IS NOT NULL
               AND service_ciphertext IS NOT NULL
               AND payload_ciphertext IS NOT NULL
             ORDER BY created_at DESC, id DESC
            """,
            (principal["vault_id"],),
        )
        return [
            VaultItemCiphertextResponse(
                item_id=int(row["id"]),
                item_type_ciphertext=base64.urlsafe_b64encode(
                    bytes(row["item_type_ciphertext"]),
                ).decode().rstrip("="),
                service_ciphertext=base64.urlsafe_b64encode(
                    bytes(row["service_ciphertext"]),
                ).decode().rstrip("="),
                payload_ciphertext=base64.urlsafe_b64encode(
                    bytes(row["payload_ciphertext"]),
                ).decode().rstrip("="),
                created_at=row["created_at"].isoformat(),
                title_indexed=bool(row["title_indexed"]),
                title_revision=int(row["title_revision"]),
            )
            for row in (cur.fetchall() or [])
        ]
    finally:
        conn.close()


@router.delete("/vault/ciphertext/vault-items/{item_id}", response_model=dict)
def delete_vault_item_ciphertext(
    item_id: int,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Delete one opaque vault item owned by the active vault."""
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT encrypted_data IS NOT NULL FROM vault_items "
            "WHERE id = %s AND vault_id = %s FOR UPDATE",
            (item_id, principal["vault_id"]),
        )
        row = cur.fetchone()
        if row is None:
            conn.rollback()
            raise HTTPException(status_code=404, detail="item not found")
        if row[0]:
            # Staged MVK ciphertext is not yet the active copy. Only the
            # proof-gated migration path may retire its legacy counterpart.
            conn.rollback()
            raise HTTPException(status_code=409, detail="legacy_item_migration_required")
        cur.execute(
            "DELETE FROM vault_items WHERE id = %s AND vault_id = %s "
            "AND encrypted_data IS NULL",
            (item_id, principal["vault_id"]),
        )
        if cur.rowcount != 1:
            conn.rollback()
            raise HTTPException(status_code=404, detail="item not found")
        conn.commit()
        return {"status": "deleted", "item_id": item_id}
    finally:
        conn.close()


class UploadedFileMetadataRequest(BaseModel):
    file_id: str = Field(..., min_length=1, max_length=128)
    file_name_ciphertext: Optional[str] = None
    saved_name_ciphertext: Optional[str] = None
    content_type_ciphertext: Optional[str] = None
    detected_type_ciphertext: Optional[str] = None
    detected_service_ciphertext: Optional[str] = None
    asset_type_ciphertext: Optional[str] = None
    # Legacy plaintext guardrail.
    file_name: Optional[str] = None
    saved_name: Optional[str] = None
    content_type: Optional[str] = None
    detected_type: Optional[str] = None
    detected_service: Optional[str] = None
    asset_type: Optional[str] = None


class UploadedFileMetadataResponse(BaseModel):
    file_id: str
    updated_columns: list[str]


@router.post(
    "/vault/ciphertext/uploaded-files",
    response_model=UploadedFileMetadataResponse,
)
def uploaded_file_metadata_ciphertext(
    payload: UploadedFileMetadataRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> UploadedFileMetadataResponse:
    require_content_write(principal)
    _reject_plaintext_leak(payload, (
        "file_name", "saved_name", "content_type",
        "detected_type", "detected_service", "asset_type",
    ))

    ct_pairs: list[tuple[str, str, Optional[bytes]]] = []
    for legacy_col, ct_col, val in [
        ("file_name", "file_name_ciphertext", payload.file_name_ciphertext),
        ("saved_name", "saved_name_ciphertext", payload.saved_name_ciphertext),
        ("content_type", "content_type_ciphertext",
         payload.content_type_ciphertext),
        ("detected_type", "detected_type_ciphertext",
         payload.detected_type_ciphertext),
        ("detected_service", "detected_service_ciphertext",
         payload.detected_service_ciphertext),
        ("asset_type", "asset_type_ciphertext",
         payload.asset_type_ciphertext),
    ]:
        ct_pairs.append((legacy_col, ct_col,
                         _b64url_decode_opt(val, name=ct_col)))

    updates_ct = [(c, ct, v) for (c, ct, v) in ct_pairs if v is not None]
    if not updates_ct:
        return UploadedFileMetadataResponse(
            file_id=payload.file_id, updated_columns=[],
        )

    saved_name_updated = any(legacy == "saved_name" for legacy, _, _ in updates_ct)
    set_clauses = [f"{ct} = %s" for _, ct, _ in updates_ct]
    set_clauses.extend(f"{legacy} = NULL" for legacy, _, _ in updates_ct)
    if saved_name_updated:
        set_clauses.append("needs_naming = FALSE")
    params: list[Any] = [v for _, _, v in updates_ct]
    params.extend([payload.file_id, principal["vault_id"]])

    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "SELECT pg_advisory_xact_lock(hashtext(%s), hashtext(%s))",
            (principal["vault_id"], payload.file_id),
        )
        from routes.file_v2_routes import (
            invalidate_unverified_legacy_stage_for_file_mutation,
        )
        invalidate_unverified_legacy_stage_for_file_mutation(
            cur, principal["vault_id"], payload.file_id,
        )
        cur.execute(
            f"""
            UPDATE uploaded_files
               SET {", ".join(set_clauses)}
             WHERE id = %s
               AND vault_id = %s
            """,
            params,
        )
        if cur.rowcount != 1:
            conn.rollback()
            raise HTTPException(status_code=404, detail="file not found")
        conn.commit()
        if saved_name_updated:
            try:
                from vault_tool_result_cache import invalidate_for_event
                invalidate_for_event(
                    vault_id=principal["vault_id"], event="file_renamed",
                )
            except Exception:
                pass
    finally:
        conn.close()

    return UploadedFileMetadataResponse(
        file_id=payload.file_id,
        updated_columns=[ct for _, ct, _ in updates_ct],
    )


class NotificationCiphertextRequest(BaseModel):
    kind: str = Field(..., min_length=1, max_length=64)
    title_ciphertext: str = Field(..., min_length=1)
    body_ciphertext: str = Field(..., min_length=1)
    metadata_ciphertext: Optional[str] = None
    # Legacy plaintext guardrail.
    title: Optional[str] = None
    body: Optional[str] = None
    metadata: Optional[str] = None


class NotificationCiphertextResponse(BaseModel):
    notification_id: int


@router.post(
    "/vault/ciphertext/notifications",
    response_model=NotificationCiphertextResponse,
)
def notification_ciphertext_create(
    payload: NotificationCiphertextRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> NotificationCiphertextResponse:
    require_content_write(principal)
    _reject_plaintext_leak(payload, ("title", "body", "metadata"))

    title_ct = _b64url_decode(
        payload.title_ciphertext, name="title_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    body_ct = _b64url_decode(
        payload.body_ciphertext, name="body_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    metadata_ct = _b64url_decode_opt(
        payload.metadata_ciphertext, name="metadata_ciphertext",
    )

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            INSERT INTO notifications (
                vault_id, kind, title, body,
                title_ciphertext, body_ciphertext, metadata_ciphertext
            )
            VALUES (%s, %s, NULL, NULL, %s, %s, %s)
            RETURNING id
            """,
            (
                principal["vault_id"], payload.kind,
                title_ct, body_ct, metadata_ct,
            ),
        )
        new_id = int(cur.fetchone()["id"])
        conn.commit()
    finally:
        conn.close()

    return NotificationCiphertextResponse(notification_id=new_id)


class AiMemoryCiphertextRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    memory_id: str = Field(..., min_length=1, max_length=128)
    memory_type: str = Field(..., min_length=1, max_length=64)
    memory_lookup_hash: str = Field(
        ..., min_length=1,
        description="base64url of vault-scoped HMAC-SHA-256 of the "
                    "memory key (32 bytes).",
    )
    payload_ciphertext: str = Field(..., min_length=1)
    replace_existing: bool = False
    # Decimal text avoids precision loss in browser JSON numbers. An active
    # client obtains this around its complete, paginated private inventory.
    expected_memory_generation: Optional[str] = Field(
        default=None, pattern=r"^(0|[1-9][0-9]{0,18})$",
    )
    # Legacy plaintext guardrail.
    memory_key: Optional[str] = None
    memory_value: Optional[str] = None
    memory_normalized_key: Optional[str] = None

    @field_validator("memory_type")
    @classmethod
    def validate_memory_type(cls, value: str) -> str:
        if value not in ALLOWED_MEMORY_TYPES:
            raise ValueError("unsupported memory_type")
        return value


class AiMemoryCiphertextResponse(BaseModel):
    memory_id: str
    superseded_id: Optional[int] = None
    duplicate: bool = False


class AiMemoryCiphertextReadResponse(BaseModel):
    memory_id: str
    memory_type: str
    payload_ciphertext: str
    memory_lookup_hash: str


def _verify_memory_inventory_generation(
    cur, vault_id: str, expected: Optional[str], *, own_advances: int,
    signed_memory: bool,
) -> None:
    """Fence a V2 write after its row trigger, before transaction commit.

    Both the V2 write and every older Memory/copy writer lock the vault's
    generation row through the database trigger. Checking after the mutation
    keeps the lock order consistent with older writers and makes a stale
    inventory a rolled-back 409 rather than a persisted duplicate title.
    """
    active_copies = (
        os.getenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "false")
        .strip().lower() == "true"
    )
    cur.execute(
        "SELECT memory_inventory_generation, "
        "COALESCE((to_jsonb(vaults)->>'memory_mixed_title_fence_enabled')::boolean, "
        "FALSE) AS memory_mixed_title_fence_enabled "
        "FROM vaults "
        "WHERE vault_id=%s FOR UPDATE",
        (vault_id,),
    )
    row = cur.fetchone()
    if row is None:
        raise HTTPException(status_code=404, detail="vault_not_found")
    if expected is not None:
        if int(row["memory_inventory_generation"]) != int(expected) + own_advances:
            raise HTTPException(status_code=409, detail="memory_inventory_changed")
        return
    if not ((active_copies and signed_memory) or
            row["memory_mixed_title_fence_enabled"]):
        return
    # A previously signed native-only client can still write a native-only
    # vault. If an older row now exists, it cannot safely check that title.
    cur.execute(
        """SELECT 1 FROM vault_ai_memory WHERE vault_id=%s
             AND superseded_at IS NULL
             AND (CASE WHEN OCTET_LENGTH(payload_ciphertext) >= 29
                    THEN GET_BYTE(payload_ciphertext,0) <> 1
                    ELSE TRUE END
               OR memory_record_id IS NULL
               OR memory_lookup_hash IS NULL)
             LIMIT 1""",
        (vault_id,),
    )
    if cur.fetchone() is not None:
        raise HTTPException(
            status_code=409, detail="memory_inventory_generation_required",
        )


@router.post(
    "/vault/ciphertext/vault-ai-memory",
    response_model=AiMemoryCiphertextResponse,
)
def ai_memory_ciphertext_upsert(
    payload: AiMemoryCiphertextRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> AiMemoryCiphertextResponse:
    require_content_write(principal)
    qa = os.getenv("QA_CHAT_PRIVACY_DIAGNOSTICS", "").lower() == "true"
    if qa:
        print("BACKEND_MEMORY_V2_WRITE_REQUEST_OBSERVED=true", flush=True)
        print("BACKEND_MEMORY_V2_WRITE_HANDLER_ENTERED=true", flush=True)
    try:
        if not _memory_v2_route_enabled(principal, write=True):
            if qa:
                print("BACKEND_MEMORY_V2_WRITE_RESPONSE_STATUS=404", flush=True)
                print("BACKEND_MEMORY_V2_WRITE_SAFE_ERROR_CATEGORY=feature_disabled", flush=True)
            raise HTTPException(status_code=404, detail="memory_v2_path_disabled")
        _reject_plaintext_leak(payload, (
            "memory_key", "memory_value", "memory_normalized_key",
        ))
        if qa:
            print("BACKEND_MEMORY_V2_WRITE_VALIDATION_PASSED=true", flush=True)
        lookup_hash = _b64url_decode(
            payload.memory_lookup_hash, name="memory_lookup_hash", max_bytes=64,
        )
        if len(lookup_hash) != 32:
            raise HTTPException(status_code=400, detail="memory_lookup_hash must be 32 bytes")
        payload_ct = _b64url_decode(
            payload.payload_ciphertext, name="payload_ciphertext", max_bytes=MAX_CIPHERTEXT_BYTES,
        )
        if qa:
            print("BACKEND_MEMORY_V2_WRITE_DB_OPERATION_ENTERED=true", flush=True)
        conn = get_db()
        try:
            cur = conn.cursor(cursor_factory=RealDictCursor)
            cur.execute(
                """SELECT id, memory_record_id FROM vault_ai_memory
                   WHERE vault_id = %s AND memory_lookup_hash = %s
                     AND superseded_at IS NULL LIMIT 1""",
                (principal["vault_id"], lookup_hash),
            )
            prev = cur.fetchone()
            superseded_id: Optional[int] = None
            if prev is not None and str(prev["memory_record_id"]) != payload.memory_id:
                raise HTTPException(status_code=409, detail="memory_title_conflict")
            if (
                prev is not None
                and str(prev["memory_record_id"]) == payload.memory_id
                and not payload.replace_existing
            ):
                # The vault-scoped keyed record id represents the same
                # normalized fact and value. Do not rewrite its ciphertext or
                # pretend that an identical retry created another memory.
                _verify_memory_inventory_generation(
                    cur, principal["vault_id"],
                    payload.expected_memory_generation,
                    own_advances=0,
                    signed_memory=bool(
                        principal.get("pin_free_read_offers", 0)
                        & PIN_FREE_MEMORY_OFFER
                    ),
                )
                return AiMemoryCiphertextResponse(
                    memory_id=str(prev["id"]),
                    superseded_id=int(prev["id"]),
                    duplicate=True,
                )
            # A title hash is a uniqueness check, never permission to replace
            # another record. Only an explicit edit may update its selected
            # stable client memory_record_id.
            if payload.replace_existing:
                cur.execute(
                    """UPDATE vault_ai_memory
                       SET memory_type = %s,
                           memory_key = NULL,
                           memory_value = NULL,
                           payload_ciphertext = %s,
                           memory_lookup_hash = %s,
                           superseded_at = NULL,
                           superseded_by_id = NULL
                       WHERE vault_id = %s AND memory_record_id = %s
                         AND superseded_at IS NULL
                       RETURNING id""",
                    (
                        payload.memory_type,
                        payload_ct,
                        lookup_hash,
                        principal["vault_id"],
                        payload.memory_id,
                    ),
                )
                updated = cur.fetchone()
                if updated is None:
                    raise HTTPException(status_code=404, detail="memory_not_found")
                new_id = int(updated["id"])
            else:
                cur.execute(
                    """INSERT INTO vault_ai_memory (
                    vault_id, memory_record_id, memory_type, memory_key,
                    memory_value, payload_ciphertext, memory_lookup_hash
                ) VALUES (%s, %s, %s, NULL, NULL, %s, %s)
                ON CONFLICT DO NOTHING
                RETURNING id""",
                    (
                        principal["vault_id"],
                        payload.memory_id,
                        payload.memory_type,
                        payload_ct,
                        lookup_hash,
                    ),
                )
                inserted = cur.fetchone()
                if inserted is None:
                    # Another create may have won after the initial SELECT.
                    # Preserve it. A same-ID retry remains idempotent.
                    cur.execute(
                        """SELECT id, memory_record_id FROM vault_ai_memory
                           WHERE vault_id = %s AND memory_lookup_hash = %s
                             AND superseded_at IS NULL LIMIT 1""",
                        (principal["vault_id"], lookup_hash),
                    )
                    winner = cur.fetchone()
                    if winner is not None and str(winner["memory_record_id"]) == payload.memory_id:
                        _verify_memory_inventory_generation(
                            cur, principal["vault_id"],
                            payload.expected_memory_generation,
                            own_advances=0,
                            signed_memory=bool(
                                principal.get("pin_free_read_offers", 0)
                                & PIN_FREE_MEMORY_OFFER
                            ),
                        )
                        return AiMemoryCiphertextResponse(
                            memory_id=str(winner["id"]),
                            superseded_id=int(winner["id"]),
                            duplicate=True,
                        )
                    raise HTTPException(status_code=409, detail="memory_title_conflict")
                new_id = int(inserted["id"])
            if prev is not None:
                superseded_id = int(prev["id"])
            _verify_memory_inventory_generation(
                cur, principal["vault_id"],
                payload.expected_memory_generation,
                own_advances=1,
                signed_memory=bool(
                    principal.get("pin_free_read_offers", 0)
                    & PIN_FREE_MEMORY_OFFER
                ),
            )
            conn.commit()
        finally:
            conn.close()
        if qa:
            print("BACKEND_MEMORY_V2_WRITE_DB_OPERATION_SUCCEEDED=true", flush=True)
            print("BACKEND_MEMORY_V2_WRITE_RESPONSE_STATUS=200", flush=True)
            print("BACKEND_MEMORY_V2_WRITE_SAFE_ERROR_CATEGORY=none", flush=True)
        return AiMemoryCiphertextResponse(
            memory_id=str(new_id),
            superseded_id=superseded_id,
            duplicate=False,
        )
    except UniqueViolation as exc:
        # Concurrent edits or a stale record ID may hit a uniqueness guard.
        # Closing the uncommitted connection rolls back the attempted edit.
        raise HTTPException(status_code=409, detail="memory_title_conflict") from exc
    except HTTPException as exc:
        if qa:
            print("BACKEND_MEMORY_V2_EXCEPTION_CAUGHT=true", flush=True)
            print("BACKEND_MEMORY_V2_EXCEPTION_TYPE=HTTPException", flush=True)
            print(f"BACKEND_MEMORY_V2_WRITE_RESPONSE_STATUS={exc.status_code}", flush=True)
            print("BACKEND_MEMORY_V2_WRITE_SAFE_ERROR_CATEGORY=request_validation", flush=True)
        raise
    except Exception as exc:
        if qa:
            print("BACKEND_MEMORY_V2_EXCEPTION_CAUGHT=true", flush=True)
            print(f"BACKEND_MEMORY_V2_EXCEPTION_TYPE={type(exc).__name__}", flush=True)
            print("BACKEND_MEMORY_V2_WRITE_RESPONSE_STATUS=500", flush=True)
            print("BACKEND_MEMORY_V2_WRITE_SAFE_ERROR_CATEGORY=database_error", flush=True)
        raise


@router.get(
    "/vault/ciphertext/vault-ai-memory",
    response_model=list[AiMemoryCiphertextReadResponse],
)
def ai_memory_ciphertext_list(
    request: Request,
    http_response: Response,
    memory_lookup_hash: Optional[str] = None,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> list[AiMemoryCiphertextReadResponse]:
    """Return opaque memory envelopes only; never legacy plaintext columns."""
    if not _memory_v2_route_enabled(principal, write=False):
        raise HTTPException(status_code=404, detail="memory_v2_path_disabled")
    lookup_hash = None
    if memory_lookup_hash is not None:
        lookup_hash = _b64url_decode(
            memory_lookup_hash, name="memory_lookup_hash", max_bytes=64,
        )
        if len(lookup_hash) != 32:
            raise HTTPException(status_code=400, detail="memory_lookup_hash must be 32 bytes")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        # When active prepared-copy reads are enabled, the PIN-key source
        # remains authoritative for older writers, but this V2 endpoint must
        # return only native V2 envelopes. The separate source-bound copy
        # endpoint supplies older Memories and reports any missing copies.
        active_copies = (
            os.getenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "false")
            .strip().lower() == "true"
            and os.getenv("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED", "false")
            .strip().lower() == "true"
            and request.headers.get("x-svaultai-memory-active-copy") == "1"
        )
        cur.execute(
            """
            SELECT memory_record_id, memory_type, payload_ciphertext, memory_lookup_hash
              FROM vault_ai_memory
             WHERE vault_id = %s AND superseded_at IS NULL
               AND payload_ciphertext IS NOT NULL
               AND (%s = FALSE OR CASE
                    WHEN OCTET_LENGTH(payload_ciphertext) >= 29
                    THEN GET_BYTE(payload_ciphertext,0) = 1
                    ELSE FALSE END)
               AND (%s IS NULL OR memory_lookup_hash = %s)
             ORDER BY id
            """,
            (principal["vault_id"], active_copies, lookup_hash, lookup_hash),
        )
        rows = cur.fetchall()
    finally:
        conn.close()
    http_response.headers["Cache-Control"] = "no-store"
    return [
        AiMemoryCiphertextReadResponse(
            memory_id=str(row["memory_record_id"]),
            memory_type=str(row["memory_type"]),
            payload_ciphertext=base64.urlsafe_b64encode(
                bytes(row["payload_ciphertext"])
            ).decode().rstrip("="),
            memory_lookup_hash=base64.urlsafe_b64encode(
                # Legacy metadata migration preserves the complete payload,
                # but has no client-computed title lookup hash. Listing those
                # envelopes must still work; a filtered lookup cannot match it.
                bytes(row["memory_lookup_hash"] or b"")
            ).decode().rstrip("="),
        )
        for row in rows
    ]


@router.delete("/vault/ciphertext/vault-ai-memory/{memory_id}", response_model=dict)
def ai_memory_ciphertext_delete(
    memory_id: str,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    if not _memory_v2_route_enabled(principal, write=True):
        raise HTTPException(status_code=404, detail="memory_v2_path_disabled")
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            "DELETE FROM vault_ai_memory WHERE vault_id = %s AND memory_record_id = %s",
            (principal["vault_id"], memory_id),
        )
        conn.commit()
        if cur.rowcount != 1:
            raise HTTPException(status_code=404, detail="memory_not_found")
    finally:
        conn.close()
    return {"status": "deleted", "memory_id": memory_id}


class BeneficiaryLabelCiphertextRequest(BaseModel):
    link_id: int
    passer_label_ciphertext: str = Field(..., min_length=1)
    passer_label: Optional[str] = None


@router.post(
    "/vault/ciphertext/beneficiary-links",
    response_model=dict,
)
def beneficiary_label_ciphertext_update(
    payload: BeneficiaryLabelCiphertextRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    require_content_write(principal)
    _reject_plaintext_leak(payload, ("passer_label",))

    label_ct = _b64url_decode(
        payload.passer_label_ciphertext, name="passer_label_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )

    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            UPDATE beneficiary_links
               SET passer_label_ciphertext = %s,
                   passer_label = NULL
             WHERE id = %s
               AND passer_vault_id = %s
            """,
            (label_ct, payload.link_id, principal["vault_id"]),
        )
        if cur.rowcount != 1:
            conn.rollback()
            raise HTTPException(status_code=404, detail="link not found")
        conn.commit()
    finally:
        conn.close()

    return {"status": "ok", "link_id": payload.link_id}


class SemanticIndexKeyedHashRequest(BaseModel):
    source_kind: str = Field(..., min_length=1, max_length=32)
    uploaded_file_id: Optional[str] = None
    vault_item_id: Optional[int] = None
    embedding: list[float] = Field(...)
    keyed_content_hash: str = Field(
        ..., min_length=1,
        description="base64url of vault-scoped HMAC-SHA-256 (32 bytes).",
    )


@router.post(
    "/vault/ciphertext/semantic-index",
    response_model=dict,
)
def semantic_index_keyed_hash_upsert(
    payload: SemanticIndexKeyedHashRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    require_content_write(principal)
    if (payload.uploaded_file_id is None) == (payload.vault_item_id is None):
        raise HTTPException(
            status_code=400,
            detail="exactly one of uploaded_file_id / vault_item_id required",
        )
    if len(payload.embedding) == 0 or len(payload.embedding) > 4096:
        raise HTTPException(
            status_code=400, detail="embedding length out of range",
        )
    keyed_hash = _b64url_decode(
        payload.keyed_content_hash, name="keyed_content_hash",
        max_bytes=64,
    )
    if len(keyed_hash) != 32:
        raise HTTPException(
            status_code=400, detail="keyed_content_hash must be 32 bytes",
        )

    conn = get_db()
    try:
        cur = conn.cursor()
        if payload.uploaded_file_id is not None:
            cur.execute(
                """
                INSERT INTO semantic_index (
                    vault_id, source_kind, uploaded_file_id,
                    embedding, content_hash, keyed_content_hash
                )
                SELECT %s, %s, id, %s, NULL, %s
                  FROM uploaded_files
                 WHERE id = %s AND vault_id = %s
                ON CONFLICT (vault_id, source_kind, uploaded_file_id)
                    WHERE uploaded_file_id IS NOT NULL
                DO UPDATE SET
                    embedding          = EXCLUDED.embedding,
                    keyed_content_hash = EXCLUDED.keyed_content_hash,
                    updated_at         = NOW()
                """,
                (
                    principal["vault_id"], payload.source_kind,
                    payload.embedding, keyed_hash,
                    payload.uploaded_file_id, principal["vault_id"],
                ),
            )
            if cur.rowcount != 1:
                raise HTTPException(404, detail="uploaded_file_not_found")
        else:
            cur.execute(
                """
                INSERT INTO semantic_index (
                    vault_id, source_kind, vault_item_id,
                    embedding, content_hash, keyed_content_hash
                )
                SELECT %s, %s, id, %s, NULL, %s
                  FROM vault_items
                 WHERE id = %s AND vault_id = %s
                ON CONFLICT (vault_id, source_kind, vault_item_id)
                    WHERE vault_item_id IS NOT NULL
                DO UPDATE SET
                    embedding          = EXCLUDED.embedding,
                    keyed_content_hash = EXCLUDED.keyed_content_hash,
                    updated_at         = NOW()
                """,
                (
                    principal["vault_id"], payload.source_kind,
                    payload.embedding, keyed_hash,
                    payload.vault_item_id, principal["vault_id"],
                ),
            )
            if cur.rowcount != 1:
                raise HTTPException(404, detail="vault_item_not_found")
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

    return {"status": "ok"}


class InheritanceRewrapUpload(BaseModel):
    link_id: int
    wrapped_vault_key: str = Field(..., min_length=1)


@router.post(
    "/vault/ciphertext/inheritance-rewrap",
    response_model=dict,
)
def inheritance_rewrap_upload(
    payload: InheritanceRewrapUpload,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    require_content_write(principal)
    """Passer's client uploads the beneficiary-wrapped MVK envelope
    at pairing time. Server persists the opaque bytes only. Server
    never learns MVK or the passer/beneficiary private keys.
    """
    wrapped = _b64url_decode(
        payload.wrapped_vault_key,
        name="wrapped_vault_key", max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            UPDATE beneficiary_links
               SET wrapped_vault_key = %s
             WHERE id = %s
               AND passer_vault_id = %s
            """,
            (wrapped.hex(), payload.link_id, principal["vault_id"]),
        )
        if cur.rowcount != 1:
            conn.rollback()
            raise HTTPException(status_code=404, detail="link not found")
        conn.commit()
    finally:
        conn.close()
    return {"status": "ok"}


_CRYPTO_NETWORKS = ("solana", "mainnet", "tron")

_CRYPTO_DRAFTS_TABLE = {
    "solana": "crypto_solana_drafts",
    "mainnet": "crypto_mainnet_drafts",
    "tron": "crypto_tron_drafts",
}
_CRYPTO_LOCKS_TABLE = {
    "solana": "crypto_solana_wallet_locks",
    "mainnet": "crypto_mainnet_wallet_locks",
    "tron": "crypto_tron_wallet_locks",
}
_CRYPTO_HISTORY_TABLE = {
    "solana": "crypto_solana_outgoing_history",
    "mainnet": "crypto_mainnet_outgoing_history",
    "tron": "crypto_tron_outgoing_history",
}


class CryptoDraftCiphertextRequest(BaseModel):
    network: str = Field(..., min_length=1, max_length=16)
    draft_id: str = Field(..., min_length=1, max_length=128)
    draft_payload_ciphertext: str = Field(..., min_length=1)
    sender_address_lookup_hash: str = Field(
        ..., min_length=1,
        description="base64url of vault-scoped HMAC(sender_address).",
    )


@router.post(
    "/vault/ciphertext/crypto-drafts",
    response_model=dict,
)
def crypto_draft_ciphertext_persist(
    payload: CryptoDraftCiphertextRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    require_content_write(principal)
    """Called by the ZK client immediately AFTER a draft is created
    via /crypto/{asset}/send/draft. Replaces the persisted
    sender_address / destination_address / value / fee / asset
    plaintext values with a single ciphertext blob, and swaps in the
    keyed lookup hash for wallet-lock lookup. The plaintext values
    remain in RAM ONLY inside the draft-create request; after this
    call they no longer exist on disk. The draft state machine
    (blockhash, expires_at, nonces, single-flight lock) is
    unchanged.

    Preserves send/broadcast semantics — the wallet lock keyed by
    the hash continues to work because the sender_address_lookup_hash
    is a stable function of the vault key + sender_address.
    """
    network = payload.network.lower()
    if network not in _CRYPTO_NETWORKS:
        raise HTTPException(status_code=400, detail="unknown network")

    payload_ct = _b64url_decode(
        payload.draft_payload_ciphertext, name="draft_payload_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )
    lookup_hash = _b64url_decode(
        payload.sender_address_lookup_hash,
        name="sender_address_lookup_hash", max_bytes=64,
    )
    if len(lookup_hash) != 32:
        raise HTTPException(
            status_code=400,
            detail="sender_address_lookup_hash must be 32 bytes",
        )

    drafts_table = _CRYPTO_DRAFTS_TABLE[network]
    locks_table = _CRYPTO_LOCKS_TABLE[network]
    sender_column = (
        "sender_address_lower" if network == "mainnet" else "sender_address"
    )

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)

        cur.execute(
            f"""
            SELECT {sender_column} AS sender_address
              FROM {drafts_table}
             WHERE draft_id = %s
               AND vault_id = %s
            """,
            (payload.draft_id, str(principal["vault_id"])),
        )
        row = cur.fetchone()
        if row is None:
            raise HTTPException(status_code=404, detail="draft not found")
        old_sender = row["sender_address"]

        if network == "mainnet":
            cur.execute(
                f"""
                UPDATE {drafts_table}
                   SET draft_payload_ciphertext = %s,
                       sender_address_lookup_hash = %s
                 WHERE draft_id = %s
                   AND vault_id = %s
                """,
                (
                    payload_ct,
                    lookup_hash,
                    payload.draft_id,
                    str(principal["vault_id"]),
                ),
            )
        else:
            cur.execute(
                f"""
                UPDATE {drafts_table}
                   SET draft_payload_ciphertext = %s
                 WHERE draft_id = %s
                   AND vault_id = %s
                """,
                (payload_ct, payload.draft_id, str(principal["vault_id"])),
            )

        if old_sender:
            cur.execute(
                f"""
                UPDATE {locks_table}
                   SET sender_address_lookup_hash = %s
                 WHERE {sender_column} = %s
                """,
                (lookup_hash, old_sender),
            )

        conn.commit()
    finally:
        conn.close()

    return {"status": "ok", "draft_id": payload.draft_id}


class CryptoHistoryCiphertextRequest(BaseModel):
    network: str = Field(..., min_length=1, max_length=16)
    signature_lookup_hash: str = Field(
        ..., min_length=1,
        description="base64url of vault-scoped HMAC(signature).",
    )
    outcome_payload_ciphertext: str = Field(..., min_length=1)


@router.post(
    "/vault/ciphertext/crypto-history",
    response_model=dict,
)
def crypto_history_ciphertext_write(
    payload: CryptoHistoryCiphertextRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    require_content_write(principal)
    """ZK client calls this after successful broadcast. The server
    persists ONLY the keyed signature hash (for chain-dedup) and the
    ciphertext outcome payload (holds sender/destination/amount/
    signature). No plaintext transactional metadata is retained.

    Idempotent under the (vault_id, signature_lookup_hash) key.
    """
    network = payload.network.lower()
    if network not in _CRYPTO_NETWORKS:
        raise HTTPException(status_code=400, detail="unknown network")

    sig_hash = _b64url_decode(
        payload.signature_lookup_hash,
        name="signature_lookup_hash", max_bytes=64,
    )
    if len(sig_hash) != 32:
        raise HTTPException(
            status_code=400,
            detail="signature_lookup_hash must be 32 bytes",
        )
    outcome_ct = _b64url_decode(
        payload.outcome_payload_ciphertext,
        name="outcome_payload_ciphertext",
        max_bytes=MAX_CIPHERTEXT_BYTES,
    )

    hist_table = _CRYPTO_HISTORY_TABLE[network]

    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            f"""
            UPDATE {hist_table}
               SET signature_lookup_hash    = %s,
                   outcome_payload_ciphertext = %s
             WHERE vault_id = %s
               AND signature_lookup_hash IS NULL
             RETURNING 1
            """,
            (sig_hash, outcome_ct, str(principal["vault_id"])),
        )
        conn.commit()
    finally:
        conn.close()

    return {"status": "ok"}


__all__ = ["router"]
