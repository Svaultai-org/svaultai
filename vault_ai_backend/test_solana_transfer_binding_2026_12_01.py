"""A signed SOL wire transaction must match its issued draft message."""

import base64
from unittest import mock

import pytest
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat
from fastapi import HTTPException

import auth_local
from solana_rpc import _base58_encode_bytes, build_sol_transfer_message_bytes
from solana_transfer_validation import (
    InvalidSolanaDraftTransaction, message_commitment, verify_signed_transfer,
)


@pytest.fixture(autouse=True)
def _test_secret(monkeypatch):
    monkeypatch.setenv("VAULT_SESSION_SECRET", "s" * 48)
    auth_local.reset_secret_for_tests()
    yield
    auth_local.reset_secret_for_tests()


def _signed_transfer(*, amount=1_000_000, destination=None, blockhash=None):
    key = Ed25519PrivateKey.from_private_bytes(b"a" * 32)
    sender = key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)
    message = build_sol_transfer_message_bytes(
        from_address_b58=_base58_encode_bytes(sender),
        to_address_b58=_base58_encode_bytes(destination or b"b" * 32),
        lamports=amount,
        recent_blockhash_b58=_base58_encode_bytes(blockhash or b"c" * 32),
    )
    wire = bytes([1]) + key.sign(message) + message
    return base64.b64encode(wire).decode("ascii"), message


def test_valid_signed_transfer_matches_opaque_draft_commitment():
    signed, message = _signed_transfer()
    verify_signed_transfer(signed, message_commitment(message))


@pytest.mark.parametrize("change", [
    {"destination": b"d" * 32},
    {"amount": 2_000_000},
    {"blockhash": b"e" * 32},
])
def test_changed_transfer_fields_are_rejected(change):
    _, intended_message = _signed_transfer()
    signed, _ = _signed_transfer(**change)
    with pytest.raises(InvalidSolanaDraftTransaction):
        verify_signed_transfer(signed, message_commitment(intended_message))


def test_invalid_signature_and_missing_commitment_are_rejected():
    signed, message = _signed_transfer()
    wire = bytearray(base64.b64decode(signed))
    wire[1] ^= 1
    with pytest.raises(InvalidSolanaDraftTransaction):
        verify_signed_transfer(base64.b64encode(wire).decode(), message_commitment(message))
    with pytest.raises(InvalidSolanaDraftTransaction):
        verify_signed_transfer(signed, None)


def test_versioned_or_extra_instruction_message_is_rejected():
    signed, message = _signed_transfer()
    wire = bytearray(base64.b64decode(signed))
    wire[65] = 0x80
    with pytest.raises(InvalidSolanaDraftTransaction):
        verify_signed_transfer(base64.b64encode(wire).decode(), message_commitment(message))

    # Even a valid Ed25519 signature for a message with an extra byte cannot
    # match the commitment to the canonical single-instruction draft.
    key = Ed25519PrivateKey.from_private_bytes(b"a" * 32)
    extra = message + b"\x00"
    altered = base64.b64encode(bytes([1]) + key.sign(extra) + extra).decode()
    with pytest.raises(InvalidSolanaDraftTransaction):
        verify_signed_transfer(altered, message_commitment(message))


def test_route_rejects_different_signed_message_before_claim():
    from routes import crypto_wallet_routes as routes
    from routes.crypto_wallet_routes import SendBroadcastPayload

    signed, _ = _signed_transfer(amount=2_000_000)
    _, intended = _signed_transfer()
    draft = {
        "consumed": False,
        "message_commitment": message_commitment(intended),
    }
    with (mock.patch("vault_config.solana_enabled", return_value=True),
          mock.patch("vault_config.solana_send_enabled", return_value=True),
          mock.patch("vault_config.solana_send_paused", return_value=False),
          mock.patch.object(routes, "_check_solana_broadcast_rate_limit", return_value=None),
          mock.patch.object(routes._solana_store, "load_draft_readonly", return_value=(draft, None)),
          mock.patch.object(routes._solana_store, "claim_draft") as claim):
        with pytest.raises(HTTPException) as caught:
            routes._solana_broadcast_dispatch(
                "SOL",
                SendBroadcastPayload(signedTransaction=signed, draftId="a" * 32),
                {"vault_id": "test-vault"},
            )
    assert caught.value.status_code == 422
    assert caught.value.detail["wallet_engine"] == "signed_tx_draft_mismatch"
    claim.assert_not_called()
