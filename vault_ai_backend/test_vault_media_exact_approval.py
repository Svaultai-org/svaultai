"""A changed normalized image or PDF page can never reuse an approval."""

from __future__ import annotations

import json
from unittest import mock

from test_vault_file_excerpt_approval import _Connection
from vault_ai_analysis_consent import trusted_cloud_analysis_turn
from vault_inspection_tools import read_image_with_vision
from vault_pdf_page_vision import (
    _inspect_one_png_with_vision, inspect_pdf_pages_with_vision,
)
from vault_complete_search import find_in_vault


def test_image_preview_changed_bytes_and_replay_fail_closed():
    records = {}
    normalized = [b"normalized-original-image"]
    fake_response = mock.MagicMock()
    fake_response.choices[0].message.content = "A synthetic image answer"
    fake_client = mock.MagicMock()
    fake_client.chat.completions.create.return_value = fake_response
    row = {
        "file_name": "private.png", "saved_name": "private.png",
        "content_type": "image/png", "asset_type": "image",
    }
    with mock.patch.dict("os.environ", {
        "VAULTAI_MEDIA_EXACT_APPROVAL_ENABLED": "1",
        "OPENAI_API_KEY": "synthetic-key",
    }), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), mock.patch(
        "vault_core.get_db", side_effect=lambda: _Connection(records),
    ), mock.patch(
        "vault_inspection_tools._fetch_file_row", return_value=row,
    ), mock.patch(
        "vault_inspection_tools._decrypt_file_bytes", return_value=b"source",
    ), mock.patch(
        "vault_image_formats.normalize_for_vision",
        side_effect=lambda *_args, **_kwargs: (normalized[0], "image/png"),
    ), mock.patch(
        "vault_inspection_tools._resolve_vision_model",
        return_value="synthetic-model",
    ), mock.patch(
        "openai.OpenAI", return_value=fake_client,
    ), trusted_cloud_analysis_turn(
        "Send this image to OpenAI to inspect.", session_id="session-1",
    ):
        preview = json.loads(read_image_with_vision(
            vault_id="vault-1", key=b"x" * 32,
            file_id="file-1", question="Is this my card?",
            search_query="find my card",
        ))
        assert preview["type"] == "cloud_media_approval"
        assert preview["kind"] == "image"
        assert preview["media_sha256"]
        assert preview["search_query"] == "find my card"
        fake_client.chat.completions.create.assert_not_called()
        code = preview["approval_code"]

        normalized[0] = b"changed-image"
        denied = json.loads(read_image_with_vision(
            vault_id="vault-1", key=b"x" * 32,
            file_id="file-1", question="Is this my card?",
            approved_code=code,
            search_query="find my card",
        ))
        assert denied["error"] == "exact_media_approval_expired_or_changed"
        fake_client.chat.completions.create.assert_not_called()

        normalized[0] = b"normalized-original-image"
        changed_search = json.loads(read_image_with_vision(
            vault_id="vault-1", key=b"x" * 32,
            file_id="file-1", question="Is this my card?",
            approved_code=code, search_query="find another card",
        ))
        assert changed_search["error"] == (
            "exact_media_approval_expired_or_changed"
        )
        fake_client.chat.completions.create.assert_not_called()
        approved = json.loads(read_image_with_vision(
            vault_id="vault-1", key=b"x" * 32,
            file_id="file-1", question="Is this my card?",
            approved_code=code,
            search_query="find my card",
        ))
        assert approved["analysis"] == "A synthetic image answer"
        assert fake_client.chat.completions.create.call_count == 1
        replay = json.loads(read_image_with_vision(
            vault_id="vault-1", key=b"x" * 32,
            file_id="file-1", question="Is this my card?",
            approved_code=code,
            search_query="find my card",
        ))
        assert replay["error"] == "exact_media_approval_expired_or_changed"
        assert fake_client.chat.completions.create.call_count == 1


