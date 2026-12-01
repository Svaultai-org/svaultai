"""Synthetic route checks without database or network provider calls."""

import base64
import hashlib
import os

os.environ.setdefault("DATABASE_URL", "postgresql://unused")

from fastapi import FastAPI
from fastapi.testclient import TestClient

from auth_local import PIN_FREE_FILE_DOWNLOAD_OFFER
from routes import zk_private_audio_video_routes as av_route
from vault_private_audio_video import inspect_private_av


SOURCE = b"ID3" + b"\x00" * 20
CODE = "a" * 32
PRINCIPAL = {
    "vault_id": "synthetic-vault-id",
    "token_id": "synthetic-session-id",
    "pin_free_read_offers": PIN_FREE_FILE_DOWNLOAD_OFFER,
}


def client(monkeypatch, *, principal=PRINCIPAL, spent=True):
    monkeypatch.setattr(av_route, "_enabled", lambda: True)
    monkeypatch.setattr(av_route, "enforce_chat_rate_limit", lambda *_a, **_k: None)
    monkeypatch.setattr(av_route, "enforce_private_media_provider_budget",
                        lambda *_a, **_k: None)
    monkeypatch.setattr(av_route, "issue_media_approval", lambda **_k: CODE)
    consume_calls = []
    provider_calls = []

    def consume(**kwargs):
        consume_calls.append(kwargs)
        return spent

    def transcribe(**kwargs):
        provider_calls.append(kwargs)
        return ("synthetic spoken words", False)

    monkeypatch.setattr(av_route, "consume_media_approval", consume)
    # Exercise the real approval ordering while substituting only the cloud.
    from vault_private_audio_video import transcribe_approved
    def approved(**kwargs):
        return transcribe_approved(
            **kwargs,
            provider=lambda packet, source: (
                transcribe(packet=packet, source=source)[0]
            ),
        )
    monkeypatch.setattr(av_route, "transcribe_approved", approved)
    app = FastAPI()
    app.dependency_overrides[av_route.verify_trusted_device] = lambda: principal
    app.include_router(av_route.router)
    return TestClient(app), consume_calls, provider_calls


def body(source=SOURCE):
    packet = inspect_private_av(
        file_id="synthetic-file-1", media_kind="audio",
        mime_type="audio/mpeg", question="What is said?", source=source,
    )
    return {
        "file_id": packet.file_id,
        "media_kind": packet.media_kind,
        "mime_type": packet.mime_type,
        "question": packet.question,
        "byte_sha256": packet.byte_sha256,
        "size_bytes": packet.size_bytes,
        "media_base64": base64.b64encode(source).decode("ascii"),
        "approval_code": CODE,
    }, packet


def test_denied_or_changed_media_never_reaches_provider(monkeypatch):
    http, consumes, sent = client(monkeypatch, spent=False)
    payload, _ = body()
    denied = http.post("/chat/zk/audio-video", json=payload)
    assert denied.status_code == 409
    assert len(consumes) == 1 and sent == []
    payload["media_base64"] = base64.b64encode(SOURCE + b"X").decode("ascii")
    changed = http.post("/chat/zk/audio-video", json=payload)
    assert changed.status_code == 422
    assert len(consumes) == 1 and sent == []


def test_signed_offer_and_ready_v2_required(monkeypatch):
    http, consumes, sent = client(
        monkeypatch, principal={**PRINCIPAL, "pin_free_read_offers": 0},
    )
    payload, packet = body()
    unauthorized = http.post("/chat/zk/audio-video", json=payload)
    assert unauthorized.status_code == 409
    auth = http.post("/chat/zk/audio-video/authorize", json={
        "file_id": packet.file_id, "media_kind": "audio",
        "packet_sha256": packet.approval_sha256(),
        "zk_proof_token": "opaque-proof-1",
    })
    assert auth.status_code == 409
    assert consumes == [] and sent == []


def test_raw_pin_and_vault_name_fields_are_rejected(monkeypatch):
    http, consumes, sent = client(monkeypatch)
    payload, _ = body()
    payload["pin"] = "123456"
    assert http.post("/chat/zk/audio-video", json=payload).status_code == 422
    del payload["pin"]
    payload["vault_name"] = "synthetic-name"
    assert http.post("/chat/zk/audio-video", json=payload).status_code == 422
    assert consumes == [] and sent == []


def test_exact_approval_returns_ephemeral_transcript(monkeypatch):
    http, consumes, sent = client(monkeypatch)
    payload, packet = body()
    result = http.post("/chat/zk/audio-video", json=payload)
    assert result.status_code == 200
    assert result.headers["cache-control"] == "no-store"
    assert result.json()["transcript"] == "synthetic spoken words"
    assert len(consumes) == 1 and len(sent) == 1
    assert consumes[0]["packet_sha256"] == packet.approval_sha256()
    assert consumes[0]["legacy_download_offered"] is False
    assert "pin" not in result.text.lower()
    assert hashlib.sha256(SOURCE).hexdigest() == result.json()["byte_sha256"]


def test_exhausted_vault_budget_never_calls_transcription_provider(monkeypatch):
    from fastapi import HTTPException
    http, consumes, sent = client(monkeypatch)
    def exhausted(_vault):
        raise HTTPException(429, detail="private_media_budget_exceeded")
    monkeypatch.setattr(av_route, "enforce_private_media_provider_budget",
                        exhausted)
    payload, _ = body()
    result = http.post("/chat/zk/audio-video", json=payload)
    assert result.status_code == 429
    assert len(consumes) == 1 and sent == []
