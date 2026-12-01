"""Synthetic owner-confirmed Memory cutover on an isolated PostgreSQL DB."""

from __future__ import annotations

import base64
import hashlib
import os
import uuid

from fastapi import HTTPException, Request
from psycopg2.extras import RealDictCursor
import psycopg2
import pytest

from auth_local import PIN_FREE_MEMORY_OFFER
from legacy_source_snapshot import MEMORY_SOURCE_FIELDS, source_snapshot
from routes import legacy_memory_v2_copy_routes as route


def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _request() -> Request:
    return Request({"type": "http", "method": "POST", "path": "/promote",
                    "headers": [(b"x-svaultai-strict-pin-free-client", b"v1")]})


def _principal(vault_id: str) -> dict:
    return {"vault_id": vault_id, "auth_method": "opaque",
            "pin_free_read_offers": PIN_FREE_MEMORY_OFFER}


def _enable(monkeypatch) -> None:
    for key in ("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED",
                "VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED",
                "VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED",
                "VAULTAI_ZK_LEGACY_MEMORY_PROMOTE_ENABLED"):
        monkeypatch.setenv(key, "true")
    monkeypatch.setenv("VAULTAI_STRICT_RAW_PIN_INGRESS_ENABLED", "true")
    monkeypatch.setattr(route, "strict_raw_pin_ingress_enabled", lambda: True)
    monkeypatch.setattr(route, "require_content_write", lambda _principal: None)
    monkeypatch.setattr(route, "consume_recent_zk_proof_on_cursor",
                        lambda _token, _principal, _cur: None)


def test_promotion_disabled_before_opening_database(monkeypatch):
    for key in ("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED",
                "VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED",
                "VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED"):
        monkeypatch.setenv(key, "true")
    monkeypatch.delenv("VAULTAI_ZK_LEGACY_MEMORY_PROMOTE_ENABLED", raising=False)
    monkeypatch.setattr(route, "get_db", lambda: pytest.fail("database opened"))
    payload = route.LegacyMemoryCopyPromoteRequest(
        source_snapshot="A" * 43, payload_sha256="B" * 43,
        memory_lookup_hash="C" * 43, expected_memory_generation="0",
        zk_proof_token="synthetic-proof", client_verified_exact_readback=True,
        client_confirmed_cutover=True,
    )
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            1, payload, _request(), _principal(str(uuid.uuid4())))
    assert error.value.status_code == 404


@pytest.mark.parametrize("gate,status", [
    ("strict_off", 409), ("header_missing", 426),
    ("legacy_session", 409), ("offer_missing", 409),
])
def test_promotion_requires_private_owner_session_before_database(
        monkeypatch, gate, status):
    _enable(monkeypatch)
    monkeypatch.setattr(route, "get_db", lambda: pytest.fail("database opened"))
    principal = _principal(str(uuid.uuid4()))
    request = _request()
    if gate == "strict_off":
        monkeypatch.setattr(route, "strict_raw_pin_ingress_enabled", lambda: False)
    elif gate == "header_missing":
        request = Request({"type": "http", "method": "POST", "path": "/promote",
                           "headers": []})
    elif gate == "legacy_session":
        principal["auth_method"] = "legacy"
    else:
        principal["pin_free_read_offers"] = 0
    payload = route.LegacyMemoryCopyPromoteRequest(
        source_snapshot="A" * 43, payload_sha256="B" * 43,
        memory_lookup_hash="C" * 43, expected_memory_generation="0",
        zk_proof_token="synthetic-proof", client_verified_exact_readback=True,
        client_confirmed_cutover=True,
    )
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            1, payload, request, principal)
    assert error.value.status_code == status


