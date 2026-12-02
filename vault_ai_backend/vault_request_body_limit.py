"""Bound request bodies by received bytes, including chunked requests."""

from __future__ import annotations

from starlette.requests import Request


class RequestBodyTooLarge(ValueError):
    pass


class InvalidContentLength(ValueError):
    pass


async def buffer_bounded_body(request: Request, limit: int) -> int:
    """Read no more than ``limit`` bytes and replay them to the route parser."""
    value = request.headers.get("content-length")
    if value is not None:
        if (not value or len(value) > 20 or not value.isascii()
                or not value.isdecimal()):
            raise InvalidContentLength("Invalid Content-Length")
        if int(value) > limit:
            raise RequestBodyTooLarge("Request body too large")

    body = bytearray()
    async for chunk in request.stream():
        if len(chunk) > limit - len(body):
            raise RequestBodyTooLarge("Request body too large")
        body.extend(chunk)
    # Starlette's CachedRequest replays this bounded body to FastAPI.
    request._body = bytes(body)
    return len(body)


async def read_upload_with_cap(upload, limit: int) -> bytes:
    """Never ask UploadFile to materialize more than the file cap plus one.

    The request middleware already bounds the multipart body. This second
    limit protects direct handler use and any future middleware rearrangement.
    """
    if limit < 0:
        raise ValueError("Invalid upload limit")
    data = await upload.read(limit + 1)
    if len(data) > limit:
        raise RequestBodyTooLarge("Uploaded file too large")
    return data
