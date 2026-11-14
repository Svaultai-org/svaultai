"""Opaque WalletBackupV2 persistence. This module intentionally has no decrypt primitive."""
from __future__ import annotations

import base64
import binascii
import os
import re

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict, Field
from psycopg2.errors import UniqueViolation
from psycopg2.extras import RealDictCursor

from auth_local import SessionPrincipal
from device_gate import verify_trusted_device
from legacy_source_snapshot import (
    source_snapshot as legacy_source_snapshot,
    wallet_backup_source_digest,
)
from vault_core import get_db
from zk_migration_flags import ZkMigrationFlags
from subscription_entitlement import require_content_write, require_crypto_access

router = APIRouter(tags=["wallet-backup-v2"])
SUPPORTED_SECRET_TYPES = {"private_key", "seed_phrase", "recovery_phrase"}
LEGACY_ITEM_TYPES = {
    "crypto_private_key": "private_key",
    "crypto_seed_phrase": "seed_phrase",
    "crypto_recovery_phrase": "recovery_phrase",
}
MAX_LEGACY_BACKUP_CIPHERTEXT_CHARS = 128 * 1024


def _enabled(*, write: bool = False) -> None:
    flags = ZkMigrationFlags.from_environment(os.environ)
    flags.validate_dependencies()
    enabled = flags.wallet_backup_write_enabled if write else flags.wallet_backup_read_enabled
    if not enabled:
        raise HTTPException(status_code=404, detail="wallet_backup_v2_disabled")


def _decode(value: str) -> bytes:
    try:
        decoded = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    except (binascii.Error, ValueError) as exc:
        raise HTTPException(status_code=400, detail="invalid_base64url") from exc
    if not decoded:
        raise HTTPException(status_code=400, detail="empty_ciphertext")
    return decoded


class WalletBackupV2CreateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    backup_record_id: str = Field(min_length=16, max_length=128, pattern=r"^[A-Za-z0-9_-]+$")
    secret_type: str
    payload_ciphertext: str = Field(min_length=1)
    envelope_version: str = Field(pattern=r"^client_mvk_v2$")


class WalletBackupV2BindLegacyRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    source_item_id: int = Field(gt=0)
    source_snapshot: str = Field(pattern=r"^[A-Za-z0-9_-]{43}$")


@router.post("/vault/wallet-backup-v2")
def create_wallet_backup_v2(payload: WalletBackupV2CreateRequest,
                            principal: SessionPrincipal = Depends(verify_trusted_device)):
    require_content_write(principal)
    require_crypto_access(principal)
    _enabled(write=True)
    if payload.secret_type not in SUPPORTED_SECRET_TYPES:
        raise HTTPException(status_code=400, detail="unsupported_secret_type")
    ciphertext = _decode(payload.payload_ciphertext)
    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute("""INSERT INTO wallet_backup_v2_records
          (vault_id,backup_record_id,secret_type,payload_ciphertext,envelope_version)
          VALUES(%s,%s,%s,%s,%s)""", (principal["vault_id"], payload.backup_record_id,
          payload.secret_type, ciphertext, payload.envelope_version))
        conn.commit()
        return {"backup_record_id": payload.backup_record_id,
                "envelope_version": payload.envelope_version}
    finally:
        conn.close()


