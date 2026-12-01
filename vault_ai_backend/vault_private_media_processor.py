"""Bounded normalization of approved image/PDF bytes in a worker process."""

from __future__ import annotations

import io
import math
import multiprocessing
import os
import sys
import warnings


MAX_MEDIA_BYTES = 6 * 1024 * 1024
MAX_PAGES = 2
MAX_PIXELS = 16_000_000
MAX_EDGE = 1800
MAX_OUTPUT_BYTES = 2 * 1024 * 1024
WORKER_MEMORY_BYTES = 512 * 1024 * 1024
WORKER_TIMEOUT_SECONDS = 10


def _jpeg(image) -> bytes | None:
    from PIL import ImageOps

    image = ImageOps.exif_transpose(image)
    image.thumbnail((MAX_EDGE, MAX_EDGE))
    output = io.BytesIO()
    image.convert("RGB").save(output, format="JPEG", quality=82)
    encoded = output.getvalue()
    return encoded if 0 < len(encoded) <= MAX_OUTPUT_BYTES else None


def _normalize_image(raw: bytes, mime_type: str) -> list[bytes] | None:
    from PIL import Image

    expected = {
        "image/jpeg": "JPEG", "image/png": "PNG", "image/webp": "WEBP",
    }.get(mime_type)
    if expected is None:
        return None
    with warnings.catch_warnings():
        warnings.simplefilter("error", Image.DecompressionBombWarning)
        with Image.open(io.BytesIO(raw)) as image:
            if image.format != expected or getattr(image, "n_frames", 1) != 1:
                return None
            if image.width < 1 or image.height < 1 or \
                    image.width * image.height > MAX_PIXELS:
                return None
            image.load()
            encoded = _jpeg(image)
    return [encoded] if encoded else None


def _normalize_pdf(raw: bytes) -> list[bytes] | None:
    if not raw.startswith(b"%PDF-"):
        return None
    import fitz
    from PIL import Image

    document = fitz.open(stream=raw, filetype="pdf")
    try:
        if document.is_encrypted or not 1 <= document.page_count <= 100:
            return None
        pages: list[bytes] = []
        for index in range(min(document.page_count, MAX_PAGES)):
            page = document.load_page(index)
            width, height = float(page.rect.width), float(page.rect.height)
            if not (math.isfinite(width) and math.isfinite(height)) or \
                    width <= 0 or height <= 0:
                return None
            scale = min(
                1.4, MAX_EDGE / width, MAX_EDGE / height,
                math.sqrt(MAX_PIXELS / (width * height)),
            )
            if scale <= 0:
                return None
            pix = page.get_pixmap(
                matrix=fitz.Matrix(scale, scale), colorspace=fitz.csRGB,
                alpha=False,
            )
            if pix.width * pix.height > MAX_PIXELS:
                return None
            image = Image.frombytes("RGB", (pix.width, pix.height), pix.samples)
            encoded = _jpeg(image)
            if encoded is None:
                return None
            pages.append(encoded)
        return pages or None
    finally:
        document.close()


def _worker(connection, raw: bytes, media_kind: str, mime_type: str) -> None:
    # Media decoders parse untrusted bytes. Do not expose application secrets
    # from the parent's environment to their worker process.
    os.environ.clear()
    try:
        import resource

        resource.setrlimit(resource.RLIMIT_CPU, (5, 5))
        if sys.platform.startswith("linux"):
            soft, hard = resource.getrlimit(resource.RLIMIT_AS)
            cap = min(
                WORKER_MEMORY_BYTES,
                soft if soft != resource.RLIM_INFINITY else WORKER_MEMORY_BYTES,
                hard if hard != resource.RLIM_INFINITY else WORKER_MEMORY_BYTES,
            )
            resource.setrlimit(resource.RLIMIT_AS, (cap, cap))
    except (ImportError, OSError, ValueError):
        if sys.platform.startswith("linux"):
            connection.send(None)
            connection.close()
            return
    try:
        result = (
            _normalize_image(raw, mime_type) if media_kind == "image"
            else _normalize_pdf(raw) if media_kind == "pdf" and
            mime_type == "application/pdf" else None
        )
        connection.send(result)
    except BaseException:
        connection.send(None)
    finally:
        connection.close()


def normalize_approved_media(raw: bytes, media_kind: str,
                             mime_type: str) -> list[bytes] | None:
    """Return at most two bounded JPEGs; never write plaintext to disk."""
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_MEDIA_BYTES:
        return None
    if media_kind not in ("image", "pdf"):
        return None
    context = multiprocessing.get_context("spawn")
    parent, child = context.Pipe(duplex=False)
    process = context.Process(target=_worker, args=(child, raw, media_kind, mime_type))
    process.daemon = True
    started = False
    try:
        process.start()
        started = True
        child.close()
        if not parent.poll(WORKER_TIMEOUT_SECONDS):
            return None
        result = parent.recv()
        if not isinstance(result, list) or not 1 <= len(result) <= MAX_PAGES:
            return None
        if any(not isinstance(page, bytes) or
               not 0 < len(page) <= MAX_OUTPUT_BYTES for page in result):
            return None
        return result
    except (AssertionError, EOFError, OSError, RuntimeError):
        return None
    finally:
        if started:
            if process.is_alive():
                process.terminate()
            process.join(timeout=1)
            if process.is_alive():
                process.kill()
                process.join(timeout=1)
        parent.close()
        child.close()


__all__ = ["MAX_MEDIA_BYTES", "normalize_approved_media"]
