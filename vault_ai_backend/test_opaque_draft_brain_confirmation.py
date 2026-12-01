"""The v1 chat brain cannot consume a client-owned generated login draft."""

from types import SimpleNamespace

import vault_credential_draft as drafts
from vault_chat_decision_router import _confirm_save_credential_draft


def test_v1_text_confirmation_preserves_opaque_draft():
    drafts._reset_store_for_test()
    created = drafts.store_draft(
        vault_id="synthetic-vault",
        service_name="Example",
        username="synthetic-user",
        password="synthetic-password",
        opaque_server_storage=True,
    )

    result = _confirm_save_credential_draft(
        snapshot=SimpleNamespace(vault_id="synthetic-vault"),
        key=b"x" * 32,
        memory={},
    )

    assert result.handled is True
    assert result.metadata["action"] == "client_finalize_required"
    assert "Tap Save" in result.reply_text
    stored = drafts.get_draft(
        vault_id="synthetic-vault", draft_id=created.draft_id,
    )
    assert stored is not None
    assert stored.opaque_server_storage is True
    assert stored.password == ""
