

from __future__ import annotations

import json
import logging
import os
import re
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from typing import Any, Optional

from fastapi import APIRouter, Depends, HTTPException, Query, Request
from pydantic import BaseModel, Field

from crypto_wallet_schemas import (
    ASSET_ROLLOUT_PHASE,
    BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    ENGINE_STATUS_DISABLED,
    ENGINE_STATUS_NOT_READY,
    ENGINE_STATUS_UNSUPPORTED,
    KEY_ORIGIN_GENERATED_CLIENT_SIDE,
    SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
    SCHEMA_CRYPTO_WALLET_BALANCE_V1,
    SIGNING_MODE_CLIENT_SIDE,
    SPECIAL_DESIGN_ASSETS,
    WALLET_BALANCE_STATUS_AVAILABLE,
    WALLET_BALANCE_STATUS_UNAVAILABLE,
    WALLET_ENGINE_ASSETS,
    PlaintextKeyRejected,
    asset_is_wallet_engine_supported,
    engine_disabled_envelope,
    rejects_plaintext_secret,
)
from crypto_entitlement import require_crypto_entitlement
from device_gate import verify_trusted_device
from vault_config import (
    crypto_wallet_engine_enabled,
    ethereum_sepolia_rpc_url,
    ethereum_sepolia_token_contract,
    ethereum_sepolia_token_decimals,
    ethereum_sepolia_token_unit,
)

                                                                    
from vault_core import get_db
from psycopg2.extras import RealDictCursor


logger = logging.getLogger("crypto_wallet_routes")


router = APIRouter(tags=["crypto-wallet-engine"])


def _reject_legacy_wallet_write_when_v2_enabled() -> None:
    from zk_migration_flags import ZkMigrationFlags
    if ZkMigrationFlags.from_environment(os.environ).wallet_write_enabled:
        raise HTTPException(status_code=410, detail="legacy_wallet_write_disabled")


ITEM_TYPE_WALLET_ACCOUNT: str = "crypto_wallet_account"


import hashlib
import threading
import time as _time
from collections import deque


_MAINNET_SAFETY_LOCK = threading.Lock()
_MAINNET_BROADCAST_TIMES: dict[str, "deque[float]"] = {}


























_MAINNET_WALLET_INFLIGHT: set[tuple[str, str]] = set()


























_MAINNET_DRAFTS: dict[str, dict[str, Any]] = {}
_MAINNET_DRAFT_TTL_SECS: int = 300
_MAINNET_DRAFT_ID_RE = __import__("re").compile(
    r"^[A-Za-z0-9_-]{16,64}$",
)


_MAINNET_IDEMPOTENCY_CACHE: dict[tuple[str, str], dict[str, Any]] = {}
_IDEMPOTENCY_TTL_SECS: int = 24 * 60 * 60
_IDEMPOTENCY_KEY_RE = __import__("re").compile(r"^[A-Za-z0-9._\-]{8,128}$")


# 2026-07-13: shared-state backend for the mainnet safety primitives.
# In production this is the Postgres-backed
# `crypto_mainnet_control_store`, atomic across all workers and
# containers. Tests monkey-patch `_mainnet_store` on this module
# with a fake in-process backend so they exercise the routing paths
# without a live database.
import crypto_mainnet_control_store as _mainnet_store
# 2026-07-14 (Round 6 hardening): SOL + TRON control stores mirror the
# ETH pattern (register_draft → claim → consume → record_outcome).
# Same rebind trick from conftest.py — tests swap in an in-process
# FakeSolanaStore / FakeTronStore.
import crypto_solana_control_store as _solana_store
import crypto_tron_control_store as _tron_store


_SOLANA_SAFETY_LOCK = threading.Lock()
_SOLANA_BROADCAST_TIMES: dict[str, "deque[float]"] = {}
_SOLANA_IDEMPOTENCY_CACHE: dict[tuple[str, str], dict[str, Any]] = {}


_TRON_SAFETY_LOCK = threading.Lock()
_TRON_BROADCAST_TIMES: dict[str, "deque[float]"] = {}
_TRON_IDEMPOTENCY_CACHE: dict[tuple[str, str], dict[str, Any]] = {}


def reset_mainnet_safety_state_for_tests() -> None:


    with _MAINNET_SAFETY_LOCK:
        _MAINNET_BROADCAST_TIMES.clear()
        _MAINNET_IDEMPOTENCY_CACHE.clear()
        _MAINNET_WALLET_INFLIGHT.clear()
        _MAINNET_DRAFTS.clear()
    try:
        _mainnet_store.reset_for_tests()
    except Exception:
        pass


def _mainnet_lock_key(
    network_id: str, sender_address: str,
) -> tuple[str, str]:
    """Canonical lock key: (network_id, lowercase sender address).

    Uses the on-chain sender address as the concurrency identity so
    two vaults that happen to share nothing but a vault_id-space
    cannot collide, and so a hypothetical future multi-wallet-per-
    (vault, network) design would still lock at address granularity.
    Callers MUST derive `sender_address` from server-side wallet
    state (`_load_wallet_account_record_network(...).publicAddress`)
    — never from a caller-supplied `fromAddress` payload field.
    """
    addr_lower = (sender_address or "").strip().lower()
    return (network_id, addr_lower)


def _try_acquire_mainnet_wallet_lock(
    network_id: str, sender_address: str,
) -> Optional[str]:
    """Reserve the (network_id, sender_address) slot for a mainnet
    broadcast via the shared Postgres store. Returns the owner-safe
    `lock_token` on success (which the caller MUST pass back to
    `_release_mainnet_wallet_lock`). Returns None if another
    broadcast against the same on-chain sender is already in
    flight in ANY worker or container.

    Fails CLOSED — a store-side exception propagates so the route
    returns 500 rather than silently letting the broadcast through
    without the guarantee.
    """
    key = _mainnet_lock_key(network_id, sender_address)
    if not key[1]:
        return None
    return _mainnet_store.acquire_wallet_lock(
        network_id=network_id, sender_address=sender_address,
    )


def _release_mainnet_wallet_lock(
    network_id: str, sender_address: str, lock_token: str,
) -> None:
    """Release the (network_id, sender_address) mainnet-broadcast
    slot in the shared store. Owner-safe: the DB row is only
    removed if the caller's `lock_token` matches the one currently
    holding the slot, so a stale attempt after lease-expiry cannot
    delete a fresh acquire.
    """
    if not lock_token:
        return
    try:
        _mainnet_store.release_wallet_lock(
            network_id=network_id,
            sender_address=sender_address,
            lock_token=lock_token,
        )
    except Exception:



        logger.warning(
            "[WALLET-ENGINE] mainnet_wallet_lock_release_failed "
            "network=%s", network_id,
        )










def _purge_expired_drafts_locked(now: float) -> None:
    expired = [
        did for did, d in _MAINNET_DRAFTS.items()
        if d.get("expires_at", 0) <= now
    ]
    for did in expired:
        _MAINNET_DRAFTS.pop(did, None)


def _generate_draft_id() -> str:



    import secrets as _secrets
    return _secrets.token_urlsafe(24)


def _register_mainnet_draft(
    *,
    vault_id: str,
    network_id: str,
    asset: str,
    sender_address: str,
    destination_address: str,
    value_wei: int,
    data_hex: str,
    nonce: int,
    ciphertext_first_pair: Optional[tuple[bytes, bytes]] = None,
    gas_limit: int,
    gas_price: int,
    chain_id: int,
    transaction_to: str,
) -> Optional[str]:
    """Register a fresh mainnet send draft via the shared store.

    The Postgres store performs atomic per-`(network, sender)`
    single-active-draft enforcement using a transaction-scoped
    advisory lock, so a second concurrent draft for the same
    wallet — even on a different worker or container — returns
    None (draft-conflict) instead of both succeeding.

    Fails CLOSED: a store-side exception propagates so the caller
    returns 500. A silent None (draft-conflict) is never emitted
    for a DB error.
    """
    if ciphertext_first_pair is not None:
        payload_ct, sender_lh = ciphertext_first_pair
        from verified_assets import PAXG_ASSET, REGISTERED_TOKEN_ASSETS
        public_intent_fields = ({
            "asset": asset, "sender_address": sender_address,
            "destination_address": destination_address,
            "value_wei": int(value_wei), "data_hex": data_hex,
            "transaction_to": transaction_to,
        } if asset in REGISTERED_TOKEN_ASSETS else None)
        return _mainnet_store.register_draft_ciphertext_first(
            vault_id=str(vault_id),
            network_id=network_id,
            sender_address_lookup_hash=sender_lh,
            draft_payload_ciphertext=payload_ct,
            nonce=int(nonce),
            gas_limit=int(gas_limit),
            gas_price=int(gas_price),
            chain_id=int(chain_id),
            ttl_secs=_MAINNET_DRAFT_TTL_SECS,
            **({("paxg_intent_fields" if asset == PAXG_ASSET else "kag_intent_fields"): public_intent_fields}
               if public_intent_fields is not None else {}),
        )
    return _mainnet_store.register_draft(
        vault_id=str(vault_id),
        network_id=network_id,
        sender_address=sender_address,
        asset=asset,
        destination_address=destination_address,
        value_wei=int(value_wei),
        data_hex=data_hex,
        nonce=int(nonce),
        gas_limit=int(gas_limit),
        gas_price=int(gas_price),
        chain_id=int(chain_id),
        transaction_to=transaction_to,
        ttl_secs=_MAINNET_DRAFT_TTL_SECS,
    )


def _validate_draft_id(raw: Optional[str]) -> Optional[str]:



    if raw is None:
        return None
    candidate = str(raw).strip()
    if not candidate:
        return None
    if not _MAINNET_DRAFT_ID_RE.match(candidate):
        return None
    return candidate


def _load_mainnet_draft_readonly(
    *,
    draft_id: str,
    vault_id: str,
    network_id: str,
) -> tuple[Optional[dict[str, Any]], Optional[str]]:
    """SELECT-only draft fetch. Does NOT mutate state. Used to load
    the draft's fields BEFORE running signed-transaction
    verification so that a mismatched signed tx cannot burn a
    legitimate draft.
    """
    return _mainnet_store.load_draft_readonly(
        draft_id=draft_id,
        vault_id=str(vault_id),
        network_id=network_id,
    )


def _claim_mainnet_draft(
    *,
    draft_id: str,
    vault_id: str,
    network_id: str,
    lease_secs: int = 60,
) -> tuple[Optional[str], Optional[str]]:
    """Atomically transition a draft ACTIVE -> CLAIMED.

    Returns (claim_token, None) on success or (None, error_code)
    with one of: `unknown_or_expired_draft`, `draft_vault_mismatch`,
    `draft_network_mismatch`, `draft_already_consumed`, or
    `draft_already_claimed`. Owner-safe: the returned claim_token
    is the ONLY way to subsequently release or consume the draft.
    """
    return _mainnet_store.claim_draft(
        draft_id=draft_id,
        vault_id=str(vault_id),
        network_id=network_id,
        lease_secs=int(lease_secs),
    )


def _release_claimed_mainnet_draft(
    *, draft_id: str, claim_token: str,
) -> bool:
    """Owner-safe transition CLAIMED -> ACTIVE. Called on structural
    or cryptographic signed-transaction verification failure
    BEFORE any RPC broadcast — the caller can then re-sign against
    the same draft with the correct fields and retry."""
    try:
        return _mainnet_store.release_claimed_draft(
            draft_id=draft_id, claim_token=claim_token,
        )
    except Exception:
        logger.warning(
            "[WALLET-ENGINE] mainnet_draft_release_failed "
            "draft=%s",
            (draft_id or "")[:16],
        )
        return False


def _consume_claimed_mainnet_draft(
    *, draft_id: str, claim_token: str, local_tx_hash: str,
) -> bool:
    """Owner-safe transition CLAIMED -> CONSUMED (outcome pending).
    Records the local keccak256 hash of the raw signed transaction
    so future retries can identify which transaction was (or may
    have been) submitted even if the RPC broadcast times out
    ambiguously. Leaves `claim_token` in place so the subsequent
    `_record_mainnet_broadcast_outcome` write can be owner-safe.
    """
    return _mainnet_store.consume_claimed_draft(
        draft_id=draft_id,
        claim_token=claim_token,
        local_tx_hash=local_tx_hash,
    )


def _record_mainnet_broadcast_outcome(
    *, draft_id: str, claim_token: str, outcome: str,
) -> bool:
    """Owner-safe, write-once persist of the terminal broadcast
    outcome onto a CONSUMED draft. Called immediately after the RPC
    call completes (success or failure) so a subsequent replay
    dispatches from the true outcome instead of blindly returning
    `already_submitted`. False return means the outcome was already
    recorded (or the claim_token no longer matches) -- the caller's
    envelope is still returned to the client; a stale worker cannot
    overwrite a fresh worker's terminal state.
    """
    return _mainnet_store.record_broadcast_outcome(
        draft_id=draft_id,
        claim_token=claim_token,
        outcome=outcome,
    )


# 2026-07-13 (canary hardening): number of `eth_getTransactionByHash`
# / `eth_getTransactionReceipt` polls we perform inside the broadcast
# HTTP request after the RPC's echoed hash but before we return the
# outcome. Total time-budget = _VISIBILITY_POLLS * _VISIBILITY_INTERVAL_S.
# Kept small so the broadcast HTTP request finishes well within any
# reasonable frontend timeout; a longer visibility check is delegated
# to the transaction-status endpoint the client polls afterwards.
_VISIBILITY_POLLS: int = 3
_VISIBILITY_INTERVAL_S: float = 0.4


def _mainnet_visibility_after_broadcast(
    *, rpc_url: str, local_tx_hash: str,
    max_polls: int = _VISIBILITY_POLLS,
    interval_s: float = _VISIBILITY_INTERVAL_S,
) -> tuple[bool, str]:
    """Bounded post-broadcast visibility check.

    Canary incident 2026-07-13: `eth_sendRawTransaction` returned a
    valid-shaped hash for the canary transaction but the transaction
    was never visible on Ethereum Mainnet. The old code took
    "RPC returned a hash" as sufficient evidence for `submitted`;
    that classification is now REJECTED.

    A transaction is `submitted` iff at least one Ethereum RPC returns
    non-null for `eth_getTransactionByHash(local_hash)` OR non-null
    for `eth_getTransactionReceipt(local_hash)`. If both stay null for
    the whole visibility window, the outcome is `submission_uncertain`
    and the client is told to keep checking. `submitted` is NEVER
    inferred from the RPC echo alone.

    Ambiguous RPC transport errors during visibility polling do not
    downgrade an already-observed transaction — but they DO leave the
    outcome uncertain if we never actually observed one.

    Returns:
        (visible: bool, reason: str)
            visible=True  → observed on RPC → caller records `submitted`
            visible=False → not yet observed within budget → caller records
                            `submission_uncertain`; `reason` is a short
                            non-sensitive token for the log line only.
    """
    from evm_rpc import (
        EvmRpcError, eth_get_transaction_by_hash_at_url,
        eth_get_transaction_receipt_at_url,
    )
    last_reason = "not_yet_visible"
    for attempt in range(max_polls):
        try:
            tx = eth_get_transaction_by_hash_at_url(
                rpc_url, local_tx_hash,
            )
        except EvmRpcError as exc:
            last_reason = f"by_hash_{exc.code}"
            tx = None
        if tx is not None:
            return True, "by_hash"
        try:
            receipt = eth_get_transaction_receipt_at_url(
                rpc_url, local_tx_hash,
            )
        except EvmRpcError as exc:
            last_reason = f"receipt_{exc.code}"
            receipt = None
        if receipt is not None:
            return True, "receipt"
        if attempt < max_polls - 1:
            _time.sleep(interval_s)
    return False, last_reason


def reset_solana_safety_state_for_tests() -> None:
    with _SOLANA_SAFETY_LOCK:
        _SOLANA_BROADCAST_TIMES.clear()
        _SOLANA_IDEMPOTENCY_CACHE.clear()


def reset_tron_safety_state_for_tests() -> None:
    with _TRON_SAFETY_LOCK:
        _TRON_BROADCAST_TIMES.clear()
        _TRON_IDEMPOTENCY_CACHE.clear()


def _hash_signed_tx(signed_tx_hex: str) -> str:


    return hashlib.sha256(
        (signed_tx_hex or "").encode("utf-8"),
    ).hexdigest()


def _now_secs() -> float:
    return _time.time()


def _purge_idempotency_cache_locked(now: float) -> None:

    expired = [
        k for k, v in _MAINNET_IDEMPOTENCY_CACHE.items()
        if v.get("expires_at", 0) <= now
    ]
    for k in expired:
        _MAINNET_IDEMPOTENCY_CACHE.pop(k, None)


def _check_mainnet_broadcast_rate_limit(
    vault_id: str,
) -> Optional[dict[str, Any]]:


    from vault_config import (
        ethereum_mainnet_broadcast_rate_limit,
        ethereum_mainnet_broadcast_rate_window_secs,
    )
    cap = ethereum_mainnet_broadcast_rate_limit()
    window = ethereum_mainnet_broadcast_rate_window_secs()
    if cap <= 0:
        return None
    now = _now_secs()
    horizon = now - window
    with _MAINNET_SAFETY_LOCK:
        events = _MAINNET_BROADCAST_TIMES.setdefault(vault_id, deque())
        while events and events[0] < horizon:
            events.popleft()
        if len(events) >= cap:
                                                                   
                                               
            oldest = events[0]
            retry_after = max(1, int(window - (now - oldest)) + 1)
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_rate_limited "
                "vault=%s count=%d retry_after=%ds",
                str(vault_id)[:8] + "…", len(events), retry_after,
            )
            return {
                "envelope": {
                    "wallet_engine": "rate_limited",
                    "status":        "rate_limited",
                    "network":       "Ethereum Mainnet",
                    "message": (
                        "Too many recent mainnet broadcast attempts. "
                        "Wait a moment before retrying."
                    ),
                    "retryAfterSeconds": retry_after,
                },
                "retry_after": retry_after,
            }
        events.append(now)
    return None


def _lookup_idempotent_broadcast(
    vault_id: str, idempotency_key: str, signed_tx_hex: str,
) -> tuple[Optional[dict[str, Any]], Optional[str]]:


    if not idempotency_key:
        return None, None
    sig_hash = _hash_signed_tx(signed_tx_hex)
    with _MAINNET_SAFETY_LOCK:
        _purge_idempotency_cache_locked(_now_secs())
        entry = _MAINNET_IDEMPOTENCY_CACHE.get(
            (vault_id, idempotency_key),
        )
        if entry is None:
            return None, None
        if entry.get("hash") != sig_hash:
            return None, "idempotency_conflict"
        return dict(entry.get("envelope") or {}), None


def _record_idempotent_broadcast(
    vault_id: str,
    idempotency_key: str,
    signed_tx_hex: str,
    envelope: dict[str, Any],
) -> None:
    if not idempotency_key:
        return
    with _MAINNET_SAFETY_LOCK:
        _MAINNET_IDEMPOTENCY_CACHE[(vault_id, idempotency_key)] = {
            "hash":       _hash_signed_tx(signed_tx_hex),
            "envelope":   dict(envelope),
            "expires_at": _now_secs() + _IDEMPOTENCY_TTL_SECS,
        }


def _validate_idempotency_key(raw: Optional[str]) -> Optional[str]:


    if raw is None:
        return None
    candidate = str(raw).strip()
    if not candidate:
        return None
    if not _IDEMPOTENCY_KEY_RE.match(candidate):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_idempotency_key",
                "message": (
                    "The idempotency key must be 8-128 chars from "
                    "[A-Za-z0-9._-]."
                ),
            },
        )
    return candidate


ALLOWED_NETWORKS_FOR_ASSET: dict[str, frozenset[str]] = {
    "ETH":        frozenset({"ethereum_sepolia"}),
    "USDT_ERC20": frozenset({"ethereum_sepolia"}),
    "USDC_ERC20": frozenset({"ethereum_sepolia"}),
}


WEI_PER_ETH: int = 10**18


ERC20_TOKEN_ASSETS: frozenset[str] = frozenset({
    "USDT_ERC20",
    "USDC_ERC20",
})

# Mainnet-only verified real assets must never expand the legacy Sepolia set.
MAINNET_ERC20_TOKEN_ASSETS = ERC20_TOKEN_ASSETS | frozenset({"PAXG_ERC20", "KAG_ERC20"})


def _mainnet_asset_gate(asset: str, capability: str):
    from verified_assets import new_asset_gate
    return new_asset_gate(_normalize_asset(asset), "ethereum_mainnet", capability)


def _paxg_rpc_fee_valid(gas_limit: Any, gas_price: Any, nonce: Any = 0) -> bool:
    # Closed new tokens only: malformed/zero RPC quantities cannot become a signed draft
    # or an apparent zero-cost fee quote. BIGINT-backed fields must fit the DB.
    return (
        isinstance(gas_limit, int) and not isinstance(gas_limit, bool)
        and 0 < gas_limit < 2**63
        and isinstance(gas_price, int) and not isinstance(gas_price, bool)
        and 0 < gas_price < 2**256
        and isinstance(nonce, int) and not isinstance(nonce, bool)
        and 0 <= nonce < 2**63
    )


def _underlying_eth_asset(norm_asset: str) -> str:


    if norm_asset in ERC20_TOKEN_ASSETS:
        return "ETH"
    return norm_asset


def _is_token_asset(norm_asset: str) -> bool:
    return norm_asset in ERC20_TOKEN_ASSETS


class CreateWalletPayload(BaseModel):


    walletLabel:           str = Field(..., min_length=1, max_length=80)
    publicAddress:         str = Field(..., min_length=1, max_length=200)
    network:               str = Field(..., min_length=1, max_length=80)
    encryptedWalletSecret: str = Field(..., min_length=8, max_length=8192)
    restoreHeight:         Optional[int] = Field(default=None, ge=0)
    scannerMode:           Optional[str] = Field(
        default=None, max_length=40,
    )

    model_config = {"extra": "forbid"}


class SendDraftPayload(BaseModel):


    fromAddress:        str
    destinationAddress: str
    amountEth:          Optional[str] = None
    amountSol:          Optional[str] = None
    amountUsdt:         Optional[str] = None
    # ZK / ciphertext-first mode: when BOTH fields are supplied, the
    # server will persist the draft via register_draft_ciphertext_first
    # and no readable sender/destination/asset/amount/fee columns are
    # written. The server still receives the plaintext transaction
    # details transiently in-request (from the fields above) to run
    # gas / nonce / blockhash / RPC-side validation, but discards
    # them at end-of-request.
    draftPayloadCiphertext:      Optional[str] = None
    senderAddressLookupHash:     Optional[str] = None

    model_config = {"extra": "forbid"}

    def is_ciphertext_first(self) -> bool:
        return bool(
            self.draftPayloadCiphertext and self.senderAddressLookupHash
        )

    def reject_mixed_shape(self) -> None:
        one_present = bool(
            self.draftPayloadCiphertext or self.senderAddressLookupHash
        )
        both_present = self.is_ciphertext_first()
        if one_present and not both_present:
            raise HTTPException(
                status_code=400,
                detail={
                    "wallet_engine": "mixed_ciphertext_request",
                    "message": (
                        "Ciphertext-first mode requires BOTH "
                        "draftPayloadCiphertext and "
                        "senderAddressLookupHash. Supply both or "
                        "neither."
                    ),
                },
            )


def _decode_ciphertext_first_fields(
    payload: SendDraftPayload,
) -> Optional[tuple[bytes, bytes]]:
    """Return (draft_payload_ciphertext_bytes, sender_lookup_hash_bytes)
    when the payload is ciphertext-first; None otherwise. Raises
    HTTP 400 on malformed base64url or wrong-length hash.
    """
    if not payload.is_ciphertext_first():
        return None
    import base64 as _b64
    import binascii as _binascii
    try:
        pad_ct = payload.draftPayloadCiphertext + "=" * (
            -len(payload.draftPayloadCiphertext) % 4
        )
        pad_lh = payload.senderAddressLookupHash + "=" * (
            -len(payload.senderAddressLookupHash) % 4
        )
        ct = _b64.urlsafe_b64decode(pad_ct)
        lh = _b64.urlsafe_b64decode(pad_lh)
    except (_binascii.Error, ValueError):
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": "invalid_ciphertext_encoding",
                "message": "ciphertext / hash must be base64url",
            },
        )
    if len(lh) != 32:
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": "invalid_sender_lookup_hash",
                "message": "sender_address_lookup_hash must be 32 bytes",
            },
        )
    if len(ct) < 1 or len(ct) > 64 * 1024:
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": "invalid_draft_payload_ciphertext",
                "message": "draft_payload_ciphertext length out of range",
            },
        )
    return (ct, lh)


# 2026-07-14 (Round 10 — Max UX): payload for the fee-estimate
# endpoint used by the client's Max button. No amount is required —
# the endpoint returns the authoritative maximum network fee the
# server would authorize for a plain transfer to `destinationAddress`
# so the client can compute `available - fee` locally without
# creating a persisted draft first.
class SendFeeEstimatePayload(BaseModel):


    fromAddress:        str
    destinationAddress: str
    asset:              str
    # Exact token amount is required only by the new closed-issuer signing flow.
    # Existing ETH/USDT/USDC callers keep their original no-amount semantics.
    amountEth:          Optional[str] = None

    model_config = {"extra": "forbid"}


class SendBroadcastPayload(BaseModel):


    signedTransaction: Any
    idempotencyKey:    Optional[str] = None
    draftId:           Optional[str] = None

    model_config = {"extra": "forbid"}


def _refuse_plaintext_keys(payload: Any) -> None:
    try:
        if hasattr(payload, "model_dump"):
            scan_target = payload.model_dump()
        elif hasattr(payload, "dict"):
            scan_target = payload.dict()
        else:
            scan_target = payload
        rejects_plaintext_secret(scan_target)
    except PlaintextKeyRejected as exc:
        logger.warning(
            "[WALLET-ENGINE] refused plaintext-key fields=%s",
            sorted(set(exc.field_names)),
        )
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "plaintext_key_rejected",
                "message": (
                    "Crypto Wallet Engine routes refuse plaintext "
                    "private keys, seed phrases, recovery phrases, "
                    "or any other spendable-secret field. The "
                    "engine is non-custodial — encrypt the secret "
                    "client-side and send only the ciphertext."
                ),
                "rejectedFields": sorted(set(exc.field_names)),
            },
        )


def _engine_off_response() -> dict[str, Any]:
    return engine_disabled_envelope(status=ENGINE_STATUS_DISABLED)


def _unsupported_asset_response(asset: str) -> dict[str, Any]:
    body = engine_disabled_envelope(status=ENGINE_STATUS_UNSUPPORTED)
    body["asset"] = asset
    return body


def _not_ready_response(asset: str, capability: str) -> dict[str, Any]:
    body = engine_disabled_envelope(status=ENGINE_STATUS_NOT_READY)
    body["asset"] = asset
    body["capability"] = capability
    body["rolloutPhase"] = ASSET_ROLLOUT_PHASE.get(asset.strip().upper())
    return body


def _normalize_asset(asset: str) -> str:
    if not isinstance(asset, str):
        return ""
    return asset.strip().upper().replace("-", "_").replace(" ", "_")


def _is_slice2_live_asset(asset: str) -> bool:


    return asset == "ETH" or asset in ERC20_TOKEN_ASSETS


