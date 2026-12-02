"""Synthetic proof and atomic source-coverage checks for metadata migration."""

import base64
import sqlite3
from unittest import mock

import pytest
from fastapi import HTTPException, Response

from routes import auth_zk_routes, vault_metadata_migration_routes as migration


VAULT = "00000000-0000-4000-8000-000000000001"
PRINCIPAL = {"vault_id": VAULT, "token_id": "00000000-0000-4000-8000-000000000002"}
ENVELOPE = base64.urlsafe_b64encode(b"\x01" + b"n" * 12 + b"t" * 16).decode().rstrip("=")


class _Cursor:
    def __init__(self, db):
        self.db = db
        self.rowcount = 0

    def execute(self, sql, params=()):
        result = self.db.execute(
            sql.replace("xmin::text", "row_version").replace("%s", "?"),
            params,
        )
        self.rowcount = result.rowcount
        return result


class _Connection:
    def __init__(self):
        self.db = sqlite3.connect(":memory:")
        self.db.execute(
            "CREATE TABLE notifications (id INTEGER PRIMARY KEY, vault_id TEXT, "
            "row_version TEXT NOT NULL DEFAULT '1', "
            "title TEXT, body TEXT, metadata TEXT, title_ciphertext BLOB, "
            "body_ciphertext BLOB, metadata_ciphertext BLOB)"
        )
        self.db.execute(
            "INSERT INTO notifications(id,vault_id,title,body) VALUES (1,?,?,?)",
            (VAULT, "synthetic title", "synthetic body"),
        )
        self.db.commit()

    def cursor(self, **_kwargs):
        return _Cursor(self.db)

    def commit(self):
        self.db.commit()

    def rollback(self):
        self.db.rollback()

    def close(self):
        pass


def _apply(conn, ciphertext, *, row_version="1"):
    payload = migration.ApplyBatchRequest(
        table="notifications", zk_proof_token="synthetic-proof",
        rows=[migration.ApplyBatchRow(
            row_id=1, row_version=row_version, ciphertext=ciphertext,
        )],
    )
    with mock.patch.object(migration, "get_db", return_value=conn), mock.patch.object(
        migration, "consume_recent_zk_proof_on_cursor"
    ):
        return migration.apply_batch(payload, PRINCIPAL)


def test_stolen_session_cannot_read_plaintext_without_opaque_proof():
    conn = mock.MagicMock()
    payload = migration.NextBatchRequest(zk_proof_token="invalid-proof")
    with mock.patch.object(migration, "get_db", return_value=conn), mock.patch.object(
        migration, "require_recent_zk_proof_on_cursor",
        side_effect=HTTPException(status_code=401, detail="wrong proof"),
    ):
        with pytest.raises(HTTPException) as error:
            migration.next_batch(payload, Response(), PRINCIPAL)
    assert error.value.status_code == 401
    conn.cursor.return_value.execute.assert_not_called()
    conn.close.assert_called_once()


def test_file_repair_requires_fresh_proof_before_reading_labels():
    conn = mock.MagicMock()
    payload = migration.NextBatchRequest(zk_proof_token="invalid-proof")
    with mock.patch.object(migration, "get_db", return_value=conn), mock.patch.object(
        migration, "require_recent_zk_proof_on_cursor",
        side_effect=HTTPException(status_code=401, detail="wrong proof"),
    ):
        with pytest.raises(HTTPException) as error:
            migration.file_repair_next(payload, Response(), PRINCIPAL)
    assert error.value.status_code == 401
    conn.cursor.return_value.execute.assert_not_called()
    conn.close.assert_called_once()


def test_file_repair_requires_fresh_proof_before_writing_labels():
    conn = mock.MagicMock()
    payload = migration.FileRepairApplyRequest(
        zk_proof_token="invalid-proof",
        rows=[migration.FileRepairRow(
            row_id="synthetic-file", row_version="42",
            ciphertext={"file_name_ciphertext": ENVELOPE},
            existing_ciphertext={},
        )],
    )
    with mock.patch.object(migration, "get_db", return_value=conn), mock.patch.object(
        migration, "consume_recent_zk_proof_on_cursor",
        side_effect=HTTPException(status_code=401, detail="wrong proof"),
    ):
        with pytest.raises(HTTPException) as error:
            migration.file_repair_apply(payload, PRINCIPAL)
    assert error.value.status_code == 401
    conn.cursor.return_value.execute.assert_not_called()
    conn.rollback.assert_called_once()
    conn.close.assert_called_once()


