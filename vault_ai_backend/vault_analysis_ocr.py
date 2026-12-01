

from __future__ import annotations

import logging
import os
import signal
import subprocess
import sys
import tempfile
from typing import Optional, Tuple


logger = logging.getLogger(__name__)


_OCR_EXTENSIONS: frozenset[str] = frozenset({
    "jpg", "jpeg", "png", "webp", "tiff", "tif", "bmp",
})

_OCR_MIME_PREFIXES: tuple[str, ...] = (
    "image/jpeg",
    "image/png",
    "image/webp",
    "image/tiff",
    "image/bmp",
)


MAX_OCR_CHARS = 200_000
MAX_OCR_SOURCE_BYTES = 16 * 1024 * 1024
# vault_core.encrypt_bytes adds a 12-byte nonce and 16-byte GCM tag before
# base64 encoding. Reject larger inline blobs before decrypting another copy.
MAX_OCR_ENCRYPTED_B64_CHARS = 4 * ((MAX_OCR_SOURCE_BYTES + 28 + 2) // 3)
MAX_OCR_PIXELS = 20_000_000
MAX_OCR_DIMENSION = 20_000
OCR_WORKER_MEMORY_BYTES = 512 * 1024 * 1024
OCR_WORKER_CPU_SECONDS = 25
OCR_WORKER_WALL_SECONDS = 35


_OCR_TIMEOUT_SECONDS = 30


def _detect_ocr_backend() -> Tuple[bool, str]:


    try:
        import pytesseract              
    except Exception:
        return (False, "pytesseract-missing")
    try:
        from PIL import Image              
    except Exception:
        return (False, "pillow-missing")
                                                               
                                                         
    return (True, "pytesseract")


_IS_BOUNDED_WORKER = (
    __name__ == "__main__"
    and len(sys.argv) == 2
    and sys.argv[1] == "--bounded-worker"
)
if _IS_BOUNDED_WORKER:
    # The worker must establish its limits before importing Pillow/Tesseract.
    OCR_AVAILABLE, OCR_BACKEND = False, "bounded-worker"
else:
    OCR_AVAILABLE, OCR_BACKEND = _detect_ocr_backend()


_OCR_ENGINE = None                            


def set_ocr_engine(fn) -> None:


    global _OCR_ENGINE
    _OCR_ENGINE = fn


def reset_ocr_engine() -> None:


    global _OCR_ENGINE
    _OCR_ENGINE = _default_ocr_engine if OCR_AVAILABLE else None


def _default_ocr_engine(image_bytes: bytes, mime: Optional[str]) -> str:

    # The file is untrusted even after decryption. Never let Pillow or
    # Tesseract parse it in the API process. The child receives bytes over
    # stdin, sets CPU/address-space limits before decoding, and has a bounded
    # lifetime. Neither the image nor extracted text appears in argv or logs.
    if len(image_bytes) > MAX_OCR_SOURCE_BYTES:
        raise OCRError("image exceeds OCR source limit")
    process = None
    with tempfile.TemporaryDirectory(prefix="svaultai-ocr-") as temporary_dir:
        environment = os.environ.copy()
        environment["TMPDIR"] = temporary_dir
        try:
            process = subprocess.Popen(
                [sys.executable, "-m", "vault_analysis_ocr", "--bounded-worker"],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                env=environment,
                start_new_session=True,
            )
            output, _ = process.communicate(
                input=image_bytes, timeout=OCR_WORKER_WALL_SECONDS,
            )
        except subprocess.TimeoutExpired as exc:
            raise OCRError("OCR timed out") from exc
        except (OSError, ValueError) as exc:
            raise OCRError("OCR worker unavailable") from exc
        finally:
            if process is not None:
                if process.poll() is None or process.returncode != 0:
                    # Even if Python died from its CPU limit, Tesseract may
                    # still be alive in its process group.
                    try:
                        if os.name == "posix":
                            os.killpg(process.pid, signal.SIGKILL)
                        else:
                            process.kill()
                    except ProcessLookupError:
                        pass
                if process.poll() is None:
                    process.kill()
                try:
                    process.wait(timeout=1)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=1)
                for stream in (process.stdin, process.stdout):
                    if stream is not None:
                        stream.close()
    if process.returncode != 0:
        if process.returncode == 2:
            raise OCRError("image exceeds OCR limits")
        raise OCRError("OCR could not process image")
    if len(output) > (MAX_OCR_CHARS + 1) * 4:
        raise OCRError("OCR output exceeds limit")
    return output.decode("utf-8", errors="replace")


def _set_worker_limits() -> bool:
    try:
        import resource

        for kind, bound in (
            (resource.RLIMIT_CPU, OCR_WORKER_CPU_SECONDS),
            (resource.RLIMIT_AS, OCR_WORKER_MEMORY_BYTES),
        ):
            soft, hard = resource.getrlimit(kind)
            cap = min(
                bound,
                soft if soft != resource.RLIM_INFINITY else bound,
                hard if hard != resource.RLIM_INFINITY else bound,
            )
            resource.setrlimit(kind, (cap, cap))
        return True
    except (ImportError, OSError, ValueError):
        # Fail closed if this platform cannot enforce the worker limits.
        return False


