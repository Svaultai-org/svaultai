"""Resource-bounded extraction of untrusted compressed documents."""

from __future__ import annotations

import io
import json
import multiprocessing
import sys


MAX_SOURCE_BYTES = 16 * 1024 * 1024
MAX_EXTRACTED_CHARS = 4 * 1024 * 1024
EXTRACTION_TIMEOUT_SECONDS = 10
WORKER_MEMORY_BYTES = 512 * 1024 * 1024
MAX_ARCHIVE_REPORT_BYTES = 8 * 1024 * 1024

def _parse_document(file_name: str, file_bytes: bytes) -> str | None:
    lower = file_name.lower()
    if lower.endswith(".pdf"):
        from secure_document_extractor import extract_pdf_text_with_layout

        structured = extract_pdf_text_with_layout(file_bytes)
        if structured:
            return structured
        try:
            import PyPDF2
        except ImportError:
            return None
        reader = PyPDF2.PdfReader(io.BytesIO(file_bytes))
        pages = []
        length = 0
        for page_number, page in enumerate(reader.pages, 1):
            page_text = (page.extract_text() or "").strip()
            if page_text:
                block = (
                    f"[[SVAULTAI_PAGE:{page_number}]]\n"
                    f"[[SVAULTAI_RECORD:p{page_number}-r1]]\n"
                    f"{page_text}"
                )
                length += len(block) + 1
                if length > MAX_EXTRACTED_CHARS:
                    return None
                pages.append(block)
        return "\n".join(pages).strip()
    if lower.endswith(".docx"):
        import docx

        document = docx.Document(io.BytesIO(file_bytes))
        paragraphs = []
        length = 0
        for paragraph in document.paragraphs:
            if paragraph.text:
                length += len(paragraph.text) + 1
                if length > MAX_EXTRACTED_CHARS:
                    return None
                paragraphs.append(paragraph.text)
        return "\n".join(paragraphs).strip()
    if lower.endswith(".xlsx"):
        import openpyxl

        workbook = openpyxl.load_workbook(
            io.BytesIO(file_bytes), data_only=True, read_only=True,
        )
        rows = []
        length = 0
        try:
            for sheet in workbook.worksheets:
                rows.append(f"[Sheet: {sheet.title}]")
                length += len(rows[-1]) + 1
                for row in sheet.iter_rows(values_only=True):
                    values = [str(cell).strip() for cell in row
                              if cell is not None and str(cell).strip()]
                    if values:
                        text = " | ".join(values)
                        length += len(text) + 1
                        if length > MAX_EXTRACTED_CHARS:
                            return None
                        rows.append(text)
        finally:
            workbook.close()
        return "\n".join(rows).strip()
    return None


def _worker(
    connection, mode: str, file_name: str, file_bytes: bytes,
    content_type: str | None,
) -> None:
    try:
        import resource

        resource.setrlimit(resource.RLIMIT_CPU, (5, 5))
    except (ImportError, OSError, ValueError):
        pass
    if sys.platform.startswith("linux"):
        # On Linux the memory limit is mandatory. If the worker cannot set it,
        # skip analysis rather than parse a compressed document unbounded.
        try:
            import resource

            soft, hard = resource.getrlimit(resource.RLIMIT_AS)
            cap = min(
                WORKER_MEMORY_BYTES,
                soft if soft != resource.RLIM_INFINITY else WORKER_MEMORY_BYTES,
                hard if hard != resource.RLIM_INFINITY else WORKER_MEMORY_BYTES,
            )
            resource.setrlimit(resource.RLIMIT_AS, (cap, cap))
        except (ImportError, OSError, ValueError):
            connection.send(None)
            connection.close()
            return
    try:
        if mode == "archive":
            from vault_archive_indexing import index_archive

            result = index_archive(
                file_bytes, file_name=file_name, content_type=content_type,
            )
            if len(json.dumps(result).encode("utf-8")) > MAX_ARCHIVE_REPORT_BYTES:
                result = None
        else:
            result = _parse_document(file_name, file_bytes)
            if result is not None and (
                len(result) > MAX_EXTRACTED_CHARS
                or len(result.encode("utf-8")) > MAX_EXTRACTED_CHARS
            ):
                result = None
        connection.send(result)
    except BaseException:
        connection.send(None)
    finally:
        connection.close()


def _run_untrusted(
    mode: str, file_name: str, file_bytes: bytes,
    content_type: str | None = None,
) -> object:
    context = multiprocessing.get_context("spawn")
    parent, child = context.Pipe(duplex=False)
    process = context.Process(
        target=_worker,
        args=(child, mode, file_name, file_bytes, content_type),
    )
    process.daemon = True
    started = False
    try:
        process.start()
        started = True
        child.close()
        if not parent.poll(EXTRACTION_TIMEOUT_SECONDS):
            return None
        return parent.recv()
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


def extract_text_bounded(file_name: str, file_bytes: bytes) -> str | None:
    """Return reviewable text, or skip analysis without affecting upload."""
    if len(file_bytes) > MAX_SOURCE_BYTES:
        return None
    lower = file_name.lower()
    if lower.endswith((".txt", ".csv", ".json")):
        if len(file_bytes) > MAX_EXTRACTED_CHARS:
            return None
        decoded = file_bytes.decode("utf-8", errors="ignore")
        if lower.endswith(".json"):
            try:
                formatted = json.dumps(json.loads(decoded), indent=2)
                return formatted if len(formatted.encode("utf-8")) <= MAX_EXTRACTED_CHARS else None
            except Exception:
                return decoded.strip()
        return decoded.strip()
    if not lower.endswith((".pdf", ".docx", ".xlsx")):
        return None
    text = _run_untrusted("document", file_name, file_bytes)
    return text if isinstance(text, str) and len(text.encode("utf-8")) <= MAX_EXTRACTED_CHARS else None


def index_archive_bounded(
    file_name: str, file_bytes: bytes, content_type: str | None = None,
) -> dict | None:
    """Run archive indexing outside the request process under the same caps."""
    if len(file_bytes) > MAX_SOURCE_BYTES:
        return None
    report = _run_untrusted("archive", file_name, file_bytes, content_type)
    return report if isinstance(report, dict) else None
