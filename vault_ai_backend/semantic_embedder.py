

from __future__ import annotations

import asyncio
import hashlib
import hmac
import logging
import os
from typing import Optional

from vault_core import get_db


logger = logging.getLogger(__name__)


try:
    from vault_config import ai as _ai_cfg
    _a = _ai_cfg()
    EMBED_MODEL = _a.embedding_model
    EMBED_DIM = _a.embedding_dim
    MAX_INPUT_CHARS = _a.metadata_embed_cap_chars
except Exception:
    EMBED_MODEL = "text-embedding-3-small"
    EMBED_DIM = 1536
    MAX_INPUT_CHARS = 256                                                    

                                                                    
ALLOWED_FILE_KINDS = {
    "file_name", "saved_name", "asset_type", "detected_service",
    "semantic_profile",
}
ALLOWED_ITEM_KINDS = {"item_service", "item_type"}
ALLOWED_KINDS = ALLOWED_FILE_KINDS | ALLOWED_ITEM_KINDS
LOCAL_EMBED_MODEL = "local:hmac-token-v1"


def build_semantic_profile_text(
    *,
    saved_name: Optional[str] = None,
    asset_type: Optional[str] = None,
    doc_type: Optional[str] = None,
    doc_family: Optional[str] = None,
    tags: Optional[list[str]] = None,
    file_name: Optional[str] = None,
) -> str:


    parts: list[str] = []
    seen: set[str] = set()

    def _add(value: Optional[str]) -> None:
        if not value:
            return
        norm = str(value).strip().lower()
        if not norm or norm in seen:
            return
        seen.add(norm)
        parts.append(norm)

    _add(saved_name)
    _add(doc_type)
    _add(asset_type)
    _add(doc_family)
    for tag in (tags or []):
        _add(tag)
    _add(file_name)
    return " ".join(parts)


def is_enabled() -> bool:
    return os.getenv("VAULTAI_SEMANTIC_SEARCH_ENABLED", "false").lower() == "true"


def content_hash(text: str, *, key: bytes | None = None) -> bytes:
    if key:
        secret = hmac.digest(key, b"svaultai-semantic-index-hash-v1", "sha256")
        return hmac.digest(secret, text.encode("utf-8"), "sha256")
    return hashlib.sha256(text.encode("utf-8")).digest()


async def embed_text(
    openai_client, text: str, *, key: bytes | None = None,
) -> Optional[list[float]]:
    del openai_client
    if not is_enabled() or not text or not key:
        return None
    from vault_embedding import generate_embedding
    return generate_embedding(text[:MAX_INPUT_CHARS], key=key)


async def upsert_uploaded_file_inline(
    openai_client,
    conn,
    vault_id: str,
    file_id: str,
    kind: str,
    text: str,
    *, key: bytes | None = None,
) -> None:
    if not is_enabled() or not text or not key or kind not in ALLOWED_FILE_KINDS:
        return
    vec = await embed_text(openai_client, text, key=key)
    if vec is None:
        return
    h = content_hash(text, key=key)
    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO semantic_index
                (vault_id, source_kind, uploaded_file_id, embedding,
                 embedding_model, content_hash)
            VALUES (%s, %s, %s, %s, %s, %s)
            ON CONFLICT (vault_id, source_kind, uploaded_file_id)
            WHERE uploaded_file_id IS NOT NULL
            DO UPDATE SET embedding = EXCLUDED.embedding,
                          embedding_model = EXCLUDED.embedding_model,
                          content_hash = EXCLUDED.content_hash,
                          updated_at = NOW()
            WHERE semantic_index.content_hash <> EXCLUDED.content_hash
               OR semantic_index.embedding_model IS DISTINCT FROM
                  EXCLUDED.embedding_model;
            """,
            (vault_id, kind, file_id, vec, LOCAL_EMBED_MODEL, h),
        )
    conn.commit()


async def upsert_vault_item_inline(
    openai_client,
    conn,
    vault_id: str,
    item_id: int,
    kind: str,
    text: str,
    *, key: bytes | None = None,
) -> None:
    if not is_enabled() or not text or not key or kind not in ALLOWED_ITEM_KINDS:
        return
    try:
        from vault_core import is_vault_zk_adopted
        if is_vault_zk_adopted(vault_id):
            return
    except Exception:
        pass
    vec = await embed_text(openai_client, text, key=key)
    if vec is None:
        return
    h = content_hash(text, key=key)
    with conn.cursor() as cur:
        cur.execute(
            """
            INSERT INTO semantic_index
                (vault_id, source_kind, vault_item_id, embedding,
                 embedding_model, content_hash)
            VALUES (%s, %s, %s, %s, %s, %s)
            ON CONFLICT (vault_id, source_kind, vault_item_id)
            WHERE vault_item_id IS NOT NULL
            DO UPDATE SET embedding = EXCLUDED.embedding,
                          embedding_model = EXCLUDED.embedding_model,
                          content_hash = EXCLUDED.content_hash,
                          updated_at = NOW()
            WHERE semantic_index.content_hash <> EXCLUDED.content_hash
               OR semantic_index.embedding_model IS DISTINCT FROM
                  EXCLUDED.embedding_model;
            """,
            (vault_id, kind, item_id, vec, LOCAL_EMBED_MODEL, h),
        )
    conn.commit()


async def _run_uploaded_file_embedding(
    openai_client, vault_id: str, file_id: str, kind: str, text: str
) -> None:
    try:
        if not is_enabled() or not text or kind not in ALLOWED_FILE_KINDS:
            return
        # The file-bound gate below permits opted-in legacy files even when
        # their vault uses OPAQUE, while rejecting all V2 file records.
        from vault_ai_analysis_consent import trusted_file_cloud_analysis_turn
        with trusted_file_cloud_analysis_turn(
            vault_id, file_id, "search",
        ) as allowed:
            if not allowed:
                return
            vec = await embed_text(openai_client, text)
        if vec is None:
            return
        h = content_hash(text)
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO semantic_index
                        (vault_id, source_kind, uploaded_file_id, embedding, content_hash)
                    VALUES (%s, %s, %s, %s, %s)
                    ON CONFLICT (vault_id, source_kind, uploaded_file_id)
                    WHERE uploaded_file_id IS NOT NULL
                    DO UPDATE SET embedding = EXCLUDED.embedding,
                                  content_hash = EXCLUDED.content_hash,
                                  updated_at = NOW()
                    WHERE semantic_index.content_hash <> EXCLUDED.content_hash;
                    """,
                    (vault_id, kind, file_id, vec, h),
                )
            conn.commit()
        finally:
            conn.close()
    except Exception as e:
        logger.warning(
            "semantic upsert (uploaded_file vault=%s file=%s kind=%s) failed: %s",
            vault_id, file_id, kind, e,
        )


