"""Per-vault metadata migration endpoints (lazy backfill after unlock).

The client drives this loop after successful unlock. Each batch is
transactional: the client submits ciphertext values for a set of
legacy plaintext rows. For memory, the server stages an aggregate
ciphertext but retains all source fields until a separate, owner-verified
cutover. Other metadata columns are cleared after ciphertext write.

Design invariants:

  * Every endpoint requires a trusted device and valid session for the
    caller's vault. No admin path exists.
  * The server never learns which vault key was used to produce the
    ciphertext. Payloads are opaque BYTEA.
  * A generic batch never overwrites an existing encrypted metadata value.
    File metadata with an existing copy is handled only by the dedicated
    owner-device readback/CAS repair path.
  * The server never reveals the plaintext (or lack thereof) of any
    other vault. Every SELECT is filtered by ``vault_id =
    principal["vault_id"]``.

Only ``uploaded_files``, ``vault_items``, ``notifications``, and
``vault_ai_memory`` are wired into the batch loop this turn.
``vault_document_metadata``, ``beneficiary_links``,
``crypto_*_drafts`` and the wallet-lock hash follow the same shape
and can be added by extending ``_TABLES`` without new endpoints.
"""

from __future__ import annotations

import base64
import binascii
import logging
import os
from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException, Request, Response, status
from pydantic import BaseModel, Field
from psycopg2.extras import RealDictCursor

from auth_local import (
    SessionPrincipal,
    PIN_FREE_ITEM_READ_OFFER,
    PIN_FREE_FILE_LIST_OFFER,
    PIN_FREE_FILE_DOWNLOAD_OFFER,
    PIN_FREE_PRIVATE_CHAT_OFFER,
    upgrade_opaque_read_offer_token,
)
from file_v2_client_capability import request_has_file_v2_reader
from device_gate import verify_trusted_device
from routes.auth_zk_routes import (
    _pin_free_legacy_file_download_ready,
    _pin_free_legacy_file_list_ready,
    _signed_private_chat_negotiation,
    _signed_read_offer_negotiation,
    consume_recent_zk_proof_on_cursor,
    pin_free_v2_file_reader_enabled,
    require_recent_zk_proof_on_cursor,
)
from vault_core import get_db


logger = logging.getLogger(__name__)
router = APIRouter()


BATCH_SIZE_DEFAULT = 100
BATCH_SIZE_MAX = 250

MAX_CIPHERTEXT_BYTES = 128 * 1024
MEMORY_PAYLOAD_FORMAT = "json_object_v1"


def _b64url_decode(text: str, *, name: str) -> bytes:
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
    if len(raw) > MAX_CIPHERTEXT_BYTES:
        raise HTTPException(
            status_code=413, detail=f"{name} exceeds byte limit",
        )
    return raw


class _TableSpec:
    """Describes one table's legacy → ciphertext migration shape."""

    def __init__(
        self,
        *,
        table: str,
        id_column: str,
        plaintext_columns: tuple[str, ...],
        ciphertext_columns: tuple[str, ...],
        cursor_column: str,
    ) -> None:
        self.table = table
        self.id_column = id_column
        self.plaintext_columns = plaintext_columns
        self.ciphertext_columns = ciphertext_columns
        self.cursor_column = cursor_column


_TABLES: dict[str, _TableSpec] = {
    "uploaded_files": _TableSpec(
        table="uploaded_files",
        id_column="id",
        plaintext_columns=(
            "file_name", "saved_name", "content_type",
            "detected_type", "detected_service", "asset_type",
        ),
        ciphertext_columns=(
            "file_name_ciphertext", "saved_name_ciphertext",
            "content_type_ciphertext", "detected_type_ciphertext",
            "detected_service_ciphertext", "asset_type_ciphertext",
        ),
        cursor_column="uploaded_files_done_upto",
    ),
    "vault_items": _TableSpec(
        table="vault_items",
        id_column="id",
        plaintext_columns=("item_type", "service"),
        ciphertext_columns=("item_type_ciphertext", "service_ciphertext"),
        cursor_column="vault_items_done_upto",
    ),
    "notifications": _TableSpec(
        table="notifications",
        id_column="id",
        plaintext_columns=("title", "body", "metadata"),
        ciphertext_columns=(
            "title_ciphertext", "body_ciphertext", "metadata_ciphertext",
        ),
        cursor_column="notifications_done_upto",
    ),
    "vault_ai_memory": _TableSpec(
        table="vault_ai_memory",
        id_column="id",
        plaintext_columns=(
            "memory_key", "memory_value", "memory_normalized_key",
        ),
        ciphertext_columns=("payload_ciphertext",),
        cursor_column="vault_ai_memory_done_upto",
    ),
}


