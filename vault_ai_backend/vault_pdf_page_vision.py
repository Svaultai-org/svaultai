

from __future__ import annotations

import base64
import hashlib
import io
import json
import logging
import os
from contextvars import ContextVar
from typing import Any, Optional


logger = logging.getLogger(__name__)
_APPROVED_PDF_VISION: ContextVar[bool] = ContextVar(
    "svaultai_exact_pdf_vision_approved", default=False,
)


MAX_PDF_PAGES_PER_DOC: int = int(
    os.getenv("VAULTAI_PDF_VISION_MAX_PAGES", "3"),
)
DEFAULT_RENDER_DPI: int = int(
    os.getenv("VAULTAI_PDF_VISION_DPI", "144"),
)

                                                        
MAX_PNG_BYTES: int = int(
    os.getenv("VAULTAI_PDF_VISION_MAX_PNG_BYTES", str(6 * 1024 * 1024)),
)


_VISION_TIMEOUT_SECONDS: int = int(
    os.getenv("VAULTAI_VISION_TIMEOUT_S", "30"),
)


def render_pdf_pages_to_png(
    pdf_bytes: bytes,
    *,
    max_pages: int = MAX_PDF_PAGES_PER_DOC,
    dpi: int = DEFAULT_RENDER_DPI,
) -> tuple[list[bytes], int]:


    if not pdf_bytes:
        return [], 0
    try:
        import fitz
    except Exception:
        logger.exception("[PDF-PAGE-VISION] fitz import failed")
        return [], 0

    try:
        doc = fitz.open(stream=pdf_bytes, filetype="pdf")
    except Exception:
        logger.exception("[PDF-PAGE-VISION] fitz.open failed")
        return [], 0

    rendered: list[bytes] = []
    total_pages = 0
    try:
        total_pages = int(doc.page_count or 0)
        page_cap = min(total_pages, max(1, int(max_pages)))
        for i in range(page_cap):
            try:
                page = doc.load_page(i)
                pix = page.get_pixmap(dpi=int(dpi))
                png = pix.tobytes("png")
                if not png:
                    continue
                if len(png) > MAX_PNG_BYTES:
                                                           
                                                          
                    logger.warning(
                        "[PDF-PAGE-VISION] dropped oversize page "
                        "idx=%d size_bytes=%d limit=%d",
                        i, len(png), MAX_PNG_BYTES,
                    )
                    continue
                rendered.append(png)
            except Exception:
                logger.exception(
                    "[PDF-PAGE-VISION] render failed idx=%d", i,
                )
                continue
    finally:
        try:
            doc.close()
        except Exception:
            pass

    return rendered, total_pages


def _resolve_vision_model() -> str:
    try:
        from vault_config import ai as _ai_cfg
        return _ai_cfg().vision_model
    except Exception:
        return os.getenv("VAULTAI_VISION_MODEL") or ""


def _inspect_one_png_with_vision(
    png_bytes: bytes, question: str,
) -> Optional[str]:


    # This helper may send page bytes only inside the inspector after an
    # exact, one-use approval ticket has been spent for those page hashes.
    if not _APPROVED_PDF_VISION.get():
        return None
    if not png_bytes or not question:
        return None
    try:
        from openai import OpenAI
    except Exception:
        return None

    api_key = os.getenv("OPENAI_API_KEY") or ""
    if not api_key:
        return None

    model = _resolve_vision_model()
    if not model:
        return None

    try:
        b64 = base64.b64encode(png_bytes).decode("ascii")
        data_url = f"data:image/png;base64,{b64}"
        client = OpenAI(api_key=api_key, timeout=_VISION_TIMEOUT_SECONDS)
        from vault_ai_provider import chat_completion_compat_kwargs
        resp = client.chat.completions.create(
            model=model,
            messages=[{
                "role": "user",
                "content": [
                    {
                        "type": "text",
                        "text": (
                            "You are inspecting one page of a "
                            "PDF stored in a private user vault. "
                            "Be precise. If the page shows an "
                            "ID document, passport, driver "
                            "license, or identity card, state "
                            "the document type and the name "
                            "visible on it. Do NOT invent data. "
                            "If you can't tell, say so plainly.\n\n"
                            f"User's question: {question}"
                        ),
                    },
                    {
                        "type": "image_url",
                        "image_url": {"url": data_url},
                    },
                ],
            }],
            **chat_completion_compat_kwargs(
                model, max_tokens=600, temperature=0.0,
            ),
        )
        return (resp.choices[0].message.content or "").strip() or None
    except Exception:
        logger.exception("[PDF-PAGE-VISION] vision call failed")
        return None