@pytest.fixture
def synthetic_memory(monkeypatch):
    dsn = os.getenv("VAULTAI_TEST_DATABASE_URL")
    if not dsn:
        pytest.skip("isolated migrated PostgreSQL DSN not configured")
    parsed = psycopg2.extensions.parse_dsn(dsn)
    assert parsed.get("host") == "127.0.0.1"
    assert dsn == os.getenv("DATABASE_URL")
    _enable(monkeypatch)
    vault_id = str(uuid.uuid4())
    name = "vault-" + vault_id.replace("-", "")
    old_bytes = base64.b64encode(bytes([4]) * 29)
    copy_bytes = b"\x01" + bytes([5]) * 28
    lookup_hash = bytes([6]) * 32
    conn = psycopg2.connect(dsn)
    try:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute("""
                INSERT INTO vaults (
                  vault_id,vault_name,pin_salt,pin_verifier,
                  username_lookup_v1,vault_handle,
                  opaque_registration_record,wrapped_mvk,
                  wrapped_sk_vault,pk_vault_public,
                  display_name_ciphertext
                ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)
            """, (vault_id, name, "synthetic-salt", "synthetic-verifier",
                  bytes([7]) * 32, bytes([8]) * 15, b"synthetic-record",
                  b"synthetic-mvk", b"synthetic-sk", bytes([9]) * 32,
                  b"synthetic-display"))
            cur.execute("""
                INSERT INTO vault_ai_memory
                  (vault_id,memory_type,memory_key,memory_value,payload_ciphertext)
                VALUES (%s,'note',NULL,NULL,%s) RETURNING id
            """, (vault_id, old_bytes))
            memory_id = cur.fetchone()["id"]
            old = {"payload_ciphertext": old_bytes, "memory_type": "note",
                   "memory_record_id": None, "memory_lookup_hash": None}
            snapshot = source_snapshot(
                "memory", old, vault_id=vault_id, record_id=memory_id)
            cur.execute("""
                INSERT INTO memory_v2_prepared_copies
                  (legacy_memory_id,vault_id,source_snapshot,memory_record_id,
                   memory_type,payload_ciphertext,owner_verified_stage)
                VALUES (%s,%s,%s,%s,'note',%s,TRUE)
            """, (memory_id, vault_id, snapshot,
                  f"memory-migrated-{memory_id}", copy_bytes))
            cur.execute("SELECT memory_inventory_generation FROM vaults WHERE vault_id=%s",
                        (vault_id,))
            generation = str(cur.fetchone()["memory_inventory_generation"])
        conn.commit()
        payload = route.LegacyMemoryCopyPromoteRequest(
            source_snapshot=snapshot,
            payload_sha256=_b64(hashlib.sha256(copy_bytes).digest()),
            memory_lookup_hash=_b64(lookup_hash),
            expected_memory_generation=generation,
            zk_proof_token="synthetic-proof",
            client_verified_exact_readback=True,
            client_confirmed_cutover=True,
        )
        yield (dsn, vault_id, memory_id, old_bytes, copy_bytes, payload)
    finally:
        conn.rollback()
        with conn.cursor() as cur:
            cur.execute("DELETE FROM vaults WHERE vault_id=%s", (vault_id,))
        conn.commit()
        conn.close()


def _state(dsn: str, vault_id: str, memory_id: int):
    conn = psycopg2.connect(dsn)
    try:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute("SELECT id,payload_ciphertext,superseded_at,superseded_by_id "
                        "FROM vault_ai_memory WHERE vault_id=%s ORDER BY id",
                        (vault_id,))
            memories = cur.fetchall()
            cur.execute("SELECT * FROM memory_v2_prepared_copies "
                        "WHERE legacy_memory_id=%s", (memory_id,))
            prepared = cur.fetchone()
            cur.execute("SELECT memory_inventory_generation FROM vaults "
                        "WHERE vault_id=%s", (vault_id,))
            generation = cur.fetchone()["memory_inventory_generation"]
        return memories, prepared, generation
    finally:
        conn.close()