def _bounded_worker_main() -> int:
    if not _set_worker_limits():
        return 3
    try:
        import io
        import warnings

        import pytesseract
        from PIL import Image

        image_bytes = sys.stdin.buffer.read(MAX_OCR_SOURCE_BYTES + 1)
        if not image_bytes or len(image_bytes) > MAX_OCR_SOURCE_BYTES:
            return 2
        Image.MAX_IMAGE_PIXELS = MAX_OCR_PIXELS
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            try:
                with Image.open(io.BytesIO(image_bytes)) as image:
                    if (
                        image.width > MAX_OCR_DIMENSION
                        or image.height > MAX_OCR_DIMENSION
                        or image.width * image.height > MAX_OCR_PIXELS
                    ):
                        return 2
                    image.load()
                    if image.mode not in ("L", "RGB", "RGBA"):
                        image = image.convert("RGB")
                    text = pytesseract.image_to_string(
                        image, timeout=_OCR_TIMEOUT_SECONDS,
                    )
            except (Image.DecompressionBombWarning, Image.DecompressionBombError):
                return 2
        # Keep IPC bounded, including the extra character used to report
        # truncation to extract_ocr_text.
        sys.stdout.buffer.write(text[:MAX_OCR_CHARS + 1].encode("utf-8"))
        return 0
    except BaseException:
        # Exceptions can include attacker-controlled filenames or OCR text.
        return 3


if OCR_AVAILABLE:
    _OCR_ENGINE = _default_ocr_engine


class OCRError(Exception):
    pass


def file_extension(file_name: Optional[str]) -> Optional[str]:
    if not file_name:
        return None
    name = file_name.strip().lower()
    dot = name.rfind(".")
    if dot <= 0 or dot >= len(name) - 1:
        return None
    return name[dot + 1:]


def supports_ocr(
    *, file_name: Optional[str], content_type: Optional[str] = None,
) -> bool:


    ext = file_extension(file_name)
    if ext == "svg":
                                                                      
        return False
    try:
        from vault_image_formats import (
            canonicalize_image_mime,
            is_image_row,
        )
        canonical_mime = canonicalize_image_mime(content_type)
                                                                    
                                                               
        if is_image_row(
            mime=canonical_mime or content_type,
            file_name=file_name,
        ):
                                                                
                                     
            if canonical_mime == "image/svg+xml":
                return False
            return True
    except Exception:
                                                                  
                                                             
        pass
    if ext and ext in _OCR_EXTENSIONS:
        return True
    mime = (content_type or "").strip().lower()
    if any(mime == prefix for prefix in _OCR_MIME_PREFIXES):
        return True
    return False


def _truncate(text: str, *, cap: int = MAX_OCR_CHARS) -> Tuple[str, bool]:
    if len(text) <= cap:
        return text, False
    return text[:cap], True


def extract_ocr_text(
    *,
    file_name: str,
    file_bytes: bytes,
    content_type: Optional[str] = None,
    max_chars: int = MAX_OCR_CHARS,
) -> Tuple[str, bool]:


    if not supports_ocr(
        file_name=file_name, content_type=content_type,
    ):
        raise OCRError(
            f"OCR not supported for {file_name!r}"
        )
    if not file_bytes:
        raise OCRError("no image bytes to OCR")
    if len(file_bytes) > MAX_OCR_SOURCE_BYTES:
        raise OCRError("image exceeds OCR source limit")
    engine = _OCR_ENGINE
    if engine is None:
        raise OCRError(
            "OCR engine unavailable: install pytesseract + tesseract "
            "or inject a test engine via set_ocr_engine"
        )
    mime = (content_type or "").strip().lower() or None
    try:
        text = engine(file_bytes, mime)
    except OCRError:
        raise
    except Exception as exc:
                                                               
                                       
        raise OCRError(f"OCR engine error: {exc}") from exc
    if text is None:
        return "", False
                                                               
                                                        
    normalised = _normalise_ocr_text(str(text))
    truncated = False
    if max_chars and len(normalised) > max_chars:
        normalised = normalised[:max_chars]
        truncated = True
    return normalised, truncated


def _normalise_ocr_text(raw: str) -> str:


    out_lines: list[str] = []
    for line in raw.replace("\f", "\n").splitlines():
        clean = "".join(
            ch for ch in line
            if (ord(ch) >= 0x20 or ch in ("\t",))
        ).rstrip()
        out_lines.append(clean)
                                                          
    collapsed: list[str] = []
    last_blank = False
    for line in out_lines:
        if not line.strip():
            if last_blank:
                continue
            collapsed.append("")
            last_blank = True
        else:
            collapsed.append(line)
            last_blank = False
    return "\n".join(collapsed).strip()


if __name__ == "__main__":
    if _IS_BOUNDED_WORKER:
        raise SystemExit(_bounded_worker_main())
    raise SystemExit(3)
