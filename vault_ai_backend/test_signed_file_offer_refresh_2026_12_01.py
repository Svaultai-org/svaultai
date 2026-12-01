"""A repaired vault can gain file offers without another OPAQUE login."""

from unittest import mock

import pytest
from fastapi import HTTPException, Response
from starlette.requests import Request

import auth_local
from routes import vault_metadata_migration_routes as routes


class _Connection:
    def __init__(self):
        self.commits = 0
        self.rollbacks = 0
        self.closed = False

    def cursor(self):
        return object()

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        self.closed = True


def _request(token: str, *, private_chat: bool = False) -> Request:
    headers = [
        (b"authorization", f"Bearer {token}".encode()),
        (b"x-svaultai-pin-free-read-offers", b"1"),
        (b"x-svaultai-file-v2-reader", b"1"),
    ]
    if private_chat:
        headers.append((b"x-svaultai-pin-free-private-chat", b"1"))
    return Request({
        "type": "http", "method": "POST",
        "path": "/vault/metadata-migration/files/refresh-offers",
        "headers": headers,
    })


@pytest.fixture(autouse=True)
def _secret(monkeypatch):
    monkeypatch.setenv("VAULT_SESSION_SECRET", "s" * 48)
    monkeypatch.setenv("VAULTAI_SIGNED_READ_OFFERS_ENABLED", "true")
    auth_local.reset_secret_for_tests()
    yield
    auth_local.reset_secret_for_tests()


def _signed_item_token() -> str:
    original = auth_local._format_token(bytes.fromhex("11" * 16))
    return auth_local.sign_opaque_read_offer_token(
        original, auth_local.PIN_FREE_ITEM_READ_OFFER,
    )


def _principal() -> auth_local.SessionPrincipal:
    return {
        "vault_id": "11111111-1111-1111-1111-111111111111",
        "vault_name": "", "token_id": "11111111-1111-1111-1111-111111111111",
        "device_id": "synthetic-device", "file_v2_reader_capable": True,
        "pin_free_read_offers": auth_local.PIN_FREE_ITEM_READ_OFFER,
    }


def test_upgrade_requires_an_existing_signed_opaque_read_offer():
    old = _signed_item_token()
    renewed = auth_local.upgrade_opaque_read_offer_token(old, 7)
    assert auth_local._parse_token_claims(renewed) == (bytes.fromhex("11" * 16), 7)
    with pytest.raises(ValueError):
        auth_local.upgrade_opaque_read_offer_token(
            auth_local._format_token(bytes.fromhex("11" * 16)), 7,
        )
    with pytest.raises(ValueError):
        auth_local.upgrade_opaque_read_offer_token(old, 6)


def test_refresh_uses_proof_and_fresh_readiness_checks(monkeypatch):
    old = _signed_item_token()
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "pin_free_v2_file_reader_enabled", lambda: True)
    with mock.patch.object(routes, "require_recent_zk_proof_on_cursor") as require, \
         mock.patch.object(routes, "consume_recent_zk_proof_on_cursor") as consume, \
         mock.patch.object(routes, "_pin_free_legacy_file_list_ready", return_value=True) as listed, \
         mock.patch.object(routes, "_pin_free_legacy_file_download_ready", return_value=True) as downloadable:
        response = Response()
        result = routes.refresh_file_offers_after_repair(
            routes.FileOfferRefreshRequest(zk_proof_token="synthetic-proof"),
            _request(old), response, _principal(),
        )
    assert auth_local._parse_token_claims(result["session_token"]) == (
        bytes.fromhex("11" * 16), 7,
    )
    assert result["pin_free_legacy_file_list"] is True
    assert result["pin_free_legacy_file_download"] is True
    assert response.headers["Cache-Control"] == "no-store"
    assert connection.commits == 1 and connection.rollbacks == 0
    assert connection.closed
    require.assert_called_once()
    consume.assert_called_once()
    listed.assert_called_once()
    downloadable.assert_called_once()


def test_incomplete_repair_does_not_consume_proof_or_grant_file_access(monkeypatch):
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "pin_free_v2_file_reader_enabled", lambda: True)
    with mock.patch.object(routes, "require_recent_zk_proof_on_cursor"), \
         mock.patch.object(routes, "consume_recent_zk_proof_on_cursor") as consume, \
         mock.patch.object(routes, "_pin_free_legacy_file_list_ready", return_value=False):
        with pytest.raises(HTTPException) as exc:
            routes.refresh_file_offers_after_repair(
                routes.FileOfferRefreshRequest(zk_proof_token="synthetic-proof"),
                _request(_signed_item_token()), Response(), _principal(),
            )
    assert exc.value.status_code == 409
    assert connection.commits == 0 and connection.rollbacks == 1
    consume.assert_not_called()


def test_private_chat_offer_uses_the_same_repaired_file_checks(monkeypatch):
    for flag in (
        "VAULTAI_SIGNED_PRIVATE_CHAT_ENABLED",
        "VAULTAI_ZK_GENERAL_CHAT_ENABLED",
        "VAULTAI_ZK_PRIVATE_MEDIA_ENABLED",
        "VAULTAI_ZK_PRIVATE_LEGACY_MEDIA_ENABLED",
        "VAULTAI_ZK_LEGACY_EXPORT_ENABLED",
    ):
        monkeypatch.setenv(flag, "true")
    monkeypatch.setattr(routes, "get_db", _Connection)
    monkeypatch.setattr(routes, "pin_free_v2_file_reader_enabled", lambda: True)
    with mock.patch.object(routes, "require_recent_zk_proof_on_cursor"), \
         mock.patch.object(routes, "consume_recent_zk_proof_on_cursor"), \
         mock.patch.object(routes, "_pin_free_legacy_file_list_ready", return_value=True), \
         mock.patch.object(routes, "_pin_free_legacy_file_download_ready", return_value=True):
        result = routes.refresh_file_offers_after_repair(
            routes.FileOfferRefreshRequest(zk_proof_token="synthetic-proof"),
            _request(_signed_item_token(), private_chat=True),
            Response(), _principal(),
        )
    assert result["pin_free_private_chat_signed"] is True
    assert auth_local._parse_token_claims(result["session_token"])[1] == 519
