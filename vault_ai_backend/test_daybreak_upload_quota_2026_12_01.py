"""Account-wide upload reservations include all vaults and pending V2 files."""

from __future__ import annotations

import asyncio
import sys
from types import SimpleNamespace

import pytest
from fastapi import HTTPException

import billing
from routes import chunked_upload_routes as route
from storage_quota import account_usage_for_update, pending_v2_staging


MIB = 1024 * 1024


class _Cursor:
    def __init__(self, db):
        self.db = db
        self.result = None
        self.sql = []

    def execute(self, sql, params):
        compact = " ".join(sql.lower().split())
        self.sql.append(compact)
        if compact.startswith("select total_bytes, account_id from vaults"):
            self.result = {"total_bytes": self.db.vault_used,
                           "account_id": self.db.account_id}
        elif compact.startswith("select account_id from accounts"):
            self.result = {"account_id": self.db.account_id}
        elif "as staged_bytes" in compact:
            self.result = {"staged_bytes": self.db.staged,
                           "staged_files": self.db.staged_files}
        elif compact.startswith("select coalesce(sum(total_bytes)"):
            self.result = {"used": self.db.account_used}
        elif compact.startswith("insert into uploaded_files"):
            self.db.uploads += 1
            self.result = None
        elif compact.startswith("update vaults set total_bytes = total_bytes +"):
            self.db.vault_used += params[0]
            self.db.account_used += params[0]
            self.result = None
        elif compact.startswith("insert into account_storage_totals"):
            self.db.account_counter = params[1]
            self.result = None
        else:
            raise AssertionError(f"unexpected SQL: {compact}")

    def fetchone(self):
        return self.result


class _Db:
    def __init__(self, account_used, staged, limit):
        self.account_id = "synthetic-account"
        self.account_used = account_used
        self.account_counter = account_used
        self.vault_used = account_used
        self.staged = staged
        self.staged_files = int(staged > 0)
        self.limit = limit
        self.uploads = 0
        self.commits = 0
        self.rollbacks = 0
        self.cur = _Cursor(self)

    def cursor(self, **_):
        return self.cur

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        pass


def _init(db, monkeypatch):
    monkeypatch.setattr(route, "get_db", lambda: db)
    monkeypatch.setattr(route, "verify_vault_pin", lambda *_: None)
    monkeypatch.setattr(route, "_sweep_stale_uploads_for", lambda *_: None)
    monkeypatch.setattr(route, "issue_chunk_token",
                        lambda **_: ("synthetic-upload-token", 123))
    monkeypatch.setitem(sys.modules, "main", SimpleNamespace(
        _sanitize_relative_path=lambda value: value,
        _validate_import_id_for_upload=lambda *_: None,
    ))
    monkeypatch.setattr(billing, "get_entitlement", lambda _:
                        SimpleNamespace(used_bytes=db.account_counter,
                                        effective_limit_bytes=db.limit))
    payload = route.ChunkInitRequest(
        vault_name="synthetic", pin="000000", filename="synthetic.txt",
        filename_ciphertext="AQID", total_bytes=MIB, chunk_size=MIB,
    )
    return asyncio.run(route.upload_file_init(payload, {"vault_id": "synthetic-vault"}))


def test_chunk_init_rejects_account_used_plus_unfinished_v2(monkeypatch):
    db = _Db(account_used=MIB, staged=MIB // 2, limit=2 * MIB)
    db.vault_used = MIB // 4  # The rest belongs to another vault in the account.
    with pytest.raises(HTTPException) as rejected:
        _init(db, monkeypatch)
    assert rejected.value.status_code == 413
    assert db.uploads == 0 and db.commits == 0
    assert any("from accounts" in sql and "for update" in sql
               for sql in db.cur.sql)


def test_chunk_init_reserves_vault_and_account_in_one_commit(monkeypatch):
    db = _Db(account_used=MIB // 2, staged=MIB // 4, limit=2 * MIB)
    result = _init(db, monkeypatch)
    assert result["status"] == "initialized"
    assert db.uploads == 1 and db.commits == 1
    assert db.vault_used == MIB + MIB // 2
    assert db.account_counter == db.account_used == db.vault_used


def test_pending_v2_scope_and_account_lock(monkeypatch):
    db = _Db(account_used=MIB, staged=MIB // 2, limit=2 * MIB)
    monkeypatch.setattr(billing, "get_entitlement", lambda _:
                        SimpleNamespace(used_bytes=MIB,
                                        effective_limit_bytes=2 * MIB))
    assert account_usage_for_update(db.cur, db.account_id) == (2 * MIB, MIB)
    assert pending_v2_staging(db.cur, account_id=db.account_id) == (MIB // 2, 1)
    assert "join vaults v on v.vault_id::text = f.vault_id" in db.cur.sql[-1]


def test_aborting_chunk_upload_releases_account_reservation(monkeypatch):
    db = _Db(account_used=MIB, staged=0, limit=2 * MIB)

    class AbortCursor(_Cursor):
        def execute(self, sql, params):
            compact = " ".join(sql.lower().split())
            if compact.startswith("delete from uploaded_files"):
                self.result = {"file_size": MIB, "import_id": None}
                self.sql.append(compact)
            elif compact.startswith("update vaults set total_bytes = greatest"):
                db.vault_used -= MIB
                db.account_used -= MIB
                self.result = {"account_id": db.account_id}
                self.sql.append(compact)
            else:
                super().execute(sql, params)

    db.cur = AbortCursor(db)
    monkeypatch.setattr(route, "get_db", lambda: db)
    monkeypatch.setitem(sys.modules, "main", SimpleNamespace(
        _bump_import_batch_on_failure=lambda **_: None,
    ))
    result = asyncio.run(route._abort_pending_chunk_upload(
        vault_id="synthetic-vault", file_id="synthetic-file",
    ))
    assert result["status"] == "aborted"
    assert db.vault_used == db.account_used == db.account_counter == 0
    assert db.commits == 1 and db.rollbacks == 0
