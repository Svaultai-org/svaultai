"""Search evidence must be reviewed exactly before provider egress."""

from __future__ import annotations

import asyncio

from fastapi import HTTPException
import pytest

import main
from vault_memory_answer_composer import provider_memory_packet
from vault_credential_files_composer import provider_credential_packet
from vault_provider_search_approval import packet_json


def test_memory_projection_omits_internal_ids_paths_and_secret_values():
    facts = {
        "vault_id": "vault-private", "user_question": "Find my tax file",
        "intent": "search_vault_content", "matching_file_count": 1,
        "matching_files": [{"file_id": "internal-id", "file_name": "tax.pdf"}],
        "evidence_chunks": [{
            "file_id": "internal-id", "chunk_id": "private-chunk",
            "relative_path": "private/folder", "file_name": "tax.pdf",
            "snippet": "approved excerpt", "score": 0.8,
        }],
        "verified_records": [{
            "file_id": "internal-id", "file_name": "tax.pdf",
            "service": "Tax service",
            "safe_fields": {"password": "do-not-send", "email": "secret@site"},
            "secret_fields_present": ["password"],
        }],
        "verified_record_count": 1,
        "coverage": {"total_files": 3, "analyzed_files": 2,
                     "is_complete": False, "legacy": {"tenant": "hidden"}},
    }
    packet = provider_memory_packet(facts)
    wire = packet_json(packet)
    for forbidden in (
        "vault-private", "internal-id", "private-chunk", "private/folder",
        "do-not-send", "secret@site", "hidden",
    ):
        assert forbidden not in wire
    assert "approved excerpt" in wire
    assert packet["allow_secret_reveal"] is False


def test_credential_projection_omits_paths_ids_and_raw_fields():
    facts = {
        "vault_id": "vault-private", "user_question": "Which logins?",
        "verified_file_count": 1, "total_records_across_files": 2,
        "verified_credential_files": [{
            "file_id": "internal-id", "relative_path": "private/folder",
            "file_name": "logins.txt", "safe_service_names": ["Service A"],
            "record_count": 2, "password": "do-not-send",
        }],
        "coverage": {"total_files": 1, "is_complete": True},
    }
    wire = packet_json(provider_credential_packet(facts))
    for forbidden in ("vault-private", "internal-id", "private/folder",
                      "do-not-send"):
        assert forbidden not in wire
    assert "Service A" in wire


def test_invalid_or_changed_ticket_never_calls_provider(monkeypatch):
    import vault_provider_search_approval as approval
    monkeypatch.setattr(approval, "enabled", lambda: True)
    monkeypatch.setattr(approval, "consume_approval", lambda **_kw: None)

    async def forbidden_provider(**_kwargs):
        raise AssertionError("provider received unapproved evidence")

    import vault_ai_provider
    monkeypatch.setattr(vault_ai_provider, "chat_complete_with_fallback",
                        forbidden_provider)
    request = main.ProviderEvidenceApprovalRequest(
        code="a" * 32, packet={"snippet": "private"},
    )
    with pytest.raises(HTTPException) as rejected:
        asyncio.run(main.approve_provider_evidence_endpoint.__wrapped__(
            request=None, payload=request,
            principal={"vault_id": "vault-a", "token_id": "session-a"},
        ))
    assert rejected.value.status_code == 409


def test_approved_packet_is_exact_provider_user_content(monkeypatch):
    import vault_provider_search_approval as approval
    import vault_ai_provider

    monkeypatch.setattr(approval, "enabled", lambda: True)
    packet = {"file_name": "chosen.txt", "snippet": "reviewed text"}
    observed = []

    def consume(**kwargs):
        assert kwargs == {
            "vault_id": "vault-a", "session_id": "session-a",
            "code": "a" * 32, "packet": packet,
        }
        return "memory_search"

    async def provider(**kwargs):
        observed.append(kwargs["messages"])
        return type("ProviderResult", (), {"content": "Grounded answer"})()

    monkeypatch.setattr(approval, "consume_approval", consume)
    monkeypatch.setattr(vault_ai_provider, "chat_complete_with_fallback",
                        provider)
    request = main.ProviderEvidenceApprovalRequest(
        code="a" * 32, packet=packet,
    )
    response = asyncio.run(main.approve_provider_evidence_endpoint.__wrapped__(
        request=None, payload=request,
        principal={"vault_id": "vault-a", "token_id": "session-a"},
    ))
    assert response.status_code == 200
    assert observed[0][1] == {
        "role": "user", "content": packet_json(packet),
    }


def test_private_approval_never_sends_plaintext_before_spend(monkeypatch):
    import vault_provider_search_approval as approval
    import vault_ai_provider
    monkeypatch.setattr(approval, "enabled", lambda: True)
    preview = '{"kind":"private_memory","local_result":"private QA"}'
    import hashlib
    digest = hashlib.sha256(preview.encode()).hexdigest()
    observed = []

    def issue(**kwargs):
        assert kwargs["digest"] == digest
        assert "private QA" not in repr(kwargs)
        observed.append("issue")
        return "b" * 32

    def consume(**kwargs):
        observed.append("consume")
        assert kwargs["preview_json"] == preview
        return ("private_memory", preview)

    async def provider(**kwargs):
        observed.append("provider")
        assert kwargs["messages"][1]["content"] == preview
        return type("ProviderResult", (), {"content": "Grounded QA"})()

    monkeypatch.setattr(approval, "issue_private_approval", issue)
    monkeypatch.setattr(approval, "consume_private_approval", consume)
    monkeypatch.setattr(vault_ai_provider, "chat_complete_with_fallback",
                        provider)
    issued = asyncio.run(main.authorize_private_evidence_endpoint.__wrapped__(
        request=None,
        payload=main.PrivateEvidenceIssueRequest(
            kind="private_memory", digest=digest, source_file_ids=[],
        ),
        principal={"vault_id": "vault-a", "token_id": "session-a"},
    ))
    assert issued.status_code == 200
    assert observed == ["issue"]
    approved = asyncio.run(main.approve_private_evidence_endpoint.__wrapped__(
        request=None,
        payload=main.PrivateEvidenceApprovalRequest(
            code="b" * 32, preview_json=preview,
        ),
        principal={"vault_id": "vault-a", "token_id": "session-a"},
    ))
    assert approved.status_code == 200
    assert observed == ["issue", "consume", "provider"]
