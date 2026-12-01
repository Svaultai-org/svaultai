"""Minimal keyless Google Play Billing bridge for Cloud Run.

This service has no database and no entitlement-writing endpoint. Hostinger
remains the only component that can validate account binding and change a
billing entitlement.
"""

from __future__ import annotations

import json
import logging
import os
from typing import Any, Mapping

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, Response
from starlette.concurrency import run_in_threadpool

from .protocol import (
    AuthenticationError,
    AuthenticatedRequest,
    MAX_REQUEST_BYTES,
    NonceReplayCache,
    ReplayError,
    RESPONSE_SIGNATURE_HEADER,
    authenticate_request,
    canonical_json,
    response_signature,
)
from .publisher import (
    PRODUCT_ID,
    PRODUCT_IDS,
    PublisherConfigurationError,
    PublisherTransientError,
    PublisherVerificationError,
    PurchaseNotFoundError,
    acknowledge_subscription,
    get_subscription,
    verify_catalog,
)


app = FastAPI(
    title="SVaultAI Google Play Billing Bridge",
    docs_url=None,
    redoc_url=None,
    openapi_url=None,
)
_replay_cache = NonceReplayCache()
_logger = logging.getLogger("svaultai.google_play_billing_bridge")

_CATALOG_REJECTION_CODES = {
    "request JSON is invalid": "request_json_invalid",
    "request fields are invalid": "request_fields_invalid",
    "product is not in the fixed catalog": "product_not_allowed",
    "Android Publisher returned invalid JSON": "publisher_json_invalid",
    "Google Play package mismatch": "package_mismatch",
    "Google Play product mismatch": "product_mismatch",
    "Google Play base plans missing": "base_plans_missing",
    "Google Play base plan mismatch": "base_plan_mismatch",
    "Google Play active auto-renewing plan mismatch": "plan_mismatch",
}


def _catalog_rejection_code(error: PublisherVerificationError) -> str:
    # Only fixed codes reach logs. Never log an upstream exception, request,
    # product, purchase token, response body, or credential.
    cause = error.__cause__
    if isinstance(cause, PublisherVerificationError):
        if str(cause) == "Publisher response is too large":
            return "publisher_response_too_large"
        if str(cause) == "compressed Publisher response is forbidden":
            return "publisher_response_compressed"
    message = str(error)
    if message.startswith("Android Publisher rejected request ("):
        return "publisher_http_rejected"
    return _CATALOG_REJECTION_CODES.get(message, "other_verification_error")


def _secret() -> bytes:
    value = os.getenv("VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", "").strip()
    secret = value.encode("utf-8")
    if len(secret) < 32:
        raise PublisherConfigurationError("bridge HMAC secret is not configured")
    return secret


def _signed_response(
    payload: Mapping[str, Any], *, status: int, auth: AuthenticatedRequest,
    secret: bytes,
) -> Response:
    body = canonical_json(payload)
    signature = response_signature(
        secret=secret,
        timestamp=auth.timestamp,
        nonce=auth.nonce,
        status=status,
        body=body,
    )
    return Response(
        content=body,
        media_type="application/json",
        status_code=status,
        headers={RESPONSE_SIGNATURE_HEADER: signature},
    )


def _payload(body: bytes, *, allowed: set[str]) -> dict[str, Any]:
    try:
        decoded = json.loads(body.decode("utf-8"))
    except Exception as exc:
        raise PublisherVerificationError("request JSON is invalid") from exc
    if not isinstance(decoded, dict) or set(decoded) - allowed:
        raise PublisherVerificationError("request fields are invalid")
    return decoded


def _purchase_token(payload: Mapping[str, Any]) -> str:
    token = payload.get("purchase_token")
    if not isinstance(token, str) or not token or len(token) > 4096:
        raise PublisherVerificationError("purchase token is invalid")
    return token