def test_pdf_preview_changed_page_and_replay_fail_closed():
    records = {}
    pages = [[b"rendered-original-page"]]
    with mock.patch.dict(
        "os.environ", {"VAULTAI_MEDIA_EXACT_APPROVAL_ENABLED": "1"},
    ), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), mock.patch(
        "vault_core.get_db", side_effect=lambda: _Connection(records),
    ), mock.patch(
        "vault_pdf_page_vision.render_pdf_pages_to_png",
        side_effect=lambda *_args, **_kwargs: (pages[0], 1),
    ), mock.patch(
        "vault_pdf_page_vision._inspect_one_png_with_vision",
        return_value="A synthetic PDF page answer",
    ) as vision, trusted_cloud_analysis_turn(
        "Send these PDF pages to OpenAI to inspect.",
        session_id="session-1",
    ):
        preview = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=1,
        )
        assert preview["error"] == "cloud_media_approval_required"
        assert preview["approval"]["page_sha256"]
        vision.assert_not_called()
        code = preview["approval"]["approval_code"]

        pages[0] = [b"changed-page"]
        denied = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=1, approved_code=code,
        )
        assert denied["error"] == "exact_media_approval_expired_or_changed"
        vision.assert_not_called()

        pages[0] = [b"rendered-original-page"]
        approved = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=1, approved_code=code,
        )
        assert approved["page_results"][0]["analysis"] == (
            "A synthetic PDF page answer"
        )
        assert vision.call_count == 1
        replay = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=1, approved_code=code,
        )
        assert replay["error"] == "exact_media_approval_expired_or_changed"
        assert vision.call_count == 1


def test_image_search_returns_approval_card_to_owner():
    row = {
        "id": "file-1", "content_type": "image/jpeg",
        "saved_name": "private.jpg", "asset_type": "image",
        "extracted_text": None,
    }
    preview = {
        "type": "cloud_media_approval", "kind": "image",
        "file_id": "file-1", "file_name": "private.jpg",
        "question": "Find my ID", "approval_code": "a" * 32,
        "media_sha256": "b" * 64,
    }
    with mock.patch(
        "main._list_uploaded_files_for_credential_search",
        return_value=[row],
    ), mock.patch(
        "vault_inspection_tools.read_image_with_vision",
        return_value=json.dumps(preview),
    ):
        result = json.loads(find_in_vault(
            vault_id="vault-1", key=b"x" * 32,
            query="show me my ID photos",
        ))
    assert result == preview


def test_pdf_approval_reuses_original_render_limit_when_page_skipped():
    records = {}
    render_limits = []

    def render(_pdf_bytes, *, max_pages, dpi):
        render_limits.append(max_pages)
        return [b"second-rendered-page"], 2

    with mock.patch.dict(
        "os.environ", {"VAULTAI_MEDIA_EXACT_APPROVAL_ENABLED": "1"},
    ), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), mock.patch(
        "vault_core.get_db", side_effect=lambda: _Connection(records),
    ), mock.patch(
        "vault_pdf_page_vision.render_pdf_pages_to_png",
        side_effect=render,
    ), mock.patch(
        "vault_pdf_page_vision._inspect_one_png_with_vision",
        return_value="Synthetic answer",
    ), trusted_cloud_analysis_turn(
        "Send these PDF pages to OpenAI to inspect.",
        session_id="session-1",
    ):
        preview = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=2,
        )
        assert preview["approval"]["page_count"] == 1
        assert preview["approval"]["render_limit"] == 2
        approved = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=2,
            approved_code=preview["approval"]["approval_code"],
        )
        assert approved["page_results"][0]["analysis"] == "Synthetic answer"
    assert render_limits == [2, 2]


