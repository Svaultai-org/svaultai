"""Metadata search uses a vault-keyed local model and isolates old rows."""

from __future__ import annotations

import asyncio
from pathlib import Path
from unittest import mock

import semantic_embedder as semantic
from routes import semantic_search_routes as routes
from vault_ai_analysis_consent import trusted_cloud_analysis_turn


def test_metadata_embedding_never_calls_provider_even_with_broad_consent():
    client = mock.Mock()
    client.embeddings.create = mock.AsyncMock(
        side_effect=AssertionError("provider received private metadata"),
    )
    with mock.patch.object(semantic, "is_enabled", return_value=True), \
         trusted_cloud_analysis_turn(
             "Send these search results to OpenAI to summarize them."
         ):
        first = asyncio.run(semantic.embed_text(
            client, "passport for Alice", key=b"vault-key-A",
        ))
        second = asyncio.run(semantic.embed_text(
            client, "passport for Alice", key=b"vault-key-B",
        ))
    assert len(first) == semantic.EMBED_DIM
    assert first != second
    client.embeddings.create.assert_not_awaited()


def test_metadata_write_binds_model_and_hash_to_vault_key():
    conn = mock.MagicMock()
    with mock.patch.object(semantic, "is_enabled", return_value=True):
        asyncio.run(semantic.upsert_uploaded_file_inline(
            None, conn, "vault-1", "file-1", "file_name",
            "private-passport.pdf", key=b"vault-key-A",
        ))
    sql, params = conn.cursor.return_value.__enter__.return_value.execute.call_args.args
    assert "embedding_model" in sql
    assert params[4] == semantic.LOCAL_EMBED_MODEL
    assert params[5] == semantic.content_hash(
        "private-passport.pdf", key=b"vault-key-A",
    )
    assert params[5] != semantic.content_hash("private-passport.pdf")
    assert len(params[3]) == semantic.EMBED_DIM


def test_search_route_requires_active_key_and_filters_old_model():
    conn = mock.MagicMock()
    conn.cursor.return_value.fetchall.return_value = []
    cache = mock.MagicMock()
    cache.get.return_value = b"vault-key-A"
    with mock.patch.object(routes, "is_enabled", return_value=True), \
         mock.patch.object(semantic, "is_enabled", return_value=True), \
         mock.patch.object(routes, "get_cache", return_value=cache), \
         mock.patch.object(routes, "_rate_limit_query"), \
         mock.patch.object(routes, "get_db", return_value=conn):
        result = asyncio.run(routes.semantic_query(
            routes.SemanticQueryRequest(query="my passport"),
            request=None,
            principal={"vault_id": "vault-1", "token_id": "session-1"},
        ))
    assert result == {"results": []}
    sql, params = conn.cursor.return_value.execute.call_args.args
    assert "embedding_model = %s" in sql
    assert semantic.LOCAL_EMBED_MODEL in params
    assert sql.count("%s") == len(params)


def test_gradual_reindex_excludes_v2_files_and_uses_local_key():
    conn = mock.MagicMock()
    conn.cursor.return_value.fetchall.return_value = [{
        "id": "file-1", "file_name": "passport.pdf",
        "saved_name": "Travel ID", "asset_type": "id_document",
        "detected_service": None,
    }]
    with mock.patch.object(semantic, "is_enabled", return_value=True), \
         mock.patch.object(semantic, "get_db", return_value=conn), \
         mock.patch.object(
             semantic, "upsert_uploaded_file_inline",
             new_callable=mock.AsyncMock,
         ) as upsert:
        count = asyncio.run(semantic.reindex_local_metadata_for_vault(
            vault_id="vault-1", key=b"vault-key-A",
        ))
    assert count == 4
    sql, params = conn.cursor.return_value.execute.call_args.args
    assert "NOT EXISTS" in sql and "file_v2_records" in sql
    assert params[0] == semantic.LOCAL_EMBED_MODEL
    assert all(call.kwargs["key"] == b"vault-key-A" for call in upsert.call_args_list)


def test_migration_preserves_old_vectors_and_adds_model_discriminator():
    source = (
        Path(__file__).parent / "migrations" / "versions"
        / "0085_local_semantic_index_model.py"
    ).read_text()
    assert 'down_revision = "0084_provider_search_approval"' in source
    assert "ADD COLUMN embedding_model" in source
    assert "DELETE FROM semantic_index" not in source
