"""Exercise the OCR subprocess boundary without needing a local Tesseract install."""

from __future__ import annotations

import os
import pathlib
import struct
import tempfile
import unittest
import zlib
from unittest.mock import patch

import vault_analysis_ocr as ocr


def _png(width: int, height: int) -> bytes:
    """A valid, highly compressible grayscale PNG."""
    def chunk(kind: bytes, payload: bytes) -> bytes:
        return (
            struct.pack(">I", len(payload)) + kind + payload
            + struct.pack(">I", zlib.crc32(kind + payload))
        )

    compressor = zlib.compressobj(level=9)
    row = b"\x00" + b"\xff" * width
    compressed = bytearray()
    for _ in range(height):
        compressed.extend(compressor.compress(row))
    compressed.extend(compressor.flush())
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 0, 0, 0, 0))
        + chunk(b"IDAT", bytes(compressed))
        + chunk(b"IEND", b"")
    )


class OcrSandboxTests(unittest.TestCase):
    def setUp(self) -> None:
        self._original_engine = ocr._OCR_ENGINE
        self._modules = tempfile.TemporaryDirectory(prefix="svaultai-ocr-test-")
        root = pathlib.Path(self._modules.name)
        package = root / "PIL"
        package.mkdir()
        (package / "__init__.py").write_text("", encoding="utf-8")
        (package / "Image.py").write_text(
            """\
import struct

MAX_IMAGE_PIXELS = None
class DecompressionBombWarning(Warning):
    pass
class DecompressionBombError(Exception):
    pass

class FakeImage:
    mode = "RGB"
    def __init__(self, payload):
        self.width, self.height = struct.unpack(">II", payload[16:24])
        self.loaded = False
    def __enter__(self):
        return self
    def __exit__(self, *args):
        return False
    def load(self):
        if self.width * self.height > 20000000:
            raise AssertionError("oversized image was decoded")
        self.loaded = True

def open(stream):
    payload = stream.read()
    if not payload.startswith(b"\\x89PNG\\r\\n\\x1a\\n"):
        raise ValueError("invalid image")
    return FakeImage(payload)
""",
            encoding="utf-8",
        )
        (root / "pytesseract.py").write_text(
            """\
import time
def image_to_string(image, timeout):
    assert image.loaded
    if image.width == 2:
        time.sleep(2)
    return "Synthetic receipt total 42"
""",
            encoding="utf-8",
        )
        # macOS blocks lowering RLIMIT_AS in this sandbox. Override that one
        # resource call only inside these fake-module child processes; the
        # Linux QA run must exercise the real limit separately.
        (root / "sitecustomize.py").write_text(
            """\
import resource
import sys
if sys.platform == "darwin":
    _original = resource.setrlimit
    def _test_setrlimit(kind, limits):
        if kind == resource.RLIMIT_AS:
            return None
        return _original(kind, limits)
    resource.setrlimit = _test_setrlimit
""",
            encoding="utf-8",
        )
        self._environment = patch.dict(
            os.environ,
            {"PYTHONPATH": self._modules.name + os.pathsep + os.environ.get("PYTHONPATH", "")},
        )
        self._environment.start()
        ocr.set_ocr_engine(ocr._default_ocr_engine)

    def tearDown(self) -> None:
        ocr._OCR_ENGINE = self._original_engine
        self._environment.stop()
        self._modules.cleanup()

    def test_small_image_still_returns_ocr_text(self) -> None:
        text, truncated = ocr.extract_ocr_text(
            file_name="receipt.png", file_bytes=_png(1, 1),
            content_type="image/png",
        )
        self.assertEqual(text, "Synthetic receipt total 42")
        self.assertFalse(truncated)

    def test_small_compressed_oversized_image_is_rejected_before_decode(self) -> None:
        bomb = _png(5_000, 5_000)
        self.assertLess(len(bomb), 100_000)
        with self.assertRaisesRegex(ocr.OCRError, "image exceeds OCR limits"):
            ocr.extract_ocr_text(
                file_name="bomb.png", file_bytes=bomb,
                content_type="image/png",
            )

    def test_source_byte_cap_runs_before_engine(self) -> None:
        with self.assertRaisesRegex(ocr.OCRError, "source limit"):
            ocr.extract_ocr_text(
                file_name="huge.png",
                file_bytes=b"x" * (ocr.MAX_OCR_SOURCE_BYTES + 1),
            )

    def test_worker_timeout_is_reported_without_child_error_text(self) -> None:
        with patch.object(ocr, "OCR_WORKER_WALL_SECONDS", 0.2):
            with self.assertRaisesRegex(ocr.OCRError, "OCR timed out"):
                ocr.extract_ocr_text(
                    file_name="slow.png", file_bytes=_png(2, 1),
                    content_type="image/png",
                )


if __name__ == "__main__":
    unittest.main()
