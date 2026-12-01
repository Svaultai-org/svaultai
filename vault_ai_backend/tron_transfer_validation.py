"""Validate the actual TRON protobuf bytes before a USDT transfer is signed.

The provider's JSON review fields and txID are not authority: the signing key
signs SHA-256(raw_data_hex).  Decode that exact byte string with a deliberately
narrow protocol allowlist so a provider cannot substitute another contract call.
Field numbers follow tronprotocol/protocol core/Tron.proto and
core/contract/smart_contract.proto.
"""

from __future__ import annotations

import hashlib
from typing import Any


_ANY_TYPE = b"type.googleapis.com/protocol.TriggerSmartContract"
_TRANSFER_SELECTOR = bytes.fromhex("a9059cbb")
_MAX_RAW_BYTES = 4096


class UnsafeTronTransfer(ValueError):
    """The provider or caller supplied bytes outside the approved transfer."""


def _read_varint(data: bytes, offset: int) -> tuple[int, int]:
    start = offset
    value = 0
    for index in range(10):
        if offset >= len(data):
            raise UnsafeTronTransfer("truncated protobuf varint")
        byte = data[offset]
        offset += 1
        value |= (byte & 0x7f) << (7 * index)
        if byte < 0x80:
            if index == 9 and byte > 1:
                raise UnsafeTronTransfer("protobuf varint overflow")
            if offset - start > 1 and value < (1 << (7 * index)):
                raise UnsafeTronTransfer("noncanonical protobuf varint")
            return value, offset
    raise UnsafeTronTransfer("protobuf varint overflow")


def _fields(data: bytes, allowed: dict[int, int]) -> dict[int, list[Any]]:
    result: dict[int, list[Any]] = {}
    offset = 0
    while offset < len(data):
        tag, offset = _read_varint(data, offset)
        field, wire_type = tag >> 3, tag & 7
        if field not in allowed or allowed[field] != wire_type:
            raise UnsafeTronTransfer("unexpected protobuf field")
        if field in result:
            raise UnsafeTronTransfer("duplicate protobuf field")
        if wire_type == 0:
            value, offset = _read_varint(data, offset)
        else:
            size, offset = _read_varint(data, offset)
            if size > len(data) - offset:
                raise UnsafeTronTransfer("truncated protobuf field")
            value = data[offset:offset + size]
            offset += size
        result[field] = [value]
    return result


def _one(fields: dict[int, list[Any]], field: int, default: Any = None) -> Any:
    return fields[field][0] if field in fields else default


def _decode(raw_hex: str) -> dict[str, Any]:
    if not isinstance(raw_hex, str) or len(raw_hex) > _MAX_RAW_BYTES * 2:
        raise UnsafeTronTransfer("invalid raw transaction length")
    try:
        raw_bytes = bytes.fromhex(raw_hex)
    except ValueError as exc:
        raise UnsafeTronTransfer("invalid raw transaction hex") from exc
    if not raw_bytes or len(raw_bytes) > _MAX_RAW_BYTES:
        raise UnsafeTronTransfer("invalid raw transaction length")
    # Transaction.raw: ref block, expiry, exactly one contract, timestamp, fee.
    raw = _fields(raw_bytes, {1: 2, 3: 0, 4: 2, 8: 0, 11: 2, 14: 0, 18: 0})
    ref_bytes = _one(raw, 1)
    ref_hash = _one(raw, 4)
    expiration = _one(raw, 8)
    contract_bytes = _one(raw, 11)
    timestamp = _one(raw, 14)
    fee_limit = _one(raw, 18)
    if (not isinstance(ref_bytes, bytes) or len(ref_bytes) != 2
            or not isinstance(ref_hash, bytes) or len(ref_hash) != 8
            or not isinstance(contract_bytes, bytes)
            or not isinstance(timestamp, int) or timestamp <= 0
            or not isinstance(expiration, int) or expiration <= timestamp
            or not isinstance(fee_limit, int) or fee_limit <= 0):
        raise UnsafeTronTransfer("incomplete TRON transaction")

    contract = _fields(contract_bytes, {1: 0, 2: 2, 5: 0})
    if (_one(contract, 1) != 31 or _one(contract, 5, 0) != 0
            or not isinstance(_one(contract, 2), bytes)):
        raise UnsafeTronTransfer("unexpected TRON contract or permission")
    any_value = _fields(_one(contract, 2), {1: 2, 2: 2})
    if _one(any_value, 1) != _ANY_TYPE or not isinstance(_one(any_value, 2), bytes):
        raise UnsafeTronTransfer("unexpected TRON contract payload")
    trigger = _fields(_one(any_value, 2), {1: 2, 2: 2, 3: 0, 4: 2, 5: 0, 6: 0})
    owner = _one(trigger, 1)
    token = _one(trigger, 2)
    call_data = _one(trigger, 4)
    if (not isinstance(owner, bytes) or len(owner) != 21 or owner[0] != 0x41
            or not isinstance(token, bytes) or len(token) != 21 or token[0] != 0x41
            or not isinstance(call_data, bytes) or len(call_data) != 68
            or call_data[:4] != _TRANSFER_SELECTOR
            or call_data[4:16] != b"\0" * 12
            or _one(trigger, 3, 0) != 0
            or _one(trigger, 5, 0) != 0
            or _one(trigger, 6, 0) != 0):
        raise UnsafeTronTransfer("unexpected TRON transfer action")
    amount = int.from_bytes(call_data[36:], "big")
    if amount <= 0:
        raise UnsafeTronTransfer("zero TRON transfer")
    return {
        "txid": hashlib.sha256(raw_bytes).hexdigest(),
        "raw_hex": raw_bytes.hex(),
        "owner": owner.hex(),
        "token": token.hex(),
        "destination": call_data[16:36].hex(),
        "amount": amount,
        "fee_limit": fee_limit,
        "expiration": expiration,
        "timestamp": timestamp,
        "ref_bytes": ref_bytes.hex(),
        "ref_hash": ref_hash.hex(),
        "data": call_data.hex(),
    }


