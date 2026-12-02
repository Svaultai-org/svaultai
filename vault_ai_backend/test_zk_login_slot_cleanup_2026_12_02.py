"""Abandoned OPAQUE slots expire even when no further login occurs."""

from __future__ import annotations

import asyncio
import os
import sys
import threading
from types import SimpleNamespace

import pytest
import psycopg2

import zk_login_slot_cleanup as cleanup


class _Cursor:
    def __init__(self, rows, *, fail=False):
        self.rows = rows
        self.fail = fail
        self.rowcount = 0
        self.commands = []

    def __enter__(self):
        return self

    def __exit__(self, *_args):
        return False

    def execute(self, sql, params=None):
        self.commands.append((sql, params))
        if "DELETE FROM vault_zk_login_slots" in sql:
            if self.fail:
                raise RuntimeError("synthetic database failure")
            self.rowcount = self.rows.pop(0)


class _Connection:
    def __init__(self, rows, *, fail=False):
        self.rows = rows
        self.fail = fail
        self.cursors = []
        self.commits = 0
        self.rollbacks = 0
        self.closed = False

    def cursor(self):
        cur = _Cursor(self.rows, fail=self.fail)
        self.cursors.append(cur)
        return cur

    def commit(self):
        self.commits += 1

    def rollback(self):
        self.rollbacks += 1

    def close(self):
        self.closed = True


def test_sweep_commits_bounded_batches_and_filters_expired_slots(monkeypatch):
    conn = _Connection([128, 4])
    monkeypatch.setitem(sys.modules, "vault_core", SimpleNamespace(get_db=lambda: conn))

    assert cleanup.sweep_expired_login_slots() == 132
    assert conn.commits == 2
    assert conn.rollbacks == 0
    assert conn.closed
    for cur in conn.cursors:
        query, params = cur.commands[1]
        assert "WHERE expires_at <= NOW()" in query
        assert "FOR UPDATE SKIP LOCKED" in query
        assert params == (cleanup.SLOT_SWEEP_BATCH_SIZE,)


def test_sweep_rolls_back_and_releases_connection_on_failure(monkeypatch):
    conn = _Connection([], fail=True)
    monkeypatch.setitem(sys.modules, "vault_core", SimpleNamespace(get_db=lambda: conn))

    with pytest.raises(RuntimeError, match="synthetic database failure"):
        cleanup.sweep_expired_login_slots()
    assert conn.commits == 0
    assert conn.rollbacks == 1
    assert conn.closed


@pytest.mark.asyncio
async def test_shutdown_waits_for_running_sweep(monkeypatch):
    started = threading.Event()
    release = threading.Event()
    finished = threading.Event()

    def slow_sweep():
        started.set()
        release.wait(timeout=2)
        finished.set()
        return 0

    monkeypatch.setattr(cleanup, "sweep_expired_login_slots", slow_sweep)
    task = asyncio.create_task(cleanup.run_expired_login_slot_cleanup())
    assert await asyncio.to_thread(started.wait, 2)
    task.cancel()
    await asyncio.sleep(0)
    assert not task.done()
    release.set()
    with pytest.raises(asyncio.CancelledError):
        await asyncio.wait_for(task, timeout=2)
    assert finished.is_set()


@pytest.mark.asyncio
async def test_database_error_retries_on_next_interval(monkeypatch):
    calls = []
    second_run = asyncio.Event()

    def flaky_sweep():
        calls.append(1)
        if len(calls) == 1:
            raise RuntimeError("synthetic database outage")
        second_run.set()
        return 0

    monkeypatch.setattr(cleanup, "sweep_expired_login_slots", flaky_sweep)
    monkeypatch.setattr(cleanup, "SLOT_SWEEP_INTERVAL_SECONDS", 0.01)
    task = asyncio.create_task(cleanup.run_expired_login_slot_cleanup())
    await asyncio.wait_for(second_run.wait(), timeout=2)
    task.cancel()
    with pytest.raises(asyncio.CancelledError):
        await task
    assert len(calls) >= 2


@pytest.mark.skipif(
    not os.getenv("TEST_DATABASE_URL"),
    reason="disposable PostgreSQL TEST_DATABASE_URL required",
)
def test_postgres_sweep_deletes_expired_but_preserves_live(monkeypatch):
    # A temporary table shadows the production name in this session. No
    # existing vault rows are read or changed, even if the DSN is mis-set.
    conn = psycopg2.connect(os.environ["TEST_DATABASE_URL"])

    class _Lease:
        def cursor(self):
            return conn.cursor()

        def commit(self):
            conn.commit()

        def rollback(self):
            conn.rollback()

        def close(self):
            pass

    try:
        with conn.cursor() as cur:
            cur.execute(
                "CREATE TEMP TABLE vault_zk_login_slots ("
                "slot_id TEXT PRIMARY KEY, expires_at TIMESTAMPTZ NOT NULL)"
            )
            cur.executemany(
                "INSERT INTO vault_zk_login_slots VALUES "
                "(%s, NOW() - INTERVAL '1 second')",
                [(f"expired-{i}",) for i in range(130)],
            )
            cur.execute(
                "INSERT INTO vault_zk_login_slots VALUES "
                "('live', NOW() + INTERVAL '90 seconds')"
            )
        conn.commit()
        monkeypatch.setitem(
            sys.modules, "vault_core", SimpleNamespace(get_db=lambda: _Lease()),
        )
        assert cleanup.sweep_expired_login_slots() == 130
        with conn.cursor() as cur:
            cur.execute("SELECT slot_id FROM vault_zk_login_slots")
            assert cur.fetchall() == [("live",)]
    finally:
        conn.close()
