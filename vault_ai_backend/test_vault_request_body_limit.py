import asyncio

import pytest
from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from fastapi.testclient import TestClient

from vault_request_body_limit import (
    InvalidContentLength, RequestBodyTooLarge, buffer_bounded_body,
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
