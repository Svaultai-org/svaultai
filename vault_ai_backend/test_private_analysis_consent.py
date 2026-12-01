"""Private vault evidence is provider-local only after an explicit turn."""

import asyncio
from unittest import mock

from vault_ai_analysis_consent import explicit_cloud_analysis_consent
from vault_file_read_composer import compose_file_read_answer
from vault_inspection_tools import read_image_with_vision


def test_consent_requires_anchored_affirmative_command():
    assert explicit_cloud_analysis_consent(
        "Send this file to OpenAI to analyze it."
    )
    assert explicit_cloud_analysis_consent(
        "Send these search results to OpenAI to summarize them."
    )
    assert not explicit_cloud_analysis_consent(
        "Do not send this file to OpenAI to analyze it."
    )
    assert not explicit_cloud_analysis_consent(
        "What is in the file? Send this file to OpenAI to analyze it."
    )
    assert not explicit_cloud_analysis_consent("What is in the file?")


def test_file_read_default_returns_local_preview_without_provider_call():
    with mock.patch(
        "vault_ai_provider.chat_complete_with_fallback",
        side_effect=AssertionError("provider called without consent"),
    ):
        reply = asyncio.run(compose_file_read_answer(
            user_question="What is in this file?",
            vault_id="synthetic-vault",
            file_id="synthetic-file",
            file_name="notes.txt",
            extracted_text="Private synthetic note for preview",
            authorized_unlocked=True,
        ))
    assert "Private synthetic note for preview" in reply
    assert "OpenAI" in reply


def test_image_default_does_not_fetch_or_send_bytes():
    with mock.patch(
        "vault_inspection_tools._fetch_file_row",
        side_effect=AssertionError("private file fetched before consent"),
    ):
        result = read_image_with_vision(
            vault_id="synthetic-vault", key=b"x" * 32,
            file_id="synthetic-image", question="Who is in this photo?",
        )
    assert "cloud_analysis_consent_required" in result