async def _authenticated(request: Request) -> tuple[bytes, bytes, AuthenticatedRequest]:
    # Do not let Starlette buffer an unauthenticated body before the protocol's
    # size check. This is the same limit authenticate_request enforces after
    # the bytes have been collected for HMAC verification.
    declared_length = request.headers.get("content-length")
    if declared_length is not None:
        try:
            if int(declared_length) < 0 or int(declared_length) > MAX_REQUEST_BYTES:
                raise AuthenticationError("request body is too large")
        except ValueError as exc:
            raise AuthenticationError("request content length is invalid") from exc
    collected = bytearray()
    async for chunk in request.stream():
        if len(collected) + len(chunk) > MAX_REQUEST_BYTES:
            raise AuthenticationError("request body is too large")
        collected.extend(chunk)
    body = bytes(collected)
    secret = _secret()
    auth = authenticate_request(
        headers=request.headers,
        method=request.method,
        path=request.url.path,
        body=body,
        secret=secret,
        replay_cache=_replay_cache,
    )
    return body, secret, auth


async def _run(request: Request, operation) -> Response:
    try:
        body, secret, auth = await _authenticated(request)
    except ReplayError:
        secret = _secret()
        auth = AuthenticatedRequest(
            timestamp=str(request.headers.get("X-SVaultAI-Timestamp", "")),
            nonce=str(request.headers.get("X-SVaultAI-Nonce", "")),
        )
        return _signed_response(
            {"error": "request_replayed"},
            status=409,
            auth=auth,
            secret=secret,
        )
    except AuthenticationError:
        return JSONResponse({"error": "authentication_failed"}, status_code=401)
    except PublisherConfigurationError:
        return JSONResponse({"error": "service_unavailable"}, status_code=503)
    try:
        result = await run_in_threadpool(operation, body)
        return _signed_response(result, status=200, auth=auth, secret=secret)
    except PurchaseNotFoundError:
        return _signed_response(
            {"error": "purchase_not_found"},
            status=404,
            auth=auth,
            secret=secret,
        )
    except PublisherConfigurationError:
        return _signed_response(
            {"error": "publisher_auth_unavailable"},
            status=503,
            auth=auth,
            secret=secret,
        )
    except PublisherTransientError:
        return _signed_response(
            {"error": "publisher_temporarily_unavailable"},
            status=503,
            auth=auth,
            secret=secret,
        )
    except PublisherVerificationError as exc:
        if request.url.path == "/v1/catalog:verify":
            _logger.warning(
                "catalog_verify_rejected reason=%s",
                _catalog_rejection_code(exc),
            )
        return _signed_response(
            {"error": "publisher_request_rejected"},
            status=400,
            auth=auth,
            secret=secret,
        )
    except Exception:
        # Fail closed and keep credential/transport details out of the wire
        # response. Cloud Run logs still retain the request-level 503 signal.
        return _signed_response(
            {"error": "publisher_temporarily_unavailable"},
            status=503,
            auth=auth,
            secret=secret,
        )


@app.get("/v1/health")
def health():
    # Public but deliberately non-operative: it neither resolves ADC nor calls
    # Android Publisher and cannot read or mutate billing state.
    try:
        _secret()
    except PublisherConfigurationError:
        return JSONResponse({"status": "not_ready"}, status_code=503)
    return {"status": "ok"}


@app.post("/v1/subscriptions:get")
async def subscriptions_get(request: Request):
    def operation(body: bytes) -> Mapping[str, Any]:
        payload = _payload(body, allowed={"purchase_token"})
        return {"subscription": get_subscription(_purchase_token(payload))}

    return await _run(request, operation)


@app.post("/v1/subscriptions:acknowledge")
async def subscriptions_acknowledge(request: Request):
    def operation(body: bytes) -> Mapping[str, Any]:
        payload = _payload(body, allowed={"product_id", "purchase_token"})
        if payload.get("product_id") not in PRODUCT_IDS:
            raise PublisherVerificationError("product is not in the fixed catalog")
        acknowledge_subscription(payload["product_id"], _purchase_token(payload))
        return {"acknowledged": True}

    return await _run(request, operation)


@app.post("/v1/catalog:verify")
async def catalog_verify(request: Request):
    def operation(body: bytes) -> Mapping[str, Any]:
        payload = _payload(body, allowed={"product_id"})
        if payload.get("product_id") not in PRODUCT_IDS:
            raise PublisherVerificationError("product is not in the fixed catalog")
        return verify_catalog(payload["product_id"])

    return await _run(request, operation)
