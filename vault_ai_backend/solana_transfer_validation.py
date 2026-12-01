"""Bind a signed SOL transfer to the exact message issued by the draft.

The app signs one legacy System Program transfer message.  Store a keyed
commitment to that canonical message so ciphertext-first drafts can be checked
without persisting the wallet address, recipient, or amount in readable form.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import hmac

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


_DOMAIN = b"svaultai/solana-draft-message/v1\x00"
_MAX_WIRE_BYTES = 1232


class InvalidSolanaDraftTransaction(ValueError):
    """The signed wire transaction differs from its server-issued draft."""


def message_commitment(message: bytes) -> bytes:
    if not isinstance(message, bytes) or not message:
        raise ValueError("Solana draft message is required")
    # VAULT_SESSION_SECRET is required and stable across all production workers.
    from auth_local import _get_secret
    return hmac.new(_get_secret(), _DOMAIN + message, hashlib.sha256).digest()


def verify_signed_transfer(signed_transaction_base64: str,
                           expected_commitment: bytes | None) -> None:
    if not isinstance(signed_transaction_base64, str):
        raise InvalidSolanaDraftTransaction("missing signed transaction")
    if len(signed_transaction_base64) > 4 * ((_MAX_WIRE_BYTES + 2) // 3):
        raise InvalidSolanaDraftTransaction("oversized signed transaction")
    try:
        wire = base64.b64decode(signed_transaction_base64, validate=True)
    except (ValueError, binascii.Error) as exc:
        raise InvalidSolanaDraftTransaction("invalid transaction encoding") from exc
    # The current client emits exactly one signature followed by the legacy
    # message. Reject compact-u16 alternatives, versioned messages, extra
    # signatures, and all modified instructions by exact commitment match.
    if len(wire) < 66 or len(wire) > _MAX_WIRE_BYTES or wire[0] != 1:
        raise InvalidSolanaDraftTransaction("unexpected transaction envelope")
    signature = wire[1:65]
    message = wire[65:]
    if not message or message[0] != 1:
        raise InvalidSolanaDraftTransaction("unexpected message version")
    if not isinstance(expected_commitment, bytes) or len(expected_commitment) != 32:
        raise InvalidSolanaDraftTransaction("unbound or expired draft")
    if not hmac.compare_digest(message_commitment(message), expected_commitment):
        raise InvalidSolanaDraftTransaction("signed message differs from draft")
    # A canonical SOL transfer always has its fee-paying signer as the first
    # account key: header (3 bytes), key count (1), public key (32).
    public_key = message[4:36]
    if len(public_key) != 32:
        raise InvalidSolanaDraftTransaction("missing fee-paying signer")
    try:
        Ed25519PublicKey.from_public_bytes(public_key).verify(signature, message)
    except (InvalidSignature, ValueError) as exc:
        raise InvalidSolanaDraftTransaction("invalid Solana signer") from exc