def _generic_uploaded_file_eligibility() -> str:
    """Allow the old batch writer only for untouched, complete file labels.

    The generic client cannot prove that pre-existing ciphertext opens to
    the plaintext it is about to clear. The dedicated file repair endpoint
    performs that owner-device readback and checks the old bytes under CAS.
    Use this predicate for both batch selection and the final UPDATE so a
    concurrent file/V2 change cannot bypass the boundary.
    """
    ciphertext_empty = " AND ".join(
        f"{column} IS NULL"
        for column in _TABLES["uploaded_files"].ciphertext_columns
    )
    return (
        "AND upload_status = 'complete' "
        f"AND {ciphertext_empty} "
        "AND NOT EXISTS ("
        "SELECT 1 FROM file_v2_records r "
        "WHERE r.file_id = uploaded_files.id "
        "AND r.vault_id = uploaded_files.vault_id::text)"
    )


def _ensure_state_row(cur, vault_id: str) -> None:
    cur.execute(
        """
        INSERT INTO vault_metadata_migration_state (vault_id)
        VALUES (%s)
        ON CONFLICT (vault_id) DO NOTHING
        """,
        (vault_id,),
    )


class NextBatchResponse(BaseModel):
    table: str
    rows: list[dict[str, Any]]
    remaining_estimate: int
    completed_tables: list[str]


class NextBatchRequest(BaseModel):
    zk_proof_token: str = Field(..., min_length=1, max_length=128)


class ApplyBatchRow(BaseModel):
    row_id: Any = Field(..., description="Primary-key value (int or text).")
    # PostgreSQL's row version from next-batch. Older clients omit it; their
    # destructive metadata writes are skipped until they upgrade.
    row_version: Optional[str] = Field(None, min_length=1, max_length=32)
    ciphertext: dict[str, str] = Field(
        ..., description="Per-column base64url ciphertext values.",
    )


class ApplyBatchRequest(BaseModel):
    table: str = Field(..., min_length=1, max_length=64)
    rows: list[ApplyBatchRow]
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    memory_payload_format: Optional[str] = Field(None, max_length=32)


class ApplyBatchResponse(BaseModel):
    applied: int
    skipped: int


class MigrationStatusResponse(BaseModel):
    completed_tables: list[str]
    pending_tables: list[str]
    completed_at: Optional[str]


class MemoryReadbackResponse(BaseModel):
    row_id: int
    payload_ciphertext: str


class FileRepairRow(BaseModel):
    row_id: str = Field(..., min_length=1, max_length=256)
    row_version: str = Field(..., min_length=1, max_length=32)
    ciphertext: dict[str, str]
    existing_ciphertext: dict[str, str]


class FileRepairApplyRequest(BaseModel):
    zk_proof_token: str = Field(..., min_length=1, max_length=128)
    rows: list[FileRepairRow]


def _file_repair_columns() -> tuple[tuple[str, str], ...]:
    spec = _TABLES["uploaded_files"]
    return tuple(zip(spec.plaintext_columns, spec.ciphertext_columns))


