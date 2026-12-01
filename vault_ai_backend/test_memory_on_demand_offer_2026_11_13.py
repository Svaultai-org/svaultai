"""Default-off owner Memory recovery without a PIN-bearing request."""

from fastapi import HTTPException, Request, Response
import pytest

from auth_local import PIN_FREE_MEMORY_OFFER
from legacy_source_snapshot import source_snapshot
from routes import auth_zk_routes as auth
from routes import legacy_memory_v2_copy_routes as copies


REQUIRED_SERVER_FLAGS = (
    "VAULTAI_ZK_LEGACY_MEMORY_ON_DEMAND_ENABLED",
    "VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED",
    "VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED",
    "VAULTAI_ZK_LEGACY_MEMORY_STAGE_CONFIRM_ENABLED",
    "VAULTAI_ZK_LEGACY_EXPORT_ENABLED",
)


def _request(*, signed: bool = True, on_demand: bool = False) -> Request:
    headers = []
    if signed:
        headers.append((b"x-svaultai-pin-free-memory", b"1"))
    if on_demand:
        headers.append((b"x-svaultai-memory-on-demand", b"1"))
    return Request({"type": "http", "method": "POST",
                    "path": "/auth/zk-login-finalize", "headers": headers})


def _enable_base_memory(monkeypatch):
    monkeypatch.setenv("MEMORY_V2_READ_ENABLED", "true")
    monkeypatch.setenv("MEMORY_V2_WRITE_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_SIGNED_MEMORY_OFFER_ENABLED", "true")


def test_on_demand_offer_requires_explicit_client_and_all_server_gates(monkeypatch):
    _enable_base_memory(monkeypatch)
    with pytest.raises(HTTPException) as missing_signed:
        auth._signed_memory_negotiation(
            _request(signed=False, on_demand=True), signed_reads=True,
        )
    assert missing_signed.value.status_code == 400
    for name in REQUIRED_SERVER_FLAGS:
        monkeypatch.delenv(name, raising=False)
    with pytest.raises(HTTPException) as disabled:
        auth._signed_memory_negotiation(
            _request(on_demand=True), signed_reads=True,
        )
    assert disabled.value.detail == "memory_on_demand_unavailable"
    for name in REQUIRED_SERVER_FLAGS[:-1]:
        monkeypatch.setenv(name, "true")
    with pytest.raises(HTTPException):
        auth._signed_memory_negotiation(
            _request(on_demand=True), signed_reads=True,
        )
    monkeypatch.setenv(REQUIRED_SERVER_FLAGS[-1], "true")
    assert auth._signed_memory_negotiation(
        _request(on_demand=True), signed_reads=True,
    ) is True


def test_missing_copy_can_be_offered_only_with_owner_recovery(monkeypatch):
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "true")
    for name in REQUIRED_SERVER_FLAGS:
        monkeypatch.setenv(name, "true")
    row = {
        "id": 42, "payload_ciphertext": b"Q" * 50,
        "memory_type": "note", "memory_record_id": None,
        "memory_lookup_hash": None, "copy_ciphertext": None,
        "owner_verified_edit": False, "owner_verified_stage": False,
    }

    class Cursor:
        def execute(self, _query, _params):
            pass

        def fetchall(self):
            return [row]

    class Conn:
        def cursor(self, **_kwargs):
            return Cursor()

    conn = Conn()
    assert auth._memory_v2_offer_ready(
        conn, "synthetic-vault", allow_prepared=True,
    ) is False
    assert auth._memory_v2_offer_ready(
        conn, "synthetic-vault", allow_prepared=True,
        allow_on_demand=True,
    ) is True
    row["owner_verified_stage"] = True
    assert auth._memory_v2_offer_ready(
        conn, "synthetic-vault", allow_prepared=True,
        allow_on_demand=True,
    ) is False
    row["owner_verified_stage"] = False
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_EXPORT_ENABLED", "false")
    assert auth._memory_v2_offer_ready(
        conn, "synthetic-vault", allow_prepared=True,
        allow_on_demand=True,
    ) is False
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_EXPORT_ENABLED", "true")
    row["payload_ciphertext"] = b""
    assert auth._memory_v2_offer_ready(
        conn, "synthetic-vault", allow_prepared=True,
        allow_on_demand=True,
    ) is False


def test_signed_memory_list_hides_unverified_owner_copy(monkeypatch):
    vault_id = "synthetic-vault"
    row = {
        "id": 42, "payload_ciphertext": b"Q" * 50,
        "memory_type": "note", "memory_record_id": None,
        "memory_lookup_hash": None,
        "copy_record_id": "memory-migrated-42", "copy_type": "note",
        "copy_ciphertext": b"\x01" + b"x" * 28,
        "owner_verified_edit": False, "owner_verified_stage": False,
    }
    row["source_snapshot"] = source_snapshot(
        "memory", row, vault_id=vault_id, record_id=42,
    )

    class Cursor:
        def execute(self, _query, _params):
            pass

        def fetchall(self):
            return [row]

    class Conn:
        def cursor(self, **_kwargs):
            return Cursor()

        def close(self):
            pass

    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MEMORY_COPY_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MEMORY_ACTIVE_ENABLED", "true")
    monkeypatch.setattr(copies, "get_db", Conn)
    signed = copies.list_active_legacy_memory_copies(
        Response(), after_memory_id=0, limit=20,
        principal={"vault_id": vault_id,
                   "pin_free_read_offers": PIN_FREE_MEMORY_OFFER},
    )
    assert signed == {"copies": [], "unavailable_count": 1,
                      "has_more": False, "next_after_memory_id": 42}
    transitional = copies.list_active_legacy_memory_copies(
        Response(), after_memory_id=0, limit=20,
        principal={"vault_id": vault_id, "pin_free_read_offers": 0},
    )
    assert len(transitional["copies"]) == 1
    assert transitional["copies"][0]["owner_verified"] is False
    row["owner_verified_stage"] = True
    verified = copies.list_active_legacy_memory_copies(
        Response(), after_memory_id=0, limit=20,
        principal={"vault_id": vault_id,
                   "pin_free_read_offers": PIN_FREE_MEMORY_OFFER},
    )
    assert len(verified["copies"]) == 1
    assert verified["copies"][0]["owner_verified"] is True
    assert verified["unavailable_count"] == 0
