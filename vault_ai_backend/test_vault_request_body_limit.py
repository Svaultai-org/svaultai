import asyncio
import importlib

import pytest
from fastapi import BackgroundTasks, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from vault_request_body_limit import (
    InvalidContentLength, RequestBodyTooLarge, buffer_bounded_body,
    read_upload_with_cap,
)


def _request(chunks, headers=()):
    pending = list(chunks)

    async def receive():
        chunk = pending.pop(0)
        return {"type": "http.request", "body": chunk,
                "more_body": bool(pending)}

    scope = {"type": "http", "method": "POST", "path": "/",
             "headers": list(headers), "query_string": b""}
    return Request(scope, receive)


def test_lengthless_stream_is_counted():
    request = _request((b"123", b"456"))
    with pytest.raises(RequestBodyTooLarge):
        asyncio.run(buffer_bounded_body(request, 5))


def test_malformed_length_is_rejected():
    request = _request((b"x",), ((b"content-length", b"not-a-number"),))
    with pytest.raises(InvalidContentLength):
        asyncio.run(buffer_bounded_body(request, 5))
    huge_decimal = _request((b"x",), ((b"content-length", b"9" * 5000),))
    with pytest.raises(InvalidContentLength):
        asyncio.run(buffer_bounded_body(huge_decimal, 5))


def test_bounded_body_reaches_normal_fastapi_parser():
    app = FastAPI()

    @app.middleware("http")
    async def limit(request, call_next):
        try:
            await buffer_bounded_body(request, 5)
        except RequestBodyTooLarge:
            return JSONResponse({"detail": "too large"}, status_code=413)
        return await call_next(request)

    @app.post("/")
    async def echo(request: Request):
        return {"body": (await request.body()).decode()}

    client = TestClient(app)
    assert client.post("/", content=b"12345").json() == {"body": "12345"}
    assert client.post("/", content=b"123456").status_code == 413


def test_upload_reader_uses_max_plus_one_and_never_reads_unbounded():
    class SyntheticUpload:
        def __init__(self, data):
            self.data = data
            self.read_sizes = []

        async def read(self, size):
            self.read_sizes.append(size)
            return self.data[:size]

    exact = SyntheticUpload(b"12345")
    assert asyncio.run(read_upload_with_cap(exact, 5)) == b"12345"
    assert exact.read_sizes == [6]

    oversized = SyntheticUpload(b"1234567")
    with pytest.raises(RequestBodyTooLarge):
        asyncio.run(read_upload_with_cap(oversized, 5))
    assert oversized.read_sizes == [6]


def test_legacy_upload_stops_before_save_when_file_exceeds_cap(monkeypatch):
    monkeypatch.setenv("DATABASE_URL", "postgresql://invalid:invalid@127.0.0.1:1/invalid")
    monkeypatch.setenv("OPENAI_API_KEY", "synthetic-test-key")
    monkeypatch.setenv("CORS_ALLOWED_ORIGIN_REGEX", "^https://synthetic[.]example$")
    main = importlib.import_module("main")
    entitlement = importlib.import_module("subscription_entitlement")
    monkeypatch.setattr(main, "MAX_UPLOAD_BYTES", 5)
    monkeypatch.setattr(main, "get_verified_vault_key", lambda *_: b"x" * 32)
    monkeypatch.setattr(entitlement, "require_content_write", lambda *_: None)
    monkeypatch.setattr(main, "save_uploaded_file", lambda **_: (_ for _ in ()).throw(
        AssertionError("oversized file reached storage"),
    ))

    class SyntheticUpload:
        filename = "synthetic.txt"
        content_type = "text/plain"
        requested = None

        async def read(self, size):
            self.requested = size
            return b"123456"

    upload = SyntheticUpload()
    with pytest.raises(HTTPException) as exc:
        asyncio.run(main.upload_file_endpoint(
            request=Request({"type": "http", "method": "POST",
                             "path": "/upload-file", "headers": []}),
            background_tasks=BackgroundTasks(), vault_name="synthetic",
            pin="synthetic", file=upload,
            principal={"vault_id": "synthetic-vault"},
        ))
    assert exc.value.status_code == 413
    assert upload.requested == 6


def test_chunk_upload_stops_before_database_when_frame_exceeds_cap(monkeypatch):
    route = importlib.import_module("routes.chunked_upload_routes")
    monkeypatch.setattr(route, "CHUNK_UPLOAD_MAX_CHUNK_BYTES", 3)
    monkeypatch.setattr(route, "CHUNK_FRAME_OVERHEAD", 2)
    monkeypatch.setattr(route, "verify_chunk_token", lambda *_, **__: None)
    monkeypatch.setattr(route, "get_db", lambda: (_ for _ in ()).throw(
        AssertionError("oversized chunk reached database"),
    ))

    class SyntheticChunk:
        requested = None

        async def read(self, size):
            self.requested = size
            return b"123456"

    chunk = SyntheticChunk()
    with pytest.raises(HTTPException) as exc:
        asyncio.run(route.upload_file_chunk(
            file_id="synthetic", chunk_index=0, upload_token="synthetic",
            chunk=chunk, principal={"vault_id": "synthetic-vault"},
        ))
    assert exc.value.status_code == 413
    assert chunk.requested == 6
