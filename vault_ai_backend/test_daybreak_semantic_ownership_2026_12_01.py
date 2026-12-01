"""Client semantic metadata cannot point at another vault's file or item."""

from __future__ import annotations

import base64
from pathlib import Path

import pytest
from fastapi import HTTPException

from routes import vault_ciphertext_write_routes as route


class _Cursor:
    def __init__(self, owner: str):
        self.owner = owner
        self.rowcount = 0
        self.sql = ""

    def execute(self, sql, params):
        self.sql = " ".join(sql.split())
        self.rowcount = int(params[-1] == self.owner)


class _Db:
    def __init__(self, owner: str):
        self.cur = _Cursor(owner)
        self.commits = 0
        self.rollbacks = 0

    def cursor(self):
        return self.cur

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        pass


@pytest.mark.parametrize("source", ["uploaded_file_id", "vault_item_id"])
def test_semantic_write_requires_source_owner(monkeypatch, source):
    db = _Db("vault-owner")
    monkeypatch.setattr(route, "get_db", lambda: db)
    monkeypatch.setattr(route, "require_content_write", lambda _: None)
    payload = route.SemanticIndexKeyedHashRequest(
        source_kind="semantic_profile", embedding=[0.1],
        keyed_content_hash=base64.urlsafe_b64encode(bytes(32)).decode().rstrip("="),
        **{source: "file-1" if source == "uploaded_file_id" else 1},
    )

    with pytest.raises(HTTPException) as rejected:
        route.semantic_index_keyed_hash_upsert(payload, {"vault_id": "vault-other"})
    assert rejected.value.status_code == 404
    assert db.commits == 0 and db.rollbacks == 1
    assert "SELECT" in db.cur.sql and "vault_id = %s" in db.cur.sql

    assert route.semantic_index_keyed_hash_upsert(
        payload, {"vault_id": "vault-owner"},
    ) == {"status": "ok"}
    assert db.commits == 1


def test_retrieval_requires_matching_index_and_file_vault():
    source = (Path(__file__).parent / "main.py").read_text()
    assert "JOIN uploaded_files uf ON uf.id = si.uploaded_file_id\n" \
           "                                            AND uf.vault_id = si.vault_id" in source