def _hex_equal(value: Any, expected: str) -> bool:
    return isinstance(value, str) and value.lower() == expected


def _json_matches_bytes(raw_data: Any, decoded: dict[str, Any]) -> bool:
    if not isinstance(raw_data, dict):
        return False
    contracts = raw_data.get("contract")
    if not isinstance(contracts, list) or len(contracts) != 1:
        return False
    contract = contracts[0]
    if not isinstance(contract, dict) or contract.get("type") != "TriggerSmartContract":
        return False
    parameter = contract.get("parameter")
    if not isinstance(parameter, dict) or parameter.get("type_url") != _ANY_TYPE.decode():
        return False
    value = parameter.get("value")
    if not isinstance(value, dict):
        return False
    try:
        return (
            _hex_equal(raw_data.get("ref_block_bytes"), decoded["ref_bytes"])
            and _hex_equal(raw_data.get("ref_block_hash"), decoded["ref_hash"])
            and int(raw_data.get("expiration")) == decoded["expiration"]
            and int(raw_data.get("timestamp")) == decoded["timestamp"]
            and int(raw_data.get("fee_limit")) == decoded["fee_limit"]
            and _hex_equal(value.get("owner_address"), decoded["owner"])
            and _hex_equal(value.get("contract_address"), decoded["token"])
            and _hex_equal(value.get("data"), decoded["data"])
            and int(value.get("call_value", 0)) == 0
            and int(value.get("call_token_value", 0)) == 0
            and int(value.get("token_id", 0)) == 0
        )
    except (TypeError, ValueError):
        return False


def validate_unsigned_transfer(
    transaction: dict[str, Any], *, txid: str, raw_hex: str,
    owner_hex: str, token_hex: str, destination_evm_hex: str,
    amount: int, fee_limit: int,
) -> dict[str, Any]:
    decoded = _decode(raw_hex)
    if (not isinstance(transaction, dict)
            or not _hex_equal(txid, decoded["txid"])
            or not _hex_equal(transaction.get("txID"), decoded["txid"])
            or not _hex_equal(transaction.get("raw_data_hex"), decoded["raw_hex"])
            or not _json_matches_bytes(transaction.get("raw_data"), decoded)
            or decoded["owner"] != owner_hex.lower()
            or decoded["token"] != token_hex.lower()
            or decoded["destination"] != destination_evm_hex.lower()
            or decoded["amount"] != amount
            or decoded["fee_limit"] != fee_limit):
        raise UnsafeTronTransfer("TRON draft differs from requested transfer")
    return decoded


def validate_signed_transfer(
    transaction: dict[str, Any], *, expected_txid: str,
) -> None:
    decoded = _decode(transaction.get("raw_data_hex"))
    if (not _hex_equal(transaction.get("txID"), decoded["txid"])
            or not _hex_equal(expected_txid, decoded["txid"])
            or not _json_matches_bytes(transaction.get("raw_data"), decoded)):
        raise UnsafeTronTransfer("signed TRON bytes differ from validated draft")
