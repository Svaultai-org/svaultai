

from __future__ import annotations

import logging
from typing import Optional


logger = logging.getLogger(__name__)


try:
    from vault_config import ai as _ai_cfg
    _a = _ai_cfg()
    EMBED_MODEL = _a.embedding_model
    EMBED_DIM = _a.embedding_dim
    MAX_INPUT_CHARS = _a.brain_query_embed_cap_chars
except Exception:
    EMBED_MODEL = "text-embedding-3-small"
    EMBED_DIM = 1536
                                                                           
                                                                          
    MAX_INPUT_CHARS = 8000


async def embed_for_brain(
    openai_client,
    text: str,
) -> Optional[list[float]]:
    # Chunk text and follow-up questions can be decrypted vault evidence.
    # No exact owner preview/one-use approval exists for this path. Retrieval
    # continues through local lexical and structured evidence matching.
    del openai_client, text
    return None


def make_query_embed_fn(openai_client):


    async def _embed(text: str) -> Optional[list[float]]:
        return await embed_for_brain(openai_client, text)
    return _embed


__all__ = [
    "EMBED_MODEL",
    "EMBED_DIM",
    "MAX_INPUT_CHARS",
    "embed_for_brain",
    "make_query_embed_fn",
]
