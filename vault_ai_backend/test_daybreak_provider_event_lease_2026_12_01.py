"""A crashed provider event can be reclaimed without stale completion."""

from __future__ import annotations

from pathlib import Path

import pytest
from fastapi import HTTPException

import billing_entitlements as ledger
from routes import provider_billing_routes as routes


class _EventDb:
    def __init__(self):
        self.outcome = None
        self.token = None
        self.expired = False
        self.result = None
        self.commits = 0

    def cursor(self):
        return self

    def execute(self, sql, params):
        compact = " ".join(sql.lower().split())
        if compact.startswith("insert into provider_event_log"):
            assert "claim_expires_at <= now()" in compact
            assert "excluded.signature_verified = true" in compact
            assert "returning claim_token" in compact
            new_token = params[5]
            if self.outcome in (None, "error") or (
                self.outcome == "processing" and self.expired
            ):
                self.outcome = "processing"
                self.token = new_token
                self.expired = False
                self.result = (new_token,)
            else:
                self.result = None
        elif compact.startswith("update provider_event_log"):
            assert "claim_token = %s and outcome = 'processing'" in compact
            outcome, _error, _source, _event_id, token = params
            if self.outcome == "processing" and token == self.token:
                self.outcome = outcome
                self.result = (1,)
            else:
                self.result = None
        elif compact.startswith("select outcome = 'processing'"):
            self.result = (self.outcome == "processing" and not self.expired,)
        else:
            raise AssertionError(f"unexpected SQL: {compact}")

    def fetchone(self):
        return self.result

    def commit(self):
        self.commits += 1

    def rollback(self):
        pass

    def close(self):
        pass


def _claim():
    return ledger.claim_provider_event(
        source="google_play", event_id="synthetic-event",
        signature_verified=True, environment="production",
        sanitized_payload={"kind": "subscription"},
    )


def test_unexpired_duplicate_waits_but_crashed_claim_is_retried(monkeypatch):
    db = _EventDb()
    monkeypatch.setattr(ledger, "get_db", lambda: db)
    first = _claim()
    assert first and db.outcome == "processing"
    with pytest.raises(ledger.ProviderEventLeaseActiveError):
        _claim()
    db.expired = True
    second = _claim()
    assert second and second != first

    assert ledger.finish_provider_event(
        source="google_play", event_id="synthetic-event",
        claim_token=first, outcome="applied",
    ) is False
    assert db.outcome == "processing"
    assert ledger.finish_provider_event(
        source="google_play", event_id="synthetic-event",
        claim_token=second, outcome="applied",
    ) is True
    assert db.outcome == "applied" and _claim() is None


def test_error_event_remains_retryable(monkeypatch):
    db = _EventDb()
    monkeypatch.setattr(ledger, "get_db", lambda: db)
    first = _claim()
    assert ledger.finish_provider_event(
        source="google_play", event_id="synthetic-event",
        claim_token=first, outcome="error",
    ) is True
    assert _claim() != first


def test_route_returns_retryable_status_for_active_claim(monkeypatch):
    def active_claim(**_kwargs):
        raise ledger.ProviderEventLeaseActiveError("processing")

    monkeypatch.setattr(ledger, "claim_provider_event", active_claim)
    with pytest.raises(HTTPException) as caught:
        routes._claim_or_retry(source="google_play", event_id="synthetic-event")
    assert caught.value.status_code == 503
    assert caught.value.headers == {"Retry-After": "5"}


def test_lease_migration_adds_metadata_without_deleting_events():
    source = (Path(__file__).parent / "migrations" / "versions" /
              "0065_billing_event_lease.py").read_text()
    assert 'down_revision = "0064_solana_draft_message_commitment"' in source
    assert "ADD COLUMN claim_token TEXT" in source
    assert "ADD COLUMN claim_expires_at TIMESTAMPTZ" in source
    assert "ADD COLUMN claimed_at TIMESTAMPTZ" in source
    assert "ADD COLUMN attempt_count INTEGER NOT NULL DEFAULT 0" in source
    assert "DELETE FROM provider_event_log" not in source
