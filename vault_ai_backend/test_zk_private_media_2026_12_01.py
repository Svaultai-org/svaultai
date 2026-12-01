"""Synthetic privacy and exact-ticket checks for private image/PDF chat."""

from __future__ import annotations

import asyncio
import base64
import hashlib
import io
from unittest import mock

import pytest
from fastapi import HTTPException, Request, Response
from PIL import Image

from routes.zk_private_media_routes import (
    MediaAnalyzeRequest, MediaAuthorizeRequest, analyze_private_media,
    authorize_private_media,
)
from vault_private_media_approval import (
    consume_media_approval, issue_media_approval, media_packet_digest,
)
from vault_private_media_processor import (
    MAX_MEDIA_BYTES, normalize_approved_media,
)


class _Cursor:
    def __init__(self, state):
        self.state = state
        self.result = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False

    def execute(self, sql, params=None):
        self.result = None
        if "FROM file_v2_records" in sql:
            self.result = self.state["v2"]
        elif "FROM uploaded_files" in sql:
            self.result = ("file-1",) if self.state["legacy"] else None
        elif sql.strip().startswith("INSERT INTO provider_search_approvals"):
            code, vault, session, digest, ids = params
            self.state["tickets"][code] = {
                "vault": vault, "session": session, "digest": digest,
                "ids": ids, "spent": False,
            }
        elif sql.strip().startswith("SELECT source_file_ids"):
            code, vault, session, digest = params
            ticket = self.state["tickets"].get(code)
            if ticket and not ticket["spent"] and ticket["vault"] == vault \
                    and ticket["session"] == session and \
                    ticket["digest"] == digest:
                self.result = (ticket["ids"],)
        elif sql.strip().startswith("UPDATE provider_search_approvals"):
            code = params[0]
            ticket = self.state["tickets"].get(code)
            if ticket and not ticket["spent"]:
                ticket["spent"] = True
                self.result = (1,)

    def fetchone(self):
        return self.result


class _Connection:
    def __init__(self, state):
        self.state = state

    def cursor(self):
        return _Cursor(self.state)

    def commit(self):
        pass

    def close(self):
        pass


def _digest(question="What is shown?", byte_sha256="b" * 64):
    return media_packet_digest(
        file_id="file-1", media_kind="image", mime_type="image/png",
        question=question, byte_sha256=byte_sha256, size_bytes=5,
    )


def test_ticket_binds_file_session_question_bytes_and_one_use():
    state = {"v2": ("client_verified", "client_v2_ready"),
             "legacy": False, "tickets": {}}
    with mock.patch("vault_core.get_db", side_effect=lambda: _Connection(state)), \
         mock.patch("routes.auth_zk_routes.consume_recent_zk_proof_on_cursor") as proof:
        code = issue_media_approval(
            vault_id="vault-1", session_id="session-1", file_id="file-1",
            media_kind="image", packet_sha256=_digest(),
            zk_proof_token="opaque-proof-1",
            legacy_download_offered=False,
        )
        assert code and len(code) == 32
        assert proof.call_count == 1
        assert proof.call_args.args[:2] == (
            "opaque-proof-1", {"vault_id": "vault-1", "token_id": "session-1"},
        )
        assert "What is shown?" not in repr(state)
        def spend(**changes):
            return consume_media_approval(**{
                "vault_id": "vault-1", "session_id": "session-1",
                "file_id": "file-1", "media_kind": "image", "code": code,
                "packet_sha256": _digest(), "legacy_download_offered": False,
                **changes,
            })
        assert not spend(session_id="session-2")
        assert not spend(file_id="file-2")
        assert not spend(packet_sha256=_digest(question="Changed"))
        assert not spend(packet_sha256=_digest(byte_sha256="c" * 64))
        assert spend()
        assert not spend()


def test_ticket_requires_ready_v2_or_signed_legacy_offer():
    state = {"v2": ("not_verified", "file_v2_written"),
             "legacy": True, "tickets": {}}
    with mock.patch("vault_core.get_db", side_effect=lambda: _Connection(state)), \
         mock.patch("routes.auth_zk_routes.consume_recent_zk_proof_on_cursor") as proof:
        kwargs = dict(
            vault_id="vault-1", session_id="session-1", file_id="file-1",
            media_kind="pdf", packet_sha256=_digest(),
            zk_proof_token="opaque-proof-1",
        )
        assert issue_media_approval(**kwargs, legacy_download_offered=True) is None
        proof.assert_not_called()
        state["v2"] = None
        assert issue_media_approval(**kwargs, legacy_download_offered=False) is None
        assert issue_media_approval(**kwargs, legacy_download_offered=True)
        proof.assert_called_once()


