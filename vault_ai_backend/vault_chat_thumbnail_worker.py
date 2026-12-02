"""Render untrusted vault search thumbnails outside the API process."""

from __future__ import annotations

import io
import math
import multiprocessing
import os
import sys
import warnings


MAX_SOURCE_BYTES = 16 * 1024 * 1024
MAX_PIXELS = 16_000_000
MAX_EDGE = 512
MAX_OUTPUT_BYTES = 48 * 1024
WORKER_MEMORY_BYTES = 512 * 1024 * 1024
WORKER_TIMEOUT_SECONDS = 3


def _encode_jpeg(image, quality: int, max_side: int) -> bytes | None:
    from PIL import Image, ImageOps

    image = ImageOps.exif_transpose(image)
    image.thumbnail((max_side, max_side), Image.Resampling.LANCZOS)
    output = io.BytesIO()
    image.convert("RGB").save(
        output, format="JPEG", quality=quality, optimize=True,
    )
    encoded = output.getvalue()
    return encoded if 0 < len(encoded) <= MAX_OUTPUT_BYTES else None


def _render_image(raw: bytes, quality: int, max_side: int) -> bytes | None:
    from PIL import Image
    from vault_image_formats import register_optional_decoders

    register_optional_decoders()
    with warnings.catch_warnings():
        warnings.simplefilter("error", Image.DecompressionBombWarning)
        with Image.open(io.BytesIO(raw)) as image:
            if getattr(image, "n_frames", 1) != 1:
                return None
            if image.width < 1 or image.height < 1 or \
                    image.width * image.height > MAX_PIXELS:
                return None
            image.load()
            return _encode_jpeg(image, quality, max_side)


def _render_pdf(raw: bytes, quality: int, max_side: int) -> bytes | None:
    if not raw.startswith(b"%PDF-"):
        return None
    import fitz
    from PIL import Image

    document = fitz.open(stream=raw, filetype="pdf")
    try:
        if document.is_encrypted or document.page_count < 1:
            return None
        page = document.load_page(0)
        width, height = float(page.rect.width), float(page.rect.height)
        if not (math.isfinite(width) and math.isfinite(height)) or \
                width <= 0 or height <= 0:
            return None
        # Raster size is bounded *before* MuPDF allocates the pixmap.
        scale = min(2.0, max_side / width, max_side / height)
        if scale <= 0:
            return None
        pix = page.get_pixmap(
            matrix=fitz.Matrix(scale, scale), colorspace=fitz.csRGB,
            alpha=False,
        )
        if pix.width * pix.height > MAX_PIXELS:
            return None
        image = Image.frombytes("RGB", (pix.width, pix.height), pix.samples)
        return _encode_jpeg(image, quality, max_side)
    finally:
        document.close()


def _worker(connection, raw: bytes, kind: str,
            quality: int, max_side: int) -> None:
    # Decoder code receives only file bytes and rendering parameters.
    os.environ.clear()
    try:
        import resource

        resource.setrlimit(resource.RLIMIT_CPU, (2, 2))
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
            _render_image(raw, quality, max_side) if kind == "image"
            else _render_pdf(raw, quality, max_side)
        )
        connection.send(result)
    except BaseException:
        connection.send(None)
    finally:
        connection.close()


def render_chat_thumbnail(raw: bytes, kind: str, quality: int = 70,
                          max_side: int = 256) -> bytes | None:
    if not isinstance(raw, bytes) or not 0 < len(raw) <= MAX_SOURCE_BYTES:
        return None
    if kind not in ("image", "pdf") or not 1 <= quality <= 95 or \
            not 1 <= max_side <= MAX_EDGE:
        return None
    context = multiprocessing.get_context("spawn")
    parent, child = context.Pipe(duplex=False)
    process = context.Process(
        target=_worker, args=(child, raw, kind, quality, max_side),
    )
    process.daemon = True
    started = False
    try:
        process.start()
        started = True
        child.close()
        if not parent.poll(WORKER_TIMEOUT_SECONDS):
            return None
        result = parent.recv()
        return result if isinstance(result, bytes) and \
            0 < len(result) <= MAX_OUTPUT_BYTES else None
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


__all__ = ["MAX_SOURCE_BYTES", "render_chat_thumbnail"]
