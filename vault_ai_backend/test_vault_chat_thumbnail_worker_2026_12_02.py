"""Untrusted search-card previews must not rasterize inside the API process."""

from __future__ import annotations

import io
import json
import struct
import zlib

import fitz
from PIL import Image

import vault_chat_result_cards as cards
from vault_chat_thumbnail_worker import (
    MAX_SOURCE_BYTES,
    render_chat_thumbnail,
)


def _pdf(width: float, height: float) -> bytes:
    document = fitz.open()
    try:
        page = document.new_page(width=width, height=height)
        page.insert_text((10, 20), "A safe preview")
        return document.tobytes()
    finally:
        document.close()


def test_normal_pdf_preview_is_small_jpeg():
    preview = render_chat_thumbnail(_pdf(612, 792), "pdf")
    assert preview is not None and preview.startswith(b"\xff\xd8\xff")
    with Image.open(io.BytesIO(preview)) as image:
        assert image.format == "JPEG"
        assert max(image.size) <= 256


def test_tiny_pdf_with_enormous_page_does_not_allocate_enormous_pixmap():
    # At the old fixed 144 DPI this page would request about 200k x 200k
    # pixels in the API process. The worker scales before rasterization.
    bomb = _pdf(100_000, 100_000)
    assert len(bomb) < 2_000
    preview = render_chat_thumbnail(bomb, "pdf")
    if preview is not None:
        with Image.open(io.BytesIO(preview)) as image:
            assert max(image.size) <= 256


def test_forged_huge_png_dimensions_are_skipped():
    image = Image.new("RGB", (1, 1))
    output = io.BytesIO()
    image.save(output, format="PNG")
    png = bytearray(output.getvalue())
    png[16:24] = struct.pack(">II", 100_000, 100_000)
    png[29:33] = struct.pack(">I", zlib.crc32(png[12:29]))
    assert render_chat_thumbnail(bytes(png), "image") is None


def test_oversize_source_is_rejected_before_worker_start():
    assert render_chat_thumbnail(b"%PDF-" + b"x" * MAX_SOURCE_BYTES, "pdf") is None


def test_search_envelope_caps_preview_attempts_and_keeps_all_hits(monkeypatch):
    attempts = []
    monkeypatch.setattr(cards, "_render_pdf_thumbnail", lambda raw: b"\xff\xd8\xff")
    hits = [{"file_id": str(index), "file_name": f"{index}.pdf",
             "file_kind": "pdf", "confidence": 0.8}
            for index in range(cards.MAX_THUMBNAIL_ATTEMPTS + 1)]
    rows = {hit["file_id"]: {"content_type": "application/pdf", "file_size": 100}
            for hit in hits}
    payload = cards.build_find_in_vault_envelope(
        query="pdf", find_result={"hits": hits, "complete": True},
        key=b"a" * 32, rows_by_id=rows,
        thumbnail_fetcher=lambda fid: attempts.append(fid) or b"%PDF-",
    )
    results = json.loads(payload)["results"]
    assert len(results) == len(hits)
    assert len(attempts) == cards.MAX_THUMBNAIL_ATTEMPTS
    assert results[-1]["thumbnail_base64"] is None


def test_known_oversize_pdf_is_not_fetched_for_preview():
    calls = []
    payload = cards.build_find_in_vault_envelope(
        query="pdf",
        find_result={"hits": [{"file_id": "huge", "file_name": "huge.pdf",
                               "file_kind": "pdf", "confidence": 0.8}]},
        key=b"a" * 32,
        rows_by_id={"huge": {"content_type": "application/pdf",
                             "file_size": MAX_SOURCE_BYTES + 1}},
        thumbnail_fetcher=lambda fid: calls.append(fid) or b"%PDF-",
    )
    assert calls == []
    assert json.loads(payload)["results"][0]["thumbnail_base64"] is None