def test_invalid_opaque_proof_mints_no_media_approval():
    state = {"v2": ("client_verified", "client_v2_ready"),
             "legacy": False, "tickets": {}}
    def reject(*_args):
        raise HTTPException(401, detail="invalid_opaque_proof")
    with mock.patch("vault_core.get_db", side_effect=lambda: _Connection(state)), \
         mock.patch("routes.auth_zk_routes.consume_recent_zk_proof_on_cursor",
                    side_effect=reject):
        with pytest.raises(HTTPException) as exc:
            issue_media_approval(
                vault_id="vault-1", session_id="session-1", file_id="file-1",
                media_kind="image", packet_sha256=_digest(),
                zk_proof_token="stolen-bearer-no-proof",
                legacy_download_offered=False,
            )
        assert exc.value.status_code == 401
        assert state["tickets"] == {}


def test_provider_never_runs_before_exact_ticket_and_bytes_match(monkeypatch):
    raw = b"image"
    payload = MediaAnalyzeRequest(
        file_id="file-1", media_kind="image", mime_type="image/png",
        question="What is shown?", byte_sha256=hashlib.sha256(raw).hexdigest(),
        size_bytes=len(raw), media_base64=base64.b64encode(raw).decode(),
        approval_code="a" * 32,
    )
    request = Request({"type": "http", "method": "POST",
                       "path": "/chat/zk/media", "headers": []})
    principal = {"vault_id": "vault-1", "token_id": "session-1",
                 "pin_free_read_offers": 4}
    monkeypatch.setenv("VAULTAI_ZK_PRIVATE_MEDIA_ENABLED", "true")
    monkeypatch.setattr(
        "routes.zk_private_media_routes.enforce_chat_rate_limit",
        lambda *_args, **_kwargs: None,
    )
    monkeypatch.setattr(
        "routes.zk_private_media_routes.enforce_private_media_provider_budget",
        lambda *_args, **_kwargs: None,
    )
    monkeypatch.setattr(
        "routes.zk_private_media_routes.normalize_approved_media",
        lambda *_args, **_kwargs: [raw],
    )
    with mock.patch(
        "routes.zk_private_media_routes.consume_media_approval",
        return_value=False,
    ), mock.patch(
        "routes.zk_private_media_routes.analyze_approved_media",
    ) as provider:
        with pytest.raises(HTTPException) as exc:
            asyncio.run(analyze_private_media(
                payload, request, Response(), principal,
            ))
        assert exc.value.status_code == 409
        provider.assert_not_called()
    with mock.patch(
        "routes.zk_private_media_routes.consume_media_approval",
        return_value=True,
    ), mock.patch(
        "routes.zk_private_media_routes.analyze_approved_media",
        return_value="Synthetic answer",
    ) as provider:
        answer = asyncio.run(analyze_private_media(
            payload, request, Response(), principal,
        ))
        assert answer == {"answer": "Synthetic answer", "mode": "private_media"}
        assert provider.call_args.kwargs["pages"] == [raw]


def test_authorization_is_digest_only_and_requires_signed_file_offer(monkeypatch):
    request = Request({"type": "http", "method": "POST",
                       "path": "/chat/zk/media/authorize", "headers": []})
    payload = MediaAuthorizeRequest(
        file_id="file-1", media_kind="image", packet_sha256=_digest(),
        zk_proof_token="opaque-proof-1",
    )
    principal = {"vault_id": "vault-1", "token_id": "session-1",
                 "pin_free_read_offers": 0}
    monkeypatch.setenv("VAULTAI_ZK_PRIVATE_MEDIA_ENABLED", "true")
    monkeypatch.setattr(
        "routes.zk_private_media_routes.enforce_chat_rate_limit",
        lambda *_args, **_kwargs: None,
    )
    monkeypatch.setattr(
        "routes.zk_private_media_routes.normalize_approved_media",
        lambda *_args, **_kwargs: [raw],
    )
    with mock.patch(
        "routes.zk_private_media_routes.issue_media_approval",
        return_value="a" * 32,
    ) as issue:
        with pytest.raises(HTTPException) as exc:
            asyncio.run(authorize_private_media(payload, request, principal))
        assert exc.value.status_code == 409
        issue.assert_not_called()
        principal["pin_free_read_offers"] = 4
        reply = asyncio.run(authorize_private_media(payload, request, principal))
        assert reply.body == b'{"code":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'
        assert set(issue.call_args.kwargs) == {
            "vault_id", "session_id", "file_id", "media_kind",
            "packet_sha256", "zk_proof_token", "legacy_download_offered",
        }
        assert "question" not in repr(issue.call_args)