def test_promote_preserves_source_and_retries_without_second_write(synthetic_memory):
    dsn, vault_id, memory_id, old_bytes, copy_bytes, payload = synthetic_memory
    before = _state(dsn, vault_id, memory_id)
    result = route.promote_confirmed_legacy_memory_copy(
        memory_id, payload, _request(), _principal(vault_id))
    assert result["promoted"] and not result["already_promoted"]
    memories, prepared, generation = _state(dsn, vault_id, memory_id)
    assert prepared is None
    assert len(memories) == 2
    assert bytes(memories[0]["payload_ciphertext"]) == old_bytes
    assert memories[0]["superseded_at"] is not None
    assert memories[0]["superseded_by_id"] == memories[1]["id"]
    assert bytes(memories[1]["payload_ciphertext"]) == copy_bytes
    assert memories[1]["superseded_at"] is None
    assert generation == before[2] + 4
    retry = route.promote_confirmed_legacy_memory_copy(
        memory_id, payload, _request(), _principal(vault_id))
    assert retry["already_promoted"] and retry["native_memory_id"] == memories[1]["id"]
    assert _state(dsn, vault_id, memory_id) == (memories, None, generation)


def test_duplicate_lookup_hash_rolls_back(synthetic_memory):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    conn = psycopg2.connect(dsn)
    with conn.cursor() as cur:
        cur.execute("""
            INSERT INTO vault_ai_memory
              (vault_id,memory_record_id,memory_type,payload_ciphertext,
               memory_lookup_hash)
            VALUES (%s,%s,'note',%s,%s)
        """, (vault_id, f"other-{memory_id}", b"\x01" + bytes([10]) * 28,
              base64.urlsafe_b64decode(payload.memory_lookup_hash + "=")))
    conn.commit()
    conn.close()
    before = _state(dsn, vault_id, memory_id)
    payload = payload.model_copy(update={"expected_memory_generation": str(before[2])})
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            memory_id, payload, _request(), _principal(vault_id))
    assert error.value.status_code == 409
    assert error.value.detail == "memory_title_conflict"
    assert _state(dsn, vault_id, memory_id) == before


def test_late_native_identity_conflict_restores_copy_and_source(synthetic_memory):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    conn = psycopg2.connect(dsn)
    try:
        with conn.cursor() as cur:
            cur.execute("""
                INSERT INTO vault_ai_memory
                  (vault_id,memory_record_id,memory_type,payload_ciphertext,
                   memory_lookup_hash,superseded_at)
                VALUES (%s,%s,'note',%s,%s,NOW())
            """, (vault_id, f"memory-migrated-{memory_id}",
                  b"\x01" + bytes([12]) * 28, bytes([13]) * 32))
        conn.commit()
    finally:
        conn.close()
    before = _state(dsn, vault_id, memory_id)
    payload = payload.model_copy(update={
        "expected_memory_generation": str(before[2]),
    })
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            memory_id, payload, _request(), _principal(vault_id))
    assert error.value.status_code == 409
    assert _state(dsn, vault_id, memory_id) == before


def test_changed_source_snapshot_rolls_back(synthetic_memory):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    before = _state(dsn, vault_id, memory_id)
    changed = payload.model_copy(update={"source_snapshot": "A" * 43})
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            memory_id, changed, _request(), _principal(vault_id))
    assert error.value.detail == "legacy_memory_changed"
    assert _state(dsn, vault_id, memory_id) == before


