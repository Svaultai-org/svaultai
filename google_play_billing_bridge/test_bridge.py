from __future__ import annotations

import asyncio
import json
import time

import pytest
from fastapi.testclient import TestClient
from starlette.requests import Request

from google_play_billing_bridge import main, publisher
from google_play_billing_bridge.protocol import (
    NONCE_HEADER,
    AuthenticationError,
    MAX_REQUEST_BYTES,
    RESPONSE_SIGNATURE_HEADER,
    SIGNATURE_HEADER,
    TIMESTAMP_HEADER,
    NonceReplayCache,
    canonical_json,
    request_signature,
    response_signature,
)


SECRET = b"test-only-bridge-secret-at-least-32-bytes"


def _request(path: str, payload: dict, *, nonce: str = "n" * 32):
    body = canonical_json(payload)
    timestamp = str(int(time.time()))
    headers = {
        "Content-Type": "application/json",
        TIMESTAMP_HEADER: timestamp,
        NONCE_HEADER: nonce,
        SIGNATURE_HEADER: request_signature(
            secret=SECRET,
            timestamp=timestamp,
            nonce=nonce,
            method="POST",
            path=path,
            body=body,
        ),
    }
    return body, timestamp, headers


def _assert_signed(response, *, timestamp: str, nonce: str):
    expected = response_signature(
        secret=SECRET,
        timestamp=timestamp,
        nonce=nonce,
        status=response.status_code,
        body=response.content,
    )
    assert response.headers[RESPONSE_SIGNATURE_HEADER] == expected


def setup_function():
    main._replay_cache = NonceReplayCache()


def _stream_request(headers, receive):
    return Request({
        "type": "http",
        "method": "POST",
        "path": "/v1/subscriptions:get",
        "scheme": "https",
        "server": ("test", 443),
        "query_string": b"",
        "headers": [(key.lower().encode(), value.encode()) for key, value in headers.items()],
    }, receive)


