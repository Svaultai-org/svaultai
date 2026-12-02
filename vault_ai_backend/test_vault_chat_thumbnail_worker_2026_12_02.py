"""Untrusted search-card previews must not rasterize inside the API process."""

from __future__ import annotations

import asyncio
import io
import json
import struct
import threading
import time
import zlib

import fitz
from PIL import Image

import vault_chat_result_cards as cards
import vault_chat_thumbnail_worker as thumbnails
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


def test_slow_worker_obeys_remaining_deadline_and_is_terminated(monkeypatch):
    waits = []
    terminated = []

    class FakePipe:
        def close(self):
            pass

        def poll(self, seconds):
            waits.append(seconds)
            time.sleep(seconds)
            return False

    class FakeProcess:
        def start(self):
            pass

        def is_alive(self):
            return not terminated

        def terminate(self):
            terminated.append(True)

        def join(self, timeout):
            pass

    class FakeContext:
        def Pipe(self, duplex):
            return FakePipe(), FakePipe()

        def Process(self, **kwargs):
            return FakeProcess()

    monkeypatch.setattr(thumbnails.multiprocessing, "get_context",
                        lambda mode: FakeContext())
    start = time.monotonic()
    assert thumbnails.render_chat_thumbnail(
        b"%PDF-test", "pdf", timeout_seconds=0.04,
    ) is None
    assert waits and 0 < waits[0] <= 0.04
    assert time.monotonic() - start < 0.2
    assert terminated


def test_worker_capacity_rejects_extra_concurrent_decode(monkeypatch):
    entered = threading.Event()
    release = threading.Event()
    started = []
    start_lock = threading.Lock()

    class FakePipe:
        def close(self):
            pass

        def poll(self, seconds):
            release.wait(timeout=min(seconds, 0.5))
            return False

    class FakeProcess:
        def start(self):
            with start_lock:
                started.append(True)
                if len(started) == thumbnails.MAX_CONCURRENT_WORKERS:
                    entered.set()

        def is_alive(self):
            return False

        def join(self, timeout):
            pass

    class FakeContext:
        def Pipe(self, duplex):
            return FakePipe(), FakePipe()

        def Process(self, **kwargs):
            return FakeProcess()

    monkeypatch.setattr(thumbnails.multiprocessing, "get_context",
                        lambda mode: FakeContext())
    workers = [threading.Thread(
        target=thumbnails.render_chat_thumbnail,
        args=(b"%PDF-test", "pdf"),
    ) for _ in range(thumbnails.MAX_CONCURRENT_WORKERS)]
    for worker in workers:
        worker.start()
    try:
        assert entered.wait(1)
        assert thumbnails.render_chat_thumbnail(b"%PDF-test", "pdf") is None
        assert len(started) == thumbnails.MAX_CONCURRENT_WORKERS
    finally:
        release.set()
        for worker in workers:
            worker.join(timeout=1)
    assert all(not worker.is_alive() for worker in workers)


def test_envelope_preview_budget_is_shared_across_hits(monkeypatch):
    attempts = []
    timeouts = []
    monkeypatch.setattr(cards, "MAX_ENVELOPE_PREVIEW_SECONDS", 0.06)
    monkeypatch.setattr(
        thumbnails, "render_chat_thumbnail",
        lambda raw, kind, **kwargs: (
            timeouts.append(kwargs["timeout_seconds"]) or b"\xff\xd8\xff"
        ),
    )
    hits = [{"file_id": str(i), "file_name": f"{i}.pdf",
             "file_kind": "pdf", "confidence": 0.8} for i in range(8)]
    rows = {h["file_id"]: {"content_type": "application/pdf",
                                "file_size": 10} for h in hits}

    def slow_fetch(fid):
        attempts.append(fid)
        time.sleep(0.025)
        return b"%PDF-test"

    payload = cards.build_find_in_vault_envelope(
        query="pdf", find_result={"hits": hits}, key=b"a" * 32,
        rows_by_id=rows, thumbnail_fetcher=slow_fetch,
    )
    assert len(json.loads(payload)["results"]) == len(hits)
    assert 1 <= len(attempts) <= 3
    assert timeouts and all(0 < budget < 0.06 for budget in timeouts)


def test_async_envelope_keeps_event_loop_live_and_limits_concurrent_builds(
    monkeypatch,
):
    active = 0
    peak = 0
    lock = threading.Lock()
    started = threading.Event()
    release = threading.Event()

    def slow_build(**kwargs):
        nonlocal active, peak
        with lock:
            active += 1
            peak = max(peak, active)
        started.set()
        release.wait(timeout=0.5)
        with lock:
            active -= 1
        return "{}"

    monkeypatch.setattr(cards, "build_find_in_vault_envelope", slow_build)

    async def run():
        tasks = [asyncio.create_task(
            cards.build_find_in_vault_envelope_async(query="x", find_result={},
                                                     key=None),
        ) for _ in range(cards.MAX_PENDING_ENVELOPES)]
        assert await asyncio.to_thread(started.wait, 1)
        # A synchronous build on this loop would prevent this timer firing.
        await asyncio.wait_for(asyncio.sleep(0.02), timeout=0.1)
        overload = await cards.build_find_in_vault_envelope_async(
            query="x", find_result={}, key=None,
        )
        assert "result_cards_busy" in overload
        release.set()
        assert await asyncio.gather(*tasks) == ["{}"] * cards.MAX_PENDING_ENVELOPES

    asyncio.run(run())
    assert peak <= 2


def test_async_envelope_times_out_without_releasing_running_slot(monkeypatch):
    release = threading.Event()
    started = threading.Event()
    monkeypatch.setattr(cards, "MAX_ASYNC_ENVELOPE_SECONDS", 0.03)

    def slow_build(**kwargs):
        started.set()
        release.wait(timeout=0.2)
        return "{}"

    monkeypatch.setattr(cards, "build_find_in_vault_envelope", slow_build)

    async def run():
        outcome = await cards.build_find_in_vault_envelope_async(
            query="x", find_result={}, key=None,
        )
        assert started.is_set()
        assert "result_cards_timed_out" in outcome

    try:
        asyncio.run(run())
    finally:
        release.set()