def inspect_pdf_pages_with_vision(
    *,
    file_id: str,
    pdf_bytes: bytes,
    question: str,
    vault_id: str = "",
    file_name: str = "",
    approved_code: str = "",
    session_id: str = "",
    search_query: str = "",
    max_pages: int = MAX_PDF_PAGES_PER_DOC,
    dpi: int = DEFAULT_RENDER_DPI,
    vision_callable: Optional[Any] = None,
) -> dict:
    if not isinstance(question, str) or not question.strip() or \
            len(question) > 500 or "\n" in question or "\r" in question:
        return {
            "pages_inspected": 0, "total_pages": 0,
            "budget_exceeded": False, "page_results": [],
            "error": "invalid_question",
        }
    if not isinstance(search_query, str) or len(search_query) > 1000:
        return {
            "pages_inspected": 0, "total_pages": 0,
            "budget_exceeded": False, "page_results": [],
            "error": "invalid_search_query",
        }
    provider_vision = vision_callable is None
    if provider_vision:
        from vault_ai_analysis_consent import (
            file_cloud_analysis_allowed,
            trusted_cloud_analysis_consented,
            trusted_cloud_session_id,
        )
        if (
            (not approved_code and
             not trusted_cloud_analysis_consented("pdf", "file"))
            or not file_cloud_analysis_allowed(vault_id, file_id)
        ):
            return {
                "pages_inspected": 0,
                "total_pages": 0,
                "budget_exceeded": False,
                "page_results": [],
                "error": "cloud_analysis_consent_required",
            }
        if os.getenv("VAULTAI_MEDIA_EXACT_APPROVAL_ENABLED") != "1":
            return {
                "pages_inspected": 0, "total_pages": 0,
                "budget_exceeded": False, "page_results": [],
                "error": "exact_media_approval_unavailable",
            }
        exact_session = session_id or trusted_cloud_session_id()
        if not exact_session:
            return {
                "pages_inspected": 0, "total_pages": 0,
                "budget_exceeded": False, "page_results": [],
                "error": "exact_media_approval_unavailable",
            }
    if vision_callable is None:
        vision_callable = _inspect_one_png_with_vision

    rendered, total_pages = render_pdf_pages_to_png(
        pdf_bytes, max_pages=max_pages, dpi=dpi,
    )
    if provider_vision and rendered:
        from vault_file_excerpt_approval import (
            consume_approval, issue_approval,
        )
        page_hashes = [hashlib.sha256(png).hexdigest() for png in rendered]
        packet = {
            "kind": "pdf",
            "file_name": file_name,
            "question": question,
            "pdf_sha256": hashlib.sha256(pdf_bytes).hexdigest(),
            "page_sha256": page_hashes,
            "page_count": len(rendered),
            "total_pages": total_pages,
            "render_limit": max_pages,
            "render_dpi": dpi,
            **({"search_query": search_query} if search_query else {}),
        }
        if not approved_code:
            code = issue_approval(
                vault_id=vault_id, session_id=exact_session,
                file_id=file_id, packet=packet,
            )
            if not code:
                return {
                    "pages_inspected": 0, "total_pages": total_pages,
                    "budget_exceeded": total_pages > len(rendered),
                    "page_results": [],
                    "error": "exact_media_approval_unavailable",
                }
            thumbnails: list[str] = []
            for png in rendered:
                try:
                    from PIL import Image
                    with Image.open(io.BytesIO(png)) as page:
                        page.thumbnail((320, 400))
                        output = io.BytesIO()
                        page.convert("RGB").save(
                            output, format="JPEG", quality=65,
                        )
                        thumbnails.append(
                            base64.b64encode(output.getvalue()).decode("ascii")
                        )
                except Exception:
                    thumbnails.append("")
            return {
                "pages_inspected": 0,
                "total_pages": total_pages,
                "budget_exceeded": total_pages > len(rendered),
                "page_results": [],
                "error": "cloud_media_approval_required",
                "approval": {
                    "type": "cloud_media_approval",
                    "kind": "pdf",
                    "file_id": file_id,
                    "file_name": file_name,
                    "question": question,
                    "mime_type": "application/pdf",
                    "size_bytes": sum(len(png) for png in rendered),
                    "media_sha256": packet["pdf_sha256"],
                    "page_sha256": page_hashes,
                    "page_count": len(rendered),
                    "total_pages": total_pages,
                    "render_limit": max_pages,
                    "approval_code": code,
                    **({"search_query": search_query} if search_query else {}),
                    "page_thumbnails_jpeg_base64": thumbnails,
                    "message": (
                        "Review these PDF pages. Approving sends the "
                        "rendered page images and this question to OpenAI once."
                    ),
                },
            }
        if not consume_approval(
            vault_id=vault_id, session_id=exact_session,
            file_id=file_id, code=approved_code, packet=packet,
        ):
            return {
                "pages_inspected": 0, "total_pages": total_pages,
                "budget_exceeded": total_pages > len(rendered),
                "page_results": [],
                "error": "exact_media_approval_expired_or_changed",
            }
    pages_inspected = 0
    page_results: list[dict] = []
    approval_context = _APPROVED_PDF_VISION.set(bool(provider_vision))
    try:
        for idx, png in enumerate(rendered):
            try:
                analysis = vision_callable(png, question)
            except Exception:
                logger.exception(
                    "[PDF-PAGE-VISION] vision_callable raised "
                    "file_id=%s idx=%d",
                    (file_id or "")[:8], idx,
                )
                analysis = None
            pages_inspected += 1
            if not analysis:
                continue
            page_results.append({
                "page_index": idx,
                "analysis":   analysis,
            })
    finally:
        _APPROVED_PDF_VISION.reset(approval_context)

    budget_exceeded = total_pages > max(1, int(max_pages))

                                                        
    logger.info(
        "[PDF-PAGE-VISION] file_id=%s pages_inspected=%d "
        "total_pages=%d budget_exceeded=%s pages_with_text=%d",
        (file_id or "")[:8],
        pages_inspected,
        total_pages,
        budget_exceeded,
        len(page_results),
    )

    return {
        "pages_inspected": pages_inspected,
        "total_pages":     total_pages,
        "budget_exceeded": budget_exceeded,
        "page_results":    page_results,
    }


__all__ = [
    "MAX_PDF_PAGES_PER_DOC",
    "DEFAULT_RENDER_DPI",
    "MAX_PNG_BYTES",
    "render_pdf_pages_to_png",
    "inspect_pdf_pages_with_vision",
]