def test_proof_read_requires_session_binding_and_live_slot():
    cursor = mock.MagicMock()
    with mock.patch.object(auth_zk_routes, "_recent_proof_belongs_to_session",
                           return_value=False):
        with pytest.raises(HTTPException):
            auth_zk_routes.require_recent_zk_proof_on_cursor(
                "synthetic-proof", PRINCIPAL, cursor,
            )
    cursor.execute.assert_not_called()
    with mock.patch.object(auth_zk_routes, "_recent_proof_belongs_to_session",
                           return_value=True):
        cursor.fetchone.return_value = None
        with pytest.raises(HTTPException):
            auth_zk_routes.require_recent_zk_proof_on_cursor(
                "synthetic-proof", PRINCIPAL, cursor,
            )
        cursor.fetchone.return_value = (1,)
        auth_zk_routes.require_recent_zk_proof_on_cursor(
            "synthetic-proof", PRINCIPAL, cursor,
        )
    assert "vault_zk_login_slots" in cursor.execute.call_args.args[0]


def test_stolen_session_cannot_apply_ciphertext_without_opaque_proof():
    conn = _Connection()
    payload = migration.ApplyBatchRequest(
        table="notifications", zk_proof_token="invalid-proof",
        rows=[migration.ApplyBatchRow(row_id=1, ciphertext={
            "title_ciphertext": ENVELOPE, "body_ciphertext": ENVELOPE,
        })],
    )
    with mock.patch.object(migration, "get_db", return_value=conn), mock.patch.object(
        migration, "consume_recent_zk_proof_on_cursor",
        side_effect=HTTPException(status_code=401, detail="wrong proof"),
    ):
        with pytest.raises(HTTPException) as error:
            migration.apply_batch(payload, PRINCIPAL)
    assert error.value.status_code == 401
    assert conn.db.execute("SELECT title,body FROM notifications").fetchone() == (
        "synthetic title", "synthetic body",
    )


def test_partial_ciphertext_does_not_erase_other_source_fields():
    conn = _Connection()
    result = _apply(conn, {"title_ciphertext": ENVELOPE})
    assert (result.applied, result.skipped) == (0, 1)
    row = conn.db.execute(
        "SELECT title,body,title_ciphertext,body_ciphertext FROM notifications"
    ).fetchone()
    assert row == ("synthetic title", "synthetic body", None, None)


def test_complete_ciphertext_clears_only_covered_source_fields():
    conn = _Connection()
    result = _apply(conn, {
        "title_ciphertext": ENVELOPE, "body_ciphertext": ENVELOPE,
    })
    assert (result.applied, result.skipped) == (1, 0)
    row = conn.db.execute(
        "SELECT title,body,title_ciphertext,body_ciphertext FROM notifications"
    ).fetchone()
    assert row == (None, None, b"\x01" + b"n" * 12 + b"t" * 16,
                   b"\x01" + b"n" * 12 + b"t" * 16)


def test_malformed_ciphertext_cannot_clear_plaintext():
    conn = _Connection()
    with pytest.raises(HTTPException) as error:
        _apply(conn, {"title_ciphertext": "AQ", "body_ciphertext": ENVELOPE})
    assert error.value.status_code == 400
    assert conn.db.execute("SELECT title,body FROM notifications").fetchone() == (
        "synthetic title", "synthetic body",
    )


def test_old_client_without_source_version_cannot_clear_plaintext():
    conn = _Connection()
    result = _apply(conn, {
        "title_ciphertext": ENVELOPE, "body_ciphertext": ENVELOPE,
    }, row_version=None)
    assert (result.applied, result.skipped) == (0, 1)
    assert conn.db.execute(
        "SELECT title,body,title_ciphertext,body_ciphertext FROM notifications"
    ).fetchone() == ("synthetic title", "synthetic body", None, None)


def test_changed_same_shape_source_cannot_be_erased():
    conn = _Connection()
    # The owner edits a still-populated field after next-batch. This is the
    # race that a NULL/non-NULL shape check alone cannot detect.
    conn.db.execute(
        "UPDATE notifications SET body='new synthetic body', row_version='2' "
        "WHERE id=1"
    )
    conn.db.commit()
    result = _apply(conn, {
        "title_ciphertext": ENVELOPE, "body_ciphertext": ENVELOPE,
    }, row_version="1")
    assert (result.applied, result.skipped) == (0, 1)
    assert conn.db.execute(
        "SELECT title,body,title_ciphertext,body_ciphertext FROM notifications"
    ).fetchone() == ("synthetic title", "new synthetic body", None, None)
