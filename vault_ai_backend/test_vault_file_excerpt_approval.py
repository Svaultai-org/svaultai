"""Synthetic checks for the exact file-packet approval boundary."""

from __future__ import annotations

from unittest import mock

from vault_file_excerpt_approval import (
    approval_code_from_message, consume_approval, issue_approval,
    media_approval_from_message, packet_digest, packet_json,
    pending_file_id,
)


class _Cursor:
    def __init__(self, records):
        self.records = records
        self.result = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False

    def execute(self, sql, params=None):
        self.result = None
        if sql.startswith("DELETE"):
            for code, row in list(self.records.items()):
                if row["expired"]:
                    del self.records[code]
        elif sql.startswith("INSERT"):
            code, vault, session, file_id, digest = params
            self.records[code] = {
                "vault": vault, "session": session, "file": file_id,
                "digest": digest, "spent": False, "expired": False,
            }
        elif sql.startswith("SELECT"):
            code, vault, session = params
            row = self.records.get(code)
            if row and row["vault"] == vault and row["session"] == session \
                    and not row["spent"] and not row["expired"]:
                self.result = (row["file"],)
        elif sql.startswith("UPDATE"):
            code, vault, session, file_id, digest = params
            row = self.records.get(code)
            if row and row["vault"] == vault and row["session"] == session \
                    and row["file"] == file_id and row["digest"] == digest \
                    and not row["spent"] and not row["expired"]:
                row["spent"] = True
                self.result = (1,)

    def fetchone(self):
        return self.result


class _Connection:
    def __init__(self, records):
        self.records = records

    def cursor(self):
        return _Cursor(self.records)

    def commit(self):
        pass

    def close(self):
        pass


def test_exact_command_parser_rejects_other_turns():
    code = "a" * 32
    assert approval_code_from_message(f"Approve OpenAI excerpt {code}") == code
    assert approval_code_from_message(f"Please Approve OpenAI excerpt {code}") is None
    assert approval_code_from_message(f"Approve OpenAI excerpt {code} and more") is None
    assert approval_code_from_message("Approve OpenAI excerpt short") is None
    assert media_approval_from_message(
        f"Approve OpenAI image {code}: Describe the selected picture"
    ) == ("image", code, "Describe the selected picture", 0, "")
    assert media_approval_from_message(
        f"Approve OpenAI PDF pages {code}/2: Find the name"
    ) == ("pdf", code, "Find the name", 2, "")
    assert media_approval_from_message(
        f"Approve OpenAI image {code}: Find the photo "
        "[search=ZmluZCBteSBwaG90bw==]"
    ) == ("image", code, "Find the photo", 0, "find my photo")
    assert media_approval_from_message(
        f"Approve OpenAI image {code}: first\nsecond"
    ) is None


def test_preview_packet_hash_covers_every_provider_byte():
    packet = {"file_name": "private.txt", "excerpt": "silver cactus"}
    assert "silver cactus" in packet_json(packet)
    assert packet_digest(packet) != packet_digest({**packet, "excerpt": "red cactus"})
    assert packet_digest(packet) != packet_digest({**packet, "file_name": "x"})


def test_ticket_bound_to_vault_session_file_packet_and_single_use():
    records = {}
    packet = {"file_name": "x.txt", "excerpt": "silver cactus"}
    with mock.patch("vault_core.get_db", side_effect=lambda: _Connection(records)):
        code = issue_approval(
            vault_id="v1", session_id="s1", file_id="f1", packet=packet,
        )
        assert code is not None and len(code) == 32
        assert pending_file_id(vault_id="v1", session_id="s1", code=code) == "f1"
        assert pending_file_id(vault_id="v2", session_id="s1", code=code) is None
        assert pending_file_id(vault_id="v1", session_id="s2", code=code) is None
        assert not consume_approval(
            vault_id="v1", session_id="s1", file_id="f2",
            code=code, packet=packet,
        )
        assert not consume_approval(
            vault_id="v1", session_id="s1", file_id="f1",
            code=code, packet={**packet, "excerpt": "changed"},
        )
        assert consume_approval(
            vault_id="v1", session_id="s1", file_id="f1",
            code=code, packet=packet,
        )
        assert not consume_approval(
            vault_id="v1", session_id="s1", file_id="f1",
            code=code, packet=packet,
        )
        assert pending_file_id(vault_id="v1", session_id="s1", code=code) is None
        assert "silver cactus" not in repr(records)


def test_expired_ticket_cannot_be_used():
    records = {}
    packet = {"file_name": "x.txt", "excerpt": "private"}
    with mock.patch("vault_core.get_db", side_effect=lambda: _Connection(records)):
        code = issue_approval(
            vault_id="v1", session_id="s1", file_id="f1", packet=packet,
        )
        next(iter(records.values()))["expired"] = True
        assert pending_file_id(vault_id="v1", session_id="s1", code=code) is None
        assert not consume_approval(
            vault_id="v1", session_id="s1", file_id="f1",
            code=code, packet=packet,
        )
