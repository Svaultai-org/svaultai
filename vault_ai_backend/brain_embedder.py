

from __future__ import annotations

import logging
from typing import Optional


logger = logging.getLogger(__name__)


try:
    from vault_config import ai as _ai_cfg
    _a = _ai_cfg()
    EMBED_MODEL = "local:hmac-token-v1"
    EMBED_DIM = _a.embedding_dim
    MAX_INPUT_CHARS = _a.brain_query_embed_cap_chars
except Exception:
    EMBED_MODEL = "local:hmac-token-v1"
    EMBED_DIM = 1536
                                                                           
                                                                          
    MAX_INPUT_CHARS = 8000


async def embed_for_brain(
    openai_client,
    text: str,
    *, key: bytes | None = None,
) -> Optional[list[float]]:
    # Vault-keyed local vectors retain private semantic retrieval. A caller
    # without the active vault key gets lexical fallback; no provider call is
    # made under any consent context.
    del openai_client
    if not key or not isinstance(text, str) or not text.strip():
        return None
    from vault_embedding import generate_embedding
    return generate_embedding(text[:MAX_INPUT_CHARS], key=key)


def make_query_embed_fn(openai_client, *, key: bytes | None = None):


    async def _embed(text: str) -> Optional[list[float]]:
        return await embed_for_brain(openai_client, text, key=key)
    _embed.__svaultai_builtin__ = True
    return _embed


__all__ = [
    "EMBED_MODEL",
    "EMBED_DIM",
    "MAX_INPUT_CHARS",
    "embed_for_brain",
    "make_query_embed_fn",
]
