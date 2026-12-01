"""Orphan cleanup requires an explicit-deletion tombstone and write guards."""

import hashlib

import pytest

from scripts import purge_tombstoned_v2_orphans as cleanup


class _Db:
    def __init__(self, *, tombstone=True, guard=True,
                 tombstone_reason="user_requested",
                 version="0066_extracted_text_quota"):
        self.version = version
        self.guard = guard
        self.rows = {name: [] for name in cleanup.TABLES}
        self.rows["file_v2_records"] = [("synthetic-deleted-vault", 2)]
        self.tombstone = tombstone
        self.tombstone_reason = tombstone_reason
        self.rowcount = 0
        self.result = []
        self.commits = 0
        self.rollbacks = 0
        self.deletes = 0

    def cursor(self):
        return self

    def execute(self, sql, _params=None):
        self.rowcount = 0
        if "FROM alembic_version" in sql:
            self.result = [(self.version,)]
        elif "FROM pg_trigger" in sql:
            self.result = [(len(cleanup.TABLES) if self.guard else 0,)]
        elif "FROM vault_deletion_tombstones" in sql:
            digest = hashlib.sha256(b"synthetic-deleted-vault").hexdigest()
            self.result = [(digest,)] if (
                self.tombstone
                and self.tombstone_reason in _params[0]
            ) else []
        else:
            for table in cleanup.TABLES:
                if f"FROM {table} t" in sql:
                    if sql.lstrip().startswith("DELETE"):
                        self.deletes += 1
                        self.rowcount = sum(count for _vault, count in self.rows[table])
                        self.rows[table] = []
                    else:
                        self.result = list(self.rows[table])
                    return
            raise AssertionError(sql)

    def fetchone(self):
        return self.result[0]

    def fetchall(self):
        return self.result

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        pass


def test_dry_run_has_no_delete_and_apply_needs_exact_inventory(monkeypatch):
    db = _Db()
    monkeypatch.setattr(cleanup, "get_db", lambda: db)
    observed = cleanup.run(apply=False, expected_records=None,
                           expected_vaults=None, expected_digest=None)
    assert observed["orphan_records"] == 2
    assert observed["orphan_vaults"] == 1
    assert observed["applied"] is False
    assert db.deletes == 0 and db.commits == 0

    with pytest.raises(RuntimeError, match="inventory changed"):
        cleanup.run(apply=True, expected_records=3, expected_vaults=1,
                    expected_digest=observed["inventory_sha256"])
    assert db.deletes == 0

    applied = cleanup.run(
        apply=True, expected_records=2, expected_vaults=1,
        expected_digest=observed["inventory_sha256"],
    )
    assert applied["applied"] is True
    assert db.deletes == 1 and db.commits == 1
    assert all(not records for records in db.rows.values())


def test_unmatched_orphan_and_missing_guard_never_delete(monkeypatch):
    db = _Db(tombstone=False)
    monkeypatch.setattr(cleanup, "get_db", lambda: db)
    with pytest.raises(RuntimeError, match="without explicit-deletion"):
        cleanup.run(apply=False, expected_records=None,
                    expected_vaults=None, expected_digest=None)
    assert db.deletes == 0

    db.tombstone = True
    db.guard = False
    db.version = "0062_beneficiary_pending_upgrade_binding"
    observed = cleanup.run(apply=False, expected_records=None,
                           expected_vaults=None, expected_digest=None)
    with pytest.raises(RuntimeError, match="parent-write guard"):
        cleanup.run(
            apply=True, expected_records=2, expected_vaults=1,
            expected_digest=observed["inventory_sha256"],
        )
    assert db.deletes == 0


def test_explicit_development_wipe_tombstone_is_eligible(monkeypatch):
    db = _Db(tombstone_reason="development_full_user_wipe")
    monkeypatch.setattr(cleanup, "get_db", lambda: db)
    observed = cleanup.run(apply=False, expected_records=None,
                           expected_vaults=None, expected_digest=None)
    assert observed["orphan_records"] == 2
    assert db.deletes == 0

    db.tombstone_reason = "unpaid_inactive_6_months"
    with pytest.raises(RuntimeError, match="without explicit-deletion"):
        cleanup.run(apply=False, expected_records=None,
                    expected_vaults=None, expected_digest=None)
    assert db.deletes == 0
