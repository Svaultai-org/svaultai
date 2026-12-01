"""V2 file pages are stable, vault scoped, and read-only.

The database case uses only temporary tables in TEST_DATABASE_URL.
"""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timezone

os.environ.setdefault("DATABASE_URL", "postgresql://fixture.invalid/test")

import psycopg2
import pytest
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient

from routes import file_v2_routes


def test_file_list_cursor_round_trip_and_invalid_input():
    row = {
        "created_at": datetime(2026, 12, 1, 10, 5, 1, 123456, timezone.utc),
        "file_id": "synthetic-file",
    }
    cursor = file_v2_routes._file_list_cursor(row)
    assert file_v2_routes._parse_file_list_cursor(cursor) == (
        row["created_at"], row["file_id"]
    )
    for invalid in ("", "not-base64", "x" * 513):
        with pytest.raises(HTTPException) as error:
            file_v2_routes._parse_file_list_cursor(invalid)
        assert error.value.status_code == 400


def test_file_list_page_shape_and_cursor_scope_without_database(monkeypatch):
    at = datetime(2026, 12, 1, 10, 0, tzinfo=timezone.utc)
    rows = [
        {"file_id": "synthetic-3", "created_at": at},
        {"file_id": "synthetic-2", "created_at": at},
        {"file_id": "synthetic-1", "created_at": at},
    ]
    executed = []

    class FakeCursor:
        def execute(self, query, params):
            executed.append((query, params))

        def fetchall(self):
            return rows if len(executed) == 1 else rows[2:]

    class FakeConnection:
        closes = 0

        def cursor(self, **_):
            return FakeCursor()

        def close(self):
            self.closes += 1

    conn = FakeConnection()
    monkeypatch.setattr(file_v2_routes, "get_db", lambda: conn)
    monkeypatch.setattr(file_v2_routes, "_enabled", lambda write=False: None)

    first = file_v2_routes.list_files({"vault_id": "synthetic-vault"}, limit=2)
    assert [row["file_id"] for row in first["files"]] == [
        "synthetic-3", "synthetic-2",
    ]
    assert first["next_cursor"]
    second = file_v2_routes.list_files(
        {"vault_id": "synthetic-vault"}, limit=2,
        cursor=first["next_cursor"],
    )
    assert [row["file_id"] for row in second["files"]] == ["synthetic-1"]
    assert second["next_cursor"] is None
    assert executed[0][1] == ("synthetic-vault", 3)
    assert executed[1][1] == ("synthetic-vault", at, "synthetic-2", 3)
    assert "(created_at,file_id)<(%s,%s)" in executed[1][0]
    assert conn.closes == 2


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"), reason="disposable PostgreSQL required",
)
def test_v2_list_pages_cover_tied_timestamps_without_cross_vault_rows(monkeypatch):
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])
    vault_id = str(uuid.uuid4())
    other_vault_id = str(uuid.uuid4())

    class BorrowedConnection:
        commits = 0

        def cursor(self, *args, **kwargs):
            return conn.cursor(*args, **kwargs)

        def close(self):
            pass

    borrowed = BorrowedConnection()
    try:
        with conn.cursor() as cur:
            cur.execute("""
                CREATE TEMP TABLE file_v2_records (
                    file_id TEXT PRIMARY KEY, vault_id TEXT NOT NULL,
                    crypto_version TEXT NOT NULL, total_bytes BIGINT NOT NULL,
                    chunk_size INTEGER NOT NULL, chunk_count INTEGER NOT NULL,
                    lifecycle_state TEXT NOT NULL,
                    verification_state TEXT NOT NULL,
                    created_at TIMESTAMPTZ NOT NULL
                )
            """)
            cur.execute("""
                INSERT INTO file_v2_records VALUES
                    ('synthetic-4', %s, 'client_mvk_v2', 0, 1, 0,
                     'client_v2_ready', 'client_verified',
                     '2026-12-01T12:00:00Z'),
                    ('synthetic-3', %s, 'client_mvk_v2', 0, 1, 0,
                     'client_v2_ready', 'client_verified',
                     '2026-12-01T11:00:00Z'),
                    ('synthetic-2', %s, 'client_mvk_v2', 0, 1, 0,
                     'client_v2_ready', 'client_verified',
                     '2026-12-01T11:00:00Z'),
                    ('synthetic-1', %s, 'client_mvk_v2', 0, 1, 0,
                     'client_v2_ready', 'client_verified',
                     '2026-12-01T10:00:00Z'),
                    ('other-vault-file', %s, 'client_mvk_v2', 0, 1, 0,
                     'client_v2_ready', 'client_verified',
                     '2026-12-01T13:00:00Z')
            """, (vault_id, vault_id, vault_id, vault_id, other_vault_id))
        conn.commit()

        monkeypatch.setattr(file_v2_routes, "get_db", lambda: borrowed)
        monkeypatch.setattr(file_v2_routes, "_enabled", lambda write=False: None)
        app = FastAPI()
        app.include_router(file_v2_routes.router)
        app.dependency_overrides[file_v2_routes.verify_trusted_device] = (
            lambda: {"vault_id": vault_id}
        )
        with TestClient(app, raise_server_exceptions=False) as client:
            first = client.get("/vault/file-v2?limit=2")
            assert first.status_code == 200, first.text
            first_json = first.json()
            second = client.get(
                "/vault/file-v2",
                params={"limit": 2, "cursor": first_json["next_cursor"]},
            )
            assert second.status_code == 200, second.text
            second_json = second.json()
            old = client.get("/vault/file-v2")
            invalid = client.get("/vault/file-v2?limit=101")
            cursor_without_limit = client.get(
                "/vault/file-v2", params={"cursor": first_json["next_cursor"]}
            )

        assert [r["file_id"] for r in first_json["files"]] == [
            "synthetic-4", "synthetic-3",
        ]
        assert [r["file_id"] for r in second_json["files"]] == [
            "synthetic-2", "synthetic-1",
        ]
        assert second_json["next_cursor"] is None
        assert "next_cursor" not in old.json()
        assert len(old.json()["files"]) == 4
        assert invalid.status_code == 400
        assert cursor_without_limit.status_code == 400
        assert borrowed.commits == 0
        with conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM file_v2_records")
            assert cur.fetchone()[0] == 5
    finally:
        conn.close()
