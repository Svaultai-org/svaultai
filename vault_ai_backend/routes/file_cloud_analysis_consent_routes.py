"""Owner-bound, per-file opt-in for legacy cloud analysis jobs."""

from __future__ import annotations

import logging

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, ConfigDict
from psycopg2.extras import RealDictCursor

from auth_local import SessionPrincipal
from device_gate import verify_trusted_device
from vault_core import get_db, is_vault_zk_adopted


logger = logging.getLogger(__name__)
router = APIRouter()


class FileCloudAnalysisChoice(BaseModel):
    model_config = ConfigDict(extra="forbid")
    allow: bool


@router.post("/vault/files/{file_id}/cloud-analysis-consent")
async def set_file_cloud_analysis_consent(
    file_id: str,
    payload: FileCloudAnalysisChoice,
    principal: SessionPrincipal = Depends(verify_trusted_device),
) -> dict:
    """Change consent for one completed legacy file in this session's vault.

    V2 files have no backend plaintext/key and cannot use this route. The
    owner binding is in the UPDATE predicate, not a user-supplied vault ID.
    """
    if not file_id or len(file_id) > 128:
        raise HTTPException(400, detail="invalid_file_id")
    vault_id = principal["vault_id"]
    if is_vault_zk_adopted(vault_id):
        raise HTTPException(409, detail="cloud_analysis_unavailable_for_private_vault")

    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """UPDATE uploaded_files
                  SET cloud_ai_analysis_consent_at =
                      CASE WHEN %s THEN COALESCE(cloud_ai_analysis_consent_at, NOW())
                           ELSE NULL END
                WHERE id = %s AND vault_id = %s
                  AND upload_status = 'complete'
                  AND file_name_ciphertext IS NULL
                  AND EXISTS (
                    SELECT 1 FROM vaults v
                    WHERE v.vault_id = uploaded_files.vault_id
                      AND v.vault_handle IS NULL
                  )
            RETURNING id, file_name, content_type, asset_type,
                      detected_service,
                      (extracted_text IS NOT NULL) AS has_extracted_text,
                      (cloud_ai_analysis_consent_at IS NOT NULL) AS allowed""",
            (payload.allow, file_id, vault_id),
        )
        row = cur.fetchone()
        if row is None:
            conn.rollback()
            raise HTTPException(404, detail="file_not_found")
        conn.commit()
    finally:
        conn.close()

    if payload.allow:
        try:
            from vault_analysis import (
                STAGE_FILE_EMBEDDING,
                default_stages_for_file,
                enqueue_analysis_job,
            )
            stages = default_stages_for_file(
                file_name=row.get("file_name"),
                content_type=row.get("content_type"),
            )
            for stage in stages:
                if stage in {"audio_transcription", "video_transcription"}:
                    enqueue_analysis_job(
                        vault_id=vault_id, file_id=file_id, stage=stage,
                    )
            if row.get("has_extracted_text"):
                enqueue_analysis_job(
                    vault_id=vault_id, file_id=file_id,
                    stage=STAGE_FILE_EMBEDDING,
                )
        except Exception:
            logger.exception("Cloud analysis enqueue failed for file=%s", file_id[:8])
        try:
            from semantic_embedder import enqueue_uploaded_file_embedding
            from vault_ai_provider import get_chat_client
            client = get_chat_client()
            for kind, text in (
                ("file_name", row.get("file_name")),
                ("asset_type", row.get("asset_type")),
                ("detected_service", row.get("detected_service")),
            ):
                if text:
                    enqueue_uploaded_file_embedding(
                        client, vault_id, file_id, kind, text,
                    )
        except Exception:
            logger.exception("Cloud metadata enqueue failed for file=%s", file_id[:8])

    return {
        "file_id": file_id,
        "cloud_analysis_allowed": bool(row["allowed"]),
    }
