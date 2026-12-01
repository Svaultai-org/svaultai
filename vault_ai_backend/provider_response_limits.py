"""Bound untrusted wallet and billing provider responses before JSON parsing."""

from __future__ import annotations

from typing import Any


class ProviderResponseTooLarge(ValueError):
    pass


def _check_length_header(headers: Any, limit: int) -> None:
    value = headers.get("content-length") if headers is not None else None
    if value is None:
        return
    try:
        length = int(value)
    except (TypeError, ValueError):
        return
    if length > limit:
        raise ProviderResponseTooLarge("provider response exceeds byte limit")


def read_urllib_response(response: Any, *, limit: int) -> bytes:
    _check_length_header(getattr(response, "headers", None), limit)
    raw = response.read(limit + 1)
    if len(raw) > limit:
        raise ProviderResponseTooLarge("provider response exceeds byte limit")
    return raw


def read_httpx_response(client: Any, method: str, url: str, *,
                        limit: int, **kwargs: Any) -> tuple[int, bytes]:
    with client.stream(method, url, **kwargs) as response:
        _check_length_header(response.headers, limit)
        chunks = bytearray()
        for chunk in response.iter_bytes():
            if len(chunks) + len(chunk) > limit:
                raise ProviderResponseTooLarge("provider response exceeds byte limit")
            chunks.extend(chunk)
        return int(response.status_code), bytes(chunks)


def read_requests_response(response: Any, *, limit: int) -> bytes:
    try:
        _check_length_header(response.headers, limit)
        chunks = bytearray()
        for chunk in response.iter_content(chunk_size=8192):
            if len(chunks) + len(chunk) > limit:
                raise ProviderResponseTooLarge("provider response exceeds byte limit")
            chunks.extend(chunk)
        return bytes(chunks)
    finally:
        response.close()


def validate_json_shape(value: Any, *, max_depth: int = 24,
                        max_nodes: int = 10000,
                        max_string: int = 131072) -> None:
    """Reject deeply nested or unusually broad JSON after byte limiting."""
    stack = [(value, 0)]
    seen = 0
    while stack:
        item, depth = stack.pop()
        seen += 1
        if seen > max_nodes or depth > max_depth:
            raise ProviderResponseTooLarge("provider JSON exceeds shape limit")
        if isinstance(item, str):
            if len(item) > max_string:
                raise ProviderResponseTooLarge("provider JSON string exceeds limit")
        elif isinstance(item, dict):
            if len(item) > max_nodes:
                raise ProviderResponseTooLarge("provider JSON object exceeds limit")
            for key, child in item.items():
                if not isinstance(key, str) or len(key) > 256:
                    raise ProviderResponseTooLarge("provider JSON key exceeds limit")
                stack.append((child, depth + 1))
        elif isinstance(item, list):
            if len(item) > max_nodes:
                raise ProviderResponseTooLarge("provider JSON array exceeds limit")
            stack.extend((child, depth + 1) for child in item)