def test_pdf_approval_calls_provider_without_reusing_preview_turn_consent():
    records = {}
    fake_response = mock.MagicMock()
    fake_response.choices[0].message.content = "A synthetic page answer"
    fake_client = mock.MagicMock()
    fake_client.chat.completions.create.return_value = fake_response
    with mock.patch.dict("os.environ", {
        "VAULTAI_MEDIA_EXACT_APPROVAL_ENABLED": "1",
        "OPENAI_API_KEY": "synthetic-key",
    }), mock.patch(
        "vault_ai_analysis_consent.file_cloud_analysis_allowed",
        return_value=True,
    ), mock.patch(
        "vault_core.get_db", side_effect=lambda: _Connection(records),
    ), mock.patch(
        "vault_pdf_page_vision.render_pdf_pages_to_png",
        return_value=([b"exact-rendered-page"], 1),
    ), mock.patch(
        "vault_pdf_page_vision._resolve_vision_model",
        return_value="synthetic-model",
    ), mock.patch("openai.OpenAI", return_value=fake_client):
        assert _inspect_one_png_with_vision(
            b"exact-rendered-page", "Find my ID",
        ) is None
        fake_client.chat.completions.create.assert_not_called()
        with trusted_cloud_analysis_turn(
            "Send these PDF pages to OpenAI to inspect.",
            session_id="session-1",
        ):
            preview = inspect_pdf_pages_with_vision(
                file_id="file-1", vault_id="vault-1",
                file_name="private.pdf", pdf_bytes=b"source-pdf",
                question="Find my ID", max_pages=1,
            )
        fake_client.chat.completions.create.assert_not_called()
        approved = inspect_pdf_pages_with_vision(
            file_id="file-1", vault_id="vault-1",
            file_name="private.pdf", pdf_bytes=b"source-pdf",
            question="Find my ID", max_pages=1,
            session_id="session-1",
            approved_code=preview["approval"]["approval_code"],
        )
        assert approved["page_results"][0]["analysis"] == (
            "A synthetic page answer"
        )
        assert fake_client.chat.completions.create.call_count == 1
        assert _inspect_one_png_with_vision(
            b"exact-rendered-page", "Find my ID",
        ) is None
        assert fake_client.chat.completions.create.call_count == 1


def test_approved_image_resumes_local_search_with_other_matches():
    rows = [
        {
            "id": "text-1", "content_type": "text/plain",
            "saved_name": "trip.txt", "asset_type": "file",
            "extracted_text": "The canyon trip was memorable.",
        },
        {
            "id": "image-1", "content_type": "image/jpeg",
            "saved_name": "photo.jpg", "asset_type": "image",
            "extracted_text": None,
        },
        {
            "id": "image-2", "content_type": "image/jpeg",
            "saved_name": "other.jpg", "asset_type": "image",
            "extracted_text": None,
        },
    ]
    with mock.patch(
        "main._list_uploaded_files_for_credential_search",
        return_value=rows,
    ), mock.patch(
        "vault_inspection_tools.read_image_with_vision",
        side_effect=AssertionError("unapproved media reached provider"),
    ), mock.patch(
        "vault_pdf_page_vision.inspect_pdf_pages_with_vision",
        side_effect=AssertionError("unapproved PDF reached provider"),
    ):
        result = json.loads(find_in_vault(
            vault_id="vault-1", key=b"x" * 32,
            query="canyon",
            approved_media={
                "kind": "image", "file_id": "image-1",
                "analysis": "The image shows a canyon.",
            },
            skip_unapproved_media=True,
        ))
    assert {hit["file_id"] for hit in result["hits"]} == {
        "text-1", "image-1",
    }
    assert result["partial_inspection"] is True
    assert result["complete"] is False


def test_approved_pdf_resumes_search_without_analyzing_another_pdf():
    rows = [
        {
            "id": "pdf-1", "content_type": "application/pdf",
            "saved_name": "scan-alpha.pdf", "asset_type": "file",
            "extracted_text": None,
        },
        {
            "id": "pdf-2", "content_type": "application/pdf",
            "saved_name": "scan-beta.pdf", "asset_type": "file",
            "extracted_text": None,
        },
    ]
    with mock.patch(
        "main._list_uploaded_files_for_credential_search",
        return_value=rows,
    ), mock.patch(
        "vault_complete_search._decrypt_pdf_bytes",
        side_effect=AssertionError("unapproved PDF decrypted for vision"),
    ), mock.patch(
        "vault_pdf_page_vision.inspect_pdf_pages_with_vision",
        side_effect=AssertionError("unapproved PDF reached provider"),
    ):
        result = json.loads(find_in_vault(
            vault_id="vault-1", key=b"x" * 32,
            query="show me my ID photos",
            approved_media={
                "kind": "pdf", "file_id": "pdf-1",
                "page_results": [{
                    "page_index": 0,
                    "analysis": "This is a driver's license. Name: Louis Iodato.",
                }],
                "pages_inspected": 1, "total_pages": 1,
                "budget_exceeded": False,
            },
            skip_unapproved_media=True,
        ))
    assert {hit["file_id"] for hit in result["hits"]} == {"pdf-1"}
    assert result["partial_inspection"] is True
    assert result["complete"] is False
