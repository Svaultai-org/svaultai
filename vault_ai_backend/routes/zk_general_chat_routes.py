"""PIN-free general chat for a ZK vault.

This endpoint has no vault-data tools. The client resolves saved-item and file
lookups locally from already decrypted metadata. Only user-authored general
conversation text is sent to the AI provider. The route is opt-in and does
not replace the legacy encrypted /chat pipeline.
"""

from __future__ import annotations

import asyncio
import logging
import os
from typing import Literal

from fastapi import APIRouter, Depends, HTTPException, Request, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from auth_local import SessionPrincipal
from device_gate import verify_trusted_device
from rate_limit_sensitive import enforce_chat_rate_limit
from vault_ai_provider import chat_complete_with_fallback
from vault_general_chat_approval import (
    consume_general_chat_approval, issue_general_chat_approval, packet_digest,
)


logger = logging.getLogger(__name__)
router = APIRouter()

_SYSTEM = (
    "You are SVaultAI's general chat assistant. You have no access to this "
    "person's vault, saved items, files, photos, recordings, or account "
    "secrets. Answer general questions and follow-up questions from the "
    "conversation. Never claim you searched or changed vault content. If "
    "asked about private vault content, say the app must search it locally."
)


def _enabled() -> bool:
    return os.getenv("VAULTAI_ZK_GENERAL_CHAT_ENABLED", "false").strip().lower() == "true"


def _legacy_compat_enabled() -> bool:
    # Older PIN-free web clients sent only message/history. Keep this narrow
    # compatibility path separate from the general-chat route switch so a
    # strict release can require exact one-use approval by default.
    return os.getenv(
        "VAULTAI_ZK_GENERAL_CHAT_LEGACY_COMPAT_ENABLED", "false",
    ).strip().lower() == "true"


class GeneralTurn(BaseModel):
    model_config = ConfigDict(extra="forbid")
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=4000)


class ZkGeneralChatRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    message: str = Field(min_length=1, max_length=4000)
    history: list[GeneralTurn] = Field(default_factory=list, max_length=12)
    approval_code: str | None = Field(default=None, min_length=32, max_length=32)


class ZkGeneralChatApprovalRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    digest: str = Field(min_length=64, max_length=64)


class ZkGeneralChatResponse(BaseModel):
    reply: str
    mode: Literal["general"] = "general"


@router.post("/chat/zk/general/authorize")
async def zk_general_chat_authorize(
    payload: ZkGeneralChatApprovalRequest,
    request: Request,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> JSONResponse:
    if not _enabled():
        raise HTTPException(status_code=404, detail="zk_general_chat_disabled")
    session_id = str(principal.get("token_id") or "")
    if not session_id:
        raise HTTPException(status_code=401, detail="session_required")
    enforce_chat_rate_limit(request, vault_id=principal["vault_id"])
    code = await asyncio.to_thread(
        issue_general_chat_approval,
        vault_id=str(principal["vault_id"]), session_id=session_id,
        digest=payload.digest,
    )
    if code is None:
        raise HTTPException(status_code=409, detail="general_chat_approval_unavailable")
    return JSONResponse({"code": code}, headers={"Cache-Control": "no-store"})


@router.post("/chat/zk/general", response_model=ZkGeneralChatResponse)
async def zk_general_chat(
    payload: ZkGeneralChatRequest,
    request: Request,
    response: Response,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> ZkGeneralChatResponse:
    if not _enabled():
        raise HTTPException(status_code=404, detail="zk_general_chat_disabled")
    session_id = str(principal.get("token_id") or "")
    if not session_id:
        raise HTTPException(status_code=401, detail="session_required")
    enforce_chat_rate_limit(request, vault_id=principal["vault_id"])
    if "approval_code" in payload.model_fields_set or not _legacy_compat_enabled():
        if payload.approval_code is None:
            raise HTTPException(status_code=422, detail="general_chat_approval_required")
        approved = await asyncio.to_thread(
            consume_general_chat_approval,
            vault_id=str(principal["vault_id"]), session_id=session_id,
            code=payload.approval_code,
            digest=packet_digest(
                message=payload.message,
                history=[turn.model_dump() for turn in payload.history],
            ),
        )
        if not approved:
            raise HTTPException(status_code=409, detail="general_chat_approval_invalid")
    messages = [
        {"role": "system", "content": _SYSTEM},
        *[turn.model_dump() for turn in payload.history],
        {"role": "user", "content": payload.message},
    ]
    try:
        result = await chat_complete_with_fallback(
            messages=messages, model_kind="chat", temperature=0.2,
            max_tokens=512, timeout=30,
        )
    except Exception as exc:
        logger.warning("ZK general chat unavailable: %s", type(exc).__name__)
        raise HTTPException(
            status_code=503, detail="Chat is temporarily unavailable",
        ) from None
    reply = result.content.strip()
    if not reply:
        raise HTTPException(status_code=503, detail="Chat is temporarily unavailable")
    response.headers["Cache-Control"] = "no-store"
    return ZkGeneralChatResponse(reply=reply)
