"""Provider intent prompts keep vault-derived labels and prior text local."""

import json

import pytest

from vault_chat_brain import run_chat_brain
from vault_chat_pending_action import _read_memory_login_draft
from vault_chat_semantic_decider import build_prompt
from vault_chat_turn_snapshot import (
    ActiveEntitySafeView, HistoryTurn, TurnSnapshot,
)


def test_v1_provider_prompt_omits_private_labels_and_old_turns():
    service = "PrivateServiceCanary"
    pending = _read_memory_login_draft(
        "synthetic-vault-123", {"pending_login_draft": {
            "service": service, "ts": 100.0,
        }}, now=101.0,
    )
    assert pending is not None
    assert service.lower() in pending.target_label.lower()
    assert service.lower() not in pending.action_id

    entity = ActiveEntitySafeView(
        entity_type="login",
        display_label="PrivateLabelCanary",
        is_multi=True,
        allowed_actions=("show",),
        candidates=(
            {"id": "a1" * 16, "service": "PrivateCandidateCanary"},
            {"id": "PrivateNonOpaqueIdCanary"},
        ),
        query="PrivateQueryCanary",
    )
    snapshot = TurnSnapshot(
        vault_id="synthetic-vault-123", session_id="synthetic-session",
        turn_id="synthetic-turn", vault_name="PrivateVaultNameCanary",
        reply_language="en", user_message="show the second one",
        now=101.0, pending_action=pending, active_entity=entity,
        recent_turns=(HistoryTurn(
            role="assistant", text="Password: PrivateOldTurnCanary", ts=100.0,
        ),),
        tool_names=(), conversation_digest="PrivateDigestCanary",
    )

    assert snapshot.active_entity.candidates[0]["service"] == "PrivateCandidateCanary"
    prompt = json.dumps(build_prompt(snapshot), ensure_ascii=False)
    for private in (
        service, "PrivateLabelCanary", "PrivateCandidateCanary",
        "PrivateNonOpaqueIdCanary", "PrivateQueryCanary",
        "PrivateVaultNameCanary", "PrivateOldTurnCanary",
        "PrivateDigestCanary",
    ):
        assert private not in prompt
    assert "a1" * 16 in prompt
    assert pending.action_id in prompt


@pytest.mark.asyncio
async def test_exact_follow_up_replays_same_session_turn_locally(monkeypatch):
    async def forbidden_decider(_snapshot):
        raise AssertionError("prior turn text must not reach the intent provider")

    monkeypatch.setattr("vault_chat_brain._decider_mod.decide", forbidden_decider)
    memory = {"recent_turns": [
        {"session_id": "other-session", "role": "assistant",
         "text": "Other session secret", "ts": 100.0},
        {"session_id": "current-session", "role": "user",
         "text": "Show my private item", "ts": 101.0},
        {"session_id": "current-session", "role": "assistant",
         "text": "I found your private item", "ts": 102.0},
    ]}
    result = await run_chat_brain(
        vault_id="synthetic-vault", session_id="current-session",
        turn_id="synthetic-turn", vault_name="", reply_language="en",
        user_message="What did you just say?", memory=memory,
    )
    assert result.handled
    assert result.tool == "local_recent_recall"
    assert result.reply_text == "I found your private item"

    result = await run_chat_brain(
        vault_id="synthetic-vault", session_id="current-session",
        turn_id="synthetic-turn-2", vault_name="", reply_language="en",
        user_message="What did I just ask you?", memory=memory,
    )
    assert result.reply_text == "Show my private item"


@pytest.mark.asyncio
async def test_local_recall_does_not_replay_unbound_old_session_turns():
    result = await run_chat_brain(
        vault_id="synthetic-vault", session_id="current-session",
        turn_id="synthetic-turn", vault_name="", reply_language="en",
        user_message="Repeat your last answer", memory={"recent_turns": [
            {"role": "assistant", "text": "Older unbound content", "ts": 1.0},
        ]},
    )
    assert result.handled
    assert "Older unbound content" not in result.reply_text

    no_session = await run_chat_brain(
        vault_id="synthetic-vault", session_id=None,
        turn_id="synthetic-turn-2", vault_name="", reply_language="en",
        user_message="Repeat your last answer", memory={"recent_turns": [
            {"session_id": None, "role": "assistant",
             "text": "Unbound content", "ts": 2.0},
        ]},
    )
    assert "Unbound content" not in no_session.reply_text
