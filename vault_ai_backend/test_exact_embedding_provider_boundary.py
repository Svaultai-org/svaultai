"""Background file text remains local until exact provider approval exists."""

from __future__ import annotations

from unittest import mock

import pytest

import vault_embedding as embedding
import vault_embedding_worker as worker
import vault_understanding_search as search
from vault_ai_analysis_consent import trusted_cloud_analysis_turn


def test_standing_file_consent_cannot_send_embedding_packet():
    client = mock.MagicMock()
    with mock.patch("openai.OpenAI", return_value=client), \
         trusted_cloud_analysis_turn(
             "Send this file to OpenAI to analyze it.",
             session_id="session-1",
         ), pytest.raises(
             embedding.EmbeddingError,
             match="exact_embedding_approval_required",
         ):
        embedding.generate_embedding(
            "File name: private ID | Names mentioned: A Person | "
            "Extracted text: private canary"
        )
    client.embeddings.create.assert_not_called()


def test_cloud_embedding_job_stays_queued_without_exact_preview():
    with mock.patch(
        "vault_analysis.claim_next_analysis_job",
        side_effect=AssertionError("cloud job was claimed"),
    ) as claim, mock.patch(
        "vault_embedding.uses_default_cloud_embedding_engine",
        return_value=True,
    ):
        report = worker.drain_file_embedding(
            vault_id="vault-1", key=b"x" * 32,
        )
    assert report["processed"] == 0
    assert report["deferred_reason"] == "exact_embedding_approval_required"
    claim.assert_not_called()


def test_file_name_search_remains_available_without_provider_embedding():
    row = {
        "file_id": "file-1", "file_name": "canyon-notes.txt",
        "saved_name": "canyon-notes.txt",
        "content_type": "text/plain", "asset_type": "file",
        "embedding_status": "pending",
    }
    client = mock.MagicMock()
    with mock.patch("openai.OpenAI", return_value=client), \
         mock.patch(
             "vault_understanding_search._fetch_search_rows",
             return_value=[row],
         ):
        result = search.search_vault_understanding(
            "vault-1", "canyon", key=b"x" * 32,
        )
    assert [item["file_id"] for item in result["results"]] == ["file-1"]
    assert result["semantic_available"] is False
    assert "awaiting semantic indexing" in search.format_search_reply(
        query="canyon", results=result["results"],
        pending_count=result["pending_count"],
        pending_embedding_count=result["pending_embedding_count"],
        semantic_available=result["semantic_available"],
    )
    client.embeddings.create.assert_not_called()
