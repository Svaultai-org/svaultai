import io

import openpyxl
import pymupdf

from vault_document_text_sandbox import (
    MAX_EXTRACTED_CHARS, MAX_SOURCE_BYTES, extract_text_bounded,
)


def test_normal_pdf_and_xlsx_still_extract():
    pdf = pymupdf.open()
    page = pdf.new_page()
    page.insert_text((72, 72), "Synthetic contract")
    pdf_bytes = pdf.tobytes()
    pdf.close()
    assert "Synthetic contract" in (extract_text_bounded("contract.pdf", pdf_bytes) or "")

    workbook = openpyxl.Workbook()
    workbook.active.append(["item", "value"])
    workbook.active.append(["test", "ok"])
    output = io.BytesIO()
    workbook.save(output)
    assert "test | ok" in (extract_text_bounded("sheet.xlsx", output.getvalue()) or "")


def test_large_source_and_large_plain_text_skip_derivatives():
    assert extract_text_bounded("huge.pdf", b"x" * (MAX_SOURCE_BYTES + 1)) is None
    assert extract_text_bounded("huge.txt", b"x" * (MAX_EXTRACTED_CHARS + 1)) is None


def test_malformed_compressed_document_fails_without_crashing_upload():
    assert extract_text_bounded("bad.pdf", b"not a pdf") is None