@router.post("/vault/metadata-migration/files/repair-next")
def file_repair_next(
    payload: NextBatchRequest,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
    limit: int = BATCH_SIZE_DEFAULT,
) -> dict[str, Any]:
    """Revisit file labels created after the old one-time completion marker.

    This exposes only this vault's own legacy labels to a trusted device with
    a fresh OPAQUE proof. No file content is selected.
    """
    if limit < 1 or limit > BATCH_SIZE_MAX:
        raise HTTPException(status_code=400, detail="invalid_repair_limit")
    pairs = _file_repair_columns()
    columns = ["u.id", "u.xmin::text AS row_version"]
    columns.extend(col for pair in pairs for col in pair)
    plaintext_filter = " OR ".join(f"u.{plain} IS NOT NULL" for plain, _ in pairs)
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        require_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        cur.execute(
            f"""SELECT {', '.join(columns)} FROM uploaded_files u
                 WHERE u.vault_id = %s::uuid AND u.upload_status = 'complete'
                   AND ({plaintext_filter})
                   AND NOT EXISTS (
                       SELECT 1 FROM file_v2_records r
                        WHERE r.file_id = u.id AND r.vault_id = u.vault_id::text
                          AND r.verification_state = 'client_verified'
                          AND r.lifecycle_state IN
                              ('legacy_migration_retired', 'client_v2_ready')
                   )
                 ORDER BY u.created_at, u.id LIMIT %s""",
            (principal["vault_id"], limit),
        )
        rows = cur.fetchall() or []
        response.headers["Cache-Control"] = "no-store"
        return {
            "rows": [{
                "row_id": row["id"],
                "row_version": row["row_version"],
                "plaintext": {
                    plain: row[plain] for plain, _ in pairs
                    if row[plain] is not None
                },
                "existing_ciphertext": {
                    cipher: base64.urlsafe_b64encode(bytes(row[cipher]))
                    .decode().rstrip("=")
                    for plain, cipher in pairs
                    if row[plain] is not None and row[cipher] is not None
                },
            } for row in rows],
        }
    finally:
        conn.close()