async def _run_vault_item_embedding(
    openai_client, vault_id: str, item_id: int, kind: str, text: str
) -> None:
    try:
        if not is_enabled() or not text or kind not in ALLOWED_ITEM_KINDS:
            return
        try:
            from vault_core import is_vault_zk_adopted
            if is_vault_zk_adopted(vault_id):
                return
        except Exception:
            pass
        vec = await embed_text(openai_client, text)
        if vec is None:
            return
        h = content_hash(text)
        conn = get_db()
        try:
            with conn.cursor() as cur:
                cur.execute(
                    """
                    INSERT INTO semantic_index
                        (vault_id, source_kind, vault_item_id, embedding, content_hash)
                    VALUES (%s, %s, %s, %s, %s)
                    ON CONFLICT (vault_id, source_kind, vault_item_id)
                    WHERE vault_item_id IS NOT NULL
                    DO UPDATE SET embedding = EXCLUDED.embedding,
                                  content_hash = EXCLUDED.content_hash,
                                  updated_at = NOW()
                    WHERE semantic_index.content_hash <> EXCLUDED.content_hash;
                    """,
                    (vault_id, kind, item_id, vec, h),
                )
            conn.commit()
        finally:
            conn.close()
    except Exception as e:
        logger.warning(
            "semantic upsert (vault_item vault=%s item=%s kind=%s) failed: %s",
            vault_id, item_id, kind, e,
        )


def enqueue_uploaded_file_embedding(
    openai_client, vault_id: str, file_id: str, kind: str, text: Optional[str]
) -> None:


    if not is_enabled() or not text or kind not in ALLOWED_FILE_KINDS:
        return
    try:
        loop = asyncio.get_event_loop()
        if loop.is_running():
            loop.create_task(
                _run_uploaded_file_embedding(openai_client, vault_id, file_id, kind, text)
            )
    except RuntimeError:
                                                                           
        pass
    except Exception as e:
        logger.warning("enqueue_uploaded_file_embedding scheduling failed: %s", e)


def enqueue_vault_item_embedding(
    openai_client, vault_id: str, item_id: int, kind: str, text: Optional[str]
) -> None:


    if not is_enabled() or not text or kind not in ALLOWED_ITEM_KINDS:
        return
    try:
        loop = asyncio.get_event_loop()
        if loop.is_running():
            loop.create_task(
                _run_vault_item_embedding(openai_client, vault_id, item_id, kind, text)
            )
    except RuntimeError:
        pass
    except Exception as e:
        logger.warning("enqueue_vault_item_embedding scheduling failed: %s", e)


async def reindex_local_metadata_for_vault(
    *, vault_id: str, key: bytes, max_files: int = 2,
) -> int:
    """Gradually replace older provider vectors while a legacy key is active.

    This only reads legacy uploaded-file metadata. V2 file rows are excluded,
    and the local HMAC vector never crosses a provider boundary.
    """
    if not is_enabled() or not vault_id or not key or max_files <= 0:
        return 0
    from psycopg2.extras import RealDictCursor
    conn = get_db()
    try:
        cur = conn.cursor(cursor_factory=RealDictCursor)
        cur.execute(
            """SELECT uf.id, uf.file_name, uf.saved_name,
                      uf.asset_type, uf.detected_service
                 FROM uploaded_files uf
            LEFT JOIN semantic_index si
                   ON si.vault_id = uf.vault_id
                  AND si.uploaded_file_id = uf.id
                  AND si.source_kind = 'semantic_profile'
                  AND si.embedding_model = %s
                WHERE uf.vault_id = %s AND uf.upload_status = 'complete'
                  AND si.id IS NULL
                  AND NOT EXISTS (
                    SELECT 1 FROM file_v2_records v2
                     WHERE v2.vault_id = uf.vault_id::text
                       AND v2.file_id = uf.id
                  )
                ORDER BY uf.created_at DESC LIMIT %s""",
            (LOCAL_EMBED_MODEL, vault_id, int(max_files)),
        )
        rows = list(cur.fetchall() or [])
        indexed = 0
        for row in rows:
            profile = build_semantic_profile_text(
                saved_name=row.get("saved_name"),
                asset_type=row.get("asset_type"),
                file_name=row.get("file_name"),
            )
            for kind, text in (
                ("file_name", row.get("file_name")),
                ("saved_name", row.get("saved_name")),
                ("asset_type", row.get("asset_type")),
                ("detected_service", row.get("detected_service")),
                ("semantic_profile", profile),
            ):
                if not text:
                    continue
                await upsert_uploaded_file_inline(
                    None, conn, vault_id, str(row["id"]),
                    kind, str(text), key=key,
                )
                indexed += 1
        return indexed
    finally:
        conn.close()