def _load_wallet_account_record(
    vault_id: str, asset: str,
) -> Optional[dict[str, Any]]:


    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT encrypted_data
              FROM vault_items
             WHERE vault_id = %s
               AND item_type = %s
               AND LOWER(service) = LOWER(%s)
               AND encrypted_data IS NOT NULL
             ORDER BY created_at DESC
             LIMIT 1
            """,
            (vault_id, ITEM_TYPE_WALLET_ACCOUNT, asset),
        )
        row = cur.fetchone()
        from zk_migration_flags import ZkMigrationFlags
        if ZkMigrationFlags.from_environment(os.environ).wallet_read_enabled:
            from evm_networks import NETWORK_ETHEREUM_SEPOLIA
            base_asset, _, requested_network = asset.partition(":")
            requested_network = requested_network or NETWORK_ETHEREUM_SEPOLIA
            cur.execute("""SELECT wallet_record_id,chain,network,asset,public_address,
              wallet_label,migration_state FROM wallet_v2_records
              WHERE vault_id=%s AND UPPER(asset)=UPPER(%s)
                AND migration_state='v2_verified'
              ORDER BY created_at DESC LIMIT 33""", (vault_id, base_asset))
            v2_rows = cur.fetchall()
            if len(v2_rows) > 32:
                raise HTTPException(409, detail="wallet_slot_inventory_ambiguous")
            matching_v2 = [candidate for candidate in v2_rows
                           if _record_matches_network(candidate["network"], requested_network)]
            if len(matching_v2) > 1 or (row is not None and matching_v2):
                # A verified V2 row must not be shadowed by an older row or
                # arbitrarily selected among duplicates for receive or send.
                raise HTTPException(409, detail="wallet_account_source_conflict")
            if row is None and matching_v2:
                v2 = matching_v2[0]
                return {"schema": "crypto_wallet_account_v2", "asset": v2["asset"],
                  "network": v2["network"], "walletLabel": v2["wallet_label"],
                  "publicAddress": v2["public_address"], "walletRecordId": v2["wallet_record_id"],
                  "keyOrigin": KEY_ORIGIN_GENERATED_CLIENT_SIDE,
                  "signingMode": SIGNING_MODE_CLIENT_SIDE,
                  "backupStatus": "wallet_v2_encrypted", "migrationState": v2["migration_state"]}
        if not row:
            return None
        try:
            return json.loads(row["encrypted_data"])
        except (json.JSONDecodeError, TypeError):
                                                                  
                                                                
            logger.warning(
                "[WALLET-ENGINE] malformed wallet-account row "
                "vault=%s asset=%s",
                str(vault_id)[:8] + "…", asset,
            )
            return None
    finally:
        conn.close()


def _insert_wallet_account_record(
    vault_id: str, asset: str, record: dict[str, Any],
) -> None:


    conn = get_db()
    try:
        cur = conn.cursor()
        cur.execute(
            """
            INSERT INTO vault_items
              (vault_id, item_type, service, encrypted_data)
            VALUES (%s, %s, %s, %s)
            """,
            (
                vault_id, ITEM_TYPE_WALLET_ACCOUNT, asset,
                json.dumps(record),
            ),
        )
        conn.commit()
    finally:
        conn.close()


def _service_key_for_network(asset: str, network_id: str) -> str:


    from evm_networks import NETWORK_ETHEREUM_SEPOLIA
    if network_id == NETWORK_ETHEREUM_SEPOLIA:
        return asset
    return f"{asset}:{network_id}"


def _load_wallet_account_record_network(
    vault_id: str, asset: str, network_id: str,
) -> Optional[dict[str, Any]]:


    service = _service_key_for_network(asset, network_id)
    record = _load_wallet_account_record(vault_id, service)
    if record is None:
        return None
                                                                    
                                                                 
    stored_network = (record.get("network") or "").strip()
    if stored_network and not _record_matches_network(
        stored_network, network_id,
    ):
        logger.warning(
            "[WALLET-ENGINE] record_network_mismatch "
            "vault=%s asset=%s requested=%s",
            str(vault_id)[:8] + "…", asset, network_id,
        )
        return None
    return record


def _record_matches_network(
    stored_network: str, requested_network_id: str,
) -> bool:


    from evm_networks import normalize_network_id
    requested = normalize_network_id(requested_network_id)
    stored = normalize_network_id(stored_network)
    if stored and requested:
        return stored == requested

    label = stored_network.strip().lower()
    if requested_network_id == NETWORK_SOLANA_MAINNET:
        return label in {
            "solana_mainnet", "solana mainnet", "solana",
        }
    if requested_network_id == NETWORK_TRON_MAINNET:
        return label in {
            "tron_mainnet", "tron mainnet", "tron",
        }
    if requested_network_id == NETWORK_MONERO_MAINNET:
        return label in {
            "monero_mainnet", "monero mainnet", "monero", "xmr",
        }
    return False


def _insert_wallet_account_record_network(
    vault_id: str, asset: str, network_id: str, record: dict[str, Any],
) -> None:


    service = _service_key_for_network(asset, network_id)
    _insert_wallet_account_record(vault_id, service, record)


def _summarize_for_listing(record: dict[str, Any]) -> dict[str, Any]:


    return {
        "schema":        SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":         record.get("asset"),
        "network":       record.get("network"),
        "walletLabel":   record.get("walletLabel"),
        "publicAddress": record.get("publicAddress"),
        "keyOrigin":     record.get("keyOrigin"),
        "signingMode":   record.get("signingMode"),
        "backupStatus":  record.get("backupStatus"),
    }


def _wallet_receive_source(record: dict[str, Any]) -> dict[str, Any]:
    """Bind a receive address to its encrypted backup for V2 clients."""
    if record.get("backupStatus") != "wallet_v2_encrypted":
        return {}
    return {
        "backupStatus": "wallet_v2_encrypted",
        "walletRecordId": record.get("walletRecordId"),
    }


def _wallet_v2_update_required(
    record: dict[str, Any], asset: str, network: str | None = None,
) -> dict[str, Any] | None:
    """Older encrypted-secret routes cannot read an MVK-wrapped V2 wallet.

    The record has already been selected for this vault and account slot by
    its caller. Never report that a verified private wallet is empty or needs
    recreation just because it has no older encryptedWalletSecret field.
    """
    if (record.get("schema") != "crypto_wallet_account_v2" or
            record.get("backupStatus") != "wallet_v2_encrypted" or
            record.get("migrationState") != "v2_verified" or
            not record.get("walletRecordId")):
        return None
    return {
        "status": "client_update_required",
        "wallet_engine": "client_update_required",
        "asset": asset,
        **({"network": network} if network is not None else {}),
        "message": (
            "Update SVaultAI to use this private wallet. "
            "Its encrypted backup remains saved."
        ),
    }


@router.get("/crypto/wallet/asset-catalog")
def get_asset_catalog(principal=Depends(require_crypto_entitlement)):
    from verified_assets import build_asset_catalog
    return build_asset_catalog()


@router.get("/crypto/wallet/assets")
def list_wallet_engine_assets(
    principal=Depends(verify_trusted_device),
):


    return {
        "wallet_engine": (
            "enabled" if crypto_wallet_engine_enabled() else "disabled"
        ),
        "assets": [
            {
                "asset":         a,
                "rolloutPhase":  ASSET_ROLLOUT_PHASE.get(a),
                "specialDesign": a in SPECIAL_DESIGN_ASSETS,
                                                                 
                "live":          _is_slice2_live_asset(a)
                                 and crypto_wallet_engine_enabled(),
            }
            for a in WALLET_ENGINE_ASSETS
        ],
    }


@router.get("/crypto/wallet/accounts")
def list_wallet_engine_accounts(
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        body = _engine_off_response()
        body["accounts"] = []
        return body

    vault_id = principal["vault_id"]
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """
            SELECT encrypted_data
              FROM vault_items
             WHERE vault_id = %s
               AND item_type = %s
             ORDER BY created_at DESC
            """,
            (vault_id, ITEM_TYPE_WALLET_ACCOUNT),
        )
        rows = cur.fetchall()
    finally:
        conn.close()

    accounts: list[dict[str, Any]] = []
    for row in rows:
        try:
            rec = json.loads(row["encrypted_data"])
        except (json.JSONDecodeError, TypeError):
            continue
        accounts.append(_summarize_for_listing(rec))
    return {
        "wallet_engine": "enabled",
        "accounts":      accounts,
    }


@router.get("/crypto/wallet/evm-networks")
def list_evm_networks(
    principal=Depends(verify_trusted_device),
):


    from evm_networks import (
        ALL_EVM_NETWORKS, network_config,
        is_receive_enabled, is_send_enabled,
    )
    entries: list[dict[str, Any]] = []
    for nid in ALL_EVM_NETWORKS:
        cfg = network_config(nid)
        if cfg is None:
            continue
        entries.append({
            "id":                nid,
            "displayName":       cfg.display_name,
            "chainId":           cfg.chain_id,
            "nativeAsset":       cfg.native_asset,
            "nativeUnit":        cfg.native_unit,
            "isTestnet":         cfg.is_testnet,
            "receiveEnabled":    is_receive_enabled(nid),
            "sendEnabled":       is_send_enabled(nid),
        })
    return {
        "wallet_engine": (
            "enabled" if crypto_wallet_engine_enabled() else "disabled"
        ),
        "networks": entries,
    }


@router.get("/crypto/wallet/features")
def get_wallet_features(
    principal=Depends(verify_trusted_device),
):


    from crypto_wallet_health import build_features_envelope
    return build_features_envelope()


class CryptoVaultChatClassifyRequest(BaseModel):
    message: str = Field(..., min_length=1, max_length=2000)


@router.post("/crypto/vault/chat/classify")
def classify_crypto_vault_chat(
    payload: CryptoVaultChatClassifyRequest,
    principal=Depends(verify_trusted_device),
):

    from crypto_vault_chat_control import classify_and_build
    result = classify_and_build(payload.message)

    try:
        logger = logging.getLogger("crypto_wallet_routes")
        logger.info(
            "crypto_vault_chat_classify intent=%s card_type=%s "
            "message_len=%d",
            result.get("intent"),
            result.get("card", {}).get("cardType"),
            len(payload.message),
        )
    except Exception:
        pass
    return result


class VaultChatClassifyRequest(BaseModel):
    message: str = Field(..., min_length=1, max_length=2000)


@router.post("/vault/chat/classify")
def classify_vault_chat(
    payload: VaultChatClassifyRequest,
    principal=Depends(verify_trusted_device),
):

    from vault_chat_router import classify_and_build_vault_intent
    result = classify_and_build_vault_intent(payload.message)

    try:
        logger = logging.getLogger("crypto_wallet_routes")
        logger.info(
            "vault_chat_classify intent=%s card_type=%s "
            "message_len=%d",
            result.get("intent"),
            result.get("card", {}).get("cardType"),
            len(payload.message),
        )
    except Exception:
        pass
    return result


@router.get("/crypto/wallet/xmr/scanner/status")
def get_xmr_scanner_status(
    platform: Optional[str] = Query(default=None),
    principal=Depends(require_crypto_entitlement),
):

    from xmr_scanner import (
        get_monero_scanner_adapter,
        _normalize_client_platform,
    )
    from vault_config import (
        monero_scanner_mode as _read_scanner_mode,
    )
    normalized_platform = _normalize_client_platform(platform)
    mode = _read_scanner_mode()
    adapter = get_monero_scanner_adapter(
        client_platform=normalized_platform,
    )
    envelope = adapter.get_status()

    envelope["mode"] = mode

    try:
        logger = logging.getLogger("crypto_wallet_routes")
        logger.info(
            "xmr_scanner_status_check scanner_status=%s reason=%s "
            "can_show_balance=%s can_show_activity=%s can_send=%s "
            "client_platform=%s mode=%s",
            envelope.get("scannerStatus"),
            envelope.get("reason"),
            "true" if envelope.get("canShowBalance") else "false",
            "true" if envelope.get("canShowActivity") else "false",
            "true" if envelope.get("canSend") else "false",
            normalized_platform,
            mode,
        )
    except Exception:
        pass
    return envelope


@router.get("/crypto/wallet/health")
def get_wallet_health(
    request: Request,
    principal=Depends(verify_trusted_device),
):


    from vault_config import (
        cache as _cache_cfg,
        crypto_wallet_health_admin_token,
    )
    from crypto_wallet_health import build_health_envelope
    expected = crypto_wallet_health_admin_token()
    provided = (
        request.headers.get("X-Crypto-Health-Admin-Token")
        or request.headers.get("x-crypto-health-admin-token")
        or ""
    ).strip()
    debug_ok = _cache_cfg().debug_endpoints_enabled
    if expected:
                                                  
        if not provided or not _safe_eq(expected, provided):
            raise HTTPException(
                status_code=403,
                detail={
                    "wallet_engine": "health_forbidden",
                    "message":       "Admin token required.",
                },
            )
    elif not debug_ok:
                                                         
        raise HTTPException(
            status_code=403,
            detail={
                "wallet_engine": "health_forbidden",
                "message":       (
                    "Health endpoint requires "
                    "VAULTAI_CRYPTO_HEALTH_ADMIN_TOKEN in production."
                ),
            },
        )
    import datetime
    checked_at = (
        datetime.datetime.now(datetime.timezone.utc)
        .replace(microsecond=0).isoformat()
    )
    return build_health_envelope(checked_at=checked_at)


@router.get("/crypto/wallet/diagnosis")
def get_wallet_diagnosis(
    request: Request,
    principal=Depends(verify_trusted_device),
):


    from vault_config import (
        cache as _cache_cfg,
        crypto_wallet_health_admin_token,
    )
    from crypto_wallet_diagnosis import build_diagnosis_envelope
    expected = crypto_wallet_health_admin_token()
    provided = (
        request.headers.get("X-Crypto-Health-Admin-Token")
        or request.headers.get("x-crypto-health-admin-token")
        or ""
    ).strip()
    debug_ok = _cache_cfg().debug_endpoints_enabled
    if expected:
        if not provided or not _safe_eq(expected, provided):
            raise HTTPException(
                status_code=403,
                detail={
                    "wallet_engine": "diagnosis_forbidden",
                    "message":       "Admin token required.",
                },
            )
    elif not debug_ok:
        raise HTTPException(
            status_code=403,
            detail={
                "wallet_engine": "diagnosis_forbidden",
                "message":       (
                    "Diagnosis endpoint requires "
                    "VAULTAI_CRYPTO_HEALTH_ADMIN_TOKEN in production."
                ),
            },
        )
    return build_diagnosis_envelope()


def _safe_eq(a: str, b: str) -> bool:


    import hmac
    try:
        return hmac.compare_digest(a, b)
    except (TypeError, ValueError):
        return False


@router.post("/crypto/wallet/{asset}/create")
def create_wallet_account(
    asset: str,
    payload: CreateWalletPayload,
    principal=Depends(require_crypto_entitlement),
):
    _reject_legacy_wallet_write_when_v2_enabled()
    _refuse_plaintext_keys(payload)
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "create")

                                                             
    if _is_token_asset(norm):
        return {
            "wallet_engine": "use_eth_wallet",
            "asset":         norm,
            "underlyingAsset": "ETH",
            "message": (
                "ERC20 tokens use your existing Ethereum wallet. "
                "Create an Ethereum wallet first via the ETH "
                "Receive panel; the same address holds USDT and "
                "USDC on Sepolia."
            ),
        }

                       
    from evm_networks import network_display_name, normalize_network_id
    payload_network = normalize_network_id(payload.network)
    allowed = ALLOWED_NETWORKS_FOR_ASSET.get(norm, frozenset())
    if payload_network not in allowed:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "unsupported_network",
                "message": (
                    f"Network {payload.network!r} is not supported "
                    f"for {norm} in slice 2. The engine only "
                    f"accepts: {sorted(allowed)}."
                ),
            },
        )

                                                                 
    from ethereum_sepolia_proxy import is_valid_eth_address
    if not is_valid_eth_address(payload.publicAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_public_address",
                "message": (
                    "The public address must be 0x + 40 hex chars "
                    "for an Ethereum wallet."
                ),
            },
        )

    vault_id = principal["vault_id"]

                                                                   
    existing = _load_wallet_account_record(vault_id, norm)
    if existing is not None:
        return {
            "wallet_engine": "account_exists",
            "message": (
                "A wallet account for this asset already exists in "
                "this vault. Open the existing account instead of "
                "creating a new one."
            ),
            "account": _summarize_for_listing(existing),
        }

                                                              
    record = {
        "schema":                SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":                 norm,
        "network":               network_display_name(payload_network),
        "walletLabel":           payload.walletLabel,
        "publicAddress":         payload.publicAddress,
        "encryptedWalletSecret": payload.encryptedWalletSecret,
        "keyOrigin":             KEY_ORIGIN_GENERATED_CLIENT_SIDE,
        "signingMode":           SIGNING_MODE_CLIENT_SIDE,
        "backupStatus":          BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    }
    _insert_wallet_account_record(vault_id, norm, record)

                                                                 
    logger.info(
        "[WALLET-ENGINE] created vault=%s asset=%s",
        str(vault_id)[:8] + "…", norm,
    )

    return {
        "wallet_engine": "created",
        "account":       _summarize_for_listing(record),
    }


@router.get("/crypto/wallet/{asset}")
def get_wallet_account(
    asset: str,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "account_detail")

                                                                 
    underlying = _underlying_eth_asset(norm)
    record = _load_wallet_account_record(principal["vault_id"], underlying)
    if record is None:
        return {
            "wallet_engine":    "no_account",
            "asset":            norm,
            "underlyingAsset":  underlying,
        }
    summary = _summarize_for_listing(record)
    if _is_token_asset(norm):
                                                            
                                                              
        summary["asset"] = norm
        summary["underlyingAsset"] = underlying
    return {
        "wallet_engine": "enabled",
        "account":       summary,
    }


@router.get("/crypto/wallet/{asset}/balance")
def get_wallet_balance(
    asset: str,
    address: Optional[str] = Query(default=None),
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "balance")

                                                                   
    from ethereum_sepolia_proxy import (
        eth_get_balance_wei,
        erc20_balance_of,
        SepoliaProxyError,
        is_valid_eth_address,
    )

    is_token = _is_token_asset(norm)
    token_unit = (
        ethereum_sepolia_token_unit(norm) if is_token else "ETH"
    )

    def _unavailable(reason: str, addr: Optional[str]) -> dict[str, Any]:
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         "Ethereum Sepolia",
            "publicAddress":   addr or "",
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            token_unit if is_token else None,
            "updatedAt":       None,
            "reason":          reason,
        }

    if not address or not is_valid_eth_address(address):
        return _unavailable("invalid_address", address)

    if not ethereum_sepolia_rpc_url():
        return _unavailable("rpc_not_configured", address)

                                                           
    if is_token:
        contract = ethereum_sepolia_token_contract(norm)
        if not contract:
            return _unavailable("token_contract_not_configured", address)
        if not is_valid_eth_address(contract):
                                                                
            return _unavailable("token_contract_not_configured", address)
        decimals = ethereum_sepolia_token_decimals(norm)
        try:
            base_units = erc20_balance_of(
                token_contract_address=contract,
                holder_address=address,
            )
        except SepoliaProxyError as exc:
            return _unavailable(exc.code, address)
                                                             
                                                               
        scale = Decimal(10) ** decimals
        token_value = (Decimal(base_units) / scale).normalize()
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         "Ethereum Sepolia",
            "publicAddress":   address,
            "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
            "availableAmount": format(token_value, "f"),
            "unit":            token_unit,
            "updatedAt":       None,
            "baseUnits":       str(base_units),
            "tokenContract":   contract,
            "decimals":        decimals,
        }

    try:
        wei = eth_get_balance_wei(address)
    except SepoliaProxyError as exc:
        return _unavailable(exc.code, address)

                                                                   
    eth_value = (Decimal(wei) / Decimal(WEI_PER_ETH)).normalize()
    return {
        "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset":           norm,
        "network":         "Ethereum Sepolia",
        "publicAddress":   address,
        "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
                                                                   
                                                       
        "availableAmount": format(eth_value, "f"),
        "unit":            "ETH",
                                                                   
                                                                  
        "updatedAt":       None,
        "weiAmount":       str(wei),
    }


@router.get("/crypto/wallet/{asset}/transactions")
def list_wallet_transactions(
    asset: str,
    limit: int = 20,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        body = _engine_off_response()
        body["transactions"] = []
        return body
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        body = _unsupported_asset_response(norm)
        body["transactions"] = []
        return body
    if not _is_slice2_live_asset(norm):
        body = _not_ready_response(norm, "transactions")
        body["transactions"] = []
        return body
                                                              
                                                               
    from evm_transaction_history import (
        list_erc20_transactions,
        list_eth_transactions,
    )
    underlying = _underlying_eth_asset(norm)
    record = _load_wallet_account_record(principal["vault_id"], underlying)
    if record is None:
                                                                  
                                                                  
        return {
            "status":             "ok",
            "transactionsStatus": "unavailable",
            "reason":             "no_wallet_yet",
            "asset":              norm,
            "network":            "ethereum_sepolia",
            "networkLabel":       "Ethereum Sepolia",
            "transactions":       [],
            "message": (
                "Create your Ethereum Sepolia wallet first. The "
                "Activity feed loads from the indexer using your "
                "public wallet address."
            ),
        }
    address = record.get("publicAddress")
    if _is_token_asset(norm):
        return list_erc20_transactions(
            address, asset=norm, limit=int(limit),
        )
    return list_eth_transactions(address, limit=int(limit))


@router.get("/crypto/wallet/{asset}/receive")
def get_wallet_receive(
    asset: str,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "receive")

                                                                  
    underlying = _underlying_eth_asset(norm)
    record = _load_wallet_account_record(principal["vault_id"], underlying)
    if record is None:
        if _is_token_asset(norm):
            return {
                "wallet_engine":   "create_eth_wallet_first",
                "asset":           norm,
                "underlyingAsset": "ETH",
                "message": (
                    "ERC20 tokens use your existing Ethereum wallet "
                    "address. Create an Ethereum wallet from the ETH "
                    "card first; the same address holds USDT and "
                    "USDC on Sepolia."
                ),
            }
        return {
            "wallet_engine": "no_account",
            "asset":         norm,
            "message": (
                "No wallet account exists yet for this asset. "
                "Create one to get a receive address."
            ),
        }

    if _is_token_asset(norm):
        token_unit = ethereum_sepolia_token_unit(norm)
        return {
            "wallet_engine":   "receive_ready",
            **_wallet_receive_source(record),
            "asset":           norm,
            "underlyingAsset": "ETH",
            "network":         "Ethereum Sepolia",
            "walletLabel":     record.get("walletLabel"),
            "publicAddress":   record.get("publicAddress"),
            "unit":            token_unit,
            "warning": (
                f"Only send {token_unit} on Ethereum Sepolia to this "
                f"address. Sending a different token or sending on a "
                f"different network may result in irreversible loss."
            ),
        }

    return {
        "wallet_engine": "receive_ready",
        **_wallet_receive_source(record),
        "asset":         norm,
        "network":       record.get("network"),
        "walletLabel":   record.get("walletLabel"),
        "publicAddress": record.get("publicAddress"),
        "warning": (
            "Only send Ethereum (Sepolia testnet) to this address. "
            "Sending the wrong asset or sending on the wrong network "
            "may result in irreversible loss."
        ),
    }


def _parse_amount_to_base_units(amount_str: str, decimals: int) -> int:


    if not isinstance(amount_str, str) or not amount_str.strip():
        raise ValueError("amount_required")
    if not isinstance(decimals, int) or decimals < 0:
        raise ValueError("decimals_invalid")
    s = amount_str.strip()
    if "e" in s.lower() or s.startswith("-") or s.startswith("+"):
        raise ValueError("amount_format")
    if s.count(".") > 1:
        raise ValueError("amount_format")
    head, _, tail = s.partition(".")
    if head and not head.isdigit():
        raise ValueError("amount_format")
    if tail and not tail.isdigit():
        raise ValueError("amount_format")
    if not head and not tail:
        raise ValueError("amount_format")
    head = head or "0"
                                                              
                                                               
    tail = (tail + "0" * decimals)[:decimals]
    base_units = int(head) * (10 ** decimals) + int(tail or "0")
    if base_units <= 0:
        raise ValueError("amount_must_be_positive")
    return base_units


def _parse_amount_eth_to_wei(amount_str: str) -> int:


    return _parse_amount_to_base_units(amount_str, 18)


@router.post("/crypto/wallet/{asset}/send/draft")
def create_send_draft(
    asset: str,
    payload: SendDraftPayload,
    principal=Depends(require_crypto_entitlement),
):


    _refuse_plaintext_keys(payload)
    payload.reject_mixed_shape()
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "send_draft")

                                                          
    from ethereum_sepolia_proxy import (
        SEPOLIA_CHAIN_ID,
        SepoliaProxyError,
        encode_erc20_transfer_calldata,
        eth_estimate_gas,
        eth_gas_price_wei,
        eth_get_transaction_count,
        is_valid_eth_address,
    )

    is_token = _is_token_asset(norm)

                                                               
    if not is_valid_eth_address(payload.fromAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_from_address",
                "message": (
                    "The from address must be 0x + 40 hex chars."
                ),
            },
        )
    if not is_valid_eth_address(payload.destinationAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_destination_address",
                "message": (
                    "The destination address must be 0x + 40 hex "
                    "chars."
                ),
            },
        )

                                                               
    if is_token:
        decimals = ethereum_sepolia_token_decimals(norm)
        try:
            base_units = _parse_amount_to_base_units(
                payload.amountEth, decimals,
            )
        except ValueError as exc:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_amount",
                    "message":       str(exc),
                },
            )
                                                                  
                                                                  
        value_wei = 0
    else:
        try:
            value_wei = _parse_amount_eth_to_wei(payload.amountEth)
        except ValueError as exc:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_amount",
                    "message":       str(exc),
                },
            )
        base_units = value_wei                       

                                                                
    if payload.fromAddress.lower() == payload.destinationAddress.lower():
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "self_send_refused",
                "message": (
                    "The destination address matches the from "
                    "address. Refusing to draft a self-send."
                ),
            },
        )

                                                                
    if not ethereum_sepolia_rpc_url():
        return {
            "status":              "draft_unavailable",
            "asset":               norm,
            "network":             "Ethereum Sepolia",
            "reason":              "rpc_not_configured",
            "message": (
                "Cannot draft a send transaction: the operator has "
                "not configured an Ethereum Sepolia RPC endpoint."
            ),
        }

                                                               
    token_contract = ""
    data_hex = "0x"
    if is_token:
        token_contract = ethereum_sepolia_token_contract(norm)
        if not token_contract or not is_valid_eth_address(token_contract):
            return {
                "status":  "draft_unavailable",
                "asset":   norm,
                "network": "Ethereum Sepolia",
                "reason":  "token_contract_not_configured",
                "message": (
                    "Cannot draft a token send: the operator has "
                    "not configured the ERC20 contract address for "
                    "this token on Sepolia."
                ),
            }
                                                                 
                                                                   
        data_hex = encode_erc20_transfer_calldata(
            destination_address=payload.destinationAddress,
            amount_base_units=base_units,
        )

                                                                 
    transaction_to = token_contract if is_token else payload.destinationAddress
    try:
        nonce = eth_get_transaction_count(payload.fromAddress)
        gas_price = eth_gas_price_wei()
        gas_limit = eth_estimate_gas(
            from_address=payload.fromAddress,
            to_address=transaction_to,
            value_wei=value_wei,
            data_hex=data_hex if is_token else "0x",
        )
    except SepoliaProxyError as exc:
                                                                   
                                                                   
        logger.warning(
            "[WALLET-ENGINE] draft unavailable vault=%s "
            "asset=%s reason=%s",
            str(principal["vault_id"])[:8] + "…", norm, exc.code,
        )
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "reason":  exc.code,
            "message": (
                "Cannot draft a send transaction: the upstream "
                "Sepolia RPC returned an error."
            ),
        }

                                                              
    logger.info(
        "[WALLET-ENGINE] draft ok vault=%s asset=%s",
        str(principal["vault_id"])[:8] + "…", norm,
    )

    if is_token:
        token_unit = ethereum_sepolia_token_unit(norm)
        return {
            "status":              "draft_ready",
            "asset":               norm,
            "network":             "Ethereum Sepolia",
            "fromAddress":         payload.fromAddress,
            "destinationAddress":  payload.destinationAddress,
            "amount":              payload.amountEth,
            "amountBaseUnits":     str(base_units),
            "unit":                token_unit,
            "tokenContract":       token_contract,
            "decimals":            ethereum_sepolia_token_decimals(norm),
                                                          
                                                                    
            "transactionTo":       token_contract,
            "transactionValueWei": "0",
            "dataHex":             data_hex,
            "nonce":               str(nonce),
            "gasLimit":            str(gas_limit),
            "gasPrice":            str(gas_price),
            "chainId":             SEPOLIA_CHAIN_ID,
            "feeUnit":             "ETH",
        }

    return {
        "status":             "draft_ready",
        "asset":              norm,
        "network":            "Ethereum Sepolia",
        "fromAddress":        payload.fromAddress,
        "destinationAddress": payload.destinationAddress,
        "amountEth":          payload.amountEth,
        "amountWei":          str(value_wei),
        "nonce":              str(nonce),
        "gasLimit":           str(gas_limit),
        "gasPrice":           str(gas_price),
        "chainId":            SEPOLIA_CHAIN_ID,
    }


@router.post("/crypto/wallet/{asset}/send/broadcast")
def broadcast_signed_transaction(
    asset: str,
    payload: SendBroadcastPayload,
    principal=Depends(require_crypto_entitlement),
):


    _refuse_plaintext_keys(payload)
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "send_broadcast")

    from ethereum_sepolia_proxy import (
        SepoliaProxyError,
        eth_send_raw_transaction,
        is_valid_signed_tx_hex,
    )

                                                                   
    if not is_valid_signed_tx_hex(payload.signedTransaction):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signed_tx",
                "message": (
                    "The signed transaction must be a 0x-prefixed "
                    "hex string of plausible length."
                ),
            },
        )

    if not ethereum_sepolia_rpc_url():
        return {
            "status":  "broadcast_unavailable",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot broadcast the transaction: the operator has "
                "not configured an Ethereum Sepolia RPC endpoint."
            ),
        }

    try:
        tx_hash = eth_send_raw_transaction(payload.signedTransaction)
    except SepoliaProxyError as exc:
                                                                   
                                                                 
        logger.warning(
            "[WALLET-ENGINE] broadcast unavailable vault=%s "
            "asset=%s reason=%s",
            str(principal["vault_id"])[:8] + "…", norm, exc.code,
        )
        return {
            "status":  "broadcast_unavailable",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "reason":  exc.code,
            "message": (
                "Cannot broadcast the transaction: the upstream "
                "Sepolia RPC returned an error."
            ),
        }

                                                                  
    logger.info(
        "[WALLET-ENGINE] broadcast ok vault=%s asset=%s "
        "txHashPrefix=%s",
        str(principal["vault_id"])[:8] + "…", norm,
        (tx_hash or "")[:10],
    )

    return {
        "status":  "submitted",
        "asset":   norm,
        "network": "Ethereum Sepolia",
        "txHash":  tx_hash,
    }


@router.get("/crypto/wallet/{asset}/transaction/{tx_hash}")
def get_transaction_status(
    asset: str,
    tx_hash: str,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "transaction_status")

    from ethereum_sepolia_proxy import (
        SepoliaProxyError,
        eth_get_transaction_receipt,
        is_valid_tx_hash,
    )

    if not is_valid_tx_hash(tx_hash):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_tx_hash",
                "message": (
                    "The transaction hash must be 0x + 64 hex chars."
                ),
            },
        )

    if not ethereum_sepolia_rpc_url():
        return {
            "status":  "unavailable",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "txHash":  tx_hash,
            "reason":  "rpc_not_configured",
        }

    try:
        receipt = eth_get_transaction_receipt(tx_hash)
    except SepoliaProxyError as exc:
        return {
            "status":  "unavailable",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "txHash":  tx_hash,
            "reason":  exc.code,
        }

    if receipt is None:
                                                            
                              
        return {
            "status":  "pending",
            "asset":   norm,
            "network": "Ethereum Sepolia",
            "txHash":  tx_hash,
        }

    raw_status = receipt.get("status")
                                                                  
    if raw_status == "0x1":
        status_str = "confirmed"
    elif raw_status == "0x0":
        status_str = "failed"
    else:
        status_str = "unknown"

    block_number_hex = receipt.get("blockNumber")
    block_number: Optional[int] = None
    if isinstance(block_number_hex, str) and block_number_hex.startswith("0x"):
        try:
            block_number = int(block_number_hex, 16)
        except ValueError:
            block_number = None

    return {
        "status":      status_str,
        "asset":       norm,
        "network":     "Ethereum Sepolia",
        "txHash":      tx_hash,
        "blockNumber": block_number,
    }


@router.get("/crypto/wallet/{asset}/encrypted-secret")
def get_encrypted_wallet_secret(
    asset: str,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    norm = _normalize_asset(asset)
    if not asset_is_wallet_engine_supported(norm):
        return _unsupported_asset_response(norm)
    if not _is_slice2_live_asset(norm):
        return _not_ready_response(norm, "encrypted_secret")

                                                                   
    underlying = _underlying_eth_asset(norm)
    record = _load_wallet_account_record(principal["vault_id"], underlying)
    if record is None:
                                                                  
                                                                
        if _is_token_asset(norm):
            return {
                "status":          "create_eth_wallet_first",
                "asset":           norm,
                "underlyingAsset": "ETH",
            }
        return {
            "status":  "no_account",
            "asset":   norm,
        }

    secret = record.get("encryptedWalletSecret")
    if not isinstance(secret, str) or not secret:
        update = _wallet_v2_update_required(record, norm)
        if update is not None:
            return update
                                                         
        return {
            "status":  "no_account",
            "asset":   norm,
        }

                                                                 
    logger.info(
        "[WALLET-ENGINE] encrypted_secret served vault=%s asset=%s",
        str(principal["vault_id"])[:8] + "…", norm,
    )

    response = {
        "status":                "encrypted_secret_ready",
        "asset":                 norm,
        "encryptedWalletSecret": secret,
    }
    if _is_token_asset(norm):
        response["underlyingAsset"] = underlying
    return response


def _unknown_network_envelope(raw_network: str) -> dict[str, Any]:

    return {
        "wallet_engine": "unknown_network",
        "network":       raw_network,
        "message": (
            "Unknown EVM network. Use 'ethereum_sepolia' "
            "(testnet) or 'ethereum_mainnet' (gated)."
        ),
    }


def _network_not_enabled_envelope(
    *, network_id: str, asset: str, capability: str,
) -> dict[str, Any]:


    from evm_networks import network_display_name
    return {
        "wallet_engine":  "network_not_enabled",
        "network":        network_id,
        "asset":          asset,
        "capability":     capability,
        "displayName":    network_display_name(network_id),
        "message": (
            "This EVM network's wallet flow is not enabled in this "
            "deployment. Receive and send remain disabled until "
            "the operator opts in via the network's enable flag."
        ),
    }


def _mainnet_send_paused_envelope(asset: str) -> dict[str, Any]:


    return {
        "wallet_engine": "mainnet_send_paused",
        "status":        "mainnet_send_paused",
        "asset":         asset,
        "network":       "ethereum_mainnet",
        "displayName":   "Ethereum Mainnet",
        "message": (
            "Ethereum Mainnet sending is temporarily paused. "
            "Receive, balance, and activity remain available. Try "
            "again later."
        ),
    }


def _mainnet_send_disabled_envelope(asset: str) -> dict[str, Any]:


    return {
        "wallet_engine":  "mainnet_send_disabled",
        "asset":          asset,
        "network":        "ethereum_mainnet",
        "displayName":    "Ethereum Mainnet",
        "message": (
            "Ethereum Mainnet send is disabled. Set "
            "VAULTAI_CRYPTO_ETH_MAINNET_SEND_ENABLED=true to opt in "
            "after a security review."
        ),
    }


NETWORK_SOLANA_MAINNET: str = "solana_mainnet"
NETWORK_TRON_MAINNET:   str = "tron_mainnet"
NETWORK_MONERO_MAINNET: str = "monero_mainnet"


def _resolve_network_for_route(
    raw_network: str,
) -> tuple[Optional[str], Optional[dict[str, Any]]]:

    raw_nid = str(raw_network or "").strip().lower().replace("-", "_")
    if raw_nid in {
        NETWORK_SOLANA_MAINNET,
        NETWORK_TRON_MAINNET,
        NETWORK_MONERO_MAINNET,
    }:
        return raw_nid, None
    from evm_networks import normalize_network_config, normalize_network_id
    nid = normalize_network_id(raw_network)
    if nid == NETWORK_SOLANA_MAINNET:
        return nid, None
    if nid == NETWORK_TRON_MAINNET:
        return nid, None
    if nid == NETWORK_MONERO_MAINNET:
        return nid, None
    cfg = normalize_network_config(raw_network)
    if cfg is None:
        return None, _unknown_network_envelope(raw_network)
    return cfg.id, None


@router.get("/crypto/wallet/network/{network}/{asset}")
def get_wallet_account_network(
    network: str,
    asset: str,
    principal=Depends(require_crypto_entitlement),
):


    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled,
    )
    if nid == NETWORK_TRON_MAINNET:
        return _tron_account_detail(asset, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_account_detail(asset, principal)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset, capability="account_detail",
            )
        return get_wallet_account(asset, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        from vault_config import ethereum_mainnet_erc20_receive_enabled
        norm = _normalize_asset(asset)
        integration_error = _mainnet_asset_gate(norm, "account_detail")
        if integration_error is not None:
            return integration_error
        if norm in MAINNET_ERC20_TOKEN_ASSETS:
            if not ethereum_mainnet_erc20_receive_enabled():
                body = _network_not_enabled_envelope(
                    network_id=nid, asset=norm,
                    capability="account_detail",
                )
                body["wallet_engine"] = "token_receive_disabled"
                return body
            eth_record = _load_wallet_account_record_network(
                principal["vault_id"], "ETH", nid,
            )
            if eth_record is None:
                return {
                    "wallet_engine":   "create_eth_mainnet_wallet_first",
                    "asset":           norm,
                    "network":         "Ethereum Mainnet",
                    "underlyingAsset": "ETH",
                    "message": (
                        "Mainnet ERC20 tokens use your existing "
                        "Ethereum Mainnet wallet address. Create an "
                        "Ethereum Mainnet wallet from the ETH card "
                        "first; the same address holds USDT and USDC "
                        "on Ethereum Mainnet."
                    ),
                }
            return {
                "wallet_engine": "account_ready",
                "account": {
                    "schema":          SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
                    "asset":           norm,
                    "network":         "ethereum_mainnet",
                    "walletLabel":     eth_record.get("walletLabel"),
                    "publicAddress":   eth_record.get("publicAddress"),
                    "underlyingAsset": "ETH",
                    "keyOrigin":       eth_record.get("keyOrigin"),
                    "signingMode":     eth_record.get("signingMode"),
                    "backupStatus":    eth_record.get("backupStatus"),
                },
            }
        if norm != "ETH":
            return _network_not_enabled_envelope(
                network_id=nid, asset=norm, capability="account_detail",
            )
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=norm, capability="account_detail",
            )
        record = _load_wallet_account_record_network(
            principal["vault_id"], norm, nid,
        )
        if record is None:
            return {
                "wallet_engine": "no_account",
                "asset":         norm,
                "network":       "Ethereum Mainnet",
                "message": (
                    "No Ethereum Mainnet wallet exists yet. Create "
                    "one to receive ETH on mainnet."
                ),
            }
        return {
            "wallet_engine": "account_ready",
            "account":       _summarize_for_listing(record),
        }
                                                           
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="account_detail",
    )


@router.get("/crypto/wallet/network/{network}/{asset}/receive")
def get_wallet_receive_network(
    network: str,
    asset: str,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_receive(asset, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_receive(asset, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_receive(asset, principal)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset, capability="receive",
            )
        return get_wallet_receive(asset, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _mainnet_receive(asset, principal)
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="receive",
    )


def _mainnet_receive(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:


    from evm_networks import NETWORK_ETHEREUM_MAINNET, is_receive_enabled
    from vault_config import ethereum_mainnet_erc20_receive_enabled
    norm = _normalize_asset(asset)
    integration_error = _mainnet_asset_gate(norm, "receive")
    if integration_error is not None:
        return integration_error
    if norm == "ETH":
        if not is_receive_enabled(NETWORK_ETHEREUM_MAINNET):
            return _network_not_enabled_envelope(
                network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
                capability="receive",
            )
        record = _load_wallet_account_record_network(
            principal["vault_id"], norm, NETWORK_ETHEREUM_MAINNET,
        )
        if record is None:
            return {
                "wallet_engine": "no_account",
                "asset":         norm,
                "network":       "Ethereum Mainnet",
                "message": (
                    "No Ethereum Mainnet wallet exists yet. Create "
                    "one to get a real-funds receive address. The "
                    "mainnet account uses a separate key from your "
                    "Sepolia testnet wallet."
                ),
            }
        return {
            "wallet_engine": "receive_ready",
            **_wallet_receive_source(record),
            "asset":         norm,
            "network":       "Ethereum Mainnet",
            "walletLabel":   record.get("walletLabel"),
            "publicAddress": record.get("publicAddress"),
            "warning": (
                "Ethereum Mainnet uses real funds. Only send ETH on "
                "Ethereum Mainnet to this address. Mainnet "
                "transactions cannot be reversed."
            ),
        }
    if norm in MAINNET_ERC20_TOKEN_ASSETS:
        if not ethereum_mainnet_erc20_receive_enabled():
            body = _network_not_enabled_envelope(
                network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
                capability="receive",
            )
            body["wallet_engine"] = "token_receive_disabled"
            body["message"] = (
                "Ethereum Mainnet token receive is not enabled in "
                "this deployment. Set "
                "VAULTAI_CRYPTO_ETH_MAINNET_ERC20_RECEIVE_ENABLED=true "
                "to opt in after a security review."
            )
            return body
                                                                    
                                                                     
        record = _load_wallet_account_record_network(
            principal["vault_id"], "ETH", NETWORK_ETHEREUM_MAINNET,
        )
        if record is None:
            return {
                "wallet_engine":   "create_eth_mainnet_wallet_first",
                "asset":           norm,
                "network":         "Ethereum Mainnet",
                "underlyingAsset": "ETH",
                "message": (
                    "Mainnet ERC20 tokens use your existing Ethereum "
                    "Mainnet wallet address. Create an Ethereum "
                    "Mainnet wallet from the ETH card first; the same "
                    "address holds USDT and USDC on Ethereum Mainnet."
                ),
            }
        from vault_config import ethereum_mainnet_token_unit
        from verified_assets import kag_address_gate
        issuer_error = kag_address_gate(norm, "receive", recipient=record.get("publicAddress"))
        if issuer_error is not None:
            return issuer_error
        token_unit = ethereum_mainnet_token_unit(norm)
        return {
            "wallet_engine":   "receive_ready",
            **_wallet_receive_source(record),
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "underlyingAsset": "ETH",
            "walletLabel":     record.get("walletLabel"),
            "publicAddress":   record.get("publicAddress"),
            "unit":            token_unit,
            "warning": (
                f"Only send {token_unit} on Ethereum Mainnet to this "
                "address. Mainnet funds are real and transactions "
                "cannot be reversed."
            ),
            "gasNote": (
                "Sending this token later will require ETH for gas."
            ),
            "sharedAddressNote": (
                "This token uses your Ethereum Mainnet wallet address."
            ),
        }
    return _network_not_enabled_envelope(
        network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
        capability="receive",
    )


@router.get("/crypto/wallet/network/{network}/{asset}/balance")
def get_wallet_balance_network(
    network: str,
    asset: str,
    address: Optional[str] = Query(default=None),
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_balance(asset, address, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_balance(asset, address, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_balance(asset, principal)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset, capability="balance",
            )
        return get_wallet_balance(asset, address, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _get_mainnet_balance(asset, address)
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="balance",
    )


def _get_mainnet_balance(
    asset: str, address: Optional[str],
) -> dict[str, Any]:


    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, chain_id_for, is_receive_enabled,
        token_contract_for,
    )
    from evm_rpc import (
        EvmRpcError, erc20_balance_of_at_url,
        eth_block_number_at_url, eth_chain_id_at_url,
        eth_get_balance_wei_at_url, is_valid_eth_address,
    )
    from vault_config import (
        ethereum_mainnet_erc20_receive_enabled,
        ethereum_mainnet_rpc_url,
        ethereum_mainnet_token_decimals,
        ethereum_mainnet_token_unit,
    )
    norm = _normalize_asset(asset)
    integration_error = _mainnet_asset_gate(norm, "balance")
    if integration_error is not None:
        return integration_error
    is_eth = norm == "ETH"
    is_token = norm in MAINNET_ERC20_TOKEN_ASSETS
    expected_chain_id = chain_id_for(NETWORK_ETHEREUM_MAINNET) or 1

    if not is_eth and not is_token:
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "networkId":       NETWORK_ETHEREUM_MAINNET,
            "chainId":         expected_chain_id,
            "publicAddress":   address or "",
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            None,
            "updatedAt":       None,
            "fetchedAt":       None,
            "expiresAt":       None,
            "providerStatus":  "unavailable",
            "reason":          "asset_not_enabled_on_mainnet",
        }

                                                                  
    if is_eth and not is_receive_enabled(NETWORK_ETHEREUM_MAINNET):
        return _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="balance",
        )
    if is_token and not ethereum_mainnet_erc20_receive_enabled():
        body = _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="balance",
        )
        body["wallet_engine"] = "token_receive_disabled"
        return body

    token_unit = (
        ethereum_mainnet_token_unit(norm) if is_token else "ETH"
    )

    def _unavailable(reason: str) -> dict[str, Any]:
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "networkId":       NETWORK_ETHEREUM_MAINNET,
            "chainId":         expected_chain_id,
            "publicAddress":   address or "",
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            token_unit if is_token else None,
            "updatedAt":       None,
            "fetchedAt":       None,
            "expiresAt":       None,
            "blockNumber":     None,
            "providerStatus":  "unavailable",
            "reason":          reason,
        }

    if not address or not is_valid_eth_address(address):
        return _unavailable("invalid_address")
    rpc_url = ethereum_mainnet_rpc_url()
    if not rpc_url:
        return _unavailable("rpc_not_configured")

    try:
        observed_chain_id = eth_chain_id_at_url(rpc_url)
        block_number = eth_block_number_at_url(rpc_url)
    except EvmRpcError as exc:
        return _unavailable(exc.code)
    if observed_chain_id != expected_chain_id:
        body = _unavailable("chain_mismatch")
        body["chainIdObserved"] = observed_chain_id
        return body

    fetched_at = datetime.now(timezone.utc)
    expires_at = fetched_at + timedelta(seconds=30)
    fetched_at_s = fetched_at.isoformat().replace("+00:00", "Z")
    expires_at_s = expires_at.isoformat().replace("+00:00", "Z")

    if is_token:
        contract = token_contract_for(NETWORK_ETHEREUM_MAINNET, norm)
        if not contract or not is_valid_eth_address(contract):
            return _unavailable("token_contract_not_configured")
        decimals = ethereum_mainnet_token_decimals(norm)
        try:
            base_units = erc20_balance_of_at_url(
                rpc_url,
                token_contract_address=contract,
                holder_address=address,
            )
        except EvmRpcError as exc:
            return _unavailable(exc.code)
        if norm in {"PAXG_ERC20", "KAG_ERC20"}:
            from verified_assets import paxg_base_units_to_decimal
            try:
                amount_string = paxg_base_units_to_decimal(base_units)
            except ValueError:
                return _unavailable("token_balance_invalid")
        else:
            scale = Decimal(10) ** decimals
            token_value = (Decimal(base_units) / scale).normalize()
            amount_string = format(token_value, "f")
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "networkId":       NETWORK_ETHEREUM_MAINNET,
            "publicAddress":   address,
            "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
            "availableAmount": amount_string,
            "unit":            token_unit,
            "updatedAt":       fetched_at_s,
            "fetchedAt":       fetched_at_s,
            "expiresAt":       expires_at_s,
            "blockNumber":     block_number,
            "chainId":         observed_chain_id,
            "providerStatus":  "ok",
            "baseUnits":       str(base_units),
            "confirmedBalanceBaseUnits": str(base_units),
            "pendingBalanceBaseUnits": None,
            "spendableBalanceBaseUnits": str(base_units),
            "tokenContract":   contract,
            "decimals":        decimals,
        }

    try:
        wei = eth_get_balance_wei_at_url(rpc_url, address)
    except EvmRpcError as exc:
        return _unavailable(exc.code)
    eth_value = (Decimal(wei) / Decimal(WEI_PER_ETH)).normalize()
    return {
        "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset":           norm,
        "network":         "Ethereum Mainnet",
        "networkId":       NETWORK_ETHEREUM_MAINNET,
        "publicAddress":   address,
        "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
        "availableAmount": format(eth_value, "f"),
        "unit":            "ETH",
        "updatedAt":       fetched_at_s,
        "fetchedAt":       fetched_at_s,
        "expiresAt":       expires_at_s,
        "blockNumber":     block_number,
        "chainId":         observed_chain_id,
        "providerStatus":  "ok",
        "weiAmount":       str(wei),
        "confirmedBalanceWei": str(wei),
        "pendingBalanceWei": None,
        "spendableBalanceWei": str(wei),
    }


@router.get("/crypto/wallet/network/{network}/{asset}/transactions")
def list_wallet_transactions_network(
    network: str,
    asset: str,
    limit: int = 20,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        body = _engine_off_response()
        body["transactions"] = []
        return body
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        err["transactions"] = []
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_transactions(asset, limit, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_transactions(asset, limit, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_transactions(asset, limit, principal)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            body = _network_not_enabled_envelope(
                network_id=nid, asset=asset, capability="transactions",
            )
            body["transactions"] = []
            return body
        return list_wallet_transactions(asset, limit, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _list_mainnet_transactions(asset, limit, principal)
    body = _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="transactions",
    )
    body["transactions"] = []
    return body


def _list_mainnet_transactions(
    asset: str, limit: int, principal: dict[str, Any],
) -> dict[str, Any]:


    from evm_networks import NETWORK_ETHEREUM_MAINNET, is_receive_enabled
    from evm_transaction_history import (
        list_eth_transactions, list_erc20_transactions,
    )
    from vault_config import ethereum_mainnet_erc20_receive_enabled
    norm = _normalize_asset(asset)
    integration_error = _mainnet_asset_gate(norm, "transactions")
    if integration_error is not None:
        return integration_error
    is_eth = norm == "ETH"
    is_token = norm in MAINNET_ERC20_TOKEN_ASSETS
    if not is_eth and not is_token:
        return {
            "status":             "ok",
            "transactionsStatus": "unavailable",
            "reason":             "asset_not_enabled_on_mainnet",
            "asset":              norm,
            "network":            NETWORK_ETHEREUM_MAINNET,
            "networkLabel":       "Ethereum Mainnet",
            "transactions":       [],
            "message": (
                "Mainnet transaction history is only enabled for ETH, "
                "USDT_ERC20, USDC_ERC20 and verified PAXG_ERC20/KAG_ERC20 in this build."
            ),
        }
    if is_eth and not is_receive_enabled(NETWORK_ETHEREUM_MAINNET):
        body = _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="transactions",
        )
        body["transactions"] = []
        return body
    if is_token and not ethereum_mainnet_erc20_receive_enabled():
        body = _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="transactions",
        )
        body["wallet_engine"] = "token_receive_disabled"
        body["transactions"] = []
        return body
                                                                 
                                                                
    record = _load_wallet_account_record_network(
        principal["vault_id"], "ETH", NETWORK_ETHEREUM_MAINNET,
    )
    if record is None:
        reason = (
            "no_wallet_yet" if is_eth
            else "create_eth_mainnet_wallet_first"
        )
        message = (
            "Create your Ethereum Mainnet wallet first. The "
            "Activity feed loads from the mainnet indexer using "
            "your public mainnet wallet address."
            if is_eth
            else (
                "Create your Ethereum Mainnet wallet first. ERC20 "
                "tokens share the same Ethereum Mainnet address — "
                "Activity loads from the mainnet indexer once the "
                "address exists."
            )
        )
        return {
            "status":             "ok",
            "transactionsStatus": "unavailable",
            "reason":             reason,
            "asset":              norm,
            "network":            NETWORK_ETHEREUM_MAINNET,
            "networkLabel":       "Ethereum Mainnet",
            "transactions":       [],
            "message":            message,
        }
    if is_token:
        return list_erc20_transactions(
            record.get("publicAddress"),
            asset=norm, limit=int(limit),
            network_id=NETWORK_ETHEREUM_MAINNET,
        )
    return list_eth_transactions(
        record.get("publicAddress"), limit=int(limit),
        network_id=NETWORK_ETHEREUM_MAINNET,
    )


@router.post("/crypto/wallet/network/{network}/{asset}/create")
def create_wallet_account_network(
    network: str,
    asset: str,
    payload: CreateWalletPayload,
    principal=Depends(require_crypto_entitlement),
):
    _reject_legacy_wallet_write_when_v2_enabled()
    _refuse_plaintext_keys(payload)
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _create_solana_wallet_account(asset, payload, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _create_tron_wallet_account(asset, payload, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _create_xmr_wallet_account(asset, payload, principal)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset, capability="create",
            )
        return create_wallet_account(asset, payload, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _create_mainnet_wallet_account(asset, payload, principal)
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="create",
    )


def _create_mainnet_wallet_account(
    asset: str,
    payload: "CreateWalletPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:


    from ethereum_sepolia_proxy import is_valid_eth_address
    from evm_networks import NETWORK_ETHEREUM_MAINNET, is_receive_enabled
    from vault_config import ethereum_mainnet_erc20_receive_enabled
    norm = _normalize_asset(asset)
    integration_error = _mainnet_asset_gate(norm, "create")
    if integration_error is not None:
        return integration_error
    if norm in MAINNET_ERC20_TOKEN_ASSETS:
        if not ethereum_mainnet_erc20_receive_enabled():
            body = _network_not_enabled_envelope(
                network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
                capability="create",
            )
            body["wallet_engine"] = "token_receive_disabled"
            return body
        existing_eth = _load_wallet_account_record_network(
            principal["vault_id"], "ETH", NETWORK_ETHEREUM_MAINNET,
        )
        if existing_eth is None:
            return {
                "wallet_engine":   "create_eth_mainnet_wallet_first",
                "asset":           norm,
                "network":         "Ethereum Mainnet",
                "underlyingAsset": "ETH",
                "message": (
                    "Mainnet ERC20 tokens use your existing Ethereum "
                    "Mainnet wallet address. Create an Ethereum "
                    "Mainnet wallet from the ETH card first; the same "
                    "address holds USDT and USDC on Ethereum Mainnet."
                ),
            }
        return {
            "wallet_engine":   "token_uses_eth_address",
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "underlyingAsset": "ETH",
            "publicAddress":   existing_eth.get("publicAddress"),
            "message": (
                "USDT and USDC on Ethereum Mainnet reuse your "
                "Ethereum Mainnet wallet address. No separate token "
                "wallet is created."
            ),
        }
    if not is_receive_enabled(NETWORK_ETHEREUM_MAINNET):
        return _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="create",
        )
    if norm != "ETH":
        return _network_not_enabled_envelope(
            network_id=NETWORK_ETHEREUM_MAINNET, asset=norm,
            capability="create",
        )
                                                                
                                                                  
    if not is_valid_eth_address(payload.publicAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_public_address",
                "message": (
                    "The public address must be 0x + 40 hex chars "
                    "for an Ethereum Mainnet wallet."
                ),
            },
        )
    vault_id = principal["vault_id"]
                                                              
                                                                 
    existing = _load_wallet_account_record_network(
        vault_id, norm, NETWORK_ETHEREUM_MAINNET,
    )
    if existing is not None:
        return {
            "wallet_engine": "account_exists",
            "message": (
                "An Ethereum Mainnet wallet account already exists in "
                "this vault. Open the existing account instead of "
                "creating a new one."
            ),
            "account": _summarize_for_listing(existing),
        }
    record = {
        "schema":                SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":                 norm,
                                                                  
                                                                    
        "network":               NETWORK_ETHEREUM_MAINNET,
        "walletLabel":           payload.walletLabel,
        "publicAddress":         payload.publicAddress,
        "encryptedWalletSecret": payload.encryptedWalletSecret,
        "keyOrigin":             KEY_ORIGIN_GENERATED_CLIENT_SIDE,
        "signingMode":           SIGNING_MODE_CLIENT_SIDE,
        "backupStatus":          BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    }
    _insert_wallet_account_record_network(
        vault_id, norm, NETWORK_ETHEREUM_MAINNET, record,
    )
    logger.info(
        "[WALLET-ENGINE] mainnet_created vault=%s asset=%s",
        str(vault_id)[:8] + "…", norm,
    )
    return {
        "wallet_engine": "created",
        "account":       _summarize_for_listing(record),
    }


@router.post("/crypto/wallet/network/{network}/{asset}/send/draft")
def create_send_draft_network(
    network: str,
    asset: str,
    payload: SendDraftPayload,
    principal=Depends(require_crypto_entitlement),
):
    _refuse_plaintext_keys(payload)
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_send_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_send_dispatch(asset, payload, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_send_dispatch(asset, payload, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_send_not_enabled_envelope(asset)
    if not is_send_enabled(nid):
        if nid == NETWORK_ETHEREUM_MAINNET:
            return _mainnet_send_disabled_envelope(asset)
        return _network_not_enabled_envelope(
            network_id=nid, asset=asset, capability="send_draft",
        )
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        return create_send_draft(asset, payload, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _create_mainnet_send_draft(asset, payload, principal)
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="send_draft",
    )


def _create_mainnet_send_draft(
    asset: str,
    payload: "SendDraftPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:


    from evm_networks import NETWORK_ETHEREUM_MAINNET, chain_id_for
    from evm_rpc import (
        EvmRpcError, encode_erc20_transfer_calldata,
        erc20_balance_of_at_url,
        eth_block_number_at_url, eth_chain_id_at_url,
        eth_estimate_gas_at_url, eth_gas_price_wei_at_url,
        eth_get_balance_wei_at_url,
        eth_get_transaction_count_at_url, is_valid_eth_address,
    )
    from vault_config import (
        ethereum_mainnet_rpc_url,
        ethereum_mainnet_send_paused,
        ethereum_mainnet_token_decimals,
        ethereum_mainnet_token_unit,
    )
    norm = _normalize_asset(asset)
    integration_error = _mainnet_asset_gate(norm, "send_draft")
    if integration_error is not None:
        return integration_error
                                                                     
                                                                    
    if ethereum_mainnet_send_paused():
        return _mainnet_send_paused_envelope(norm)
    is_eth = norm == "ETH"
    is_token = norm in MAINNET_ERC20_TOKEN_ASSETS
    if not is_eth and not is_token:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "asset_not_enabled_on_mainnet",
            "message": (
                "Mainnet send is only enabled for ETH, USDT_ERC20, "
                "USDC_ERC20 and verified PAXG_ERC20/KAG_ERC20 in this build."
            ),
        }

    if not is_valid_eth_address(payload.fromAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_from_address",
                "message": (
                    "The from address must be 0x + 40 hex chars."
                ),
            },
        )










    server_wallet_record = _load_wallet_account_record_network(
        principal["vault_id"], "ETH", NETWORK_ETHEREUM_MAINNET,
    )
    if server_wallet_record is None:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "no_mainnet_wallet",
            "message": (
                "No Ethereum Mainnet wallet exists for this vault. "
                "Create one first from the Receive panel."
            ),
        }
    server_from_address = (
        server_wallet_record.get("publicAddress") or ""
    ).strip()
    if not is_valid_eth_address(server_from_address):
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "malformed_wallet_address",
            "message": (
                "The stored wallet address is malformed. Contact "
                "support."
            ),
        }
    if server_from_address.lower() != payload.fromAddress.strip().lower():
        logger.warning(
            "[WALLET-ENGINE] mainnet_from_address_mismatch "
            "vault=%s asset=%s",
            str(principal["vault_id"])[:8] + "…", norm,
        )
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "from_address_mismatch",
                "message": (
                    "The from address does not match the vault's "
                    "server-recorded Ethereum Mainnet wallet."
                ),
            },
        )
    if not is_valid_eth_address(payload.destinationAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_destination_address",
                "message": (
                    "The destination address must be 0x + 40 hex "
                    "chars."
                ),
            },
        )

    if is_token:
        decimals = ethereum_mainnet_token_decimals(norm)
        try:
            if norm in {"PAXG_ERC20", "KAG_ERC20"}:
                from verified_assets import paxg_amount_base_units
                base_units = paxg_amount_base_units(payload.amountEth)
            else:
                base_units = _parse_amount_to_base_units(
                    payload.amountEth, decimals,
                )
        except ValueError as exc:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_amount",
                    "message":       str(exc),
                },
            )
        value_wei = 0
    else:
        try:
            value_wei = _parse_amount_eth_to_wei(payload.amountEth)
        except ValueError as exc:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_amount",
                    "message":       str(exc),
                },
            )
        base_units = value_wei

    if payload.fromAddress.lower() == payload.destinationAddress.lower():
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "self_send_refused",
                "message": (
                    "The destination address matches the from "
                    "address. Refusing to draft a self-send."
                ),
            },
        )

    rpc_url = ethereum_mainnet_rpc_url()
    if not rpc_url:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot draft a mainnet send: the operator has not "
                "configured an Ethereum Mainnet RPC endpoint."
            ),
        }
    expected_chain_id = chain_id_for(NETWORK_ETHEREUM_MAINNET) or 1
    try:
        observed_chain_id = eth_chain_id_at_url(rpc_url)
        block_number = eth_block_number_at_url(rpc_url)
    except EvmRpcError as exc:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  exc.code,
            "message": (
                "Cannot draft a mainnet send: the upstream Ethereum "
                "Mainnet RPC could not verify the network."
            ),
        }
    if observed_chain_id != expected_chain_id:
        return {
            "status":          "draft_unavailable",
            "asset":           norm,
            "network":         "Ethereum Mainnet",
            "reason":          "chain_mismatch",
            "chainId":         expected_chain_id,
            "chainIdObserved": observed_chain_id,
            "message": (
                "Cannot draft a mainnet send: the configured RPC is "
                "not Ethereum Mainnet."
            ),
        }

    token_contract = ""
    data_hex = "0x"
    if is_token:
        from evm_networks import token_contract_for
        token_contract = token_contract_for(
            NETWORK_ETHEREUM_MAINNET, norm,
        )
        if not token_contract or not is_valid_eth_address(token_contract):
            return {
                "status":  "draft_unavailable",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "token_contract_not_configured",
                "message": (
                    "Cannot draft a mainnet token send: the operator "
                    "has not configured the ERC20 contract address "
                    "for this token on Ethereum Mainnet."
                ),
            }
        try:
            data_hex = encode_erc20_transfer_calldata(
                destination_address=payload.destinationAddress,
                amount_base_units=base_units,
            )
        except EvmRpcError as exc:
            return {
                "status":  "draft_unavailable",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  exc.code,
                "message": (
                    "Cannot encode the token transfer calldata."
                ),
            }

    transaction_to = (
        token_contract if is_token else payload.destinationAddress
    )

    from verified_assets import kag_address_gate
    issuer_error = kag_address_gate(norm, "send_draft", sender=payload.fromAddress,
                                    recipient=payload.destinationAddress, data_hex=data_hex)
    if issuer_error is not None:
        return issuer_error

    try:
        nonce = eth_get_transaction_count_at_url(
            rpc_url, payload.fromAddress,
        )
        gas_price = eth_gas_price_wei_at_url(rpc_url)
        gas_limit = eth_estimate_gas_at_url(
            rpc_url,
            from_address=payload.fromAddress,
            to_address=transaction_to,
            value_wei=value_wei,
            data_hex=data_hex if is_token else "0x",
        )
    except EvmRpcError as exc:
        logger.warning(
            "[WALLET-ENGINE] mainnet_draft_unavailable vault=%s "
            "asset=%s reason=%s",
            str(principal["vault_id"])[:8] + "…", norm, exc.code,
        )
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  exc.code,
            "message": (
                "Cannot draft a mainnet send: the upstream Ethereum "
                "Mainnet RPC returned an error."
            ),
        }

    from verified_assets import REGISTERED_TOKEN_ASSETS
    if norm in REGISTERED_TOKEN_ASSETS and not _paxg_rpc_fee_valid(gas_limit, gas_price, nonce):
        return {
            "status": "draft_unavailable", "asset": norm, "network": "Ethereum Mainnet",
            "reason": norm.split("_")[0].lower() + "_fee_parameters_invalid",
            "message": "The Ethereum provider could not supply valid registered-token transfer parameters.",
        }

    # 2026-07-13: hard backend balance check. The mainnet draft used
    # to return `draft_ready` without verifying the sender could
    # actually pay for the transaction — so the UX was:
    #   * user drafts a send of 0.05 ETH with 0.05 ETH in the wallet
    #   * frontend hard-shows the review card and takes the PIN
    #   * broadcast fails at the RPC with `insufficient funds for
    #     gas * price + value`, the user has already unlocked their
    #     PIN and paid the mental cost of "signing".
    # For ETH: reject if `balance_wei < value_wei + gas_limit *
    # gas_price`. For ERC20: reject if the token balance is less
    # than the send amount, or if the ETH balance can't cover the
    # gas cost (uses the live estimate — never a hard-coded
    # 0.0005 ETH floor). The frontend `fetchAvailableBalance` and
    # `fetchEthBalance` still surface a friendly warning earlier;
    # this backend check is the authoritative source of truth.
    fee_wei = gas_limit * gas_price
    try:










        eth_balance_wei = eth_get_balance_wei_at_url(
            rpc_url, server_from_address, block_tag="pending",
        )
    except EvmRpcError as exc:
        logger.warning(
            "[WALLET-ENGINE] mainnet_balance_check_failed vault=%s "
            "asset=%s reason=%s",
            str(principal["vault_id"])[:8] + "…", norm, exc.code,
        )
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "balance_check_failed",
            "message": (
                "Cannot draft a mainnet send: the upstream Ethereum "
                "Mainnet RPC could not report the sender balance."
            ),
        }

    if is_token:
        # For ERC20 sends, verify the token balance (uses eth_call
        # against the same token contract Balance uses — one config
        # source) AND that the wallet has enough ETH for gas.
        try:
            token_balance = erc20_balance_of_at_url(
                rpc_url,
                token_contract_address=token_contract,
                holder_address=server_from_address,
                block_tag="pending",
            )
        except EvmRpcError as exc:
            logger.warning(
                "[WALLET-ENGINE] mainnet_token_balance_check_failed "
                "vault=%s asset=%s reason=%s",
                str(principal["vault_id"])[:8] + "…", norm, exc.code,
            )
            return {
                "status":  "draft_unavailable",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "token_balance_check_failed",
                "message": (
                    "Cannot draft a mainnet token send: the upstream "
                    "Ethereum Mainnet RPC could not report the token "
                    "balance."
                ),
            }
        if token_balance < base_units:
            logger.info(
                "[WALLET-ENGINE] mainnet_insufficient_token_balance "
                "vault=%s asset=%s",
                str(principal["vault_id"])[:8] + "…", norm,
            )
            return {
                "status":  "insufficient_balance",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "insufficient_token_balance",
                "message": (
                    "The wallet's token balance is less than the "
                    "amount to send. Reduce the amount or top up "
                    "the wallet before retrying."
                ),
                "unit":              ethereum_mainnet_token_unit(norm),
                "requiredBaseUnits": str(base_units),
                "availableBaseUnits": str(token_balance),
            }
        if eth_balance_wei < fee_wei:
            logger.info(
                "[WALLET-ENGINE] mainnet_insufficient_gas_eth "
                "vault=%s asset=%s",
                str(principal["vault_id"])[:8] + "…", norm,
            )
            return {
                "status":  "insufficient_balance",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "insufficient_gas_eth",
                "message": (
                    "The wallet's ETH balance is less than the "
                    "estimated network fee for this token send. "
                    "Top up ETH before retrying."
                ),
                "requiredWei":  str(fee_wei),
                "availableWei": str(eth_balance_wei),
            }
    else:
        # For native ETH sends, verify `value + fee <= balance`.
        # This is the exact anti-check for the "amount only, no gas
        # reservation" bug: a user with 0.05 ETH cannot draft a
        # 0.05 ETH send.
        required_wei = value_wei + fee_wei
        if eth_balance_wei < required_wei:
            logger.info(
                "[WALLET-ENGINE] mainnet_insufficient_eth_for_amount_"
                "plus_gas vault=%s",
                str(principal["vault_id"])[:8] + "…",
            )
            return {
                "status":  "insufficient_balance",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "insufficient_eth_for_amount_plus_gas",
                "message": (
                    "The wallet's ETH balance is less than the send "
                    "amount plus the estimated network fee. Reduce "
                    "the amount or top up the wallet before "
                    "retrying."
                ),
                "requiredWei":  str(required_wei),
                "availableWei": str(eth_balance_wei),
                "valueWei":     str(value_wei),
                "feeWei":       str(fee_wei),
            }

    logger.info(
        "[WALLET-ENGINE] mainnet_draft_ok vault=%s asset=%s",
        str(principal["vault_id"])[:8] + "…", norm,
    )

    mainnet_chain_id = observed_chain_id










    draft_id = _register_mainnet_draft(
        vault_id=str(principal["vault_id"]),
        network_id=NETWORK_ETHEREUM_MAINNET,
        asset=norm,
        sender_address=server_from_address,
        destination_address=payload.destinationAddress,
        value_wei=value_wei,
        data_hex=data_hex,
        nonce=nonce,
        ciphertext_first_pair=_decode_ciphertext_first_fields(payload),
        gas_limit=gas_limit,
        gas_price=gas_price,
        chain_id=int(mainnet_chain_id or 0),
        transaction_to=transaction_to,
    )
    if draft_id is None:
        logger.warning(
            "[WALLET-ENGINE] mainnet_draft_conflict "
            "vault=%s asset=%s",
            str(principal["vault_id"])[:8] + "…", norm,
        )
        return {
            "wallet_engine": "draft_conflict",
            "status":        "draft_conflict",
            "draftStatus":   "nonterminal",
            "asset":         norm,
            "network":       "Ethereum Mainnet",
            "recovery": {
                "kind": "mainnet_pending_transaction",
                "canCheckStatus": False,
                "canViewTransaction": False,
            },
            "message": (
                "A Mainnet send is still being finalized. Check "
                "activity before drafting a new one."
            ),
        }

    if is_token:
        token_unit = ethereum_mainnet_token_unit(norm)
        return {
            "status":              "draft_ready",
            "draftId":             draft_id,
            "asset":               norm,
            "network":             "Ethereum Mainnet",
            "fromAddress":         payload.fromAddress,
            "destinationAddress":  payload.destinationAddress,
            "amount":              payload.amountEth,
            "amountBaseUnits":     str(base_units),
            "unit":                token_unit,
            "tokenContract":       token_contract,
            "decimals":            ethereum_mainnet_token_decimals(norm),
            "transactionTo":       token_contract,
            "transactionValueWei": "0",
            "dataHex":             data_hex,
            "nonce":               str(nonce),
            "gasLimit":            str(gas_limit),
            "gasPrice":            str(gas_price),
            "chainId":             mainnet_chain_id,
            "blockNumber":         block_number,
            "confirmedBalanceWei": str(eth_balance_wei),
            "spendableBalanceWei": str(eth_balance_wei),
            "pendingBalanceWei":   None,
            "estimatedFeeWei":     str(fee_wei),
            "maximumFeeWei":       str(fee_wei),
            "totalMaximumDebitWei": str(fee_wei),
            "remainingBalanceWei": str(eth_balance_wei - fee_wei),
            "feeUnit":             "ETH",
            "realFundsWarning": (
                "This sends real tokens on Ethereum Mainnet. Gas is "
                "paid in ETH. Transactions cannot be reversed."
            ),
        }

    return {
        "status":             "draft_ready",
        "draftId":            draft_id,
        "asset":              norm,
        "network":            "Ethereum Mainnet",
        "fromAddress":        payload.fromAddress,
        "destinationAddress": payload.destinationAddress,
        "amountEth":          payload.amountEth,
        "amountWei":          str(value_wei),
        "nonce":              str(nonce),
        "gasLimit":           str(gas_limit),
        "gasPrice":           str(gas_price),
        "chainId":            mainnet_chain_id,
        "blockNumber":        block_number,
        "confirmedBalanceWei": str(eth_balance_wei),
        "spendableBalanceWei": str(eth_balance_wei),
        "pendingBalanceWei":  None,
        "estimatedFeeWei":    str(fee_wei),
        "maximumFeeWei":      str(fee_wei),
        "totalMaximumDebitWei": str(value_wei + fee_wei),
        "remainingBalanceWei": str(eth_balance_wei - value_wei - fee_wei),
        "feeUnit":            "ETH",
        "realFundsWarning": (
            "This sends real ETH on Ethereum Mainnet. Transactions "
            "cannot be reversed."
        ),
    }


@router.post("/crypto/wallet/network/{network}/{asset}/send/broadcast")
def broadcast_signed_transaction_network(
    network: str,
    asset: str,
    payload: SendBroadcastPayload,
    principal=Depends(require_crypto_entitlement),
):
    _refuse_plaintext_keys(payload)
    from verified_assets import REGISTERED_TOKEN_ASSETS
    from evm_networks import NETWORK_ETHEREUM_MAINNET, normalize_network_id
    registered_mainnet = (_normalize_asset(asset) in REGISTERED_TOKEN_ASSETS
                          and normalize_network_id(network) == NETWORK_ETHEREUM_MAINNET)
    if not crypto_wallet_engine_enabled() and not registered_mainnet:
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_send_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_broadcast_dispatch(
            asset, payload, principal,
        )
    if nid == NETWORK_TRON_MAINNET:
        return _tron_broadcast_dispatch(
            asset, payload, principal,
        )
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_send_not_enabled_envelope(asset)
    if not is_send_enabled(nid) and not registered_mainnet:
        if nid == NETWORK_ETHEREUM_MAINNET:
            return _mainnet_send_disabled_envelope(asset)
        return _network_not_enabled_envelope(
            network_id=nid, asset=asset, capability="send_broadcast",
        )
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        return broadcast_signed_transaction(asset, payload, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _broadcast_mainnet_signed_transaction(
            asset, payload, principal,
        )
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="send_broadcast",
    )


def _broadcast_mainnet_signed_transaction(
    asset: str,
    payload: "SendBroadcastPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:


    from evm_rpc import (
        EvmRpcError, eth_send_raw_transaction_at_url,
        eth_get_transaction_by_hash_at_url,
        eth_get_transaction_receipt_at_url,
        is_valid_signed_tx_hex,
    )
    from vault_config import (
        ethereum_mainnet_rpc_url,
        ethereum_mainnet_send_paused,
    )
    norm = _normalize_asset(asset)
    from verified_assets import REGISTERED_TOKEN_ASSETS
    registered = norm in REGISTERED_TOKEN_ASSETS
    vault_id = principal["vault_id"]

    def check_registered_draft_asset(record_asset: Any) -> dict[str, Any] | None:
        # Only the new verified token is affected. Its stored draft/cached
        # outcome cannot bypass its capability gate through an ETH route.
        from verified_assets import REGISTERED_TOKEN_ASSETS
        if norm in REGISTERED_TOKEN_ASSETS or record_asset in REGISTERED_TOKEN_ASSETS:
            if record_asset != norm:
                raise HTTPException(status_code=400, detail={
                    "wallet_engine": "draft_asset_mismatch",
                    "message": "Use the asset route matching the server-issued draft.",
                })
            # Persisted exact outcomes are read-only, even after an issuer
            # pause/upgrade. Capability checks guard only a NEW relay below.
        return None

    if not registered and ethereum_mainnet_send_paused():
        return _mainnet_send_paused_envelope(norm)
                                      
    if norm != "ETH" and norm not in MAINNET_ERC20_TOKEN_ASSETS:
        return {
            "status":  "broadcast_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "asset_not_enabled_on_mainnet",
            "message": (
                "Mainnet broadcast is only enabled for ETH, "
                "USDT_ERC20, USDC_ERC20 and verified PAXG_ERC20/KAG_ERC20 in this build."
            ),
        }
    if not is_valid_signed_tx_hex(payload.signedTransaction):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signed_tx",
                "message": (
                    "The signed transaction must be a 0x-prefixed "
                    "hex string of plausible length."
                ),
            },
        )
                         
    rpc_url = ethereum_mainnet_rpc_url()
    if not registered and not rpc_url:
        return {
            "status":  "broadcast_unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot broadcast the mainnet transaction: the "
                "operator has not configured an Ethereum Mainnet "
                "RPC endpoint."
            ),
        }
                                                                
                                                               
    idem_key = _validate_idempotency_key(
        getattr(payload, "idempotencyKey", None),
    )
    if idem_key:
        cached, conflict = _lookup_idempotent_broadcast(
            vault_id, idem_key, payload.signedTransaction,
        )
        if conflict:
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_idem_conflict "
                "vault=%s asset=%s",
                str(vault_id)[:8] + "…", norm,
            )
            raise HTTPException(
                status_code=409,
                detail={
                    "wallet_engine": "idempotency_conflict",
                    "message": (
                        "This idempotency key was already used for a "
                        "different signed transaction. Generate a "
                        "fresh key for a new send attempt."
                    ),
                },
            )
        if cached is not None:
            stored_gate = check_registered_draft_asset(cached.get("asset"))
            if stored_gate is not None:
                return stored_gate
            logger.info(
                "[WALLET-ENGINE] mainnet_broadcast_idem_hit "
                "vault=%s asset=%s",
                str(vault_id)[:8] + "…", norm,
            )
            return cached
                              
    rate_blocked = _check_mainnet_broadcast_rate_limit(vault_id) if not registered else None
    if rate_blocked is not None:
        raise HTTPException(
            status_code=429,
            detail=rate_blocked["envelope"],
            headers={
                "Retry-After": str(rate_blocked["retry_after"]),
            },
        )

    from evm_networks import NETWORK_ETHEREUM_MAINNET















    raw_draft_id = getattr(payload, "draftId", None)
    draft_id = _validate_draft_id(raw_draft_id)
    if draft_id is None:
        logger.warning(
            "[WALLET-ENGINE] mainnet_broadcast_missing_draft_id "
            "vault=%s asset=%s",
            str(vault_id)[:8] + "…", norm,
        )
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "draft_id_required",
                "message": (
                    "Mainnet broadcast requires a fresh draftId "
                    "issued by /send/draft. Re-draft and retry."
                ),
            },
        )




    # 2026-07-13: draft state machine.
    #     ACTIVE  --claim-->  CLAIMED  --consume-->  CONSUMED
    #                             |
    #                             +-- release (post-claim failure)
    #
    # Verification runs BEFORE claim, so a verify failure returns 400
    # from the pre-claim step without touching draft state -- no
    # release is needed on the verify-failure path. release_draft is
    # invoked only if the wallet-lock acquisition fails AFTER claim,
    # to hand ownership back so a fresh worker can retry.
    #
    # STEP 1: SELECT-only load. Cannot mutate draft state -- the
    # signed-tx verification MUST run before any state change so a
    # malformed / mismatching signed tx cannot burn a legitimate
    # draft.
    draft, err = _load_mainnet_draft_readonly(
        draft_id=draft_id,
        vault_id=vault_id,
        network_id=NETWORK_ETHEREUM_MAINNET,
    )
    if err is not None or draft is None:
        logger.warning(
            "[WALLET-ENGINE] mainnet_broadcast_draft_%s "
            "vault=%s asset=%s",
            err or "missing", str(vault_id)[:8] + "…", norm,
        )
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": err or "unknown_or_expired_draft",
                "message": (
                    "Mainnet broadcast: the draft is unknown or has "
                    "expired. Re-draft and retry."
                ),
            },
        )




    stored_gate = check_registered_draft_asset(draft.get("asset"))
    if stored_gate is not None:
        return stored_gate

    if draft.get("paxg_ciphertext_bound") or draft.get("kag_ciphertext_bound"):
        from evm_signed_tx_verify import decode_and_recover
        from paxg_draft_binding import bind_decoded_paxg_draft, bind_decoded_kag_draft
        decoded = decode_and_recover(str(payload.signedTransaction))
        try:
            if decoded is None:
                raise ValueError(norm.split("_")[0].lower() + "_encrypted_draft_binding_failed")
            binder = bind_decoded_kag_draft if draft.get("kag_ciphertext_bound") else bind_decoded_paxg_draft
            draft = binder(draft, decoded)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail={
                "wallet_engine": str(exc), "status": "signed_tx_binding_failed",
                "asset": norm, "message": (
                    "The signed transfer does not match its encrypted reviewed draft. "
                    "Review a fresh draft before retrying."
                ),
            }) from None

    if draft.get("consumed"):
        # 2026-07-13 CONSUMED replay dispatch.
        #
        # The previous version returned `already_submitted` for ANY
        # same-tx replay against a consumed draft. That was wrong for
        # explicit RPC rejections: the client had proof the provider
        # rejected the tx yet was told it was already_submitted. We
        # now persist the true broadcast outcome on the draft row
        # (`broadcast_outcome`) and dispatch the replay envelope from
        # that.
        #
        # Crash-window semantics: a CONSUMED row whose
        # `broadcast_outcome IS NULL` means the worker process
        # crashed between `consume_claimed_draft` and
        # `record_broadcast_outcome`. Conservative: treat as
        # `submission_uncertain`. The transaction MAY have been
        # submitted; the client should poll the local hash before
        # assuming rejection.
        cached_hash = draft.get("local_tx_hash")
        outcome = draft.get("broadcast_outcome")
        from evm_signed_tx_verify import compute_local_tx_hash
        submitted_hash = compute_local_tx_hash(
            str(payload.signedTransaction),
        )
        different_tx = not (
            cached_hash
            and submitted_hash
            and cached_hash.lower() == submitted_hash.lower()
        )
        if different_tx:
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_replay_wrong_tx "
                "vault=%s asset=%s outcome=%s",
                str(vault_id)[:8] + "…", norm, outcome,
            )
            raise HTTPException(
                status_code=409,
                detail={
                    "wallet_engine": "draft_already_consumed",
                    "message": (
                        "The draft was already broadcast against a "
                        "different signed transaction. Draft a new "
                        "send if you need to retry."
                    ),
                },
            )

        # Same-tx replay. Dispatch on persisted outcome.
        logger.info(
            "[WALLET-ENGINE] mainnet_broadcast_replay "
            "vault=%s asset=%s outcome=%s hash=%s",
            str(vault_id)[:8] + "…", norm,
            outcome or "pending", cached_hash[:14],
        )
        if outcome == "submitted" or outcome == "already_known":
            return {
                "status":  "already_submitted",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "txHash":  cached_hash,
                "message": (
                    "This draft was already broadcast with this "
                    "exact signed transaction. Check the transaction "
                    "status page for confirmation state."
                ),
            }
        if outcome == "explicitly_rejected":
            return {
                "status":  "broadcast_rejected",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "txHash":  cached_hash,
                "reason":  "previously_rejected_by_rpc",
                "message": (
                    "This signed transaction was previously rejected "
                    "by the mainnet RPC provider (for example: "
                    "insufficient funds, invalid sender, or intrinsic "
                    "gas too low). The old draft is permanently "
                    "consumed under the single-attempt policy; draft "
                    "a fresh send to retry."
                ),
            }
        # outcome == "submission_uncertain" OR outcome IS NULL
        # (crash window between consume and outcome persist).
        return {
            "status":  "submission_uncertain",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  cached_hash,
            "reason":  outcome or "outcome_not_recorded",
            "message": (
                "This draft's broadcast outcome is uncertain "
                "(transport ambiguity or a worker process interrupted "
                "between transaction consume and outcome persistence). "
                "The transaction MAY have been accepted by the "
                "network. Check the transaction status page with the "
                "returned txHash before drafting a new send."
            ),
        }
    sender_address = str(draft.get("sender_address", "")).strip()
    if not sender_address:
        raise HTTPException(
            status_code=500,
            detail={
                "wallet_engine": "draft_missing_sender",
                "message": "Draft has no sender address on record.",
            },
        )




    from evm_signed_tx_verify import (
        verify_signed_tx_against_draft, compute_local_tx_hash,
    )
    verify = verify_signed_tx_against_draft(
        raw_signed_tx_hex=str(payload.signedTransaction),
        draft=draft,
    )
    if not verify.ok:
        logger.warning(
            "[WALLET-ENGINE] mainnet_signed_tx_binding_failed "
            "vault=%s asset=%s reason=%s field=%s",
            str(vault_id)[:8] + "…", norm,
            verify.reason, verify.field,
        )
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": verify.reason
                    or "signed_tx_binding_failed",
                "status":        "signed_tx_binding_failed",
                "asset":         norm,
                "network":       "Ethereum Mainnet",
                "field":         verify.field,
                "message": (
                    "The signed transaction does not match the "
                    "server-issued draft's fields. Re-sign with the "
                    "drafted parameters and retry with the same "
                    "draftId."
                ),
            },
        )

    local_tx_hash = verify.decoded.local_tx_hash

    if registered:
        # A durable submitted/uncertain/rejected exact replay has already
        # returned above. No newer issuer/config condition can erase its hash.
        integration_error = _mainnet_asset_gate(norm, "send_broadcast")
        if integration_error is not None:
            return integration_error
        if ethereum_mainnet_send_paused():
            return _mainnet_send_paused_envelope(norm)
        if not rpc_url:
            return {"status": "broadcast_unavailable", "asset": norm,
                    "network": "Ethereum Mainnet", "reason": "rpc_not_configured",
                    "message": "No configured Ethereum RPC is available for a new transfer."}
        rate_blocked = _check_mainnet_broadcast_rate_limit(vault_id)
        if rate_blocked is not None:
            raise HTTPException(status_code=429, detail=rate_blocked["envelope"],
                                headers={"Retry-After": str(rate_blocked["retry_after"])})

    # No claim/consume/network relay until fresh exact issuer controls pass.
    from verified_assets import kag_address_gate
    issuer_error = kag_address_gate(norm, "send_broadcast", sender=sender_address,
                                    recipient=draft.get("destination_address"),
                                    data_hex=draft.get("data_hex", "0x"))
    if issuer_error is not None:
        return issuer_error








    claim_token, claim_err = _claim_mainnet_draft(
        draft_id=draft_id,
        vault_id=vault_id,
        network_id=NETWORK_ETHEREUM_MAINNET,
        lease_secs=60,
    )
    if claim_token is None:
        logger.warning(
            "[WALLET-ENGINE] mainnet_broadcast_draft_claim_%s "
            "vault=%s asset=%s",
            claim_err or "missing",
            str(vault_id)[:8] + "…", norm,
        )
        status_code = 409 if claim_err == "draft_already_claimed" else 400
        raise HTTPException(
            status_code=status_code,
            detail={
                "wallet_engine": claim_err or "draft_claim_failed",
                "message": (
                    "Mainnet broadcast: the draft could not be "
                    "atomically claimed. Retry with a fresh draft "
                    "if this persists."
                ),
            },
        )




    lock_token = _try_acquire_mainnet_wallet_lock(
        NETWORK_ETHEREUM_MAINNET, sender_address,
    )
    if not lock_token:

        _release_claimed_mainnet_draft(
            draft_id=draft_id, claim_token=claim_token,
        )
        logger.warning(
            "[WALLET-ENGINE] mainnet_wallet_broadcast_inflight "
            "vault=%s asset=%s",
            str(vault_id)[:8] + "…", norm,
        )
        raise HTTPException(
            status_code=409,
            detail={
                "wallet_engine": "wallet_broadcast_inflight",
                "status":        "wallet_broadcast_inflight",
                "asset":         norm,
                "network":       "Ethereum Mainnet",
                "message": (
                    "Another mainnet send for this wallet is already "
                    "in flight. Wait for it to finish before "
                    "submitting a new send from this wallet."
                ),
            },
        )

    try:



        consumed = _consume_claimed_mainnet_draft(
            draft_id=draft_id,
            claim_token=claim_token,
            local_tx_hash=local_tx_hash,
        )
        if not consumed:



            logger.warning(
                "[WALLET-ENGINE] mainnet_claim_lost_before_consume "
                "vault=%s asset=%s",
                str(vault_id)[:8] + "…", norm,
            )
            raise HTTPException(
                status_code=409,
                detail={
                    "wallet_engine": "draft_claim_lost",
                    "message": (
                        "The draft's claim expired before this "
                        "worker could consume it. Re-draft and "
                        "retry."
                    ),
                },
            )

        try:
            tx_hash = eth_send_raw_transaction_at_url(
                rpc_url, payload.signedTransaction,
            )
        except EvmRpcError as exc:






            rpc_msg_lower = (
                (exc.rpc_error_message or "").lower()
                if not exc.is_ambiguous else ""
            )
            is_already_known = (
                not exc.is_ambiguous
                and (
                    "already known" in rpc_msg_lower
                    or "known transaction" in rpc_msg_lower
                )
            )
            is_nonce_too_low = (
                not exc.is_ambiguous
                and "nonce too low" in rpc_msg_lower
            )
            vault_prefix = str(vault_id)[:8] + "…"
            if is_already_known:
                logger.info(
                    "[WALLET-ENGINE] mainnet_broadcast_already_known "
                    "vault=%s asset=%s localHash=%s",
                    vault_prefix, norm, local_tx_hash[:14],
                )
                _record_mainnet_broadcast_outcome(
                    draft_id=draft_id, claim_token=claim_token,
                    outcome="already_known",
                )
                envelope = {
                    "status":  "already_submitted",
                    "asset":   norm,
                    "network": "Ethereum Mainnet",
                    "txHash":  local_tx_hash,
                    "message": (
                        "The mainnet RPC provider reports this "
                        "exact transaction is already known to "
                        "the network. Check the transaction "
                        "status page with the returned txHash."
                    ),
                }
                _record_idempotent_broadcast(
                    vault_id, idem_key or "",
                    payload.signedTransaction, envelope,
                )
                return envelope
            if exc.is_ambiguous or is_nonce_too_low:
                logger.warning(
                    "[WALLET-ENGINE] mainnet_broadcast_uncertain "
                    "vault=%s asset=%s reason=%s ambiguous=%s "
                    "rpcCode=%s localHash=%s",
                    vault_prefix, norm, exc.code,
                    "yes" if exc.is_ambiguous else "no",
                    exc.rpc_error_code, local_tx_hash[:14],
                )
                if is_nonce_too_low:
                    uncertain_msg = (
                        "The mainnet RPC provider returned "
                        "`nonce too low`. This can happen if "
                        "this sender's nonce was already "
                        "consumed by a prior successful "
                        "broadcast (possibly through a different "
                        "provider). The transaction MAY already "
                        "be on-chain. Check the transaction "
                        "status page with the returned txHash "
                        "before assuming rejection or re-signing "
                        "with a new nonce."
                    )
                else:
                    uncertain_msg = (
                        "The mainnet RPC connection was "
                        "interrupted during broadcast. The "
                        "transaction MAY have been accepted by "
                        "the network. Check the transaction "
                        "status page with the returned txHash. "
                        "Do not re-sign with a new nonce until "
                        "the status is confirmed as `not_found` "
                        "on the network."
                    )
                _record_mainnet_broadcast_outcome(
                    draft_id=draft_id, claim_token=claim_token,
                    outcome="submission_uncertain",
                )
                envelope = {
                    "status":  "submission_uncertain",
                    "asset":   norm,
                    "network": "Ethereum Mainnet",
                    "reason":  exc.code,
                    "txHash":  local_tx_hash,
                    "message": uncertain_msg,
                }
                _record_idempotent_broadcast(
                    vault_id, idem_key or "",
                    payload.signedTransaction, envelope,
                )
                return envelope
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_unavailable "
                "vault=%s asset=%s reason=%s rpcCode=%s",
                vault_prefix, norm, exc.code, exc.rpc_error_code,
            )
            _record_mainnet_broadcast_outcome(
                draft_id=draft_id, claim_token=claim_token,
                outcome="explicitly_rejected",
            )
            envelope = {
                "status":  "broadcast_unavailable",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  exc.code,
                "message": (
                    "Cannot broadcast the mainnet transaction: "
                    "the upstream Ethereum Mainnet RPC returned "
                    "an explicit rejection. The draft was "
                    "consumed under the single-attempt policy; "
                    "retrying requires a fresh draft."
                ),
            }
            _record_idempotent_broadcast(
                vault_id, idem_key or "",
                payload.signedTransaction, envelope,
            )
            return envelope
        # 2026-07-13 (canary hardening): a returned hash from
        # `eth_send_raw_transaction_at_url` is NOT sufficient evidence
        # for `submitted`. The production canary (draft
        # 02ctGuBjqYXERNxD1k5AiplGgc_dyg5a, local hash
        # 0x783ddc09…4c415b) received a valid-shaped hash from the
        # provider yet was never visible on any Ethereum mainnet RPC
        # (`getTransactionByHash` → null; `getTransactionReceipt`
        # → null; sender balance unchanged). The old classification
        # was wrong. Rules now:
        #
        #   (a) If the provider's returned hash differs from our
        #       locally-derived hash, the provider is not echoing what
        #       we asked it to broadcast. This is not proof of
        #       submission — return `submission_uncertain` with the
        #       LOCAL hash so the client can keep checking.
        #   (b) Bounded post-broadcast visibility poll against
        #       `eth_getTransactionByHash` + `eth_getTransactionReceipt`
        #       (see `_mainnet_visibility_after_broadcast`). If the tx
        #       is observed within the budget → `submitted`. If not
        #       observed → `submission_uncertain`.
        #
        # `submitted` from here on means "at least one Ethereum RPC
        # can name this transaction". `submission_uncertain` means
        # "broadcast was attempted but the transaction is not yet
        # observable" — the client keeps polling the status endpoint.
        returned_hash_lc = (tx_hash or "").lower()
        local_hash_lc = local_tx_hash.lower()
        vault_prefix = str(vault_id)[:8] + "…"
        if returned_hash_lc != local_hash_lc:
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_hash_mismatch "
                "vault=%s asset=%s returnedPrefix=%s localPrefix=%s",
                vault_prefix, norm,
                returned_hash_lc[:10], local_hash_lc[:10],
            )
            _record_mainnet_broadcast_outcome(
                draft_id=draft_id, claim_token=claim_token,
                outcome="submission_uncertain",
            )
            envelope = {
                "status":  "submission_uncertain",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "returned_hash_mismatch",
                "txHash":  local_tx_hash,
                "message": (
                    "The mainnet RPC provider echoed a different "
                    "transaction hash than the one we signed. This "
                    "is not proof the transaction was broadcast. "
                    "Check the transaction status page with the "
                    "returned txHash before assuming success or "
                    "re-signing with a new nonce."
                ),
            }
            _record_idempotent_broadcast(
                vault_id, idem_key or "",
                payload.signedTransaction, envelope,
            )
            return envelope
        visible, visibility_reason = _mainnet_visibility_after_broadcast(
            rpc_url=rpc_url, local_tx_hash=local_tx_hash,
        )
        if not visible:
            logger.warning(
                "[WALLET-ENGINE] mainnet_broadcast_invisible "
                "vault=%s asset=%s localPrefix=%s lastReason=%s",
                vault_prefix, norm,
                local_hash_lc[:10], visibility_reason,
            )
            _record_mainnet_broadcast_outcome(
                draft_id=draft_id, claim_token=claim_token,
                outcome="submission_uncertain",
            )
            envelope = {
                "status":  "submission_uncertain",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "reason":  "not_yet_visible",
                "txHash":  local_tx_hash,
                "message": (
                    "The mainnet RPC provider accepted the raw "
                    "transaction but no Ethereum node has yet "
                    "reported seeing it. The transaction MAY still "
                    "propagate. Check the transaction status page "
                    "with the returned txHash. Do not re-sign with "
                    "a new nonce until the status is confirmed as "
                    "`not_found` on the network."
                ),
            }
            _record_idempotent_broadcast(
                vault_id, idem_key or "",
                payload.signedTransaction, envelope,
            )
            return envelope
        logger.info(
            "[WALLET-ENGINE] mainnet_broadcast_ok vault=%s asset=%s "
            "txHashPrefix=%s visibleVia=%s",
            vault_prefix, norm,
            local_hash_lc[:10], visibility_reason,
        )
        _record_mainnet_broadcast_outcome(
            draft_id=draft_id, claim_token=claim_token,
            outcome="submitted",
        )
        envelope = {
            "status":  "submitted",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  local_tx_hash,
        }
        _record_idempotent_broadcast(
            vault_id, idem_key or "",
            payload.signedTransaction, envelope,
        )
        return envelope
    finally:
        _release_mainnet_wallet_lock(
            NETWORK_ETHEREUM_MAINNET, sender_address, lock_token,
        )


@router.get(
    "/crypto/wallet/network/{network}/{asset}/transaction/{tx_hash}",
)
def get_transaction_status_network(
    network: str,
    asset: str,
    tx_hash: str,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled, is_send_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_transaction_status(asset, tx_hash)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_transaction_status(asset, tx_hash)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_send_not_enabled_envelope(asset)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset,
                capability="transaction_status",
            )
        return get_transaction_status(asset, tx_hash, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
                                                                    
                                                                   
        from vault_config import ethereum_mainnet_erc20_receive_enabled
        if not (
            is_receive_enabled(nid)
            or is_send_enabled(nid)
            or ethereum_mainnet_erc20_receive_enabled()
        ):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset,
                capability="transaction_status",
            )
        return _get_mainnet_transaction_status(asset, tx_hash)
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="transaction_status",
    )


def _get_mainnet_transaction_status(
    asset: str, tx_hash: str,
) -> dict[str, Any]:
    """
    Post-broadcast transaction visibility endpoint.

    2026-07-13 (canary hardening): the old implementation ONLY called
    `eth_getTransactionReceipt`. That cannot distinguish
    "the transaction is in the mempool waiting to be mined" from
    "no Ethereum node has ever seen this hash" — both return
    `receipt=null`. The production canary lived in that second bucket
    for hours and the old status endpoint kept reporting `pending`,
    which is inconsistent with the truth ("not visible anywhere").
    The status lifecycle is now:

        not_found  → getTransactionByHash null AND getTransactionReceipt null
                     (nothing on the network can name this hash)
        pending    → getTransactionByHash returns an envelope but
                     receipt is null (in mempool, awaiting inclusion)
        confirmed  → receipt.status == "0x1"
        failed     → receipt.status == "0x0"
        unavailable → transport error hitting the RPC

    The client uses `not_found` to progressively escalate the local
    outgoing Activity row from `submission_uncertain` towards
    `dropped/unknown` after a documented time window, WITHOUT
    inferring confirmation from any of it.
    """
    from evm_rpc import (
        EvmRpcError, eth_get_transaction_by_hash_at_url,
        eth_get_transaction_receipt_at_url, is_valid_tx_hash,
    )
    from vault_config import ethereum_mainnet_rpc_url
    norm = _normalize_asset(asset)

    if not is_valid_tx_hash(tx_hash):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_tx_hash",
                "message": (
                    "The transaction hash must be 0x + 64 hex chars."
                ),
            },
        )

    rpc_url = ethereum_mainnet_rpc_url()
    if not rpc_url:
        return {
            "status":  "unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  tx_hash,
            "reason":  "rpc_not_configured",
        }

    try:
        by_hash = eth_get_transaction_by_hash_at_url(rpc_url, tx_hash)
    except EvmRpcError as exc:
        return {
            "status":  "unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  tx_hash,
            "reason":  exc.code,
        }

    try:
        receipt = eth_get_transaction_receipt_at_url(rpc_url, tx_hash)
    except EvmRpcError as exc:
        return {
            "status":  "unavailable",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  tx_hash,
            "reason":  exc.code,
        }

    if receipt is None:
        if by_hash is None:
            return {
                "status":  "not_found",
                "asset":   norm,
                "network": "Ethereum Mainnet",
                "txHash":  tx_hash,
            }
        return {
            "status":  "pending",
            "asset":   norm,
            "network": "Ethereum Mainnet",
            "txHash":  tx_hash,
        }

    raw_status = receipt.get("status")
    if raw_status == "0x1":
        status_str = "confirmed"
    elif raw_status == "0x0":
        status_str = "failed"
    else:
        status_str = "unknown"

    block_number_hex = receipt.get("blockNumber")
    block_number: Optional[int] = None
    if isinstance(block_number_hex, str) and block_number_hex.startswith("0x"):
        try:
            block_number = int(block_number_hex, 16)
        except ValueError:
            block_number = None

    return {
        "status":      status_str,
        "asset":       norm,
        "network":     "Ethereum Mainnet",
        "txHash":      tx_hash,
        "blockNumber": block_number,
    }


# ---------------------------------------------------------------
# 2026-07-13 (durability slice). Vault-scoped authenticated read
# of the outgoing send history — the durable source of truth that
# lets the Activity card survive Flutter web reload / browser
# restart / re-authentication on a second device.
#
# Only projects fields already stored on `crypto_mainnet_drafts`
# (register_draft → consume_claimed_draft → record_broadcast_outcome).
# No duplicate transaction truth is created; a "draft" that never
# reached `consumed_at` never appears here.
#
# The response is deliberately narrow — never includes claim tokens,
# claim-lease timestamps, or draft-expiry timestamps. Only the
# fields the Activity card needs to render a row + let the client
# fetch chain-observed status via /transaction/{tx_hash}.
#
# Sepolia and non-EVM networks return an empty list: their outgoing
# state lives in the indexer + the client's LocalOutgoingTxStore.
# Mainnet is where the canary-caliber durability guarantee is
# required and where the shared-state Postgres store already exists.
# ---------------------------------------------------------------
# ---------------------------------------------------------------
# 2026-07-14 (Round 8 hardening): authoritative pre-sign +
# pre-broadcast draft-expiry verification.
#
# The Round-7 SOL/TRON panels signed transactions locally and only
# learned the draft had expired when the broadcast came back
# `draft_expired`. That leaked secrets (fetched + decrypted +
# signed) for a draft that never had a chance of landing on-chain.
# This endpoint lets the client fail closed BEFORE any of that
# happens.
#
# The response is intentionally narrow: `expired: bool` + a
# reason. Nothing that could leak internal state (no claim tokens,
# no lock leases, no vault_id in the body — vault scoping is
# enforced by the WHERE clause in load_draft_readonly).
#
# Fail-closed semantics:
#   * unknown / mismatched / consumed draft → `expired: true`
#     with a distinct reason so the client can preserve the form
#     and prompt for re-draft.
#   * RPC unavailable for the chain-observed side (Solana block
#     height) → `expired: null` — the client reads this as
#     "cannot verify" and BLOCKS the flow. Never treats null as
#     "not expired".
# ---------------------------------------------------------------
@router.get(
    "/crypto/wallet/network/{network}/draft/{draft_id}/expiry",
)
def get_draft_expiry_network(
    network: str,
    draft_id: str,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err

    validated = _validate_draft_id(draft_id)
    if validated is None:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_draft_id",
                "message": "The draft_id must be 16-64 chars from "
                           "[A-Za-z0-9_-].",
            },
        )

    if nid == NETWORK_SOLANA_MAINNET:
        return _get_solana_draft_expiry(
            draft_id=validated,
            vault_id=str(principal["vault_id"]),
        )
    if nid == NETWORK_TRON_MAINNET:
        return _get_tron_draft_expiry(
            draft_id=validated,
            vault_id=str(principal["vault_id"]),
        )
    # Non-SOL/TRON networks don't have this concept surface today.
    # ETH uses nonce-based ordering rather than expiry.
    return {
        "expired": False,
        "network": network,
        "reason": "no_expiry_semantics",
    }


def _get_solana_draft_expiry(
    *, draft_id: str, vault_id: str,
) -> dict[str, Any]:
    """SOL draft expiry = the draft row was consumed, OR the
    current chain block height exceeds `last_valid_block_height`.

    Chain observation is authoritative. If the RPC cannot be
    reached the response is `expired: null` (unverifiable) — the
    client MUST treat this as a block signal, not a green light.
    """
    draft, err = _solana_store.load_draft_readonly(
        draft_id=draft_id, vault_id=vault_id,
        network_id=NETWORK_SOLANA_MAINNET,
    )
    if draft is None:
        return {
            "expired": True,
            "network": "solana_mainnet",
            "reason": err or "unknown_draft",
        }
    if draft.get("consumed"):
        return {
            "expired": True,
            "network": "solana_mainnet",
            "reason": "draft_already_consumed",
        }
    from vault_config import solana_rpc_url
    from solana_rpc import (
        SolanaRpcError, sol_get_block_height_at_url,
    )
    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "expired": None,
            "network": "solana_mainnet",
            "reason": "rpc_not_configured",
        }
    try:
        current = sol_get_block_height_at_url(rpc_url)
    except SolanaRpcError as exc:
        return {
            "expired": None,
            "network": "solana_mainnet",
            "reason": exc.code,
        }
    from crypto_wallet_draft_expiry import (
        SOLANA_EXPIRY_REASON_EXCEEDED,
        SOLANA_EXPIRY_REASON_STILL_VALID,
        solana_draft_expired_by_blockheight,
    )
    raw_last_valid = draft.get("last_valid_block_height")
    try:
        last_valid = int(raw_last_valid) if raw_last_valid is not None else 0
    except (TypeError, ValueError):
        return {
            "expired": True,
            "network": "solana_mainnet",
            "reason": "malformed_last_valid_block_height",
        }
    if last_valid <= 0:
        return {
            "expired": True,
            "network": "solana_mainnet",
            "reason": "malformed_last_valid_block_height",
        }
    expired = solana_draft_expired_by_blockheight(
        current_block_height=current,
        last_valid_block_height=last_valid,
    )
    return {
        "expired": expired,
        "network": "solana_mainnet",
        "currentBlockHeight": current,
        "lastValidBlockHeight": last_valid,
        "reason": (
            SOLANA_EXPIRY_REASON_EXCEEDED
            if expired else SOLANA_EXPIRY_REASON_STILL_VALID
        ),
    }


def _get_tron_draft_expiry(
    *, draft_id: str, vault_id: str,
) -> dict[str, Any]:
    """TRON draft expiry = the draft row was consumed, OR the
    server clock has passed `expiration_ms`.

    TRON transactions include an in-network `expiration` timestamp;
    the state machine refuses to consume past-expiration drafts.
    This endpoint exposes the same check so the client can fail
    closed before signing.
    """
    draft, err = _tron_store.load_draft_readonly(
        draft_id=draft_id, vault_id=vault_id,
        network_id=NETWORK_TRON_MAINNET,
    )
    if draft is None:
        return {
            "expired": True,
            "network": "tron_mainnet",
            "reason": err or "unknown_draft",
        }
    if draft.get("consumed"):
        return {
            "expired": True,
            "network": "tron_mainnet",
            "reason": "draft_already_consumed",
        }
    from crypto_wallet_draft_expiry import (
        TRON_EXPIRY_REASON_EXPIRATION_PASSED,
        TRON_EXPIRY_REASON_STILL_VALID,
        tron_draft_expired_by_expiration_ms,
    )
    now_ms = int(_now_secs() * 1000)
    raw_exp = draft.get("expiration_ms")
    try:
        exp_ms = int(raw_exp) if raw_exp is not None else 0
    except (TypeError, ValueError):
        return {
            "expired": True,
            "network": "tron_mainnet",
            "reason": "malformed_expiration_ms",
        }
    if exp_ms <= 0:
        return {
            "expired": True,
            "network": "tron_mainnet",
            "reason": "draft_missing_expiration",
        }
    expired = tron_draft_expired_by_expiration_ms(
        now_ms=now_ms, expiration_ms=exp_ms,
    )
    return {
        "expired": expired,
        "network": "tron_mainnet",
        "nowMs": now_ms,
        "expirationMs": exp_ms,
        "reason": (
            TRON_EXPIRY_REASON_EXPIRATION_PASSED
            if expired else TRON_EXPIRY_REASON_STILL_VALID
        ),
    }


# ---------------------------------------------------------------
# 2026-07-14 (Round 10 — Max UX): fee-estimate endpoint.
#
# The Max button on the Send form must not depend on the user
# entering an amount + tapping Review first. This endpoint returns
# an authoritative maximum-fee estimate for a plain transfer to
# `destinationAddress` so the client can compute
#     maxAmount = verifiedBalance - authorizedMaxFeeBaseUnits
# and populate the amount field directly.
#
# Design:
#   * NO persisted draft — this is a read-only estimate.
#   * NO state machine — no claim / consume / broadcast slot.
#   * NO secret retrieval.
#   * Same billing entitlement + trusted-device gates as send/draft.
#   * Same authoritative RPC helpers as the real draft path
#     (eth_estimate_gas × gas_price for EVM, getFeeForMessage for
#     SOL) so the number the client subtracts is the number the
#     real draft would show.
#   * Fail-closed on any RPC error → the client shows a simple
#     "Maximum amount is temporarily unavailable" message.
#
# For ERC-20 tokens the endpoint returns the ETH gas fee that the
# ERC-20 transfer would cost — but the ERC-20 Max button uses the
# full token balance in base units (does NOT subtract this fee),
# and this value is exposed here only so the client can surface a
# separate "requires enough ETH for gas" warning if the ETH
# balance is below it.
#
# For TRC-20 the same principle applies: Max = full token balance;
# the endpoint is not called for TRC-20 Max. TRC-20 draft flow
# already verifies feeLimitSun < TRX balance before signing.
# ---------------------------------------------------------------
@router.post(
    "/crypto/wallet/network/{network}/send/fee_estimate",
)
def get_send_fee_estimate_network(
    network: str,
    payload: SendFeeEstimatePayload,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    if nid == NETWORK_SOLANA_MAINNET:
        return _get_solana_send_fee_estimate(payload)
    from evm_networks import NETWORK_ETHEREUM_MAINNET
    if nid == NETWORK_ETHEREUM_MAINNET:
        return _get_mainnet_send_fee_estimate(payload)
    return {
        "status":  "fee_estimate_unavailable",
        "network": network,
        "reason":  "no_fee_estimate_semantics",
        "message": (
            "Max on this network does not require a server fee "
            "estimate — use the full verified balance."
        ),
    }


def _get_mainnet_send_fee_estimate(
    payload: SendFeeEstimatePayload,
) -> dict[str, Any]:
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, chain_id_for, token_contract_for,
    )
    from evm_rpc import (
        EvmRpcError, encode_erc20_transfer_calldata,
        eth_block_number_at_url, eth_chain_id_at_url,
        eth_estimate_gas_at_url, eth_gas_price_wei_at_url,
        is_valid_eth_address,
    )
    from vault_config import ethereum_mainnet_rpc_url
    norm = _normalize_asset(payload.asset)
    integration_error = _mainnet_asset_gate(norm, "fee_estimate")
    if integration_error is not None:
        return integration_error
    from verified_assets import REGISTERED_TOKEN_ASSETS, paxg_amount_base_units, kag_address_gate
    exact_paxg_units = None
    if norm in REGISTERED_TOKEN_ASSETS:
        try:
            exact_paxg_units = paxg_amount_base_units(payload.amountEth)
        except (TypeError, ValueError):
            return {
                "status": "fee_estimate_unavailable", "network": "ethereum_mainnet",
                "reason": "exact_" + norm.split("_")[0].lower() + "_amount_required",
                "message": "Review an exact positive token amount before estimating its network fee.",
            }
    if norm != "ETH" and norm not in MAINNET_ERC20_TOKEN_ASSETS:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  "unsupported_asset",
        }
    if not is_valid_eth_address(payload.fromAddress):
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  "invalid_from_address",
            "message": (
                "The sender address is not a valid Ethereum "
                "address."
            ),
        }
    if not is_valid_eth_address(payload.destinationAddress):
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  "invalid_destination_address",
            "message": (
                "Enter a valid Ethereum destination address before "
                "using Max."
            ),
        }
    rpc_url = ethereum_mainnet_rpc_url()
    if not rpc_url:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot estimate fee: mainnet RPC is not "
                "configured."
            ),
        }
    expected_chain_id = chain_id_for(NETWORK_ETHEREUM_MAINNET) or 1
    try:
        observed_chain_id = eth_chain_id_at_url(rpc_url)
        block_number = eth_block_number_at_url(rpc_url)
    except EvmRpcError as exc:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  exc.code,
            "message": (
                "Cannot estimate fee: mainnet RPC could not verify "
                "the network."
            ),
        }
    if observed_chain_id != expected_chain_id:
        return {
            "status":          "fee_estimate_unavailable",
            "network":         "ethereum_mainnet",
            "reason":          "chain_mismatch",
            "chainId":         expected_chain_id,
            "chainIdObserved": observed_chain_id,
            "message": (
                "Cannot estimate fee: configured RPC is not "
                "Ethereum Mainnet."
            ),
        }
    is_token = norm in MAINNET_ERC20_TOKEN_ASSETS
    if is_token:
        token_contract = token_contract_for(
            NETWORK_ETHEREUM_MAINNET, norm,
        )
        if not token_contract or not is_valid_eth_address(
            token_contract,
        ):
            return {
                "status":  "fee_estimate_unavailable",
                "network": "ethereum_mainnet",
                "reason":  "token_contract_not_configured",
            }
        try:
            data_hex = encode_erc20_transfer_calldata(
                destination_address=payload.destinationAddress,
                amount_base_units=exact_paxg_units if exact_paxg_units is not None else 1,
            )
        except EvmRpcError as exc:
            return {
                "status":  "fee_estimate_unavailable",
                "network": "ethereum_mainnet",
                "reason":  exc.code,
            }
        tx_to = token_contract
        value_wei = 0
    else:
        data_hex = "0x"
        tx_to = payload.destinationAddress
        # Use `value_wei=0` for the estimate — the estimated gas
        # for a plain ETH transfer does not depend on the value.
        value_wei = 0
    issuer_error = kag_address_gate(norm, "fee_estimate", sender=payload.fromAddress,
                                    recipient=payload.destinationAddress, data_hex=data_hex)
    if issuer_error is not None:
        return issuer_error
    try:
        gas_limit = eth_estimate_gas_at_url(
            rpc_url,
            from_address=payload.fromAddress,
            to_address=tx_to,
            value_wei=value_wei,
            data_hex=data_hex,
        )
        gas_price = eth_gas_price_wei_at_url(rpc_url)
    except EvmRpcError as exc:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "ethereum_mainnet",
            "reason":  exc.code,
            "message": (
                "Maximum amount is temporarily unavailable. Try "
                "again."
            ),
        }
    if norm in REGISTERED_TOKEN_ASSETS and not _paxg_rpc_fee_valid(gas_limit, gas_price):
        return {
            "status": "fee_estimate_unavailable", "asset": norm, "network": "ethereum_mainnet",
            "reason": norm.split("_")[0].lower() + "_fee_parameters_invalid",
            "message": "The Ethereum provider could not supply a valid registered-token network fee.",
        }
    fee_wei = int(gas_limit) * int(gas_price)
    return {
        "status":                   "fee_estimate_ready",
        "network":                  "ethereum_mainnet",
        "asset":                    norm,
        "chainId":                  observed_chain_id,
        "blockNumber":              block_number,
        "authorizedMaxFeeBaseUnits": str(fee_wei),
        "gasLimit":                 str(int(gas_limit)),
        "gasPriceWei":              str(int(gas_price)),
        "estimatedFeeWei":          str(fee_wei),
        "maximumFeeWei":            str(fee_wei),
        "feeSource":                "eth_estimateGas_x_gasPrice",
        **({"amountBaseUnits": str(exact_paxg_units)} if exact_paxg_units is not None else {}),
    }


def _get_solana_send_fee_estimate(
    payload: SendFeeEstimatePayload,
) -> dict[str, Any]:
    from vault_config import solana_rpc_url
    from solana_rpc import (
        SolanaRpcError, build_sol_transfer_message_bytes,
        is_valid_solana_address,
        sol_get_fee_for_message_at_url,
        sol_get_latest_blockhash_at_url,
    )
    import base64 as _base64
    norm = _normalize_asset(payload.asset)
    if norm != _SOLANA_ASSET:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  "unsupported_asset",
        }
    if not is_valid_solana_address(payload.fromAddress):
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  "invalid_from_address",
        }
    if not is_valid_solana_address(payload.destinationAddress):
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  "invalid_destination_address",
            "message": (
                "Enter a valid Solana destination address before "
                "using Max."
            ),
        }
    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  "rpc_not_configured",
        }
    try:
        blockhash_result = sol_get_latest_blockhash_at_url(rpc_url)
        msg_bytes = build_sol_transfer_message_bytes(
            from_address_b58=payload.fromAddress,
            to_address_b58=payload.destinationAddress,
            lamports=1,
            recent_blockhash_b58=blockhash_result["blockhash"],
        )
        msg_b64 = _base64.b64encode(msg_bytes).decode("ascii")
        fee_lamports = sol_get_fee_for_message_at_url(
            rpc_url, msg_b64,
        )
    except SolanaRpcError as exc:
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  exc.code,
            "message": (
                "Maximum amount is temporarily unavailable. Try "
                "again."
            ),
        }
    if fee_lamports <= 0:
        # Malformed / non-positive fee → fail closed.
        return {
            "status":  "fee_estimate_unavailable",
            "network": "solana_mainnet",
            "reason":  "malformed_fee_estimate",
        }
    return {
        "status":                    "fee_estimate_ready",
        "network":                   "solana_mainnet",
        "asset":                     norm,
        "authorizedMaxFeeBaseUnits": str(int(fee_lamports)),
        "feeSource":                 "sol_getFeeForMessage",
    }


@router.get(
    "/crypto/wallet/network/{network}/outgoing/history",
)
def get_outgoing_history_network(
    network: str,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import NETWORK_ETHEREUM_MAINNET
    from vault_config import (
        ethereum_mainnet_token_decimals,
        ethereum_mainnet_token_unit,
    )
    # 2026-07-14 (Round 6 hardening): Solana + TRON durable outgoing
    # history now exists (mirrors ETH). Route each network to its
    # own store.
    if nid == NETWORK_SOLANA_MAINNET:
        try:
            rows = _solana_store.list_outgoing_history(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_SOLANA_MAINNET, limit=100,
            )
        except Exception:
            logger.warning(
                "[WALLET-ENGINE] solana_outgoing_history_failed "
                "vault=%s",
                str(principal["vault_id"])[:8] + "…",
            )
            return {
                "status": "unavailable", "network": network,
                "reason": "history_store_failed",
            }
        out_sol: list[dict[str, Any]] = []
        for r in rows:
            out_sol.append({
                "draftId":              r.get("draft_id"),
                "networkId":            r.get("network_id"),
                "asset":                r.get("asset"),
                "unit":                 "SOL",
                "decimals":             9,
                "fromAddress":          r.get("sender_address"),
                "destinationAddress":   r.get("destination_address"),
                "amountBaseUnits":      str(int(
                    r.get("value_lamports") or 0
                )),
                "feeLamports":          str(int(
                    r.get("fee_lamports") or 0
                )),
                "recentBlockhash":      r.get("recent_blockhash"),
                "lastValidBlockHeight": int(
                    r.get("last_valid_block_height") or 0
                ),
                "localSignature":       r.get("local_signature"),
                "broadcastOutcome":     r.get("broadcast_outcome"),
                "createdAt":            r.get("created_at"),
                "consumedAt":           r.get("consumed_at"),
                "outcomeRecordedAt":    r.get("outcome_recorded_at"),
            })
        return {
            "status": "ok", "network": network, "outgoing": out_sol,
        }
    if nid == NETWORK_TRON_MAINNET:
        try:
            rows = _tron_store.list_outgoing_history(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_TRON_MAINNET, limit=100,
            )
        except Exception:
            logger.warning(
                "[WALLET-ENGINE] tron_outgoing_history_failed vault=%s",
                str(principal["vault_id"])[:8] + "…",
            )
            return {
                "status": "unavailable", "network": network,
                "reason": "history_store_failed",
            }
        out_trn: list[dict[str, Any]] = []
        for r in rows:
            out_trn.append({
                "draftId":              r.get("draft_id"),
                "networkId":            r.get("network_id"),
                "asset":                r.get("asset"),
                "unit":                 "USDT",
                "decimals":             6,
                "fromAddress":          r.get("sender_address"),
                "destinationAddress":   r.get("destination_address"),
                "tokenContractAddress": r.get("token_contract_address"),
                "amountBaseUnits":      str(int(
                    r.get("amount_base_units") or 0
                )),
                "feeLimitSun":          str(int(
                    r.get("fee_limit_sun") or 0
                )),
                "expirationMs":         int(r.get("expiration_ms") or 0),
                "serverTxIdHex":        r.get("server_txid_hex"),
                "localTxIdHex":         r.get("local_txid_hex"),
                "broadcastOutcome":     r.get("broadcast_outcome"),
                "createdAt":            r.get("created_at"),
                "consumedAt":           r.get("consumed_at"),
                "outcomeRecordedAt":    r.get("outcome_recorded_at"),
            })
        return {
            "status": "ok", "network": network, "outgoing": out_trn,
        }
    if nid != NETWORK_ETHEREUM_MAINNET:
        # Sepolia + non-EVM non-SOL/TRON: no durable outgoing store.
        return {
            "status":   "ok",
            "network":  network,
            "outgoing": [],
        }
    try:
        rows = _mainnet_store.list_outgoing_history(
            vault_id=str(principal["vault_id"]),
            network_id=NETWORK_ETHEREUM_MAINNET,
            limit=100,
        )
    except Exception:
        logger.warning(
            "[WALLET-ENGINE] mainnet_outgoing_history_failed vault=%s",
            str(principal["vault_id"])[:8] + "…",
        )
        return {
            "status":  "unavailable",
            "network": network,
            "reason":  "history_store_failed",
        }
    out: list[dict[str, Any]] = []
    for r in rows:
        asset = (r.get("asset") or "").strip()
        is_token = asset in MAINNET_ERC20_TOKEN_ASSETS
        unit = (
            ethereum_mainnet_token_unit(asset) if is_token
            else "ETH"
        )
        decimals = (
            ethereum_mainnet_token_decimals(asset) if is_token
            else 18
        )
        # For token sends the payload value is 0 (native ETH value)
        # and the "amount" is inside dataHex; for the client-friendly
        # response we expose the token amount as amountBaseUnits
        # (parsed from calldata by the client when it needs to
        # render). For native ETH sends, amountBaseUnits == valueWei.
        amount_base_units: Optional[str] = None
        if not is_token:
            amount_base_units = str(int(r.get("value_wei") or 0))
        gas_limit = int(r.get("gas_limit") or 0)
        gas_price = int(r.get("gas_price") or 0)
        fee_wei = gas_limit * gas_price
        out.append({
            "draftId":             r.get("draft_id"),
            "networkId":           r.get("network_id"),
            "asset":               asset,
            "unit":                unit,
            "decimals":            decimals,
            "fromAddress":         r.get("sender_address"),
            "destinationAddress":  r.get("destination_address"),
            "transactionTo":       r.get("transaction_to"),
            "valueWei":            str(int(r.get("value_wei") or 0)),
            "amountBaseUnits":     amount_base_units,
            "dataHex":             r.get("data_hex"),
            "gasLimit":            str(gas_limit),
            "gasPrice":            str(gas_price),
            "feeWei":              str(fee_wei),
            "chainId":             int(r.get("chain_id") or 0),
            "localTxHash":         r.get("local_tx_hash"),
            "broadcastOutcome":    r.get("broadcast_outcome"),
            "createdAt":           r.get("created_at"),
            "consumedAt":          r.get("consumed_at"),
            "outcomeRecordedAt":   r.get("outcome_recorded_at"),
        })
    return {
        "status":   "ok",
        "network":  network,
        "outgoing": out,
    }


@router.get(
    "/crypto/wallet/network/{network}/{asset}/encrypted-secret",
)
def get_encrypted_wallet_secret_network(
    network: str,
    asset: str,
    principal=Depends(require_crypto_entitlement),
):
    if not crypto_wallet_engine_enabled():
        return _engine_off_response()
    nid, err = _resolve_network_for_route(network)
    if err is not None:
        return err
    from evm_networks import (
        NETWORK_ETHEREUM_MAINNET, NETWORK_ETHEREUM_SEPOLIA,
        is_receive_enabled, is_send_enabled,
    )
    if nid == NETWORK_SOLANA_MAINNET:
        return _solana_encrypted_secret(asset, principal)
    if nid == NETWORK_TRON_MAINNET:
        return _tron_encrypted_secret(asset, principal)
    if nid == NETWORK_MONERO_MAINNET:
        return _xmr_send_not_enabled_envelope(asset)
    if nid == NETWORK_ETHEREUM_SEPOLIA:
        if not is_receive_enabled(nid):
            return _network_not_enabled_envelope(
                network_id=nid, asset=asset,
                capability="encrypted_secret",
            )
        return get_encrypted_wallet_secret(asset, principal)
    if nid == NETWORK_ETHEREUM_MAINNET:
        from vault_config import ethereum_mainnet_erc20_receive_enabled
        norm = _normalize_asset(asset)
        integration_error = _mainnet_asset_gate(norm, "encrypted_secret")
        if integration_error is not None:
            return integration_error
                                                                   
                                                                  
        if norm == "ETH":
            if not (is_receive_enabled(nid) or is_send_enabled(nid)):
                return _network_not_enabled_envelope(
                    network_id=nid, asset=norm,
                    capability="encrypted_secret",
                )
        elif norm in MAINNET_ERC20_TOKEN_ASSETS:
            if not (
                ethereum_mainnet_erc20_receive_enabled()
                or is_send_enabled(nid)
            ):
                body = _network_not_enabled_envelope(
                    network_id=nid, asset=norm,
                    capability="encrypted_secret",
                )
                body["wallet_engine"] = "token_receive_disabled"
                return body
        else:
            return _network_not_enabled_envelope(
                network_id=nid, asset=norm,
                capability="encrypted_secret",
            )
                                                                        
                                                                    
        record = _load_wallet_account_record_network(
            principal["vault_id"], "ETH", NETWORK_ETHEREUM_MAINNET,
        )
        if record is None:
            if norm in MAINNET_ERC20_TOKEN_ASSETS:
                return {
                    "status":          "create_eth_mainnet_wallet_first",
                    "asset":           norm,
                    "network":         "Ethereum Mainnet",
                    "underlyingAsset": "ETH",
                }
            return {
                "status":  "no_account",
                "asset":   norm,
                "network": "Ethereum Mainnet",
            }
        secret = record.get("encryptedWalletSecret")
        if not secret:
            update = _wallet_v2_update_required(
                record, norm, "Ethereum Mainnet",
            )
            if update is not None:
                return update
            return {
                "status":  "no_account",
                "asset":   norm,
                "network": "Ethereum Mainnet",
            }
        return {
            "status":                "encrypted_secret_ready",
            "asset":                 norm,
            "network":               "Ethereum Mainnet",
            "encryptedWalletSecret": secret,
        }
    return _network_not_enabled_envelope(
        network_id=nid, asset=asset, capability="encrypted_secret",
    )


_SOLANA_ASSET: str = "SOL"
_SOLANA_NETWORK_LABEL: str = "solana_mainnet"


def _solana_disabled_envelope(
    asset: str, capability: str,
) -> dict[str, Any]:
    return {
        "wallet_engine": "solana_not_enabled",
        "asset":         _normalize_asset(asset),
        "network":       _SOLANA_NETWORK_LABEL,
        "capability":    capability,
        "message":       "Solana is temporarily unavailable.",
    }


def _solana_send_not_enabled_envelope(asset: str) -> dict[str, Any]:
    return {
        "wallet_engine": "solana_send_not_enabled",
        "asset":         _normalize_asset(asset),
        "network":       _SOLANA_NETWORK_LABEL,
        "message":       "Solana sending is not enabled yet.",
    }


def _solana_receive(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import solana_enabled
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="receive",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "receive")
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_SOLANA_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "create_solana_wallet_first",
            "asset":         norm,
            "network":       _SOLANA_NETWORK_LABEL,
            "networkLabel":  "Solana",
            "message": (
                "No Solana wallet exists yet. Create one on this "
                "device to get a real Solana receive address. The "
                "Solana wallet uses a separate key from your "
                "Ethereum wallets."
            ),
        }
    return {
        "wallet_engine": "receive_ready",
        **_wallet_receive_source(record),
        "asset":         norm,
        "network":       _SOLANA_NETWORK_LABEL,
        "networkLabel":  "Solana",
        "walletLabel":   record.get("walletLabel"),
        "publicAddress": record.get("publicAddress"),
        "warning": (
            "Only send SOL on Solana to this address."
        ),
    }


def _solana_balance(
    asset: str, address: Optional[str], principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import solana_enabled, solana_rpc_url
    from solana_rpc import (
        SolanaRpcError, is_valid_solana_address,
        lamports_to_sol_string, sol_get_balance_lamports_at_url,
    )
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="balance",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "balance")

    resolved_address = (address or "").strip()
    if not resolved_address:
        record = _load_wallet_account_record_network(
            principal["vault_id"], norm, NETWORK_SOLANA_MAINNET,
        )
        if record is None:
            return {
                "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
                "asset":           norm,
                "network":         _SOLANA_NETWORK_LABEL,
                "publicAddress":   "",
                "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
                "availableAmount": None,
                "unit":            None,
                "updatedAt":       None,
                "reason":          "no_wallet_yet",
            }
        resolved_address = (record.get("publicAddress") or "").strip()

    if not resolved_address or not is_valid_solana_address(
        resolved_address,
    ):
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _SOLANA_NETWORK_LABEL,
            "publicAddress":   "",
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            None,
            "updatedAt":       None,
            "reason":          "invalid_address",
        }

    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _SOLANA_NETWORK_LABEL,
            "publicAddress":   resolved_address,
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            None,
            "updatedAt":       None,
            "reason":          "rpc_not_configured",
        }
    try:
        lamports = sol_get_balance_lamports_at_url(
            rpc_url, resolved_address,
        )
    except SolanaRpcError as exc:
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _SOLANA_NETWORK_LABEL,
            "publicAddress":   resolved_address,
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            None,
            "updatedAt":       None,
            "reason":          exc.code,
        }

    return {
        "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset":           norm,
        "network":         _SOLANA_NETWORK_LABEL,
        "publicAddress":   resolved_address,
        "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
        "availableAmount": lamports_to_sol_string(lamports),
        "unit":            "SOL",
        "updatedAt":       None,
        "lamports":        str(lamports),
    }


SCHEMA_SOLANA_TX_STATUS_V1: str = "crypto_wallet_transaction_status_v1"


def _solana_transactions(
    asset: str,
    limit: int,
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import solana_enabled, solana_rpc_url
    from solana_rpc import (
        SolanaRpcError,
        sol_get_signatures_for_address_at_url,
    )
    norm = _normalize_asset(asset)
    if not solana_enabled():
        body = _solana_disabled_envelope(norm, "transactions")
        body["transactions"] = []
        return body

    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_SOLANA_MAINNET,
    )
    if record is None:
        return {
            "schema":              "crypto_wallet_transaction_list_v1",
            "asset":               norm,
            "network":             _SOLANA_NETWORK_LABEL,
            "transactionsStatus":  "unavailable",
            "reason":              "no_wallet_yet",
            "message": (
                "Create your Solana wallet first. The activity "
                "feed loads from Solana RPC using your public "
                "wallet address."
            ),
            "transactions":        [],
        }

    address = (record.get("publicAddress") or "").strip()
    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "schema":              "crypto_wallet_transaction_list_v1",
            "asset":               norm,
            "network":             _SOLANA_NETWORK_LABEL,
            "transactionsStatus":  "unavailable",
            "reason":              "rpc_not_configured",
            "message": (
                "Solana activity is not connected yet."
            ),
            "transactions":        [],
        }

    safe_limit = min(max(int(limit or 20), 1), 50)
    try:
        rows = sol_get_signatures_for_address_at_url(
            rpc_url, address, limit=safe_limit,
        )
    except SolanaRpcError as exc:
        return {
            "schema":              "crypto_wallet_transaction_list_v1",
            "asset":               norm,
            "network":             _SOLANA_NETWORK_LABEL,
            "transactionsStatus":  "unavailable",
            "reason":              exc.code,
            "message": (
                "Solana activity temporarily unavailable."
            ),
            "transactions":        [],
        }

    transactions = []
    for row in rows:
        sig = row.get("signature") or ""
        err = row.get("err")
        confirmation = row.get("confirmationStatus") or ""
        if err is not None:
            normalized = "failed"
        elif confirmation in ("confirmed", "finalized"):
            normalized = "confirmed"
        elif confirmation == "processed":
            normalized = "pending"
        else:
            normalized = "unknown"
        transactions.append({
            "schema":        "crypto_wallet_transaction_v1",
            "asset":         norm,
            "network":       "solana_mainnet",
            "networkLabel":  "Solana",
            "txHash":        sig,
            "direction":     "unknown",
            "amount":        None,
            "unit":          "SOL",
            "status":        normalized,
            "confirmations": None,
            "timestamp":     row.get("blockTime"),
            "source":        "rpc_signatures",
        })

    return {
        "schema":             "crypto_wallet_transaction_list_v1",
        "asset":              norm,
        "network":            _SOLANA_NETWORK_LABEL,
        "transactionsStatus": "available",
        "returned":           len(transactions),
        "limit":              safe_limit,
        "transactions":       transactions,
    }


def _solana_transaction_status(
    asset: str, signature_b58: str,
) -> dict[str, Any]:
    from vault_config import solana_enabled, solana_rpc_url
    from solana_rpc import (
        SolanaRpcError, is_valid_solana_signature,
        sol_get_signature_status_at_url,
    )
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="transaction_status",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "transaction_status")

    sig = (signature_b58 or "").strip()
    if not is_valid_solana_signature(sig):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signature",
                "message": (
                    "The signature must be a valid Solana "
                    "base58-encoded signature."
                ),
            },
        )
    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "status":             "ok",
            "schema":             SCHEMA_SOLANA_TX_STATUS_V1,
            "asset":              norm,
            "network":            _SOLANA_NETWORK_LABEL,
            "networkLabel":       "Solana",
            "signature":          sig,
            "transactionStatus":  "unavailable",
            "reason":             "rpc_not_configured",
            "slot":               None,
            "confirmations":      None,
            "confirmationStatus": None,
        }
    try:
        st = sol_get_signature_status_at_url(rpc_url, sig)
    except SolanaRpcError as exc:
        return {
            "status":             "ok",
            "schema":             SCHEMA_SOLANA_TX_STATUS_V1,
            "asset":              norm,
            "network":            _SOLANA_NETWORK_LABEL,
            "networkLabel":       "Solana",
            "signature":          sig,
            "transactionStatus":  "unavailable",
            "reason":             exc.code,
            "slot":               None,
            "confirmations":      None,
            "confirmationStatus": None,
        }
    return {
        "status":             "ok",
        "schema":             SCHEMA_SOLANA_TX_STATUS_V1,
        "asset":              norm,
        "network":            _SOLANA_NETWORK_LABEL,
        "networkLabel":       "Solana",
        "signature":          sig,
        "transactionStatus":  st.get("status") or "unavailable",
        "slot":               st.get("slot"),
        "confirmations":      st.get("confirmations"),
        "confirmationStatus": st.get("confirmationStatus"),
    }


def _create_solana_wallet_account(
    asset: str,
    payload: "CreateWalletPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import solana_enabled
    from solana_rpc import is_valid_solana_address
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="create",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "create")

    if not is_valid_solana_address(payload.publicAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_public_address",
                "message": (
                    "The public address must be a valid base58-encoded "
                    "Solana address for a Solana wallet."
                ),
            },
        )
    vault_id = principal["vault_id"]
    existing = _load_wallet_account_record_network(
        vault_id, norm, NETWORK_SOLANA_MAINNET,
    )
    if existing is not None:
        return {
            "wallet_engine": "account_exists",
            "message": (
                "A Solana wallet account already exists in this "
                "vault. Open the existing account instead of "
                "creating a new one."
            ),
            "account": _summarize_for_listing(existing),
        }
    record = {
        "schema":                SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":                 norm,
        "network":               _SOLANA_NETWORK_LABEL,
        "networkLabel":          "Solana",
        "walletLabel":           payload.walletLabel,
        "publicAddress":         payload.publicAddress,
        "encryptedWalletSecret": payload.encryptedWalletSecret,
        "keyOrigin":             KEY_ORIGIN_GENERATED_CLIENT_SIDE,
        "signingMode":           SIGNING_MODE_CLIENT_SIDE,
        "backupStatus":          BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    }
    _insert_wallet_account_record_network(
        vault_id, norm, NETWORK_SOLANA_MAINNET, record,
    )
    logger.info(
        "[WALLET-ENGINE] solana_created vault=%s asset=%s",
        str(vault_id)[:8] + "…", norm,
    )
    return {
        "wallet_engine": "created",
        "account":       _summarize_for_listing(record),
    }


SCHEMA_SOLANA_SEND_DRAFT_V1: str = "crypto_wallet_send_draft_v1"


def _solana_encrypted_secret(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        solana_enabled, solana_send_enabled,
    )
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="encrypted_secret",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "encrypted_secret")
    if not solana_send_enabled():
        return _solana_send_not_enabled_envelope(norm)
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_SOLANA_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "no_account",
            "asset":         norm,
            "network":       _SOLANA_NETWORK_LABEL,
            "message": (
                "No Solana wallet exists yet."
            ),
        }
    secret = record.get("encryptedWalletSecret")
    if not isinstance(secret, str) or not secret:
        update = _wallet_v2_update_required(record, norm, _SOLANA_NETWORK_LABEL)
        if update is not None:
            return update
        return {
            "wallet_engine": "no_encrypted_secret",
            "asset":         norm,
            "network":       _SOLANA_NETWORK_LABEL,
            "message": (
                "The stored Solana wallet record has no encrypted "
                "secret. Recreate the wallet to enable sending."
            ),
        }
    return {
        "wallet_engine":         "encrypted_secret_ready",
        "asset":                 norm,
        "network":               _SOLANA_NETWORK_LABEL,
        "encryptedWalletSecret": secret,
    }


def _solana_send_paused_envelope(asset: str) -> dict[str, Any]:
    return {
        "wallet_engine": "solana_send_paused",
        "asset":         _normalize_asset(asset),
        "network":       _SOLANA_NETWORK_LABEL,
        "message": (
            "Solana sending is temporarily paused."
        ),
    }


def _parse_sol_amount_to_lamports(amount_str: str) -> int:
    if not isinstance(amount_str, str):
        raise ValueError("Amount must be a decimal string.")
    s = amount_str.strip()
    if not s:
        raise ValueError("Amount must not be empty.")
    if not re.match(r"^\d+(?:\.\d+)?$", s):
        raise ValueError(
            "Amount must be a non-negative decimal like 0.1 or 5.",
        )
    from solana_rpc import LAMPORTS_PER_SOL
    if "." in s:
        whole_part, frac_part = s.split(".", 1)
    else:
        whole_part, frac_part = s, ""
    if len(frac_part) > 9:
        raise ValueError(
            "Solana amounts support at most 9 decimal places.",
        )
    frac_padded = frac_part.ljust(9, "0")
    whole = int(whole_part) if whole_part else 0
    frac = int(frac_padded) if frac_padded else 0
    lamports = whole * LAMPORTS_PER_SOL + frac
    if lamports <= 0:
        raise ValueError(
            "Amount must be greater than zero.",
        )
    return lamports


def _check_solana_broadcast_rate_limit(
    vault_id: str,
) -> Optional[dict[str, Any]]:
    from vault_config import (
        solana_broadcast_rate_limit,
        solana_broadcast_rate_window_secs,
    )
    cap = solana_broadcast_rate_limit()
    window = solana_broadcast_rate_window_secs()
    if cap <= 0:
        return None
    now = _now_secs()
    horizon = now - window
    with _SOLANA_SAFETY_LOCK:
        events = _SOLANA_BROADCAST_TIMES.setdefault(vault_id, deque())
        while events and events[0] < horizon:
            events.popleft()
        if len(events) >= cap:
            oldest = events[0]
            retry_after = max(1, int(window - (now - oldest)) + 1)
            logger.warning(
                "[WALLET-ENGINE] solana_broadcast_rate_limited "
                "vault=%s count=%d retry_after=%ds",
                str(vault_id)[:8] + "…", len(events), retry_after,
            )
            return {
                "envelope": {
                    "wallet_engine":     "rate_limited",
                    "status":            "rate_limited",
                    "network":           _SOLANA_NETWORK_LABEL,
                    "message": (
                        "Too many recent Solana broadcast attempts. "
                        "Wait a moment before retrying."
                    ),
                    "retryAfterSeconds": retry_after,
                },
                "retry_after": retry_after,
            }
        events.append(now)
    return None


def _lookup_solana_idempotent_broadcast(
    vault_id: str, idempotency_key: str, signed_tx_str: str,
) -> tuple[Optional[dict[str, Any]], Optional[str]]:
    if not idempotency_key:
        return None, None
    sig_hash = _hash_signed_tx(signed_tx_str)
    with _SOLANA_SAFETY_LOCK:
        now = _now_secs()
        expired = [
            k for k, v in _SOLANA_IDEMPOTENCY_CACHE.items()
            if v.get("expires_at", 0) <= now
        ]
        for k in expired:
            _SOLANA_IDEMPOTENCY_CACHE.pop(k, None)
        entry = _SOLANA_IDEMPOTENCY_CACHE.get(
            (vault_id, idempotency_key),
        )
        if entry is None:
            return None, None
        if entry.get("hash") != sig_hash:
            return None, "idempotency_conflict"
        return dict(entry.get("envelope") or {}), None


def _record_solana_idempotent_broadcast(
    vault_id: str,
    idempotency_key: str,
    signed_tx_str: str,
    envelope: dict[str, Any],
) -> None:
    if not idempotency_key:
        return
    with _SOLANA_SAFETY_LOCK:
        _SOLANA_IDEMPOTENCY_CACHE[(vault_id, idempotency_key)] = {
            "hash":       _hash_signed_tx(signed_tx_str),
            "envelope":   dict(envelope),
            "expires_at": _now_secs() + _IDEMPOTENCY_TTL_SECS,
        }


def _solana_send_dispatch(
    asset: str,
    payload: "SendDraftPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        solana_enabled, solana_rpc_url, solana_send_enabled,
        solana_send_paused,
    )
    from solana_rpc import (
        LAMPORTS_PER_SOL, SolanaRpcError,
        is_valid_solana_address, lamports_to_sol_string,
        sol_get_latest_blockhash_at_url,
    )
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="send_draft",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "send_draft")
    if not solana_send_enabled():
        return _solana_send_not_enabled_envelope(norm)
    if solana_send_paused():
        return _solana_send_paused_envelope(norm)

    from_addr = (payload.fromAddress or "").strip()
    dest_addr = (payload.destinationAddress or "").strip()
    if not is_valid_solana_address(from_addr):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_from_address",
                "message": (
                    "The from address must be a valid Solana "
                    "base58-encoded address."
                ),
            },
        )
    if not is_valid_solana_address(dest_addr):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_destination_address",
                "message": (
                    "The destination address must be a valid Solana "
                    "base58-encoded address."
                ),
            },
        )
    if from_addr == dest_addr:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "self_send_refused",
                "message": (
                    "The destination address matches the from "
                    "address. Refusing to draft a self-send."
                ),
            },
        )
    try:
        lamports = _parse_sol_amount_to_lamports(
            payload.amountSol or "",
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_amount",
                "message":       str(exc),
            },
        )

    rpc_url = solana_rpc_url()
    if not rpc_url:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": _SOLANA_NETWORK_LABEL,
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot draft a Solana send: the operator has not "
                "configured a Solana RPC endpoint."
            ),
        }

    try:
        blockhash_result = sol_get_latest_blockhash_at_url(rpc_url)
    except SolanaRpcError as exc:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": _SOLANA_NETWORK_LABEL,
            "reason":  exc.code,
            "message": (
                "Solana RPC did not return a fresh blockhash. "
                "Try again in a moment."
            ),
        }

    from solana_rpc import (
        build_sol_transfer_message_bytes,
        sol_get_fee_for_message_at_url,
    )
    from solana_transfer_validation import message_commitment
    import base64 as _base64
    fee_lamports: int = 5000
    fee_source: str = "default_lamports"
    try:
        msg_bytes = build_sol_transfer_message_bytes(
            from_address_b58=from_addr,
            to_address_b58=dest_addr,
            lamports=lamports,
            recent_blockhash_b58=blockhash_result["blockhash"],
        )
    except (SolanaRpcError, ValueError):
        return {
            "status": "draft_unavailable", "asset": norm,
            "network": _SOLANA_NETWORK_LABEL,
            "reason": "invalid_blockhash",
            "message": "Solana RPC returned an invalid blockhash. Retry.",
        }
    try:
        msg_b64 = _base64.b64encode(msg_bytes).decode("ascii")
        rpc_fee = sol_get_fee_for_message_at_url(rpc_url, msg_b64)
        if rpc_fee > 0:
            fee_lamports = rpc_fee
            fee_source = "rpc_getFeeForMessage"
    except SolanaRpcError:
        pass
    except Exception:
        pass
    fee_sol = lamports_to_sol_string(fee_lamports)
    expected_message_commitment = message_commitment(msg_bytes)

    # 2026-07-14 (Round 6 hardening): persist the Solana draft so
    # broadcast can bind the signed transaction to it. Mirrors ETH
    # Mainnet draft registration. Returns None on single-active-
    # draft-per-sender conflict.
    last_valid_block_height = (
        blockhash_result.get("lastValidBlockHeight") or 0
    )
    try:
        _sol_ct_pair = _decode_ciphertext_first_fields(payload)
        if _sol_ct_pair is not None:
            _payload_ct, _sender_lh = _sol_ct_pair
            draft_id = _solana_store.register_draft_ciphertext_first(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_SOLANA_MAINNET,
                sender_address_lookup_hash=_sender_lh,
                draft_payload_ciphertext=_payload_ct,
                recent_blockhash=str(blockhash_result["blockhash"]),
                last_valid_block_height=int(last_valid_block_height),
                message_commitment=expected_message_commitment,
                ttl_secs=60,
            )
        else:
            draft_id = _solana_store.register_draft(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_SOLANA_MAINNET,
                sender_address=from_addr,
                asset=norm,
                destination_address=dest_addr,
                value_lamports=int(lamports),
                fee_lamports=int(fee_lamports),
                recent_blockhash=str(blockhash_result["blockhash"]),
                last_valid_block_height=int(last_valid_block_height),
                message_commitment=expected_message_commitment,
                ttl_secs=60,
            )
    except Exception:
        logger.exception(
            "[WALLET-ENGINE] solana_draft_register_failed vault=%s",
            str(principal["vault_id"])[:8] + "…",
        )
        return {
            "status": "draft_unavailable", "asset": norm,
            "network": _SOLANA_NETWORK_LABEL,
            "reason": "draft_register_failed",
            "message": "Could not register a Solana draft. Retry.",
        }
    if draft_id is None:
        return {
            "wallet_engine": "draft_conflict",
            "status": "draft_conflict",
            "asset": norm,
            "network": _SOLANA_NETWORK_LABEL,
            "message": (
                "Another Solana draft for this wallet is still in "
                "flight. Wait for it to broadcast or expire."
            ),
        }

    return {
        "status":              "draft_ready",
        "schema":              SCHEMA_SOLANA_SEND_DRAFT_V1,
        "wallet_engine":       "draft_ready",
        "asset":               norm,
        "network":             _SOLANA_NETWORK_LABEL,
        "networkLabel":        "Solana",
        "fromAddress":         from_addr,
        "destinationAddress":  dest_addr,
        "amountSol":           lamports_to_sol_string(lamports),
        "lamports":            str(lamports),
        "recentBlockhash":     blockhash_result["blockhash"],
        "lastValidBlockHeight": (
            blockhash_result.get("lastValidBlockHeight")
        ),
        "feeLamports":         fee_lamports,
        "feeSol":              fee_sol,
        "feeSource":           fee_source,
        # 2026-07-14 (Round 6): draft ID must be echoed back to the
        # client and re-supplied on /broadcast so the state machine
        # can enforce single-attempt semantics.
        "draftId":             draft_id,
        "warning": (
            "Review carefully. Solana transactions cannot be "
            "reversed."
        ),
    }


def _solana_broadcast_dispatch(
    asset: str,
    payload: "SendBroadcastPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        solana_enabled, solana_rpc_url, solana_send_enabled,
        solana_send_paused,
    )
    from solana_rpc import (
        REASON_INVALID_SIGNED_TX, SolanaRpcError,
        sol_send_signed_transaction_at_url,
    )
    norm = _normalize_asset(asset)
    if norm != _SOLANA_ASSET:
        return _network_not_enabled_envelope(
            network_id=NETWORK_SOLANA_MAINNET, asset=norm,
            capability="send_broadcast",
        )
    if not solana_enabled():
        return _solana_disabled_envelope(norm, "send_broadcast")
    if not solana_send_enabled():
        return _solana_send_not_enabled_envelope(norm)
    if solana_send_paused():
        return _solana_send_paused_envelope(norm)

    signed_tx = (payload.signedTransaction or "").strip()
    if not signed_tx:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signed_transaction",
                "message": (
                    "The signedTransaction field is required for "
                    "Solana broadcast."
                ),
            },
        )

    idempotency_key = (payload.idempotencyKey or "").strip()
    if idempotency_key and not _IDEMPOTENCY_KEY_RE.match(idempotency_key):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_idempotency_key",
                "message": (
                    "idempotencyKey must be 8–128 chars from the "
                    "alphabet [A-Za-z0-9._-]."
                ),
            },
        )

    vault_id = principal["vault_id"]

    if idempotency_key:
        cached, conflict = _lookup_solana_idempotent_broadcast(
            vault_id, idempotency_key, signed_tx,
        )
        if conflict is not None:
            return {
                "wallet_engine":  "idempotency_conflict",
                "status":         "idempotency_conflict",
                "network":        _SOLANA_NETWORK_LABEL,
                "message": (
                    "This idempotencyKey has already been used with a "
                    "different signed transaction."
                ),
            }
        if cached is not None:
            return cached

    rate_limit = _check_solana_broadcast_rate_limit(vault_id)
    if rate_limit is not None:
        return rate_limit["envelope"]

    # 2026-07-14 (Round 6 hardening): draft binding + state machine.
    # 1. Validate + load the draft (SELECT-only, does not mutate).
    # 2. Claim it (ACTIVE → CLAIMED, owner-token).
    # 3. Extract the primary signature from the signed tx as the
    #    local_signature identity for consume.
    # 4. Consume (CLAIMED → CONSUMED + local_signature stamped).
    # 5. Broadcast.
    # 6. record_broadcast_outcome (owner-safe terminal write).
    raw_draft_id = getattr(payload, "draftId", None)
    draft_id = _validate_draft_id(raw_draft_id)
    if draft_id is None:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "draft_id_required",
                "message": (
                    "Solana broadcast requires a fresh draftId issued "
                    "by /send/draft. Re-draft and retry."
                ),
            },
        )
    draft, load_err = _solana_store.load_draft_readonly(
        draft_id=draft_id, vault_id=str(vault_id),
        network_id=NETWORK_SOLANA_MAINNET,
    )
    if draft is None:
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": "draft_load_failed",
                "reason": load_err or "unknown",
                "message": (
                    "Cannot broadcast: the referenced draft could not "
                    "be loaded. Re-draft and retry."
                ),
            },
        )
    if draft.get("consumed"):
        prior = draft.get("broadcast_outcome")
        if prior in {"submitted", "already_known"}:
            return {
                "wallet_engine": "already_submitted",
                "status": "already_submitted",
                "network": _SOLANA_NETWORK_LABEL,
                "asset": norm,
                "signature": draft.get("local_signature"),
                "reason": "draft_already_broadcast",
            }
        if prior == "submission_uncertain":
            return {
                "wallet_engine": "submission_uncertain",
                "status": "submission_uncertain",
                "network": _SOLANA_NETWORK_LABEL,
                "asset": norm,
                "signature": draft.get("local_signature"),
                "reason": "draft_uncertain_retry_blocked",
            }
        if prior == "explicitly_rejected":
            return {
                "wallet_engine": "broadcast_rejected",
                "status": "broadcast_rejected",
                "network": _SOLANA_NETWORK_LABEL,
                "reason": "draft_already_rejected",
                "message": (
                    "The draft was already broadcast and rejected. "
                    "Re-draft and retry."
                ),
            }
        # broadcast_outcome IS NULL → the previous worker crashed.
        # Conservative: report uncertain rather than let the caller
        # retry a duplicate broadcast against the network.
        return {
            "wallet_engine": "submission_uncertain",
            "status": "submission_uncertain",
            "network": _SOLANA_NETWORK_LABEL,
            "asset": norm,
            "signature": draft.get("local_signature"),
            "reason": "prior_broadcast_crashed_before_outcome",
        }

    from solana_transfer_validation import (
        InvalidSolanaDraftTransaction, verify_signed_transfer,
    )
    try:
        verify_signed_transfer(
            signed_tx, draft.get("message_commitment"),
        )
    except InvalidSolanaDraftTransaction as exc:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "signed_tx_draft_mismatch",
                "message": "The signed Solana transaction differs from the draft. Re-draft and re-sign.",
            },
        ) from exc

    # 2026-07-14 (Round 9): authoritative pre-broadcast block-height
    # expiry check. Same shared helper as `_get_solana_draft_expiry`
    # so the client's pre-sign endpoint check and this pre-broadcast
    # guard cannot drift. On RPC failure the transaction MUST NOT be
    # forwarded to the network (fail closed).
    from crypto_wallet_draft_expiry import (
        solana_draft_expired_by_blockheight,
    )
    from vault_config import solana_rpc_url as _sol_rpc_url_probe
    from solana_rpc import (
        SolanaRpcError as _SolRpcErrProbe,
        sol_get_block_height_at_url as _sol_get_bh_probe,
    )
    _probe_rpc_url = _sol_rpc_url_probe()
    if not _probe_rpc_url:
        return {
            "wallet_engine": "rpc_not_configured",
            "status":        "broadcast_unavailable",
            "network":       _SOLANA_NETWORK_LABEL,
            "message": (
                "Cannot broadcast: the operator has not configured a "
                "Solana RPC endpoint."
            ),
        }
    try:
        _current_bh = _sol_get_bh_probe(_probe_rpc_url)
    except _SolRpcErrProbe:
        return {
            "wallet_engine": "submission_uncertain",
            "status":        "submission_uncertain",
            "network":       _SOLANA_NETWORK_LABEL,
            "reason":        "blockheight_unverifiable_pre_broadcast",
            "message": (
                "Cannot verify Solana chain block height before "
                "broadcast. Retry — the network was not contacted."
            ),
        }
    _last_valid_probe = int(draft.get("last_valid_block_height") or 0)
    if _last_valid_probe > 0 and solana_draft_expired_by_blockheight(
        current_block_height=_current_bh,
        last_valid_block_height=_last_valid_probe,
    ):
        return {
            "wallet_engine": "draft_expired",
            "status":        "draft_expired",
            "network":       _SOLANA_NETWORK_LABEL,
            "reason":        "blockheight_exceeded",
            "currentBlockHeight":   _current_bh,
            "lastValidBlockHeight": _last_valid_probe,
            "message": (
                "The Solana draft's last-valid block height has been "
                "exceeded. Re-draft to obtain a fresh recent blockhash."
            ),
        }

    # Extract the primary Ed25519 signature (base58) — Solana
    # transaction identity. We use it as `local_signature`.
    local_signature = _extract_solana_primary_signature(signed_tx)
    if not local_signature:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signed_transaction",
                "message": (
                    "Could not extract a primary Ed25519 signature "
                    "from the signed transaction."
                ),
            },
        )

    claim_token, claim_err = _solana_store.claim_draft(
        draft_id=draft_id, vault_id=str(vault_id),
        network_id=NETWORK_SOLANA_MAINNET,
    )
    if claim_token is None:
        raise HTTPException(
            status_code=409,
            detail={
                "wallet_engine": "draft_claim_failed",
                "reason": claim_err or "unknown",
                "message": (
                    "Cannot broadcast: the draft could not be claimed. "
                    "Another request may be in flight."
                ),
            },
        )

    rpc_url = solana_rpc_url()
    if not rpc_url:
        _solana_store.release_claimed_draft(
            draft_id=draft_id, claim_token=claim_token,
        )
        return {
            "wallet_engine": "rpc_not_configured",
            "status":        "broadcast_unavailable",
            "network":       _SOLANA_NETWORK_LABEL,
            "message": (
                "Cannot broadcast: the operator has not configured a "
                "Solana RPC endpoint."
            ),
        }

    # Consume the draft BEFORE the RPC call so a crash between
    # sendRawTransaction and record_broadcast_outcome leaves the
    # draft in the "CONSUMED + outcome NULL" state — the next
    # request sees it and reports `submission_uncertain` (never
    # `submitted`).
    if not _solana_store.consume_claimed_draft(
        draft_id=draft_id, claim_token=claim_token,
        local_signature=local_signature,
    ):
        raise HTTPException(
            status_code=409,
            detail={
                "wallet_engine": "draft_consume_failed",
                "message": (
                    "Could not consume the claimed draft. It may have "
                    "been claimed by another request."
                ),
            },
        )

    try:
        signature = sol_send_signed_transaction_at_url(
            rpc_url, signed_tx,
        )
    except SolanaRpcError as exc:
        reason = exc.code
        logger.warning(
            "[WALLET-ENGINE] solana_broadcast_rpc_error "
            "vault=%s reason=%s",
            str(vault_id)[:8] + "…", reason,
        )
        # Classify the RPC error into a terminal outcome. Ambiguous
        # transport errors → submission_uncertain (the tx MAY have
        # been submitted). Explicit rejection → explicitly_rejected.
        outcome = "submission_uncertain"
        if reason in ("provider_error", "rpc_error"):
            outcome = "explicitly_rejected"
        _solana_store.record_broadcast_outcome(
            draft_id=draft_id, claim_token=claim_token,
            outcome=outcome,
        )
        if reason == REASON_INVALID_SIGNED_TX:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_signed_transaction",
                    "message": (
                        "The signedTransaction field is not a valid "
                        "base64-encoded Solana transaction."
                    ),
                },
            )
        if outcome == "submission_uncertain":
            return {
                "wallet_engine": "submission_uncertain",
                "status":        "submission_uncertain",
                "network":       _SOLANA_NETWORK_LABEL,
                "reason":        reason,
                "signature":     local_signature,
                "message": (
                    "The Solana broadcast could not be confirmed. "
                    "Check the signature status before re-signing."
                ),
            }
        return {
            "wallet_engine": "broadcast_rejected",
            "status":        "broadcast_rejected",
            "network":       _SOLANA_NETWORK_LABEL,
            "reason":        reason,
            "message": (
                "Solana broadcast was rejected by the RPC provider. "
                "Re-draft and retry."
            ),
        }

    # Successful broadcast. Cross-check that the RPC-returned
    # signature matches what we derived locally — a mismatch is not
    # `submitted` proof.
    if signature and signature != local_signature:
        _solana_store.record_broadcast_outcome(
            draft_id=draft_id, claim_token=claim_token,
            outcome="submission_uncertain",
        )
        return {
            "wallet_engine": "submission_uncertain",
            "status":        "submission_uncertain",
            "network":       _SOLANA_NETWORK_LABEL,
            "reason":        "signature_mismatch",
            "signature":     local_signature,
            "message": (
                "The RPC-returned signature did not match the locally "
                "derived one. Verify the transaction on the network "
                "before re-signing."
            ),
        }

    _solana_store.record_broadcast_outcome(
        draft_id=draft_id, claim_token=claim_token,
        outcome="submitted",
    )
    envelope = {
        "wallet_engine":         "broadcast_submitted",
        "status":                "submitted",
        "network":               _SOLANA_NETWORK_LABEL,
        "networkLabel":          "Solana",
        "asset":                 norm,
        "signature":             signature or local_signature,
        "signaturePrefix": (
            (signature or local_signature)[:8] + "…"
        ),
    }
    _record_solana_idempotent_broadcast(
        vault_id, idempotency_key, signed_tx, envelope,
    )
    logger.info(
        "[WALLET-ENGINE] solana_broadcast_ok vault=%s sig_prefix=%s",
        str(vault_id)[:8] + "…",
        (signature or local_signature)[:8] + "…",
    )
    return envelope


def _extract_solana_primary_signature(signed_tx_b64: str) -> Optional[str]:
    """Extract the first Ed25519 signature (64 bytes) from a base64-
    encoded Solana wire transaction as a base58 string.

    Solana wire format: `signatures[]` is a compact-array (u8-varint
    count followed by count × 64-byte signatures), then the message.
    We only need the first signature — that IS the transaction
    identity used by getSignatureStatus / explorers.

    Returns None on a malformed input; the caller turns this into a
    422 invalid_signed_transaction envelope.
    """
    import base64 as _base64
    try:
        raw = _base64.b64decode(signed_tx_b64, validate=False)
    except Exception:
        return None
    if len(raw) < 1 + 64:
        return None
    n = raw[0]
    # For a compact-u16 with n < 128 (which covers all realistic
    # transaction signer counts), the leading byte encodes the count
    # in a single u8. Any real send tx has 1 signer.
    if n == 0 or n > 8:
        return None
    if len(raw) < 1 + 64 * n:
        return None
    sig_bytes = raw[1:1 + 64]
    try:
        from solana_rpc import _b58encode  # type: ignore
        return _b58encode(sig_bytes)
    except Exception:
        # Fallback: use the pure-python base58 encoding if
        # solana_rpc doesn't expose an encoder.
        alphabet = ("123456789ABCDEFGHJKLMNPQRSTUVWXYZ"
                    "abcdefghijkmnopqrstuvwxyz")
        n_int = int.from_bytes(sig_bytes, "big")
        if n_int == 0:
            return "1" * 64
        out = ""
        while n_int > 0:
            n_int, r = divmod(n_int, 58)
            out = alphabet[r] + out
        # Preserve leading zeros as "1"s (base58 convention).
        pad = 0
        for b in sig_bytes:
            if b == 0:
                pad += 1
            else:
                break
        return "1" * pad + out


_TRON_NETWORK_LABEL: str = "tron_mainnet"
_TRON_ASSET_USDT_TRC20: str = "USDT_TRC20"
SCHEMA_TRON_TX_STATUS_V1: str = "crypto_wallet_transaction_status_v1"


def _tron_disabled_envelope(
    asset: str, capability: str,
) -> dict[str, Any]:
    return {
        "wallet_engine": "tron_not_enabled",
        "asset":         _normalize_asset(asset),
        "network":       _TRON_NETWORK_LABEL,
        "networkLabel":  "TRON",
        "capability":    capability,
        "message":       "USDT TRC20 is temporarily unavailable.",
    }


def _tron_send_not_enabled_envelope(asset: str) -> dict[str, Any]:
    return {
        "wallet_engine": "tron_send_not_enabled",
        "asset":         _normalize_asset(asset),
        "network":       _TRON_NETWORK_LABEL,
        "networkLabel":  "TRON",
        "message":       "USDT TRC20 sending is not enabled yet.",
    }


def _tron_supported_asset(norm: str) -> bool:
    return norm == _TRON_ASSET_USDT_TRC20


def _tron_account_detail(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import tron_enabled
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="account_detail",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "account_detail")
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_TRON_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "no_account",
            "asset":         norm,
            "network":       _TRON_NETWORK_LABEL,
            "networkLabel":  "TRON",
            "tokenStandard": "TRC20",
            "message": (
                "No TRON wallet exists yet. Create one on this device "
                "to receive USDT on TRON."
            ),
        }
    return {
        "wallet_engine": "account_ready",
        "account":       _summarize_for_listing(record),
    }


def _tron_receive(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import tron_enabled
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="receive",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "receive")
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_TRON_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "create_tron_wallet_first",
            "asset":         norm,
            "network":       _TRON_NETWORK_LABEL,
            "networkLabel":  "TRON",
            "tokenStandard": "TRC20",
            "message": (
                "No TRON wallet exists yet. Create one on this device "
                "to get a real TRON receive address. The TRON wallet "
                "uses a separate key from your Ethereum and Solana "
                "wallets."
            ),
        }
    return {
        "wallet_engine": "receive_ready",
        **_wallet_receive_source(record),
        "asset":         norm,
        "network":       _TRON_NETWORK_LABEL,
        "networkLabel":  "TRON",
        "tokenStandard": "TRC20",
        "unit":          "USDT",
        "walletLabel":   record.get("walletLabel"),
        "publicAddress": record.get("publicAddress"),
        "warning": (
            "Only send USDT TRC20 on TRON to this address. Sending on "
            "the wrong network or a different token may result in "
            "irreversible loss."
        ),
        "gasNote": (
            "Sending from this address later will require TRX for "
            "network fees."
        ),
    }


def _tron_dev_log(
    *,
    configured: bool,
    api_key_present: bool,
    contract_configured: bool,
    status: str,
    reason: str,
) -> None:




    try:
        import logging
        logger = logging.getLogger("crypto_wallet_routes")
        logger.info(
            "tron_balance_check asset=USDT_TRC20 "
            "configured=%s api_key_present=%s "
            "contract_configured=%s status=%s reason=%s",
            "true" if configured else "false",
            "true" if api_key_present else "false",
            "true" if contract_configured else "false",
            status, reason,
        )
    except Exception:
        pass


def _tron_native_fee_balance(
    address: Optional[str], principal: dict[str, Any],
) -> dict[str, Any]:
    """Read exact TRX sun for the USDT-TRC20 fee gate only.

    TRX remains unsupported for wallet creation, receive, and send.
    """
    from vault_config import tron_api_base_url, tron_api_key, tron_enabled
    from tron_rpc import (
        TronRpcError, is_valid_tron_address, sun_to_trx_string,
        tron_get_trx_balance_sun_at_url,
    )

    if not tron_enabled():
        return _tron_disabled_envelope("TRX", "balance")

    resolved_address = (address or "").strip()
    if not resolved_address:
        record = _load_wallet_account_record_network(
            principal["vault_id"], _TRON_ASSET_USDT_TRC20,
            NETWORK_TRON_MAINNET,
        )
        if record is not None:
            resolved_address = (record.get("publicAddress") or "").strip()

    def unavailable(reason: str) -> dict[str, Any]:
        return {
            "schema": SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset": "TRX",
            "network": _TRON_NETWORK_LABEL,
            "publicAddress": resolved_address,
            "balanceStatus": WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit": "TRX",
            "updatedAt": None,
            "reason": reason,
        }

    if not resolved_address:
        return unavailable("no_wallet_yet")
    if not is_valid_tron_address(resolved_address):
        return unavailable("invalid_address")
    base_url = tron_api_base_url()
    if not base_url:
        return unavailable("tron_api_not_configured")
    try:
        sun = tron_get_trx_balance_sun_at_url(
            base_url, tron_api_key(), resolved_address,
        )
    except TronRpcError as exc:
        return unavailable(exc.code)

    return {
        "schema": SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset": "TRX",
        "network": _TRON_NETWORK_LABEL,
        "publicAddress": resolved_address,
        "balanceStatus": WALLET_BALANCE_STATUS_AVAILABLE,
        "availableAmount": sun_to_trx_string(sun),
        "unit": "TRX",
        "updatedAt": None,
        "trxBalanceSun": str(sun),
        "baseUnits": str(sun),
        "availableBaseUnits": str(sun),
    }


def _tron_balance(
    asset: str, address: Optional[str], principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        tron_api_base_url, tron_api_key,
        tron_enabled, tron_usdt_contract_address,
        tron_usdt_decimals,
    )
    from tron_rpc import (
        TronRpcError, base_units_to_decimal_string,
        is_valid_tron_address, tron_get_trc20_balance_at_url,
        USDT_TRC20_UNIT,
    )
    norm = _normalize_asset(asset)
    if norm == "TRX":
        return _tron_native_fee_balance(address, principal)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="balance",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "balance")

    resolved_address = (address or "").strip()
    if not resolved_address:
        record = _load_wallet_account_record_network(
            principal["vault_id"], norm, NETWORK_TRON_MAINNET,
        )
        if record is None:
            return {
                "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
                "asset":           norm,
                "network":         _TRON_NETWORK_LABEL,
                "publicAddress":   "",
                "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
                "availableAmount": None,
                "unit":            None,
                "updatedAt":       None,
                "reason":          "no_wallet_yet",
            }
        resolved_address = (record.get("publicAddress") or "").strip()

    if not resolved_address or not is_valid_tron_address(
        resolved_address,
    ):
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _TRON_NETWORK_LABEL,
            "publicAddress":   "",
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            None,
            "updatedAt":       None,
            "reason":          "invalid_address",
        }

    base_url = tron_api_base_url()
    if not base_url:
        _tron_dev_log(
            configured=False, api_key_present=bool(tron_api_key()),
            contract_configured=bool(tron_usdt_contract_address()),
            status=WALLET_BALANCE_STATUS_UNAVAILABLE,
            reason="tron_api_not_configured",
        )
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _TRON_NETWORK_LABEL,
            "publicAddress":   resolved_address,
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            USDT_TRC20_UNIT,
            "updatedAt":       None,
            "reason":          "tron_api_not_configured",
        }

    contract = tron_usdt_contract_address()
    if not contract or not is_valid_tron_address(contract):
        _tron_dev_log(
            configured=True, api_key_present=bool(tron_api_key()),
            contract_configured=False,
            status=WALLET_BALANCE_STATUS_UNAVAILABLE,
            reason="tron_contract_not_configured",
        )
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _TRON_NETWORK_LABEL,
            "publicAddress":   resolved_address,
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            USDT_TRC20_UNIT,
            "updatedAt":       None,
            "reason":          "tron_contract_not_configured",
        }

    decimals = tron_usdt_decimals()
    try:
        base_units = tron_get_trc20_balance_at_url(
            base_url, tron_api_key(),
            contract_address_b58=contract,
            holder_address_b58=resolved_address,
        )
    except TronRpcError as exc:
        _tron_dev_log(
            configured=True, api_key_present=bool(tron_api_key()),
            contract_configured=True,
            status=WALLET_BALANCE_STATUS_UNAVAILABLE,
            reason=exc.code,
        )
        return {
            "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
            "asset":           norm,
            "network":         _TRON_NETWORK_LABEL,
            "publicAddress":   resolved_address,
            "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
            "availableAmount": None,
            "unit":            USDT_TRC20_UNIT,
            "updatedAt":       None,
            "reason":          exc.code,
        }

    _tron_dev_log(
        configured=True, api_key_present=bool(tron_api_key()),
        contract_configured=True,
        status=WALLET_BALANCE_STATUS_AVAILABLE,
        reason="ready",
    )
    return {
        "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset":           norm,
        "network":         _TRON_NETWORK_LABEL,
        "publicAddress":   resolved_address,
        "balanceStatus":   WALLET_BALANCE_STATUS_AVAILABLE,
        "availableAmount": base_units_to_decimal_string(
            base_units, decimals,
        ),
        "unit":            USDT_TRC20_UNIT,
        "updatedAt":       None,
        "baseUnits":       str(base_units),
        "decimals":        decimals,
        "tokenStandard":   "TRC20",
    }


def _tron_transactions(
    asset: str, limit: int, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import tron_enabled
    norm = _normalize_asset(asset)
    if not tron_enabled():
        body = _tron_disabled_envelope(norm, "transactions")
        body["transactions"] = []
        return body
    return {
        "schema":              "crypto_wallet_transaction_list_v1",
        "asset":               norm,
        "network":             _TRON_NETWORK_LABEL,
        "networkLabel":        "TRON",
        "transactionsStatus":  "unavailable",
        "reason":              "tron_activity_not_connected",
        "message": (
            "USDT TRC20 activity is not connected yet."
        ),
        "transactions":        [],
    }


def _tron_transaction_status(
    asset: str, tx_hash: str,
) -> dict[str, Any]:
    from vault_config import (
        tron_api_base_url, tron_api_key, tron_enabled,
    )
    from tron_rpc import (
        TronRpcError, is_valid_txid_hex,
        tron_get_transaction_info_at_url,
    )
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="transaction_status",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "transaction_status")

    txid = (tx_hash or "").strip().lower()
    if not is_valid_txid_hex(txid):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_txid",
                "message": (
                    "The transaction id must be 64 lowercase hex chars."
                ),
            },
        )

    base_url = tron_api_base_url()
    if not base_url:
        return {
            "status":            "ok",
            "schema":            SCHEMA_TRON_TX_STATUS_V1,
            "asset":             norm,
            "network":           _TRON_NETWORK_LABEL,
            "networkLabel":      "TRON",
            "txHash":            txid,
            "transactionStatus": "unavailable",
            "reason":            "rpc_not_configured",
        }
    try:
        info = tron_get_transaction_info_at_url(
            base_url, tron_api_key(), txid,
        )
    except TronRpcError as exc:
        return {
            "status":            "ok",
            "schema":            SCHEMA_TRON_TX_STATUS_V1,
            "asset":             norm,
            "network":           _TRON_NETWORK_LABEL,
            "networkLabel":      "TRON",
            "txHash":            txid,
            "transactionStatus": "unavailable",
            "reason":            exc.code,
        }
    return {
        "status":            "ok",
        "schema":            SCHEMA_TRON_TX_STATUS_V1,
        "asset":             norm,
        "network":           _TRON_NETWORK_LABEL,
        "networkLabel":      "TRON",
        "txHash":            txid,
        "transactionStatus": info.get("status") or "unavailable",
        "blockNumber":       info.get("blockNumber"),
        "blockTimeStamp":    info.get("blockTimeStamp"),
        "contractResult":    info.get("contractResult"),
    }


def _create_tron_wallet_account(
    asset: str,
    payload: "CreateWalletPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import tron_enabled
    from tron_rpc import is_valid_tron_address
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="create",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "create")

    if not is_valid_tron_address(payload.publicAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_public_address",
                "message": (
                    "The public address must be a valid TRON "
                    "Base58Check address starting with T for a TRON "
                    "wallet."
                ),
            },
        )
    vault_id = principal["vault_id"]
    existing = _load_wallet_account_record_network(
        vault_id, norm, NETWORK_TRON_MAINNET,
    )
    if existing is not None:
        return {
            "wallet_engine": "account_exists",
            "message": (
                "A TRON wallet account already exists in this vault. "
                "Open the existing account instead of creating a new "
                "one."
            ),
            "account": _summarize_for_listing(existing),
        }
    record = {
        "schema":                SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":                 norm,
        "network":               _TRON_NETWORK_LABEL,
        "networkLabel":          "TRON",
        "tokenStandard":         "TRC20",
        "walletLabel":           payload.walletLabel,
        "publicAddress":         payload.publicAddress,
        "encryptedWalletSecret": payload.encryptedWalletSecret,
        "keyOrigin":             KEY_ORIGIN_GENERATED_CLIENT_SIDE,
        "signingMode":           SIGNING_MODE_CLIENT_SIDE,
        "backupStatus":          BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    }
    _insert_wallet_account_record_network(
        vault_id, norm, NETWORK_TRON_MAINNET, record,
    )
    logger.info(
        "[WALLET-ENGINE] tron_created vault=%s asset=%s",
        str(vault_id)[:8] + "…", norm,
    )
    return {
        "wallet_engine": "created",
        "account":       _summarize_for_listing(record),
    }


SCHEMA_TRON_SEND_DRAFT_V1: str = "crypto_wallet_send_draft_v1"


def _tron_send_paused_envelope(asset: str) -> dict[str, Any]:
    return {
        "wallet_engine": "tron_send_paused",
        "asset":         _normalize_asset(asset),
        "network":       _TRON_NETWORK_LABEL,
        "networkLabel":  "TRON",
        "message": (
            "USDT TRC20 sending is temporarily paused."
        ),
    }


def _parse_usdt_amount_to_base_units(amount_str: str) -> int:
    if not isinstance(amount_str, str):
        raise ValueError("Amount must be a decimal string.")
    s = amount_str.strip()
    if not s:
        raise ValueError("Amount must not be empty.")
    if not re.match(r"^\d+(?:\.\d+)?$", s):
        raise ValueError(
            "Amount must be a non-negative decimal like 5 or 12.5.",
        )
    if "." in s:
        whole_part, frac_part = s.split(".", 1)
    else:
        whole_part, frac_part = s, ""
    if len(frac_part) > 6:
        raise ValueError(
            "USDT TRC20 amounts support at most 6 decimal places.",
        )
    frac_padded = frac_part.ljust(6, "0")
    whole = int(whole_part) if whole_part else 0
    frac = int(frac_padded) if frac_padded else 0
    base_units = whole * 1_000_000 + frac
    if base_units <= 0:
        raise ValueError("Amount must be greater than zero.")
    return base_units


def _check_tron_broadcast_rate_limit(
    vault_id: str,
) -> Optional[dict[str, Any]]:
    from vault_config import (
        tron_broadcast_rate_limit,
        tron_broadcast_rate_window_secs,
    )
    cap = tron_broadcast_rate_limit()
    window = tron_broadcast_rate_window_secs()
    if cap <= 0:
        return None
    now = _now_secs()
    horizon = now - window
    with _TRON_SAFETY_LOCK:
        events = _TRON_BROADCAST_TIMES.setdefault(vault_id, deque())
        while events and events[0] < horizon:
            events.popleft()
        if len(events) >= cap:
            oldest = events[0]
            retry_after = max(1, int(window - (now - oldest)) + 1)
            logger.warning(
                "[WALLET-ENGINE] tron_broadcast_rate_limited "
                "vault=%s count=%d retry_after=%ds",
                str(vault_id)[:8] + "…", len(events), retry_after,
            )
            return {
                "envelope": {
                    "wallet_engine":     "rate_limited",
                    "status":            "rate_limited",
                    "network":           _TRON_NETWORK_LABEL,
                    "message": (
                        "Too many recent TRON broadcast attempts. "
                        "Wait a moment before retrying."
                    ),
                    "retryAfterSeconds": retry_after,
                },
                "retry_after": retry_after,
            }
        events.append(now)
    return None


def _hash_signed_tron_tx(signed: Any) -> str:
    payload = json.dumps(signed, sort_keys=True, default=str)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def _lookup_tron_idempotent_broadcast(
    vault_id: str, idempotency_key: str, signed_tx: Any,
) -> tuple[Optional[dict[str, Any]], Optional[str]]:
    if not idempotency_key:
        return None, None
    sig_hash = _hash_signed_tron_tx(signed_tx)
    with _TRON_SAFETY_LOCK:
        now = _now_secs()
        expired = [
            k for k, v in _TRON_IDEMPOTENCY_CACHE.items()
            if v.get("expires_at", 0) <= now
        ]
        for k in expired:
            _TRON_IDEMPOTENCY_CACHE.pop(k, None)
        entry = _TRON_IDEMPOTENCY_CACHE.get(
            (vault_id, idempotency_key),
        )
        if entry is None:
            return None, None
        if entry.get("hash") != sig_hash:
            return None, "idempotency_conflict"
        return dict(entry.get("envelope") or {}), None


def _record_tron_idempotent_broadcast(
    vault_id: str, idempotency_key: str,
    signed_tx: Any, envelope: dict[str, Any],
) -> None:
    if not idempotency_key:
        return
    with _TRON_SAFETY_LOCK:
        _TRON_IDEMPOTENCY_CACHE[(vault_id, idempotency_key)] = {
            "hash":       _hash_signed_tron_tx(signed_tx),
            "envelope":   dict(envelope),
            "expires_at": _now_secs() + _IDEMPOTENCY_TTL_SECS,
        }


def _tron_encrypted_secret(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import tron_enabled, tron_send_enabled
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="encrypted_secret",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "encrypted_secret")
    if not tron_send_enabled():
        return _tron_send_not_enabled_envelope(norm)
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_TRON_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "no_account",
            "asset":         norm,
            "network":       _TRON_NETWORK_LABEL,
            "message": (
                "No TRON wallet exists yet."
            ),
        }
    secret = record.get("encryptedWalletSecret")
    if not isinstance(secret, str) or not secret:
        update = _wallet_v2_update_required(record, norm, _TRON_NETWORK_LABEL)
        if update is not None:
            return update
        return {
            "wallet_engine": "no_encrypted_secret",
            "asset":         norm,
            "network":       _TRON_NETWORK_LABEL,
            "message": (
                "The stored TRON wallet record has no encrypted "
                "secret. Recreate the wallet to enable sending."
            ),
        }
    return {
        "wallet_engine":         "encrypted_secret_ready",
        "asset":                 norm,
        "network":               _TRON_NETWORK_LABEL,
        "encryptedWalletSecret": secret,
    }


def _tron_send_dispatch(
    asset: str,
    payload: "SendDraftPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        tron_api_base_url, tron_api_key,
        tron_enabled, tron_low_trx_threshold_sun,
        tron_send_enabled, tron_send_fee_limit_sun,
        tron_send_paused, tron_usdt_contract_address,
        tron_usdt_decimals,
    )
    from tron_rpc import (
        TronRpcError, base_units_to_decimal_string,
        is_valid_tron_address, sun_to_trx_string,
        tron_create_trc20_transfer_at_url,
        tron_get_account_resource_at_url,
        tron_get_trx_balance_sun_at_url,
    )
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="send_draft",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "send_draft")
    if not tron_send_enabled():
        return _tron_send_not_enabled_envelope(norm)
    if tron_send_paused():
        return _tron_send_paused_envelope(norm)

    from_addr = (payload.fromAddress or "").strip()
    dest_addr = (payload.destinationAddress or "").strip()
    if not is_valid_tron_address(from_addr):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_from_address",
                "message": (
                    "The from address must be a valid TRON "
                    "Base58Check address."
                ),
            },
        )
    if not is_valid_tron_address(dest_addr):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_destination_address",
                "message": (
                    "The destination address must be a valid TRON "
                    "Base58Check address."
                ),
            },
        )
    if from_addr == dest_addr:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "self_send_refused",
                "message": (
                    "The destination address matches the from "
                    "address. Refusing to draft a self-send."
                ),
            },
        )
    try:
        base_units = _parse_usdt_amount_to_base_units(
            payload.amountUsdt or "",
        )
    except ValueError as exc:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_amount",
                "message":       str(exc),
            },
        )

    base_url = tron_api_base_url()
    if not base_url:
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": _TRON_NETWORK_LABEL,
            "reason":  "rpc_not_configured",
            "message": (
                "Cannot draft a TRON send: the operator has not "
                "configured a TRON API endpoint."
            ),
        }
    contract = tron_usdt_contract_address()
    if not contract or not is_valid_tron_address(contract):
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": _TRON_NETWORK_LABEL,
            "reason":  "token_contract_not_configured",
            "message": (
                "Cannot draft a TRON send: the operator has not "
                "configured the USDT TRC20 contract address."
            ),
        }

    fee_limit_sun = tron_send_fee_limit_sun()
    api_key = tron_api_key()
    try:
        draft = tron_create_trc20_transfer_at_url(
            base_url, api_key,
            contract_address_b58=contract,
            owner_address_b58=from_addr,
            destination_address_b58=dest_addr,
            amount_base_units=base_units,
            fee_limit_sun=fee_limit_sun,
        )
    except TronRpcError as exc:
        logger.warning(
            "[WALLET-ENGINE] tron_draft_unavailable vault=%s reason=%s",
            str(principal["vault_id"])[:8] + "…", exc.code,
        )
        return {
            "status":  "draft_unavailable",
            "asset":   norm,
            "network": _TRON_NETWORK_LABEL,
            "reason":  exc.code,
            "message": (
                "TRON provider did not return an unsigned transaction. "
                "Try again in a moment."
            ),
        }
    except ValueError as exc:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_amount",
                "message":       str(exc),
            },
        )

    trx_sun: Optional[int] = None
    try:
        trx_sun = tron_get_trx_balance_sun_at_url(
            base_url, api_key, from_addr,
        )
    except TronRpcError:
        trx_sun = None

    resource_status = "unavailable"
    resource_info: dict[str, Any] = {}
    try:
        resource_info = tron_get_account_resource_at_url(
            base_url, api_key, from_addr,
        )
    except TronRpcError:
        resource_info = {}

    threshold_sun = tron_low_trx_threshold_sun()
    if trx_sun is None:
        resource_status = "unavailable"
    elif trx_sun < threshold_sun:
        resource_status = "low_trx"
    else:
        resource_status = "ready"

    trx_balance_str = (
        sun_to_trx_string(trx_sun) if trx_sun is not None else None
    )

    # 2026-07-14 (Round 6 hardening): persist the TRON draft. The
    # expiration comes from the Trongrid-issued raw_data; we extract
    # it from `unsignedTransaction["raw_data"]["expiration"]` so the
    # state machine can refuse to consume an expired draft.
    unsigned = draft.get("unsignedTransaction") or {}
    raw_data = unsigned.get("raw_data") or {}
    expiration_ms = int(raw_data.get("expiration") or 0)
    contract_address = tron_usdt_contract_address()
    try:
        _tron_ct_pair = _decode_ciphertext_first_fields(payload)
        if _tron_ct_pair is not None:
            _payload_ct, _sender_lh = _tron_ct_pair
            draft_id = _tron_store.register_draft_ciphertext_first(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_TRON_MAINNET,
                sender_address_lookup_hash=_sender_lh,
                draft_payload_ciphertext=_payload_ct,
                expiration_ms=expiration_ms,
                server_txid_hex=str(draft.get("txID") or ""),
                ttl_secs=45,
            )
        else:
            draft_id = _tron_store.register_draft(
                vault_id=str(principal["vault_id"]),
                network_id=NETWORK_TRON_MAINNET,
                sender_address=from_addr,
                asset=norm,
                destination_address=dest_addr,
                token_contract_address=contract_address,
                amount_base_units=int(base_units),
                fee_limit_sun=int(fee_limit_sun),
                raw_data_hex=str(draft.get("rawDataHex") or ""),
                expiration_ms=expiration_ms,
                server_txid_hex=str(draft.get("txID") or ""),
                ttl_secs=45,
            )
    except Exception:
        logger.exception(
            "[WALLET-ENGINE] tron_draft_register_failed vault=%s",
            str(principal["vault_id"])[:8] + "…",
        )
        return {
            "status": "draft_unavailable", "asset": norm,
            "network": _TRON_NETWORK_LABEL,
            "reason": "draft_register_failed",
            "message": "Could not register a TRON draft. Retry.",
        }
    if draft_id is None:
        return {
            "wallet_engine": "draft_conflict",
            "status": "draft_conflict",
            "asset": norm,
            "network": _TRON_NETWORK_LABEL,
            "message": (
                "Another TRON draft for this wallet is still in "
                "flight. Wait for it to broadcast or expire."
            ),
        }

    return {
        "status":              "draft_ready",
        "schema":              SCHEMA_TRON_SEND_DRAFT_V1,
        "wallet_engine":       "draft_ready",
        "asset":               norm,
        "network":             _TRON_NETWORK_LABEL,
        "networkLabel":        "TRON",
        "tokenStandard":       "TRC20",
        "fromAddress":         from_addr,
        "destinationAddress":  dest_addr,
        "amountUsdt":          base_units_to_decimal_string(
            base_units, tron_usdt_decimals(),
        ),
        "amountBaseUnits":     str(base_units),
        "unsignedTransaction": draft["unsignedTransaction"],
        "txID":                draft["txID"],
        "rawDataHex":          draft["rawDataHex"],
        "feeLimitSun":         fee_limit_sun,
        "feeLimitTrx":         sun_to_trx_string(fee_limit_sun),
        "feeStatus":           "estimated",
        "trxBalanceSun":       trx_sun,
        "trxBalance":          trx_balance_str,
        "resourceStatus":      resource_status,
        "resourceInfo":        resource_info,
        # 2026-07-14 (Round 6): draftId must be echoed to the client.
        "draftId":             draft_id,
        "expirationMs":        expiration_ms,
        "feeWarning": (
            "USDT TRC20 transfers require TRX for TRON network fees."
        ),
        "warning": (
            "Review carefully. TRON transactions cannot be reversed."
        ),
    }


def _tron_broadcast_dispatch(
    asset: str,
    payload: "SendBroadcastPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import (
        tron_api_base_url, tron_api_key,
        tron_enabled, tron_send_enabled, tron_send_paused,
    )
    from tron_rpc import (
        REASON_INVALID_SIGNED_TX, TronRpcError,
        is_valid_tron_signed_transaction,
        tron_broadcast_signed_transaction_at_url,
    )
    norm = _normalize_asset(asset)
    if not _tron_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_TRON_MAINNET, asset=norm,
            capability="send_broadcast",
        )
    if not tron_enabled():
        return _tron_disabled_envelope(norm, "send_broadcast")
    if not tron_send_enabled():
        return _tron_send_not_enabled_envelope(norm)
    if tron_send_paused():
        return _tron_send_paused_envelope(norm)

    signed_tx = payload.signedTransaction
    if not is_valid_tron_signed_transaction(signed_tx):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_signed_transaction",
                "message": (
                    "The signedTransaction must be a full TRON "
                    "transaction object with txID, raw_data_hex, and a "
                    "non-empty signature array of hex strings."
                ),
            },
        )

    idempotency_key = _validate_idempotency_key(
        getattr(payload, "idempotencyKey", None),
    ) or ""

    vault_id = principal["vault_id"]

    if idempotency_key:
        cached, conflict = _lookup_tron_idempotent_broadcast(
            vault_id, idempotency_key, signed_tx,
        )
        if conflict is not None:
            logger.warning(
                "[WALLET-ENGINE] tron_broadcast_idem_conflict "
                "vault=%s",
                str(vault_id)[:8] + "…",
            )
            return {
                "wallet_engine": "idempotency_conflict",
                "status":        "idempotency_conflict",
                "network":       _TRON_NETWORK_LABEL,
                "message": (
                    "This idempotencyKey has already been used with a "
                    "different signed transaction."
                ),
            }
        if cached is not None:
            logger.info(
                "[WALLET-ENGINE] tron_broadcast_idem_hit vault=%s",
                str(vault_id)[:8] + "…",
            )
            return cached

    rate_blocked = _check_tron_broadcast_rate_limit(vault_id)
    if rate_blocked is not None:
        return rate_blocked["envelope"]

    # 2026-07-14 (Round 6 hardening): draft binding for TRON. Same
    # state machine as ETH/SOL. txID from the signed_tx must match
    # the drafted server_txid_hex — if not, the client signed a
    # different transaction than we drafted (potentially malicious
    # or a bug); refuse.
    raw_draft_id = getattr(payload, "draftId", None)
    draft_id = _validate_draft_id(raw_draft_id)
    if draft_id is None:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "draft_id_required",
                "message": (
                    "TRON broadcast requires a fresh draftId issued "
                    "by /send/draft. Re-draft and retry."
                ),
            },
        )
    draft_row, load_err = _tron_store.load_draft_readonly(
        draft_id=draft_id, vault_id=str(vault_id),
        network_id=NETWORK_TRON_MAINNET,
    )
    if draft_row is None:
        raise HTTPException(
            status_code=400,
            detail={
                "wallet_engine": "draft_load_failed",
                "reason": load_err or "unknown",
                "message": (
                    "Cannot broadcast: the referenced draft could not "
                    "be loaded. Re-draft and retry."
                ),
            },
        )
    if draft_row.get("consumed"):
        prior = draft_row.get("broadcast_outcome")
        if prior in {"submitted", "already_known"}:
            return {
                "wallet_engine": "already_submitted",
                "status": "already_submitted",
                "network": _TRON_NETWORK_LABEL,
                "asset": norm,
                "txHash": draft_row.get("local_txid_hex"),
            }
        if prior == "submission_uncertain":
            return {
                "wallet_engine": "submission_uncertain",
                "status": "submission_uncertain",
                "network": _TRON_NETWORK_LABEL,
                "asset": norm,
                "txHash": draft_row.get("local_txid_hex"),
                "reason": "draft_uncertain_retry_blocked",
            }
        if prior == "explicitly_rejected":
            return {
                "wallet_engine": "broadcast_rejected",
                "status": "broadcast_rejected",
                "network": _TRON_NETWORK_LABEL,
                "reason": "draft_already_rejected",
            }
        return {
            "wallet_engine": "submission_uncertain",
            "status": "submission_uncertain",
            "network": _TRON_NETWORK_LABEL,
            "asset": norm,
            "reason": "prior_broadcast_crashed_before_outcome",
            "txHash": draft_row.get("local_txid_hex"),
        }

    # Verify txID identity: the signed transaction's txID must
    # match what we drafted. This is TRON's identity guarantee.
    signed_txid = ""
    if isinstance(signed_tx, dict):
        signed_txid = str(signed_tx.get("txID") or "").lower()
    server_txid = str(draft_row.get("server_txid_hex") or "").lower()
    if not signed_txid or signed_txid != server_txid:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "signed_tx_id_mismatch",
                "message": (
                    "The signed transaction's txID does not match the "
                    "drafted txID. Re-draft and re-sign."
                ),
            },
        )

    # txID supplied by a client is only an assertion. Recompute it from the
    # signed protobuf bytes and check the JSON that will be broadcast. The
    # draft-time validator already bound that hash to the reviewed transfer.
    from tron_transfer_validation import (
        UnsafeTronTransfer, validate_signed_transfer,
    )
    try:
        validate_signed_transfer(signed_tx, expected_txid=server_txid)
    except UnsafeTronTransfer as exc:
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "signed_tx_bytes_mismatch",
                "message": "The signed transaction differs from the validated draft. Re-draft and re-sign.",
            },
        ) from exc

    # Expiration check — refuse to consume a draft whose in-network
    # expiration has already passed. Uses the SAME shared helper as
    # `_get_tron_draft_expiry` so the client's pre-sign endpoint
    # check and this broadcast-time guard cannot drift.
    from crypto_wallet_draft_expiry import (
        tron_draft_expired_by_expiration_ms,
    )
    now_ms = int(_now_secs() * 1000)
    exp_ms = int(draft_row.get("expiration_ms") or 0)
    if exp_ms > 0 and tron_draft_expired_by_expiration_ms(
        now_ms=now_ms, expiration_ms=exp_ms,
    ):
        return {
            "wallet_engine": "draft_expired",
            "status":        "draft_expired",
            "network":       _TRON_NETWORK_LABEL,
            "reason":        "expiration_passed",
            "message": (
                "The TRON draft's on-chain expiration has passed. "
                "Re-draft to obtain fresh ref_block + expiration."
            ),
        }

    claim_token, claim_err = _tron_store.claim_draft(
        draft_id=draft_id, vault_id=str(vault_id),
        network_id=NETWORK_TRON_MAINNET,
    )
    if claim_token is None:
        raise HTTPException(
            status_code=409,
            detail={
                "wallet_engine": "draft_claim_failed",
                "reason": claim_err or "unknown",
                "message": (
                    "Cannot broadcast: the draft could not be "
                    "claimed. Another request may be in flight."
                ),
            },
        )

    base_url = tron_api_base_url()
    if not base_url:
        _tron_store.release_claimed_draft(
            draft_id=draft_id, claim_token=claim_token,
        )
        return {
            "wallet_engine": "rpc_not_configured",
            "status":        "broadcast_unavailable",
            "network":       _TRON_NETWORK_LABEL,
            "message": (
                "Cannot broadcast: the operator has not configured a "
                "TRON API endpoint."
            ),
        }

    # Consume BEFORE the RPC call so a crash between broadcast and
    # outcome-record leaves the draft in CONSUMED-outcome-NULL. Next
    # request classifies as submission_uncertain (never submitted).
    if not _tron_store.consume_claimed_draft(
        draft_id=draft_id, claim_token=claim_token,
        local_txid_hex=signed_txid,
    ):
        raise HTTPException(
            status_code=409,
            detail={
                "wallet_engine": "draft_consume_failed",
                "message": (
                    "Could not consume the claimed draft. It may have "
                    "been claimed by another request."
                ),
            },
        )

    try:
        txid = tron_broadcast_signed_transaction_at_url(
            base_url, tron_api_key(), signed_tx,
        )
    except TronRpcError as exc:
        logger.warning(
            "[WALLET-ENGINE] tron_broadcast_rpc_error vault=%s reason=%s",
            str(vault_id)[:8] + "…", exc.code,
        )
        # Classify the RPC error. Ambiguous transport →
        # submission_uncertain; explicit rejection →
        # explicitly_rejected.
        outcome = "submission_uncertain"
        if exc.code in (
            "provider_error", "rpc_error", "broadcast_failed",
        ):
            outcome = "explicitly_rejected"
        _tron_store.record_broadcast_outcome(
            draft_id=draft_id, claim_token=claim_token,
            outcome=outcome,
        )
        if exc.code == REASON_INVALID_SIGNED_TX:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_signed_transaction",
                    "message": (
                        "The signedTransaction is not a valid TRON "
                        "signed transaction object."
                    ),
                },
            )
        if outcome == "submission_uncertain":
            return {
                "wallet_engine": "submission_uncertain",
                "status":        "submission_uncertain",
                "network":       _TRON_NETWORK_LABEL,
                "reason":        exc.code,
                "txHash":        signed_txid,
                "message": (
                    "The TRON broadcast could not be confirmed. "
                    "Check tx status before re-signing."
                ),
            }
        return {
            "wallet_engine": "broadcast_rejected",
            "status":        "broadcast_rejected",
            "network":       _TRON_NETWORK_LABEL,
            "reason":        exc.code,
            "message": "TRON broadcast rejected. Re-draft and retry.",
        }

    _tron_store.record_broadcast_outcome(
        draft_id=draft_id, claim_token=claim_token, outcome="submitted",
    )
    envelope = {
        "wallet_engine":  "broadcast_submitted",
        "status":         "submitted",
        "network":        _TRON_NETWORK_LABEL,
        "networkLabel":   "TRON",
        "asset":          norm,
        "txHash":         txid,
        "txHashPrefix":   txid[:10] + "…",
    }
    _record_tron_idempotent_broadcast(
        vault_id, idempotency_key, signed_tx, envelope,
    )
    logger.info(
        "[WALLET-ENGINE] tron_broadcast_ok vault=%s tx_prefix=%s",
        str(vault_id)[:8] + "…",
        txid[:10] + "…" if txid else "",
    )
    return envelope


_MONERO_ASSET: str = "XMR"
_MONERO_NETWORK_LABEL: str = "monero_mainnet"


def _xmr_disabled_envelope(
    asset: str, capability: str,
) -> dict[str, Any]:
    return {
        "wallet_engine": "xmr_privacy_wallet_later",
        "asset":         _normalize_asset(asset),
        "network":       _MONERO_NETWORK_LABEL,
        "networkLabel":  "Monero",
        "capability":    capability,
        "message":       "Monero privacy wallet support is planned.",
    }


def _xmr_send_not_enabled_envelope(asset: str) -> dict[str, Any]:
    return {
        "wallet_engine": "xmr_send_not_enabled",
        "asset":         _normalize_asset(asset),
        "network":       _MONERO_NETWORK_LABEL,
        "networkLabel":  "Monero",
        "message":       "Monero sending is not enabled yet.",
    }


def _xmr_supported_asset(norm: str) -> bool:
    return norm == _MONERO_ASSET


def _xmr_scanner_message() -> str:
    return (
        "Monero balance and activity require wallet scanning. "
        "Scanning is not enabled yet."
    )


def _xmr_account_detail(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import monero_enabled
    norm = _normalize_asset(asset)
    if not _xmr_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_MONERO_MAINNET, asset=norm,
            capability="account_detail",
        )
    if not monero_enabled():
        return _xmr_disabled_envelope(norm, "account_detail")
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_MONERO_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "no_account",
            "asset":         norm,
            "network":       _MONERO_NETWORK_LABEL,
            "networkLabel":  "Monero",
            "message": (
                "No Monero wallet exists yet. Create one on this "
                "device to receive XMR."
            ),
        }
    return {
        "wallet_engine": "account_ready",
        "account":       _summarize_for_listing(record),
    }


def _xmr_receive(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import monero_enabled
    norm = _normalize_asset(asset)
    if not _xmr_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_MONERO_MAINNET, asset=norm,
            capability="receive",
        )
    if not monero_enabled():
        return _xmr_disabled_envelope(norm, "receive")
    record = _load_wallet_account_record_network(
        principal["vault_id"], norm, NETWORK_MONERO_MAINNET,
    )
    if record is None:
        return {
            "wallet_engine": "create_xmr_wallet_first",
            "asset":         norm,
            "network":       _MONERO_NETWORK_LABEL,
            "networkLabel":  "Monero",
            "message": (
                "No Monero wallet exists yet. Create one on this "
                "device to get a real Monero receive address. The "
                "Monero wallet uses a separate key from your other "
                "wallets."
            ),
        }
    return {
        "wallet_engine": "receive_ready",
        **_wallet_receive_source(record),
        "asset":         norm,
        "network":       _MONERO_NETWORK_LABEL,
        "networkLabel":  "Monero",
        "walletLabel":   record.get("walletLabel"),
        "publicAddress": record.get("publicAddress"),
        "restoreHeight": record.get("restoreHeight"),
        "warning": (
            "Only send XMR on Monero to this address."
        ),
        "privacyNote": _xmr_scanner_message(),
    }


def _xmr_balance(
    asset: str, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import monero_enabled
    norm = _normalize_asset(asset)
    if not _xmr_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_MONERO_MAINNET, asset=norm,
            capability="balance",
        )
    if not monero_enabled():
        return _xmr_disabled_envelope(norm, "balance")
    return {
        "schema":          SCHEMA_CRYPTO_WALLET_BALANCE_V1,
        "asset":           norm,
        "network":         _MONERO_NETWORK_LABEL,
        "publicAddress":   "",
        "balanceStatus":   WALLET_BALANCE_STATUS_UNAVAILABLE,
        "availableAmount": None,
        "unit":            None,
        "updatedAt":       None,
        "reason":          "xmr_scanner_not_enabled",
        "message":         _xmr_scanner_message(),
    }


def _xmr_transactions(
    asset: str, limit: int, principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import monero_enabled
    norm = _normalize_asset(asset)
    if not monero_enabled():
        body = _xmr_disabled_envelope(norm, "transactions")
        body["transactions"] = []
        return body
    return {
        "schema":             "crypto_wallet_transaction_list_v1",
        "asset":              norm,
        "network":            _MONERO_NETWORK_LABEL,
        "networkLabel":       "Monero",
        "transactionsStatus": "unavailable",
        "reason":             "xmr_scanner_not_enabled",
        "message":            _xmr_scanner_message(),
        "transactions":       [],
    }


def _create_xmr_wallet_account(
    asset: str,
    payload: "CreateWalletPayload",
    principal: dict[str, Any],
) -> dict[str, Any]:
    from vault_config import monero_enabled, monero_scanner_mode
    from monero_address import is_valid_monero_primary_or_subaddress
    norm = _normalize_asset(asset)
    if not _xmr_supported_asset(norm):
        return _network_not_enabled_envelope(
            network_id=NETWORK_MONERO_MAINNET, asset=norm,
            capability="create",
        )
    if not monero_enabled():
        return _xmr_disabled_envelope(norm, "create")

    if not is_valid_monero_primary_or_subaddress(payload.publicAddress):
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_public_address",
                "message": (
                    "The public address must be a valid Monero "
                    "mainnet primary or subaddress (95 base58 chars, "
                    "correct prefix and checksum)."
                ),
            },
        )

    restore_height = payload.restoreHeight
    if restore_height is not None:
        if not isinstance(restore_height, int) or restore_height < 0:
            raise HTTPException(
                status_code=422,
                detail={
                    "wallet_engine": "invalid_restore_height",
                    "message": (
                        "restoreHeight must be a non-negative integer."
                    ),
                },
            )

    requested_scanner_mode = payload.scannerMode
    if requested_scanner_mode is not None and \
            requested_scanner_mode != "none":
        raise HTTPException(
            status_code=422,
            detail={
                "wallet_engine": "invalid_scanner_mode",
                "message": (
                    "This slice only accepts scannerMode='none'. "
                    "Backend view-only scanning is not enabled."
                ),
            },
        )
    active_scanner_mode = monero_scanner_mode()

    vault_id = principal["vault_id"]
    existing = _load_wallet_account_record_network(
        vault_id, norm, NETWORK_MONERO_MAINNET,
    )
    if existing is not None:
        return {
            "wallet_engine": "account_exists",
            "message": (
                "A Monero wallet account already exists in this "
                "vault. Open the existing account instead of "
                "creating a new one."
            ),
            "account": _summarize_for_listing(existing),
        }
    record = {
        "schema":                SCHEMA_CRYPTO_WALLET_ACCOUNT_V1,
        "asset":                 norm,
        "network":               _MONERO_NETWORK_LABEL,
        "networkLabel":          "Monero",
        "walletLabel":           payload.walletLabel,
        "publicAddress":         payload.publicAddress,
        "restoreHeight":         restore_height,
        "encryptedWalletSecret": payload.encryptedWalletSecret,
        "keyOrigin":             KEY_ORIGIN_GENERATED_CLIENT_SIDE,
        "signingMode":           SIGNING_MODE_CLIENT_SIDE,
        "scannerMode":           active_scanner_mode,
        "backupStatus":          BACKUP_STATUS_ENCRYPTED_BACKUP_SAVED,
    }
    _insert_wallet_account_record_network(
        vault_id, norm, NETWORK_MONERO_MAINNET, record,
    )
    logger.info(
        "[WALLET-ENGINE] xmr_created vault=%s asset=%s scanner=%s",
        str(vault_id)[:8] + "…", norm, active_scanner_mode,
    )
    return {
        "wallet_engine": "created",
        "account":       _summarize_for_listing(record),
    }


__all__ = [
    "router",
    "ITEM_TYPE_WALLET_ACCOUNT",
    "NETWORK_SOLANA_MAINNET",
    "NETWORK_TRON_MAINNET",
    "NETWORK_MONERO_MAINNET",
    "SCHEMA_SOLANA_SEND_DRAFT_V1",
    "SCHEMA_TRON_SEND_DRAFT_V1",
    "SCHEMA_TRON_TX_STATUS_V1",
    "reset_mainnet_safety_state_for_tests",
    "reset_solana_safety_state_for_tests",
    "reset_tron_safety_state_for_tests",
]