@router.post(
    "/vault/metadata-migration/files/repair-apply",
    response_model=ApplyBatchResponse,
)
def file_repair_apply(
    payload: FileRepairApplyRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ApplyBatchResponse:
    """CAS encrypted labels into complete files without overwriting changes."""
    if len(payload.rows) > BATCH_SIZE_MAX:
        raise HTTPException(status_code=413, detail="repair_batch_too_large")
    pairs = _file_repair_columns()
    permitted = {cipher for _, cipher in pairs}
    prepared = []
    for row in payload.rows:
        if set(row.ciphertext) & set(row.existing_ciphertext):
            raise HTTPException(status_code=400, detail="duplicate_repair_column")
        if (set(row.ciphertext) | set(row.existing_ciphertext)) - permitted:
            raise HTTPException(status_code=400, detail="unknown_repair_column")
        if not row.ciphertext and not row.existing_ciphertext:
            raise HTTPException(status_code=400, detail="empty_repair_row")
        decoded_new = {}
        decoded_existing = {}
        for source, target in (
            (row.ciphertext, decoded_new),
            (row.existing_ciphertext, decoded_existing),
        ):
            for column, encoded in source.items():
                envelope = _b64url_decode(encoded, name=column)
                if len(envelope) < 29 or envelope[0] != 1:
                    raise HTTPException(status_code=400,
                                        detail="invalid_ciphertext_envelope")
                target[column] = envelope
        prepared.append((row, decoded_new, decoded_existing))

    applied = skipped = 0
    conn = get_db()
    try:
        cur = conn.cursor()
        consume_recent_zk_proof_on_cursor(payload.zk_proof_token, principal, cur)
        for row, new, existing in sorted(prepared, key=lambda item: item[0].row_id):
            # xmin is a row-version CAS: any write between read and apply
            # changes it. Also require the exact old ciphertext bytes and
            # the same source field shape before clearing any plaintext.
            set_parts = [f"{cipher} = %s" for cipher in new]
            set_parts.extend(f"{plain} = NULL" for plain, _ in pairs)
            where_parts = ["u.id = %s", "u.vault_id = %s::uuid",
                           "u.upload_status = 'complete'", "u.xmin::text = %s",
                           "NOT EXISTS (SELECT 1 FROM file_v2_records r "
                           "WHERE r.file_id = u.id AND "
                           "r.vault_id = u.vault_id::text AND "
                           "r.verification_state = 'client_verified' AND "
                           "r.lifecycle_state IN "
                           "('legacy_migration_retired', 'client_v2_ready'))"]
            params: list[Any] = [*new.values(), row.row_id,
                                 principal["vault_id"], row.row_version]
            for plain, cipher in pairs:
                if cipher in new:
                    where_parts.extend((f"{plain} IS NOT NULL",
                                        f"{cipher} IS NULL"))
                elif cipher in existing:
                    where_parts.extend((f"{plain} IS NOT NULL",
                                        f"{cipher} = %s"))
                    params.append(existing[cipher])
                else:
                    where_parts.append(f"{plain} IS NULL")
            cur.execute(
                "SELECT pg_advisory_xact_lock(hashtext(%s), hashtext(%s))",
                (principal["vault_id"], row.row_id),
            )
            cur.execute(
                f"UPDATE uploaded_files AS u SET {', '.join(set_parts)} "
                f"WHERE {' AND '.join(where_parts)}",
                params,
            )
            if cur.rowcount == 1:
                # An unfinished V2 sidecar remains intact. Its source
                # snapshot changes with these labels, so it cannot retire
                # the legacy bytes without a fresh owner-device readback.
                applied += 1
            else:
                skipped += 1
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
    return ApplyBatchResponse(applied=applied, skipped=skipped)


class FileOfferRefreshRequest(BaseModel):
    zk_proof_token: str = Field(min_length=1, max_length=256)


@router.post("/vault/metadata-migration/files/refresh-offers")
def refresh_file_offers_after_repair(
    payload: FileOfferRefreshRequest,
    request: Request,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict[str, Any]:
    """Reissue this session's signed file offers after owner-side repair.

    The token ID and database session remain unchanged. Only the exact
    authenticated bearer receives the upgraded token, after a fresh OPAQUE
    action proof and the same complete-inventory checks used at login.
    """
    auth_parts = request.headers.get("authorization", "").split(" ", 1)
    if len(auth_parts) != 2 or auth_parts[0].lower() != "bearer" or not auth_parts[1]:
        raise HTTPException(status_code=401, detail="invalid_session")
    bearer = auth_parts[1]
    current_bits = principal.get("pin_free_read_offers", 0)
    if not (current_bits & PIN_FREE_ITEM_READ_OFFER):
        raise HTTPException(status_code=409,
                            detail="signed_item_read_offer_required")
    if not _signed_read_offer_negotiation(request):
        raise HTTPException(status_code=409,
                            detail="signed_read_offers_required")
    private_chat_requested = _signed_private_chat_negotiation(
        request, signed_reads=True,
    )
    ready_v2_reader = (
        principal.get("file_v2_reader_capable") is True
        and request_has_file_v2_reader(request)
        and pin_free_v2_file_reader_enabled()
    )
    conn = get_db()
    try:
        cur = conn.cursor()
        require_recent_zk_proof_on_cursor(
            payload.zk_proof_token, principal, cur,
        )
        file_list_ready = _pin_free_legacy_file_list_ready(
            conn, principal["vault_id"], allow_ready_v2=ready_v2_reader,
        )
        file_download_ready = file_list_ready and \
            _pin_free_legacy_file_download_ready(
                conn, principal["vault_id"],
                chunked_route_enabled=(
                    os.getenv("VAULTAI_ZK_LEGACY_CHUNK_MANIFEST_ENABLED", "false")
                    .strip().lower() == "true"
                    and bool(os.getenv("VAULTAI_UPLOAD_TOKEN_SECRET"))
                ),
                allow_ready_v2=ready_v2_reader,
            )
        if not file_download_ready:
            raise HTTPException(status_code=409,
                                detail="file_offer_refresh_not_ready")
        new_bits = (current_bits | PIN_FREE_FILE_LIST_OFFER |
                    PIN_FREE_FILE_DOWNLOAD_OFFER |
                    (PIN_FREE_PRIVATE_CHAT_OFFER if private_chat_requested
                     else 0))
        try:
            renewed = upgrade_opaque_read_offer_token(bearer, new_bits)
        except ValueError as exc:
            raise HTTPException(status_code=409,
                                detail="signed_read_offers_required") from exc
        consume_recent_zk_proof_on_cursor(
            payload.zk_proof_token, principal, cur,
        )
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
    response.headers["Cache-Control"] = "no-store"
    return {
        "session_token": renewed,
        "pin_free_read_offers_signed": True,
        "pin_free_legacy_item_read": True,
        "pin_free_legacy_file_list": True,
        "pin_free_legacy_file_download": True,
        "pin_free_private_chat_signed": private_chat_requested or
            bool(current_bits & PIN_FREE_PRIVATE_CHAT_OFFER),
    }


@router.get("/vault/metadata-migration/memory-capabilities")
def memory_migration_capabilities(
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict[str, Any]:
    """Tell newer clients this server stages copies without clearing sources."""
    return {
        "memory_payload_format": MEMORY_PAYLOAD_FORMAT,
        "preserves_legacy_source": True,
        "opaque_readback": True,
    }


@router.post(
    "/vault/metadata-migration/next-batch",
    response_model=NextBatchResponse,
)
def next_batch(
    payload: NextBatchRequest,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
    limit: int = BATCH_SIZE_DEFAULT,
) -> NextBatchResponse:
    if limit < 1 or limit > BATCH_SIZE_MAX:
        raise HTTPException(
            status_code=400,
            detail=f"limit must be between 1 and {BATCH_SIZE_MAX}",
        )

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        require_recent_zk_proof_on_cursor(
            payload.zk_proof_token, principal, cur,
        )
        response.headers["Cache-Control"] = "no-store"
        _ensure_state_row(cur, principal["vault_id"])
        cur.execute(
            "SELECT * FROM vault_metadata_migration_state WHERE vault_id = %s",
            (principal["vault_id"],),
        )
        state = cur.fetchone() or {}

        completed: list[str] = []

        for name, spec in _TABLES.items():
            # Earlier builds treated this timestamp as a permanent finish
            # marker. Legacy writes made after it were never revisited. The
            # dedicated file repair path handles already-completed file
            # tables with per-file CAS; recheck the other tables on unlock.
            if name == "uploaded_files" and state.get(spec.cursor_column) is not None:
                completed.append(name)
                continue

            plaintext_filter = " OR ".join(
                f"{col} IS NOT NULL" for col in spec.plaintext_columns
            )
            # A memory backfill stages a copy. Keep the original fields until
            # a separate owner-verified cutover can retire them. Exclude rows
            # with any existing payload so a malformed old copy is never
            # overwritten or retried on every unlock.
            needs_copy = (
                "AND payload_ciphertext IS NULL"
                if name == "vault_ai_memory" else ""
            )
            if name == "uploaded_files":
                needs_copy = _generic_uploaded_file_eligibility()
            elif name != "vault_ai_memory":
                # Rows with both plaintext and an encrypted target need an
                # owner-verified repair, not a blind replacement. Skip them
                # here so one inconsistent row cannot stall other tables.
                needs_copy = "AND " + " AND ".join(
                    f"({plain} IS NULL OR {cipher} IS NULL)"
                    for plain, cipher in zip(
                        spec.plaintext_columns, spec.ciphertext_columns,
                    )
                )
            columns_selected = [
                spec.id_column, "xmin::text AS row_version",
                *spec.plaintext_columns,
            ]
            cur.execute(
                f"""
                SELECT {', '.join(columns_selected)}
                  FROM {spec.table}
                  WHERE vault_id = %s
                    AND ({plaintext_filter})
                    {needs_copy}
                  LIMIT %s
                """,
                (principal["vault_id"], limit),
            )
            rows_raw = cur.fetchall() or []

            if not rows_raw:
                if state.get(spec.cursor_column) is None:
                    cur.execute(
                        f"""
                        UPDATE vault_metadata_migration_state
                           SET {spec.cursor_column} = NOW(),
                               updated_at = NOW()
                         WHERE vault_id = %s
                        """,
                        (principal["vault_id"],),
                    )
                    conn.commit()
                completed.append(name)
                continue

            if state.get("completed_at") is not None:
                cur.execute(
                    """UPDATE vault_metadata_migration_state
                          SET completed_at = NULL, updated_at = NOW()
                        WHERE vault_id = %s""",
                    (principal["vault_id"],),
                )

            cur.execute(
                f"""
                SELECT COUNT(*) AS n
                  FROM {spec.table}
                  WHERE vault_id = %s
                    AND ({plaintext_filter})
                    {needs_copy}
                """,
                (principal["vault_id"],),
            )
            remaining = int((cur.fetchone() or {}).get("n") or 0)

            rows_out: list[dict[str, Any]] = []
            for r in rows_raw:
                rows_out.append({
                    "row_id": r[spec.id_column],
                    "row_version": r["row_version"],
                    "plaintext": {
                        col: r[col] for col in spec.plaintext_columns
                        if r[col] is not None
                    },
                })

            conn.commit()
            return NextBatchResponse(
                table=name,
                rows=rows_out,
                remaining_estimate=remaining,
                completed_tables=completed,
            )

        cur.execute(
            """
            UPDATE vault_metadata_migration_state
               SET completed_at = COALESCE(completed_at, NOW()),
                   updated_at = NOW()
             WHERE vault_id = %s
            """,
            (principal["vault_id"],),
        )
        conn.commit()

        return NextBatchResponse(
            table="",
            rows=[],
            remaining_estimate=0,
            completed_tables=completed,
        )
    finally:
        conn.close()


@router.post(
    "/vault/metadata-migration/apply-batch",
    response_model=ApplyBatchResponse,
)
def apply_batch(
    payload: ApplyBatchRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ApplyBatchResponse:
    spec = _TABLES.get(payload.table)
    if spec is None:
        raise HTTPException(
            status_code=400, detail="unknown migration table",
        )
    if (
        payload.table == "vault_ai_memory"
        and payload.memory_payload_format != MEMORY_PAYLOAD_FORMAT
    ):
        # Older clients encrypted the last scalar field over the full payload.
        # Refuse that shape before opening a DB transaction or clearing fields.
        raise HTTPException(status_code=400, detail="memory_payload_format_required")
    if not payload.rows:
        return ApplyBatchResponse(applied=0, skipped=0)
    if len(payload.rows) > BATCH_SIZE_MAX:
        raise HTTPException(
            status_code=413,
            detail=f"batch exceeds {BATCH_SIZE_MAX} rows",
        )
    if payload.table == "vault_ai_memory":
        for row in payload.rows:
            if set(row.ciphertext) != {"payload_ciphertext"}:
                raise HTTPException(
                    status_code=400, detail="memory_aggregate_envelope_required",
                )
            envelope = _b64url_decode(
                row.ciphertext["payload_ciphertext"],
                name="payload_ciphertext",
            )
            if len(envelope) < 29 or envelope[0] != 1:
                raise HTTPException(
                    status_code=400, detail="memory_aggregate_envelope_required",
                )
    elif any(
        set(row.ciphertext) - set(spec.ciphertext_columns)
        for row in payload.rows
    ):
        raise HTTPException(status_code=400, detail="unknown_ciphertext_column")

    applied = 0
    skipped = 0

    conn = get_db()
    try:
        cur = conn.cursor()
        consume_recent_zk_proof_on_cursor(
            payload.zk_proof_token, principal, cur,
        )
        # Each file may take an advisory lock; use one order for batched
        # backfills so concurrent clients cannot lock A/B in reverse order.
        rows = (sorted(payload.rows, key=lambda row: str(row.row_id))
                if spec.table == "uploaded_files" else payload.rows)
        for row in rows:
            if row.row_version is None:
                # An older client cannot prove that the source row is still
                # the one it encrypted. Retain plaintext and any prior copy.
                skipped += 1
                continue
            ct_map: dict[str, bytes] = {}
            for ct_col in spec.ciphertext_columns:
                raw_val = row.ciphertext.get(ct_col)
                if raw_val is None:
                    continue
                envelope = _b64url_decode(raw_val, name=ct_col)
                if len(envelope) < 29 or envelope[0] != 1:
                    raise HTTPException(status_code=400,
                                        detail="invalid_ciphertext_envelope")
                ct_map[ct_col] = envelope

            if not ct_map:
                skipped += 1
                continue

            set_ciphertext_parts = [
                f"{col} = %s" for col in ct_map
            ]
            if spec.table == "vault_items":
                # A metadata backfill changes the source labels of any
                # unfinished legacy stage. Keep the old PIN ciphertext and
                # make the V2 payload eligible for a fresh snapshot stage.
                set_ciphertext_parts.append(
                    "payload_ciphertext = CASE WHEN encrypted_data IS NOT NULL "
                    "THEN NULL ELSE payload_ciphertext END"
                )
            set_plaintext_parts = (
                [] if spec.table == "vault_ai_memory" else
                [f"{col} = NULL" for col in spec.plaintext_columns]
            )
            plaintext_not_null_parts = " OR ".join(
                f"{col} IS NOT NULL" for col in spec.plaintext_columns
            )
            # The client encrypts exactly the source fields it received.
            # Check that shape in the same UPDATE that clears plaintext, so
            # an omitted or concurrently changed field can never be erased.
            source_shape = " AND ".join(
                f"{plain} IS {'NOT ' if cipher in ct_map else ''}NULL"
                for plain, cipher in zip(
                    spec.plaintext_columns, spec.ciphertext_columns,
                )
            ) if spec.table != "vault_ai_memory" else "TRUE"

            params: list[Any] = [
                *ct_map.values(),
            ]
            if payload.table == "vault_ai_memory":
                # Legacy rows predate the client-owned record identity. A
                # structural ID makes this aggregate readable/editable without
                # deriving identity or lookup values from private memory text.
                set_ciphertext_parts.append(
                    "memory_record_id = COALESCE(memory_record_id, %s)"
                )
                params.append(f"memory-migrated-{row.row_id}")
            params.extend([row.row_id, principal["vault_id"]])
            source_version_match = "AND xmin::text = %s"
            params.append(row.row_version)
            # Target emptiness is checked in the UPDATE, not just the read.
            # A concurrent writer or forged batch cannot replace an existing
            # ciphertext and then clear the plaintext it should protect.
            preserve_existing_payload = "AND " + " AND ".join(
                f"{cipher} IS NULL" for cipher in ct_map
            )
            if spec.table == "uploaded_files":
                preserve_existing_payload += (
                    " " + _generic_uploaded_file_eligibility()
                )
            if spec.table == "uploaded_files":
                cur.execute(
                    "SELECT pg_advisory_xact_lock(hashtext(%s), hashtext(%s))",
                    (principal["vault_id"], row.row_id),
                )
            cur.execute(
                f"""
                UPDATE {spec.table}
                   SET {', '.join(set_ciphertext_parts + set_plaintext_parts)}
                 WHERE {spec.id_column} = %s
                   AND vault_id = %s
                   AND ({plaintext_not_null_parts})
                   AND ({source_shape})
                   {source_version_match}
                   {preserve_existing_payload}
                """,
                params,
            )
            if cur.rowcount == 1:
                if spec.table == "uploaded_files":
                    from routes.file_v2_routes import (
                        invalidate_unverified_legacy_stage_for_file_mutation,
                    )
                    invalidate_unverified_legacy_stage_for_file_mutation(
                        cur, principal["vault_id"], row.row_id,
                    )
                applied += 1
            else:
                skipped += 1
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()

    return ApplyBatchResponse(applied=applied, skipped=skipped)


@router.get(
    "/vault/metadata-migration/memory-readback/{row_id}",
    response_model=MemoryReadbackResponse,
)
def memory_readback(
    row_id: int,
    http_response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> MemoryReadbackResponse:
    """Return only the owner's staged opaque envelope for local verification."""
    if row_id < 1:
        raise HTTPException(status_code=400, detail="invalid_memory_row_id")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """SELECT payload_ciphertext FROM vault_ai_memory
                WHERE id = %s AND vault_id = %s AND superseded_at IS NULL""",
            (row_id, principal["vault_id"]),
        )
        row = cur.fetchone()
    finally:
        conn.close()
    if row is None or row["payload_ciphertext"] is None:
        raise HTTPException(status_code=404, detail="memory_copy_not_found")
    http_response.headers["Cache-Control"] = "no-store"
    return MemoryReadbackResponse(
        row_id=row_id,
        payload_ciphertext=base64.urlsafe_b64encode(
            bytes(row["payload_ciphertext"]),
        ).decode().rstrip("="),
    )


@router.get(
    "/vault/metadata-migration/status",
    response_model=MigrationStatusResponse,
)
def status(
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> MigrationStatusResponse:
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        _ensure_state_row(cur, principal["vault_id"])
        cur.execute(
            "SELECT * FROM vault_metadata_migration_state WHERE vault_id = %s",
            (principal["vault_id"],),
        )
        state = cur.fetchone() or {}
        completed: list[str] = []
        pending: list[str] = []
        # A cursor can predate later legacy writes. Report the current data
        # state so clients never mistake stale completed_at for coverage.
        for name, spec in _TABLES.items():
            plaintext_filter = " OR ".join(
                f"{col} IS NOT NULL" for col in spec.plaintext_columns
            )
            needs_copy = (
                "AND payload_ciphertext IS NULL"
                if name == "vault_ai_memory" else ""
            )
            cur.execute(
                f"""SELECT EXISTS (SELECT 1 FROM {spec.table}
                      WHERE vault_id = %s AND ({plaintext_filter})
                      {needs_copy}) AS needs_copy""",
                (principal["vault_id"],),
            )
            if cur.fetchone()["needs_copy"]:
                pending.append(name)
            elif state.get(spec.cursor_column) is not None:
                completed.append(name)
            else:
                pending.append(name)
        conn.commit()
    finally:
        conn.close()

    completed_at = state.get("completed_at") if not pending else None
    completed_at_iso = completed_at.isoformat() if completed_at else None

    return MigrationStatusResponse(
        completed_tables=completed,
        pending_tables=pending,
        completed_at=completed_at_iso,
    )


__all__ = ["router"]
