"""Provider bytes stop at their budget even without Content-Length."""

import gzip

import httpx
import pytest

from provider_response_limits import (
    ProviderResponseTooLarge, read_httpx_response,
    read_urllib_response, validate_json_shape,
)


class _StreamingBody(httpx.SyncByteStream):
    def __init__(self, parts):
        self.parts = parts
        self.read_count = 0

    def __iter__(self):
        for part in self.parts:
            self.read_count += 1
            yield part


def test_httpx_stops_at_first_chunk_over_budget():
    body = _StreamingBody([b"a" * 4] * 100)
    transport = httpx.MockTransport(
        lambda request: httpx.Response(200, stream=body),
    )
    with httpx.Client(transport=transport) as client:
        with pytest.raises(ProviderResponseTooLarge):
            read_httpx_response(client, "GET", "https://provider.example", limit=10)
    assert body.read_count == 3


def test_declared_length_rejected_before_reading():
    body = _StreamingBody([b"a"] * 100)
    transport = httpx.MockTransport(
        lambda request: httpx.Response(
            200, headers={"Content-Length": "100"}, stream=body,
        ),
    )
    with httpx.Client(transport=transport) as client:
        with pytest.raises(ProviderResponseTooLarge):
            read_httpx_response(client, "GET", "https://provider.example", limit=10)
    assert body.read_count == 0


def test_compressed_body_rejected_before_expansion():
    wire = gzip.compress(b"x" * 8_000_000)
    assert len(wire) < 10_000
    body = _StreamingBody([wire])

    def handler(request):
        assert request.headers["accept-encoding"] == "identity"
        return httpx.Response(
            200, headers={"Content-Encoding": "gzip"}, stream=body,
        )

    with httpx.Client(transport=httpx.MockTransport(handler)) as client:
        with pytest.raises(ProviderResponseTooLarge, match="compressed"):
            read_httpx_response(
                client, "GET", "https://provider.example", limit=1_048_576,
            )
    assert body.read_count == 0


def test_small_response_and_urllib_cap():
    transport = httpx.MockTransport(
        lambda request: httpx.Response(
            200, stream=_StreamingBody([b'{"result":1}']),
        ),
    )
    with httpx.Client(transport=transport) as client:
        assert read_httpx_response(
            client, "GET", "https://provider.example", limit=32,
        ) == (200, b'{"result":1}')

    class FakeUrlopen:
        headers = {}

        def read(self, count):
            assert count == 11
            return b"x" * 11

    with pytest.raises(ProviderResponseTooLarge):
        read_urllib_response(FakeUrlopen(), limit=10)


def test_json_depth_and_width_limits():
    validate_json_shape({"result": [1, 2]})
    with pytest.raises(ProviderResponseTooLarge):
        validate_json_shape({"result": [1, 2, 3]}, max_nodes=3)
    with pytest.raises(ProviderResponseTooLarge):
        validate_json_shape({"result": [[[[1]]]]}, max_depth=2)


def test_google_bridge_streaming_keeps_response_signature(monkeypatch):
    import google_play_billing as billing

    secret = "s" * 48
    monkeypatch.setenv("VAULTAI_GOOGLE_PLAY_BRIDGE_URL", "https://bridge.example")
    monkeypatch.setenv("VAULTAI_GOOGLE_PLAY_BRIDGE_HMAC_SECRET", secret)
    monkeypatch.delenv("GOOGLE_APPLICATION_CREDENTIALS", raising=False)
    original_client = httpx.Client

    def handler(request):
        body = b'{"acknowledged":true}'
        signature = billing.GooglePlayPublisherClient._response_signature(
            secret=secret.encode(),
            timestamp=request.headers[billing.BRIDGE_TIMESTAMP_HEADER],
            nonce=request.headers[billing.BRIDGE_NONCE_HEADER],
            status=200, body=body,
        )
        return httpx.Response(
            200, stream=_StreamingBody([body]),
            headers={billing.BRIDGE_RESPONSE_SIGNATURE_HEADER: signature},
        )

    monkeypatch.setattr(
        billing.httpx, "Client",
        lambda **kwargs: original_client(transport=httpx.MockTransport(handler), **kwargs),
    )
    result = billing.GooglePlayPublisherClient()._bridge_request(
        "/v1/subscriptions:acknowledge", {"product_id": "test"},
    )
    assert result["acknowledged"] is True