def test_signed_stream_without_content_length_still_authenticates(monkeypatch):
    monkeypatch.setenv("VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode())
    body, _, headers = _request(
        "/v1/subscriptions:get", {"purchase_token": "opaque-purchase-token"},
    )
    messages = [
        {"type": "http.request", "body": body[:7], "more_body": True},
        {"type": "http.request", "body": body[7:], "more_body": False},
    ]

    async def receive():
        return messages.pop(0)

    authenticated_body, _, _ = asyncio.run(
        main._authenticated(_stream_request(headers, receive)),
    )
    assert authenticated_body == body


def test_oversize_stream_stops_before_buffering_entire_body(monkeypatch):
    monkeypatch.setenv("VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode())
    chunks_read = 0

    async def receive():
        nonlocal chunks_read
        chunks_read += 1
        return {"type": "http.request", "body": b"x" * 1024, "more_body": True}

    with pytest.raises(AuthenticationError, match="too large"):
        asyncio.run(main._authenticated(_stream_request({}, receive)))
    assert chunks_read == MAX_REQUEST_BYTES // 1024 + 1


def test_malformed_content_length_rejected_before_read(monkeypatch):
    monkeypatch.setenv("VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode())

    async def receive():
        raise AssertionError("invalid content length must be rejected before reading")

    with pytest.raises(AuthenticationError, match="content length is invalid"):
        asyncio.run(main._authenticated(
            _stream_request({"Content-Length": "not-a-number"}, receive),
        ))


def test_public_health_is_non_operative(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    monkeypatch.setattr(
        main,
        "verify_catalog",
        lambda: (_ for _ in ()).throw(AssertionError("health must not call Google")),
    )
    response = TestClient(main.app).get("/v1/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok"}


def test_subscription_lookup_requires_hmac_and_signs_response(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    monkeypatch.setattr(
        main,
        "get_subscription",
        lambda token: {"subscriptionState": "SUBSCRIPTION_STATE_ACTIVE", "token": token},
    )
    body, timestamp, headers = _request(
        "/v1/subscriptions:get", {"purchase_token": "opaque-purchase-token"},
    )
    response = TestClient(main.app).post(
        "/v1/subscriptions:get", content=body, headers=headers,
    )
    assert response.status_code == 200
    assert response.json()["subscription"]["token"] == "opaque-purchase-token"
    _assert_signed(response, timestamp=timestamp, nonce="n" * 32)


def test_invalid_auth_never_reaches_publisher(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    monkeypatch.setattr(
        main,
        "get_subscription",
        lambda _token: (_ for _ in ()).throw(AssertionError("must not call Google")),
    )
    response = TestClient(main.app).post(
        "/v1/subscriptions:get",
        json={"purchase_token": "opaque-purchase-token"},
    )
    assert response.status_code == 401


def test_nonce_replay_is_rejected_with_authenticated_error(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    monkeypatch.setattr(main, "get_subscription", lambda _token: {})
    nonce = "r" * 32
    body, timestamp, headers = _request(
        "/v1/subscriptions:get",
        {"purchase_token": "opaque-purchase-token"},
        nonce=nonce,
    )
    client = TestClient(main.app)
    assert client.post(
        "/v1/subscriptions:get", content=body, headers=headers,
    ).status_code == 200
    replay = client.post(
        "/v1/subscriptions:get", content=body, headers=headers,
    )
    assert replay.status_code == 409
    assert replay.json() == {"error": "request_replayed"}
    _assert_signed(replay, timestamp=timestamp, nonce=nonce)


def test_catalog_probe_returns_only_fixed_safe_metadata(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    safe_result = {
        "adc_resolution": "PASS",
        "adc_identity": publisher.SERVICE_ACCOUNT,
        "android_publisher_api_auth": "PASS",
        "package_name": publisher.PACKAGE_NAME,
        "product_id": publisher.PRODUCT_ID,
        "catalog_version": publisher.CATALOG_VERSION,
        "base_plan_id": publisher.BASE_PLAN_ID,
        "base_plan_type": "AUTO_RENEWING",
        "billing_period": publisher.BILLING_PERIOD,
    }
    monkeypatch.setattr(main, "verify_catalog", lambda product_id: safe_result)
    body, timestamp, headers = _request(
        "/v1/catalog:verify", {"product_id": publisher.PRODUCT_ID},
    )
    response = TestClient(main.app).post(
        "/v1/catalog:verify", content=body, headers=headers,
    )
    assert response.status_code == 200
    assert response.json() == safe_result
    assert "secret" not in json.dumps(response.json()).lower()
    _assert_signed(response, timestamp=timestamp, nonce="n" * 32)


@pytest.mark.parametrize(
    ("message", "cause_message", "expected_code"),
    [
        (
            "Android Publisher returned invalid JSON",
            "Publisher response is too large",
            "publisher_response_too_large",
        ),
        (
            "Android Publisher returned invalid JSON",
            "compressed Publisher response is forbidden",
            "publisher_response_compressed",
        ),
        ("Google Play base plan mismatch", None, "base_plan_mismatch"),
        ("PRIVATE_MARKER_DO_NOT_LOG", None, "other_verification_error"),
    ],
)
def test_catalog_rejection_logs_only_fixed_reason_code(
    monkeypatch, caplog, message, cause_message, expected_code,
):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    error = publisher.PublisherVerificationError(message)
    if cause_message:
        error.__cause__ = publisher.PublisherVerificationError(cause_message)

    def reject_catalog(_product_id):
        raise error

    monkeypatch.setattr(main, "verify_catalog", reject_catalog)
    body, timestamp, headers = _request(
        "/v1/catalog:verify", {"product_id": publisher.PRODUCT_ID},
    )
    with caplog.at_level("WARNING", logger="svaultai.google_play_billing_bridge"):
        response = TestClient(main.app).post(
            "/v1/catalog:verify", content=body, headers=headers,
        )
    assert response.status_code == 400
    assert response.json() == {"error": "publisher_request_rejected"}
    _assert_signed(response, timestamp=timestamp, nonce="n" * 32)
    messages = [
        record.getMessage() for record in caplog.records
        if record.name == "svaultai.google_play_billing_bridge"
    ]
    assert messages == [f"catalog_verify_rejected reason={expected_code}"]
    assert "PRIVATE_MARKER_DO_NOT_LOG" not in caplog.text


def test_subscription_rejection_does_not_log_private_error(monkeypatch, caplog):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )

    def reject_subscription(_token):
        raise publisher.PublisherVerificationError("PRIVATE_TOKEN_DO_NOT_LOG")

    monkeypatch.setattr(main, "get_subscription", reject_subscription)
    body, timestamp, headers = _request(
        "/v1/subscriptions:get", {"purchase_token": "PRIVATE_TOKEN_DO_NOT_LOG"},
    )
    with caplog.at_level("WARNING", logger="svaultai.google_play_billing_bridge"):
        response = TestClient(main.app).post(
            "/v1/subscriptions:get", content=body, headers=headers,
        )
    assert response.status_code == 400
    assert response.json() == {"error": "publisher_request_rejected"}
    _assert_signed(response, timestamp=timestamp, nonce="n" * 32)
    assert not [
        record for record in caplog.records
        if record.name == "svaultai.google_play_billing_bridge"
    ]
    assert "PRIVATE_TOKEN_DO_NOT_LOG" not in caplog.text


@pytest.mark.parametrize("product_id", sorted(publisher.PRODUCT_IDS))
def test_each_storage_tier_is_routed_to_publisher_for_acknowledgement(
    monkeypatch, product_id,
):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    calls = []
    monkeypatch.setattr(
        main, "acknowledge_subscription",
        lambda product, token: calls.append((product, token)),
    )
    body, timestamp, headers = _request(
        "/v1/subscriptions:acknowledge",
        {"product_id": product_id, "purchase_token": "opaque-purchase-token"},
    )
    response = TestClient(main.app).post(
        "/v1/subscriptions:acknowledge", content=body, headers=headers,
    )
    assert response.status_code == 200
    assert calls == [(product_id, "opaque-purchase-token")]
    _assert_signed(response, timestamp=timestamp, nonce="n" * 32)


def test_unknown_storage_tier_never_reaches_publisher(monkeypatch):
    monkeypatch.setenv(
        "VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", SECRET.decode(),
    )
    monkeypatch.setattr(
        main, "acknowledge_subscription",
        lambda *_args: (_ for _ in ()).throw(AssertionError("must not call Google")),
    )
    body, _, headers = _request(
        "/v1/subscriptions:acknowledge",
        {"product_id": "svaultai_storage_unlisted", "purchase_token": "token"},
    )
    response = TestClient(main.app).post(
        "/v1/subscriptions:acknowledge", content=body, headers=headers,
    )
    assert response.status_code == 400


def test_publisher_stream_stops_at_byte_limit_and_closes(monkeypatch):
    class Raw:
        reads = 0

        def stream(self, size, *, decode_content):
            assert size == 8192 and decode_content is False
            while True:
                self.reads += 1
                yield b"x" * size

    class Response:
        status_code = 200
        headers = {}

        def __init__(self):
            self.raw = Raw()
            self.closed = False

        def close(self):
            self.closed = True

    response = Response()

    class Session:
        def get(self, _url, *, timeout, stream, headers):
            assert timeout == 20 and stream is True
            assert headers["Accept-Encoding"] == "identity"
            return response

    monkeypatch.setattr(publisher, "authorized_session", lambda: Session())
    with pytest.raises(publisher.PublisherVerificationError):
        publisher.get_subscription("opaque-token")
    assert response.closed
    assert response.raw.reads == 9


def test_catalog_has_separate_one_mib_stream_bound(monkeypatch):
    catalog = {
        "packageName": publisher.PACKAGE_NAME,
        "productId": publisher.PRODUCT_ID,
        "basePlans": [{
            "basePlanId": publisher.BASE_PLAN_ID,
            "state": "ACTIVE",
            "autoRenewingBasePlanType": {
                "billingPeriodDuration": publisher.BILLING_PERIOD,
            },
        }],
        "padding": "",
    }
    minimal_body = json.dumps(catalog, separators=(",", ":")).encode()
    catalog["padding"] = "x" * (
        publisher.CATALOG_RESPONSE_MAX_BYTES - len(minimal_body)
    )
    boundary_body = json.dumps(catalog, separators=(",", ":")).encode()
    assert len(boundary_body) == publisher.CATALOG_RESPONSE_MAX_BYTES
    assert publisher.SUBSCRIPTION_RESPONSE_MAX_BYTES == 65_536

    class Raw:
        def __init__(self, body):
            self.body = body
            self.reads = 0

        def stream(self, size, *, decode_content):
            assert size == 8192 and decode_content is False
            for offset in range(0, len(self.body), size):
                self.reads += 1
                yield self.body[offset:offset + size]

    class Response:
        status_code = 200

        def __init__(self, body, *, include_length):
            self.headers = (
                {"content-length": str(len(body))} if include_length else {}
            )
            self.raw = Raw(body)
            self.closed = False

        def close(self):
            self.closed = True

    class Session:
        def __init__(self, response):
            self.response = response

        def get(self, _url, *, timeout, stream, headers):
            assert timeout == 20 and stream is True
            assert headers["Accept-Encoding"] == "identity"
            return self.response

    boundary_response = Response(boundary_body, include_length=True)
    monkeypatch.setattr(
        publisher, "authorized_session", lambda: Session(boundary_response),
    )
    result = publisher.verify_catalog(publisher.PRODUCT_ID)
    assert result["catalog_version"] == publisher.CATALOG_VERSION
    assert boundary_response.closed
    assert boundary_response.raw.reads == 128

    # With no Content-Length, the stream itself must enforce the same bound.
    oversize_response = Response(boundary_body + b" ", include_length=False)
    monkeypatch.setattr(
        publisher, "authorized_session", lambda: Session(oversize_response),
    )
    with pytest.raises(publisher.PublisherVerificationError) as caught:
        publisher.verify_catalog(publisher.PRODUCT_ID)
    assert isinstance(caught.value.__cause__, publisher.PublisherVerificationError)
    assert str(caught.value.__cause__) == "Publisher response is too large"
    assert oversize_response.closed
    assert oversize_response.raw.reads == 129


def test_downloadable_google_credentials_are_fail_closed(monkeypatch):
    monkeypatch.setenv("GOOGLE_APPLICATION_CREDENTIALS", "/forbidden/key.json")
    try:
        publisher._assert_fixed_configuration()
    except publisher.PublisherConfigurationError:
        pass
    else:
        raise AssertionError("downloadable credentials must be rejected")


def test_catalog_validation_rejects_prepaid_plan():
    payload = {
        "packageName": publisher.PACKAGE_NAME,
        "productId": publisher.PRODUCT_ID,
        "basePlans": [{
            "basePlanId": publisher.BASE_PLAN_ID,
            "state": "ACTIVE",
            "autoRenewingBasePlanType": {"billingPeriodDuration": "P1M"},
            "prepaidBasePlanType": {"billingPeriodDuration": "P1M"},
        }],
    }
    try:
        publisher.validate_catalog(payload)
    except publisher.PublisherVerificationError:
        pass
    else:
        raise AssertionError("prepaid catalog must be rejected")
