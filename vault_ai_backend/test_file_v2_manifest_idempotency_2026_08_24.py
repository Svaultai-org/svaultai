"""Executable File V2 manifest retry/idempotency contract."""

import os

os.environ.setdefault("DATABASE_URL", "postgresql://fixture.invalid/test")

from fastapi import HTTPException
import pytest

from routes import file_v2_routes as routes


@pytest.fixture(autouse=True)
def _enable_new_file_path(monkeypatch):
    monkeypatch.setenv("VAULTAI_ZK_NEW_FILE_V2_ENABLED", "true")


class _Cursor:
    def __init__(self, store):
        self.store = store
        self.result = None

    def execute(self, sql, params):
        normalized = " ".join(sql.split()).lower()
        if normalized.startswith("select pg_advisory_xact_lock("):
            self.result = None
            return
        if normalized.startswith("select total_bytes, account_id from vaults"):
            self.result = (0, None)
            return
        if "as staged_bytes" in normalized:
            vault_id = params[0]
            pending = [row for row in self.store.values()
                       if row[0] == vault_id and not row[5]]
            self.result = (sum(int(row[2]) for row in pending), len(pending))
            return
        if normalized.startswith("insert into file_v2_records"):
            (file_id, vault_id, crypto, ciphertext, total, chunk, count,
             migrating, metadata_version) = params
            if file_id in self.store:
                self.result = None
            else:
                self.store[file_id] = (
                    str(vault_id), crypto, total, chunk, count,
                    migrating, metadata_version, ciphertext,
                )
                self.result = (file_id,)
            return
        if normalized.startswith("select 1 from file_v2_records"):
            (file_id, vault_id, crypto, total, chunk, count,
             migrating, metadata_version, ciphertext) = params
            row = self.store.get(file_id)
            self.result = (1,) if row and row == (
                str(vault_id), crypto, total, chunk, count,
                migrating, metadata_version, ciphertext,
            ) else None
            return
        raise AssertionError(f"unexpected SQL: {normalized}")

    def fetchone(self):
        return self.result


class _Connection:
    def __init__(self):
        self.store = {}
        self.commits = 0
        self.rollbacks = 0
        self._before = None

    def cursor(self):
        self._before = self.store.copy()
        return _Cursor(self.store)

    def commit(self):
        self.commits += 1
        self._before = None

    def rollback(self):
        self.rollbacks += 1
        if self._before is not None:
            self.store.clear()
            self.store.update(self._before)
        self._before = None

    def close(self):
        pass


def _manifest(total=3):
    return routes.Manifest(
        file_id="file-att-stable",
        crypto_version="client_mvk_v2",
        manifest_ciphertext="AQID",
        total_bytes=total,
        chunk_size=1024,
        chunk_count=1,
    )


def test_same_vault_same_logical_manifest_is_one_authoritative_row(monkeypatch):
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)

    principal = {"vault_id": "vault-a"}
    first = routes.create_manifest(_manifest(), principal)
    second = routes.create_manifest(_manifest(), principal)

    assert first == second
    assert list(connection.store) == ["file-att-stable"]
    assert connection.commits == 2


@pytest.mark.parametrize(
    "principal,total",
    [({"vault_id": "vault-b"}, 3), ({"vault_id": "vault-a"}, 4)],
)
def test_collision_cannot_rebind_or_change_manifest(
    monkeypatch, principal, total
):
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)
    routes.create_manifest(_manifest(), {"vault_id": "vault-a"})

    with pytest.raises(HTTPException) as raised:
        routes.create_manifest(_manifest(total=total), principal)
    assert raised.value.status_code == 409
    assert len(connection.store) == 1


def test_same_logical_manifest_with_different_ciphertext_is_conflict(monkeypatch):
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)
    routes.create_manifest(_manifest(), {"vault_id": "vault-a"})

    changed = _manifest().model_copy(update={"manifest_ciphertext": "BAUG"})
    with pytest.raises(HTTPException) as raised:
        routes.create_manifest(changed, {"vault_id": "vault-a"})
    assert raised.value.status_code == 409


def test_new_manifest_cannot_exceed_pending_byte_quota(monkeypatch):
    connection = _Connection()
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)
    monkeypatch.setattr(routes, "require_content_write", lambda _: None)
    monkeypatch.setattr(routes, "MAX_VAULT_BYTES", 2)
    with pytest.raises(HTTPException) as rejected:
        routes.create_manifest(_manifest(total=3), {"vault_id": "vault-a"})
    assert rejected.value.status_code == 413
    assert connection.store == {}
    assert connection.commits == 0 and connection.rollbacks == 1


def test_empty_manifests_cannot_bypass_pending_object_cap(monkeypatch):
    connection = _Connection()
    connection.store.update({
        f"pending-{i}": ("vault-a", "client_mvk_v2", 0, 1024, 0,
                         False, 1, b"encrypted")
        for i in range(routes.MAX_PENDING_V2_FILES)
    })
    monkeypatch.setattr(routes, "get_db", lambda: connection)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)
    monkeypatch.setattr(routes, "require_content_write", lambda _: None)
    empty = routes.Manifest(
        file_id="one-more", crypto_version="client_mvk_v2",
        manifest_ciphertext="AQID", total_bytes=0, chunk_size=1024,
        chunk_count=0,
    )
    with pytest.raises(HTTPException) as rejected:
        routes.create_manifest(empty, {"vault_id": "vault-a"})
    assert rejected.value.status_code == 413
    assert "one-more" not in connection.store


def test_extra_manifest_write_is_default_off_before_database(monkeypatch):
    monkeypatch.delenv("VAULTAI_ZK_LEGACY_FILE_EXTRA_STAGE_ENABLED", raising=False)
    monkeypatch.setattr(routes, "_enabled", lambda write=False: None)
    monkeypatch.setattr(
        routes, "require_content_write",
        lambda _: pytest.fail("billing database reached"),
    )
    monkeypatch.setattr(routes, "get_db", lambda: pytest.fail("database reached"))
    candidate = routes.Manifest(
        file_id="synthetic-legacy-extra",
        crypto_version="client_mvk_v2",
        manifest_ciphertext="AQID",
        total_bytes=3,
        chunk_size=1024,
        chunk_count=1,
        migrating_legacy=True,
        source_snapshot="A" * 43,
        migration_metadata_version=2,
    )
    with pytest.raises(HTTPException) as blocked:
        routes.create_manifest(candidate, {"vault_id": "vault-a"})
    assert blocked.value.status_code == 404
    assert blocked.value.detail == "file_v2_extra_stage_disabled"
