"""Private chunk and query text must not reach a secondary provider sink."""

from __future__ import annotations

import ast
import asyncio
from pathlib import Path
from unittest import mock

from brain_embedder import embed_for_brain, make_query_embed_fn
from vault_ai_analysis_consent import trusted_cloud_analysis_turn


def test_brain_embedding_never_sends_chunk_under_broad_consent():
    client = mock.Mock()
    client.embeddings.create = mock.AsyncMock(
        side_effect=AssertionError("provider must not receive vault chunk"),
    )
    with trusted_cloud_analysis_turn(
        "Send these search results to OpenAI to summarize them."
    ):
        assert asyncio.run(embed_for_brain(
            client, "PIN=123456 private document chunk",
        )) is None
    client.embeddings.create.assert_not_awaited()


def test_query_embedding_factory_preserves_local_fallback():
    client = mock.Mock()
    client.embeddings.create = mock.AsyncMock(
        side_effect=AssertionError("provider must not receive query"),
    )
    fn = make_query_embed_fn(client)
    assert asyncio.run(fn("find my red coat recording")) is None
    client.embeddings.create.assert_not_awaited()


def test_brain_chunk_and_query_use_same_vault_keyed_local_space():
    client = mock.Mock()
    client.embeddings.create = mock.AsyncMock(
        side_effect=AssertionError("provider must not receive vault text"),
    )
    key = b"synthetic-vault-key"
    chunk = asyncio.run(embed_for_brain(
        client, "bank account statement", key=key,
    ))
    query = asyncio.run(make_query_embed_fn(client, key=key)(
        "money and finance",
    ))
    other_vault = asyncio.run(embed_for_brain(
        client, "bank account statement", key=b"other-key",
    ))
    from vault_embedding import cosine_similarity, EMBEDDING_DIM
    assert len(chunk) == len(query) == EMBEDDING_DIM
    assert chunk != other_vault
    assert cosine_similarity(chunk, query) > 0
    client.embeddings.create.assert_not_awaited()


def test_brain_embedder_logging_never_contains_plaintext():
    tree = ast.parse(
        (Path(__file__).parent / "brain_embedder.py").read_text(
            encoding="utf-8",
        ),
    )
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call):
            continue
        if not isinstance(node.func, ast.Attribute):
            continue
        if node.func.attr not in {
            "info", "warning", "error", "exception", "debug",
        }:
            continue
        assert all(
            not isinstance(arg, ast.JoinedStr)
            or all(
                not isinstance(value, ast.FormattedValue)
                or not isinstance(value.value, ast.Name)
                or value.value.id not in {"text", "payload", "input"}
                for value in arg.values
            )
            for arg in node.args
        )
