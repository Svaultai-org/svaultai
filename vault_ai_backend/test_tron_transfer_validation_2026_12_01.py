"""A provider response must match the transfer before the user signs it."""

import hashlib
from unittest import mock

import pytest
from fastapi import HTTPException

from tron_rpc import (
    REASON_DRAFT_BUILD_FAILED, TronRpcError,
    hex_to_tron_address, tron_create_trc20_transfer_at_url,
)
from tron_transfer_validation import UnsafeTronTransfer, validate_signed_transfer


OWNER = "41" + "11" * 20
TOKEN = "41" + "22" * 20
DEST = "33" * 20
AMOUNT = 1_250_000
FEE = 100_000_000


def _varint(value):
    encoded = bytearray()
    while value >= 128:
        encoded.append((value & 127) | 128)
        value >>= 7
    encoded.append(value)
    return bytes(encoded)


def _num(field, value):
    return _varint(field << 3) + _varint(value)


def _blob(field, value):
    return _varint((field << 3) | 2) + _varint(len(value)) + value


def _provider_response(*, owner=OWNER, token=TOKEN, dest=DEST,
                       amount=AMOUNT, fee=FEE, extra_contract=b""):
    data = bytes.fromhex("a9059cbb" + "00" * 12 + dest) + amount.to_bytes(32, "big")
    trigger = (_blob(1, bytes.fromhex(owner))
               + _blob(2, bytes.fromhex(token)) + _blob(4, data))
    any_value = (_blob(1, b"type.googleapis.com/protocol.TriggerSmartContract")
                 + _blob(2, trigger))
    contract = _num(1, 31) + _blob(2, any_value)
    raw = (_blob(1, bytes.fromhex("abcd"))
           + _blob(4, bytes.fromhex("0123456789abcdef"))
           + _num(8, 1_800_000_060_000)
           + _blob(11, contract) + extra_contract
           + _num(14, 1_800_000_000_000) + _num(18, fee))
    txid = hashlib.sha256(raw).hexdigest()
    tx = {
        "txID": txid,
        "raw_data_hex": raw.hex(),
        "raw_data": {
            "ref_block_bytes": "abcd",
            "ref_block_hash": "0123456789abcdef",
            "expiration": 1_800_000_060_000,
            "timestamp": 1_800_000_000_000,
            "fee_limit": fee,
            "contract": [{
                "type": "TriggerSmartContract",
                "parameter": {
                    "type_url": "type.googleapis.com/protocol.TriggerSmartContract",
                    "value": {
                        "owner_address": owner,
                        "contract_address": token,
                        "data": data.hex(),
                    },
                },
            }],
        },
    }
    return {"result": {"result": True}, "transaction": tx}


def _draft(response):
    with mock.patch("tron_rpc._post_tron_json", return_value=response):
        return tron_create_trc20_transfer_at_url(
            "https://provider.example", "", contract_address_b58=hex_to_tron_address(TOKEN),
            owner_address_b58=hex_to_tron_address(OWNER),
            destination_address_b58=hex_to_tron_address("41" + DEST),
            amount_base_units=AMOUNT, fee_limit_sun=FEE,
        )


def test_valid_provider_transaction_is_accepted():
    response = _provider_response()
    draft = _draft(response)
    assert draft["txID"] == response["transaction"]["txID"]
    signed = {**draft["unsignedTransaction"], "signature": ["ab" * 65]}
    validate_signed_transfer(signed, expected_txid=draft["txID"])


@pytest.mark.parametrize("change", [
    {"dest": "44" * 20},
    {"amount": AMOUNT + 1},
    {"token": "41" + "44" * 20},
    {"owner": "41" + "44" * 20},
    {"fee": FEE * 2},
    {"extra_contract": _blob(11, _num(1, 31))},
])
def test_provider_cannot_substitute_its_own_action(change):
    response = _provider_response(**change)
    with pytest.raises(TronRpcError) as caught:
        _draft(response)
    assert caught.value.code == REASON_DRAFT_BUILD_FAILED


def test_provider_cannot_mislabel_txid_or_json():
    response = _provider_response()
    response["transaction"]["txID"] = "a" * 64
    with pytest.raises(TronRpcError):
        _draft(response)

    response = _provider_response()
    response["transaction"]["raw_data"]["contract"][0]["parameter"]["value"]["data"] = "deadbeef"
    with pytest.raises(TronRpcError):
        _draft(response)


def test_broadcast_cannot_replace_validated_raw_bytes():
    original = _provider_response()["transaction"]
    changed = _provider_response(dest="44" * 20)["transaction"]
    signed = {**changed, "txID": original["txID"], "signature": ["ab" * 65]}
    with pytest.raises(UnsafeTronTransfer):
        validate_signed_transfer(signed, expected_txid=original["txID"])


def test_broadcast_route_rejects_changed_bytes_before_claim():
    from routes import crypto_wallet_routes as routes
    from routes.crypto_wallet_routes import SendBroadcastPayload

    original = _provider_response()["transaction"]
    changed = _provider_response(dest="44" * 20)["transaction"]
    signed = {**changed, "txID": original["txID"], "signature": ["ab" * 65]}
    draft = {
        "server_txid_hex": original["txID"], "consumed": False,
    }
    with (mock.patch("vault_config.tron_enabled", return_value=True),
          mock.patch("vault_config.tron_send_enabled", return_value=True),
          mock.patch("vault_config.tron_send_paused", return_value=False),
          mock.patch.object(routes, "_check_tron_broadcast_rate_limit", return_value=None),
          mock.patch.object(routes._tron_store, "load_draft_readonly", return_value=(draft, None)),
          mock.patch.object(routes._tron_store, "claim_draft") as claim):
        with pytest.raises(HTTPException) as caught:
            routes._tron_broadcast_dispatch(
                "USDT_TRC20",
                SendBroadcastPayload(signedTransaction=signed, draftId="a" * 32),
                {"vault_id": "test-vault"},
            )
    assert caught.value.status_code == 422
    assert caught.value.detail["wallet_engine"] == "signed_tx_bytes_mismatch"
    claim.assert_not_called()
