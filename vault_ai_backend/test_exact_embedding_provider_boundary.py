"""Vault-keyed local vectors preserve retrieval without provider disclosure."""

from __future__ import annotations

from unittest import mock

import pytest

import vault_embedding as embedding
import vault_embedding_worker as worker
import vault_understanding_search as search
from vault_ai_analysis_consent import trusted_cloud_analysis_turn


def test_private_embedding_never_calls_provider_even_under_chat_consent():
    client = mock.MagicMock()
    text = "File name: private ID | Names mentioned: A Person"
    with mock.patch("openai.OpenAI", return_value=client), \
         trusted_cloud_analysis_turn(
             "Send this file to OpenAI to analyze it.",
             session_id="session-1",
         ):
        vector = embedding.generate_embedding(text, key=b"vault-key-A")
    assert len(vector) == embedding.EMBEDDING_DIM
    assert embedding.cosine_similarity(vector, vector) == pytest.approx(1.0)
    client.embeddings.create.assert_not_called()


def test_local_vector_and_input_hash_are_vault_keyed():
    text = "Private Red Coat Photograph"
    first = embedding.generate_embedding(text, key=b"vault-key-A")
    repeat = embedding.generate_embedding(text, key=b"vault-key-A")
    second = embedding.generate_embedding(text, key=b"vault-key-B")
    assert first == repeat
    assert first != second
    assert embedding.hash_safe_input(text, key=b"vault-key-A") != \
        embedding.hash_safe_input(text, key=b"vault-key-B")
    with pytest.raises(embedding.EmbeddingError, match="local_embedding_key_required"):
        embedding.generate_embedding(text)


def test_queued_file_job_finishes_with_local_vector_and_no_provider_call():
    client = mock.MagicMock()
    captured = {}

    def capture_upsert(**kwargs):
        captured.update(kwargs)

    with mock.patch("openai.OpenAI", return_value=client), \
         mock.patch.object(worker, "_load_understanding_for_embedding", return_value=None), \
         mock.patch.object(worker, "_load_file_row_for_embedding", return_value={
             "file_name": "travel-note.txt", "extracted_text": "ciphertext",
             "extracted_text_encrypted": True, "extracted_text_version": 1,
         }), \
         mock.patch("vault_core.decrypt_message", return_value="flight to Paris"), \
         mock.patch.object(worker, "_lookup_cached_embedding", return_value=None), \
         mock.patch.object(worker, "_upsert_embedding_vector", side_effect=capture_upsert), \
         mock.patch("vault_analysis.complete_analysis_job", return_value=True), \
         mock.patch("vault_relationship_worker.enqueue_relationship_building"):
        assert worker._process_one_embedding_job(
            job={"job_id": "job-1", "file_id": "file-1"},
            vault_id="vault-1", key=b"vault-key-A",
        )
    assert len(captured["vector"]) == embedding.EMBEDDING_DIM
    assert captured["safe_input_hash"] != embedding.hash_safe_input(
        "File name: travel-note | Extracted text: flight to Paris",
    )
    client.embeddings.create.assert_not_called()


def test_search_ignores_old_provider_vector_and_keeps_filename_match():
    row = {
        "file_id": "file-1", "file_name": "canyon-notes.txt",
        "saved_name": "canyon-notes.txt", "content_type": "text/plain",
        "asset_type": "file", "embedding_status": "ready",
        "embedding_model": "openai:text-embedding-3-small",
        "embedding_vector_decoded": [1.0] * embedding.EMBEDDING_DIM,
    }
    client = mock.MagicMock()
    with mock.patch("openai.OpenAI", return_value=client), \
         mock.patch(
             "vault_understanding_search._fetch_search_rows",
             return_value=[row],
         ):
        result = search.search_vault_understanding(
            "vault-1", "canyon", key=b"vault-key-A",
        )
    assert [item["file_id"] for item in result["results"]] == ["file-1"]
    assert result["embedded_count"] == 0
    assert result["pending_embedding_count"] == 1
    assert result["semantic_available"] is True
    client.embeddings.create.assert_not_called()


def test_local_concept_match_recovers_related_financial_terms():
    key = b"vault-key-A"
    bank = embedding.generate_embedding("bank account statement", key=key)
    finance = embedding.generate_embedding("financial money", key=key)
    travel = embedding.generate_embedding("flight hotel itinerary", key=key)
    assert embedding.cosine_similarity(bank, finance) > \
        embedding.cosine_similarity(bank, travel)