def test_spent_ticket_with_exhausted_budget_never_calls_image_provider(monkeypatch):
    raw = b"image"
    payload = MediaAnalyzeRequest(
        file_id="file-1", media_kind="image", mime_type="image/png",
        question="What is shown?", byte_sha256=hashlib.sha256(raw).hexdigest(),
        size_bytes=len(raw), media_base64=base64.b64encode(raw).decode(),
        approval_code="a" * 32,
    )
    request = Request({"type": "http", "method": "POST",
                       "path": "/chat/zk/media", "headers": []})
    principal = {"vault_id": "vault-1", "token_id": "session-1",
                 "pin_free_read_offers": 4}
    monkeypatch.setenv("VAULTAI_ZK_PRIVATE_MEDIA_ENABLED", "true")
    monkeypatch.setattr(
        "routes.zk_private_media_routes.enforce_chat_rate_limit",
        lambda *_args, **_kwargs: None,
    )
    monkeypatch.setattr(
        "routes.zk_private_media_routes.normalize_approved_media",
        lambda *_args, **_kwargs: [raw],
    )
    def exhausted(_vault):
        raise HTTPException(429, detail="private_media_budget_exceeded")
    with mock.patch("routes.zk_private_media_routes.consume_media_approval",
                    return_value=True), \
         mock.patch("routes.zk_private_media_routes.enforce_private_media_provider_budget",
                    side_effect=exhausted), \
         mock.patch("routes.zk_private_media_routes.analyze_approved_media") as provider:
        with pytest.raises(HTTPException) as exc:
            asyncio.run(analyze_private_media(
                payload, request, Response(), principal,
            ))
        assert exc.value.status_code == 429
        provider.assert_not_called()


def test_invalid_image_spends_no_provider_budget(monkeypatch):
    raw = b"not-an-image"
    payload = MediaAnalyzeRequest(
        file_id="file-1", media_kind="image", mime_type="image/png",
        question="What is shown?", byte_sha256=hashlib.sha256(raw).hexdigest(),
        size_bytes=len(raw), media_base64=base64.b64encode(raw).decode(),
        approval_code="a" * 32,
    )
    request = Request({"type": "http", "method": "POST",
                       "path": "/chat/zk/media", "headers": []})
    principal = {"vault_id": "vault-1", "token_id": "session-1",
                 "pin_free_read_offers": 4}
    monkeypatch.setenv("VAULTAI_ZK_PRIVATE_MEDIA_ENABLED", "true")
    monkeypatch.setattr(
        "routes.zk_private_media_routes.enforce_chat_rate_limit",
        lambda *_args, **_kwargs: None,
    )
    with mock.patch("routes.zk_private_media_routes.consume_media_approval",
                    return_value=True), \
         mock.patch("routes.zk_private_media_routes.enforce_private_media_provider_budget") as budget, \
         mock.patch("routes.zk_private_media_routes.analyze_approved_media") as provider:
        with pytest.raises(HTTPException) as exc:
            asyncio.run(analyze_private_media(
                payload, request, Response(), principal,
            ))
        assert exc.value.status_code == 422
        budget.assert_not_called()
        provider.assert_not_called()


def test_image_processor_rejects_mismatch_and_oversize():
    output = io.BytesIO()
    Image.new("RGB", (20, 20), "red").save(output, format="PNG")
    raw = output.getvalue()
    assert normalize_approved_media(raw, "image", "image/jpeg") is None
    normalized = normalize_approved_media(raw, "image", "image/png")
    assert normalized and len(normalized) == 1
    assert normalized[0].startswith(b"\xff\xd8")
    assert normalize_approved_media(b"x" * (MAX_MEDIA_BYTES + 1),
                                    "image", "image/png") is None


def test_pdf_processor_sends_only_first_two_bounded_pages():
    fitz = pytest.importorskip("fitz")
    document = fitz.open()
    try:
        for number in range(3):
            page = document.new_page(width=350, height=450)
            page.insert_text((40, 50), f"Synthetic page {number + 1}")
        raw = document.tobytes()
    finally:
        document.close()
    normalized = normalize_approved_media(raw, "pdf", "application/pdf")
    assert normalized and len(normalized) == 2
    assert all(page.startswith(b"\xff\xd8") for page in normalized)
    assert normalize_approved_media(raw, "pdf", "image/jpeg") is None
