"""Brain retrieval and old-vector migration stay in the keyed local space."""

from __future__ import annotations

import asyncio
from unittest import mock

import vault_brain_indexer as indexer
import vault_brain_retrieval as retrieval


def _fake_conn(rows):
    conn = mock.MagicMock()
    conn.cursor.return_value.fetchall.return_value = rows
    return conn


def test_brain_semantic_queries_filter_old_provider_model():
    for query in (
        lambda: retrieval._semantic_search(
            vault_id="vault-1", vector=[1.0, 0.0],
            top_k=4, min_similarity=0.2,
        ),
        lambda: retrieval._semantic_search_per_file(
            vault_id="vault-1", vector=[1.0, 0.0],
            per_file_cap=2, candidate_limit=4, min_similarity=0.2,
        ),
    ):
        conn = _fake_conn([])
        with mock.patch("vault_core.get_db", return_value=conn):
            assert query() == []
        sql, params = conn.cursor.return_value.execute.call_args.args
        assert "embedding_model = %s" in sql
        assert indexer.EMBED_MODEL in params
        assert sql.count("%s") == len(params)


def test_reindex_one_file_uses_local_keyed_embedder():
    conn = mock.MagicMock()
    conn.cursor.return_value.fetchone.return_value = ("file-1",)
    with mock.patch("vault_core.get_db", return_value=conn), \
         mock.patch.object(
             indexer, "index_chunks_for_file",
             new_callable=mock.AsyncMock,
             return_value=indexer.IndexerReport(chunks_embedded=1),
         ) as index:
        report = asyncio.run(indexer.reindex_stale_chunks_for_vault(
            vault_id="vault-1", key=b"vault-key-A",
        ))
    assert report.chunks_embedded == 1
    sql, params = conn.cursor.return_value.execute.call_args.args
    assert "embedding_model IS DISTINCT FROM %s" in sql
    assert params == ("vault-1", indexer.EMBED_MODEL)
    kwargs = index.call_args.kwargs
    assert kwargs["file_id"] == "file-1"
    vector = asyncio.run(kwargs["embed_fn"]("bank statement"))
    assert len(vector) == indexer.EMBEDDING_DIM
