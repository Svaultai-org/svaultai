"""Default-off exact owner-approved private audio/MP4 transcription.

The client decrypts a ready V2 file locally. Only the owner-approved bytes
reach this route; no vault name, PIN, file name, or plaintext transcript is
stored. A video is transcribed for its audio track only.
"""

from __future__ import annotations

import asyncio
import base64
import binascii
import hashlib
import os

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from auth_local import PIN_FREE_FILE_DOWNLOAD_OFFER, SessionPrincipal
from device_gate import verify_trusted_device
from rate_limit_sensitive import enforce_chat_rate_limit
from vault_private_audio_video import (
    MAX_PRIVATE_AV_BYTES, PrivateMediaError, inspect_private_av,
    transcribe_approved,
)
from vault_private_media_approval import (
    consume_media_approval, issue_media_approval,
)
from vault_private_media_budget import enforce_private_media_provider_budget


router = APIRouter()
# The 24 MB media cap expands to 32 MB as base64; main.py's streaming body
# limiter must use this exact scoped cap for /chat/zk/audio-video only.
MAX_PRIVATE_AV_BODY_BYTES = 33_000_000


def _enabled() -> bool:
    return os.getenv("VAULTAI_ZK_PRIVATE_AUDIO_VIDEO_ENABLED", "false").strip().lower() == "true"


def _ready_session(principal: SessionPrincipal) -> str:
    offers = principal.get("pin_free_read_offers", 0)
    if type(offers) is not int or not offers & PIN_FREE_FILE_DOWNLOAD_OFFER:
        raise HTTPException(409, detail="pin_free_file_session_required")
    session_id = str(principal.get("token_id") or "")
    if not session_id:
        raise HTTPException(401, detail="session_required")
    return session_id


class AVAuthorizeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    file_id: str = Field(min_length=1, max_length=128)
    media_kind: str = Field(pattern=r"^(audio|video)$")
    packet_sha256: str = Field(pattern=r"^[0-9a-f]{64}$")
    zk_proof_token: str = Field(min_length=1, max_length=128)


class AVTranscribeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    file_id: str = Field(min_length=1, max_length=128)
    media_kind: str = Field(pattern=r"^(audio|video)$")
    mime_type: str = Field(max_length=32)
    question: str = Field(min_length=1, max_length=4096)
    byte_sha256: str = Field(pattern=r"^[0-9a-f]{64}$")
    size_bytes: int = Field(ge=16, le=MAX_PRIVATE_AV_BYTES)
    media_base64: str = Field(min_length=24, max_length=32_000_000)
    approval_code: str = Field(pattern=r"^[0-9a-f]{32}$")


@router.post("/chat/zk/audio-video/authorize")
async def authorize_private_audio_video(
    payload: AVAuthorizeRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> JSONResponse:
    if not _enabled():
        raise HTTPException(404, detail="private_audio_video_disabled")
    session_id = _ready_session(principal)
    enforce_chat_rate_limit(request, vault_id=principal["vault_id"])
    code = await asyncio.to_thread(
        issue_media_approval,
        vault_id=str(principal["vault_id"]), session_id=session_id,
        file_id=payload.file_id, media_kind=payload.media_kind,
        packet_sha256=payload.packet_sha256,
        zk_proof_token=payload.zk_proof_token,
        legacy_download_offered=False,
    )
    if not code:
        raise HTTPException(409, detail="private_media_approval_unavailable")
    return JSONResponse({"code": code}, headers={"Cache-Control": "no-store"})


@router.post("/chat/zk/audio-video")
async def transcribe_private_audio_video(
    payload: AVTranscribeRequest,
    request: Request,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    if not _enabled():
        raise HTTPException(404, detail="private_audio_video_disabled")
    session_id = _ready_session(principal)
    enforce_chat_rate_limit(request, vault_id=principal["vault_id"])
    try:
        source = base64.b64decode(payload.media_base64, validate=True)
    except (ValueError, binascii.Error):
        raise HTTPException(422, detail="private_media_invalid") from None
    if len(source) != payload.size_bytes or \
            hashlib.sha256(source).hexdigest() != payload.byte_sha256:
        raise HTTPException(422, detail="private_media_changed")
    try:
        packet = inspect_private_av(
            file_id=payload.file_id, media_kind=payload.media_kind,
            mime_type=payload.mime_type, question=payload.question,
            source=source,
        )
    except PrivateMediaError as exc:
        raise HTTPException(422, detail=str(exc)) from None

    def consume_exact(digest: str) -> bool:
        spent = consume_media_approval(
            vault_id=str(principal["vault_id"]), session_id=session_id,
            file_id=payload.file_id, media_kind=payload.media_kind,
            code=payload.approval_code, packet_sha256=digest,
            legacy_download_offered=False,
        )
        if spent:
            enforce_private_media_provider_budget(str(principal["vault_id"]))
        return spent

    try:
        transcript, truncated = await asyncio.to_thread(
            transcribe_approved,
            packet=packet, source=source,
            consume_exact_approval=consume_exact,
        )
    except PrivateMediaError as exc:
        code = str(exc)
        status = 409 if code == "private_media_approval_invalid" else 503
        raise HTTPException(status, detail=code) from None
    response.headers["Cache-Control"] = "no-store"
    return {
        "transcript": transcript,
        "truncated": truncated,
        "mode": "private_audio_video",
        "media_kind": payload.media_kind,
        "file_id": payload.file_id,
        "byte_sha256": packet.byte_sha256,
    }


__all__ = ["router", "MAX_PRIVATE_AV_BODY_BYTES"]