@router.post("/vault/wallet-backup-v2/{backup_record_id}/bind-legacy-source")
def bind_wallet_backup_v2_legacy_source(
    backup_record_id: str,
    payload: WalletBackupV2BindLegacyRequest,
    principal: SessionPrincipal = Depends(verify_trusted_device),
):
    """Bind an owner-readback V2 copy to unchanged old ciphertext metadata.

    The encrypted payload remains opaque. Old unbound V2 backups stay readable
    but cannot qualify a sensitive legacy item for retirement.
    """
    require_content_write(principal)
    require_crypto_access(principal)
    _enabled(write=True)
    if os.getenv("VAULTAI_ZK_WALLET_BACKUP_SOURCE_BIND_ENABLED", "false").lower() != "true":
        raise HTTPException(status_code=404, detail="wallet_backup_source_bind_disabled")
    if not re.fullmatch(r"wb2_[A-Za-z0-9_-]{43}", backup_record_id):
        raise HTTPException(status_code=400, detail="wallet_backup_record_id_invalid")
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            "SELECT LEFT(encrypted_data,%s) AS encrypted_data,"
            "LENGTH(encrypted_data) AS legacy_chars,"
            "item_type,service,item_type_ciphertext,"
            "service_ciphertext FROM vault_items WHERE id=%s AND vault_id=%s "
            "FOR UPDATE",
            (MAX_LEGACY_BACKUP_CIPHERTEXT_CHARS + 1,
             payload.source_item_id, principal["vault_id"]),
        )
        source = cur.fetchone()
        if source is None or source["encrypted_data"] is None:
            raise HTTPException(status_code=409, detail="old_wallet_backup_source_missing")
        if int(source["legacy_chars"]) > MAX_LEGACY_BACKUP_CIPHERTEXT_CHARS:
            raise HTTPException(status_code=413, detail="old_wallet_backup_source_too_large")
        expected_type = LEGACY_ITEM_TYPES.get(source["item_type"])
        if expected_type is None or legacy_source_snapshot(
            "item", source, vault_id=principal["vault_id"],
            record_id=payload.source_item_id,
        ) != payload.source_snapshot:
            raise HTTPException(status_code=409, detail="old_wallet_backup_source_changed")
        digest = wallet_backup_source_digest(
            source, vault_id=principal["vault_id"],
            record_id=payload.source_item_id,
        )
        cur.execute(
            "SELECT id,secret_type,legacy_source_item_id,legacy_source_digest "
            "FROM wallet_backup_v2_records WHERE vault_id=%s AND "
            "backup_record_id=%s FOR UPDATE",
            (principal["vault_id"], backup_record_id),
        )
        backup = cur.fetchone()
        if backup is None:
            raise HTTPException(status_code=404, detail="wallet_backup_v2_not_found")
        if backup["secret_type"] != expected_type:
            raise HTTPException(status_code=409, detail="wallet_backup_source_type_mismatch")
        if backup["legacy_source_item_id"] is not None:
            if (int(backup["legacy_source_item_id"]) != payload.source_item_id or
                    bytes(backup["legacy_source_digest"]) != digest):
                raise HTTPException(status_code=409, detail="wallet_backup_source_binding_conflict")
            conn.commit()
            return {"backup_record_id": backup_record_id,
                    "source_item_id": payload.source_item_id,
                    "bound": True, "already_bound": True}
        cur.execute(
            "UPDATE wallet_backup_v2_records SET legacy_source_item_id=%s,"
            "legacy_source_digest=%s,updated_at=NOW() WHERE id=%s AND "
            "legacy_source_item_id IS NULL",
            (payload.source_item_id, digest, backup["id"]),
        )
        if cur.rowcount != 1:
            raise HTTPException(status_code=409, detail="wallet_backup_source_binding_conflict")
        conn.commit()
        return {"backup_record_id": backup_record_id,
                "source_item_id": payload.source_item_id,
                "bound": True, "already_bound": False}
    except UniqueViolation as exc:
        conn.rollback()
        raise HTTPException(status_code=409,
                            detail="wallet_backup_source_already_bound") from exc
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


@router.get("/vault/wallet-backup-v2")
def list_wallet_backup_v2(principal: SessionPrincipal = Depends(verify_trusted_device)):
    require_crypto_access(principal)
    _enabled()
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute("""SELECT backup_record_id,secret_type,envelope_version,created_at,updated_at
          FROM wallet_backup_v2_records WHERE vault_id=%s ORDER BY created_at DESC""",
          (principal["vault_id"],))
        return {"backups": [dict(row) for row in cur.fetchall()]}
    finally:
        conn.close()


@router.get("/vault/wallet-backup-v2/{backup_record_id}")
def read_wallet_backup_v2(backup_record_id: str,
                          principal: SessionPrincipal = Depends(verify_trusted_device)):
    require_crypto_access(principal)
    _enabled()
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute("""SELECT backup_record_id,secret_type,payload_ciphertext,envelope_version,
          created_at,updated_at FROM wallet_backup_v2_records
          WHERE vault_id=%s AND backup_record_id=%s""",
          (principal["vault_id"], backup_record_id))
        row = cur.fetchone()
        if not row:
            raise HTTPException(status_code=404, detail="wallet_backup_v2_not_found")
        row["payload_ciphertext"] = base64.urlsafe_b64encode(
            bytes(row["payload_ciphertext"])).decode().rstrip("=")
        return dict(row)
    finally:
        conn.close()


@router.delete("/vault/wallet-backup-v2/{backup_record_id}")
def delete_wallet_backup_v2(backup_record_id: str,
                            principal: SessionPrincipal = Depends(verify_trusted_device)):
    # This route previously erased an encrypted backup with only a trusted
    # session. No client uses it. Keep copies intact until a separate action
    # accepts and consumes a one-time OPAQUE proof for the exact record.
    raise HTTPException(
        status_code=410,
        detail="wallet_backup_v2_delete_requires_opaque_proof",
    )