@pytest.mark.parametrize("same_lookup_hash", [False, True])
def test_rotated_old_hash_and_backfilled_id_can_promote(
        synthetic_memory, same_lookup_hash):
    dsn, vault_id, memory_id, old_bytes, copy_bytes, payload = synthetic_memory
    prepared_id = f"memory-migrated-{memory_id}"
    old_hash = (base64.urlsafe_b64decode(payload.memory_lookup_hash + "=")
                if same_lookup_hash else bytes([11]) * 32)
    conn = psycopg2.connect(dsn)
    try:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute("DELETE FROM memory_v2_prepared_copies "
                        "WHERE legacy_memory_id=%s", (memory_id,))
            cur.execute("UPDATE vault_ai_memory SET memory_lookup_hash=%s, "
                        "memory_record_id=%s WHERE id=%s",
                        (old_hash, prepared_id, memory_id))
            cur.execute("SELECT " + ",".join(MEMORY_SOURCE_FIELDS) +
                        " FROM vault_ai_memory WHERE id=%s", (memory_id,))
            old = cur.fetchone()
            snapshot = source_snapshot(
                "memory", old, vault_id=vault_id, record_id=memory_id)
            cur.execute("""
                INSERT INTO memory_v2_prepared_copies
                  (legacy_memory_id,vault_id,source_snapshot,memory_record_id,
                   memory_type,payload_ciphertext,owner_verified_stage)
                VALUES (%s,%s,%s,%s,'note',%s,TRUE)
            """, (memory_id, vault_id, snapshot, prepared_id, copy_bytes))
            cur.execute("SELECT memory_inventory_generation FROM vaults "
                        "WHERE vault_id=%s", (vault_id,))
            generation = str(cur.fetchone()["memory_inventory_generation"])
        conn.commit()
    finally:
        conn.close()
    payload = payload.model_copy(update={
        "source_snapshot": snapshot,
        "expected_memory_generation": generation,
    })
    result = route.promote_confirmed_legacy_memory_copy(
        memory_id, payload, _request(), _principal(vault_id))
    assert result["memory_record_id"] == f"{prepared_id}-v2"
    memories, prepared, new_generation = _state(dsn, vault_id, memory_id)
    assert prepared is None and new_generation == int(generation) + 4
    assert bytes(memories[0]["payload_ciphertext"]) == old_bytes
    assert memories[0]["superseded_by_id"] == memories[1]["id"]
    assert bytes(memories[1]["payload_ciphertext"]) == copy_bytes
    assert route.promote_confirmed_legacy_memory_copy(
        memory_id, payload, _request(), _principal(vault_id)
    )["already_promoted"] is True


def test_changed_readback_digest_rolls_back(synthetic_memory):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    before = _state(dsn, vault_id, memory_id)
    changed = payload.model_copy(update={"payload_sha256": "A" * 43})
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            memory_id, changed, _request(), _principal(vault_id))
    assert error.value.detail == "memory_copy_changed"
    assert _state(dsn, vault_id, memory_id) == before


def test_invalid_one_use_owner_proof_rolls_back(synthetic_memory, monkeypatch):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    before = _state(dsn, vault_id, memory_id)
    def reject(_token, _principal, _cur):
        raise HTTPException(status_code=401, detail="invalid_owner_proof")
    monkeypatch.setattr(route, "consume_recent_zk_proof_on_cursor", reject)
    with pytest.raises(HTTPException) as error:
        route.promote_confirmed_legacy_memory_copy(
            memory_id, payload, _request(), _principal(vault_id))
    assert error.value.status_code == 401
    assert _state(dsn, vault_id, memory_id) == before


def test_concurrent_source_lock_returns_busy_without_mutation(synthetic_memory):
    dsn, vault_id, memory_id, _old_bytes, _copy_bytes, payload = synthetic_memory
    before = _state(dsn, vault_id, memory_id)
    competing = psycopg2.connect(dsn)
    try:
        with competing.cursor() as cur:
            cur.execute("SELECT id FROM vault_ai_memory WHERE id=%s FOR UPDATE",
                        (memory_id,))
        with pytest.raises(HTTPException) as error:
            route.promote_confirmed_legacy_memory_copy(
                memory_id, payload, _request(), _principal(vault_id))
        assert error.value.status_code == 409
        assert error.value.detail == "memory_promotion_busy"
    finally:
        competing.rollback()
        competing.close()
    assert _state(dsn, vault_id, memory_id) == before
