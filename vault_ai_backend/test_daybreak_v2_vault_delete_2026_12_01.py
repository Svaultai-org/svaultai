"""Deleting a vault also removes V2 rows without a vault foreign key."""

from __future__ import annotations

from pathlib import Path

import pytest

import vault_deletion_service as service


class _Cursor:
    def __init__(self, fail_table=None, account_id=None):
        self.fail_table = fail_table
        self.account_id = account_id
        self.queries = []
        self.rowcount = 0

    def execute(self, sql, params):
        self.queries.append((" ".join(sql.split()), params))
        if self.fail_table and f"DELETE FROM {self.fail_table} " in sql:
            raise RuntimeError("synthetic delete failure")
        self.rowcount = 1 if "DELETE FROM vaults" in sql else 0

    def fetchone(self):
        return (self.account_id,)


class _Db:
    def __init__(self, fail_table=None, account_id=None):
        self.cur = _Cursor(fail_table, account_id)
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


def test_v2_rows_deleted_in_parent_transaction(monkeypatch):
    db = _Db()
    monkeypatch.setattr(service, "get_db", lambda: db)
    assert service._delete_vault_row("vault-1") is True
    assert db.commits == 1 and db.rollbacks == 0
    sql = [query for query, _ in db.cur.queries]
    assert sql == [
        "DELETE FROM vaults WHERE vault_id = %s RETURNING account_id",
        "DELETE FROM file_v2_records WHERE vault_id = %s",
        "DELETE FROM wallet_backup_v2_records WHERE vault_id = %s",
        "DELETE FROM wallet_v2_records WHERE vault_id = %s",
    ]
    assert all(params == ("vault-1",) for _, params in db.cur.queries)


def test_v2_cleanup_failure_rolls_back_parent_delete(monkeypatch):
    db = _Db("wallet_v2_records")
    monkeypatch.setattr(service, "get_db", lambda: db)
    with pytest.raises(RuntimeError):
        service._delete_vault_row("vault-1")
    assert db.commits == 0 and db.rollbacks == 1


def test_parent_delete_reconciles_surviving_account_in_transaction(monkeypatch):
    import storage_quota

    db = _Db(account_id="account-1")
    synced = []
    monkeypatch.setattr(service, "get_db", lambda: db)
    monkeypatch.setattr(storage_quota, "sync_account_storage_total",
                        lambda cursor, account: synced.append((cursor, account)))
    assert service._delete_vault_row("vault-1") is True
    assert synced == [(db.cur, "account-1")]
    assert db.commits == 1


def test_v2_parent_guard_is_additive_and_covers_all_three_tables():
    migration = (Path(__file__).parent / "migrations" / "versions" /
                 "0063_v2_vault_parent_write_guard.py").read_text()
    assert "FOR KEY SHARE" in migration
    for table in service._V2_TABLES_WITHOUT_VAULT_FK:
        assert f'"{table}"' in migration
