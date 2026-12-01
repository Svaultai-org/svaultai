"""A rotated network address cannot reset an approved media spend budget."""

from unittest.mock import patch

import pytest
from fastapi import HTTPException

from rate_limit_backend import InMemoryRateLimitBackend, RateLimitDecision
from vault_private_media_budget import (
    CALLS_PER_HOUR, BUCKET, enforce_private_media_provider_budget,
)


def test_provider_budget_is_global_to_vault_not_ip():
    backend = InMemoryRateLimitBackend()
    with patch("vault_private_media_budget.get_rate_limit_backend",
               return_value=backend):
        # This helper accepts no IP and all routes call it with the trusted
        # principal vault ID after the one-use ticket was spent.
        for _ in range(CALLS_PER_HOUR):
            enforce_private_media_provider_budget("vault-one")
        with pytest.raises(HTTPException) as exc:
            enforce_private_media_provider_budget("vault-one")
        assert exc.value.status_code == 429
        assert exc.value.headers["Retry-After"]
        enforce_private_media_provider_budget("vault-two")


def test_provider_budget_fails_closed_if_redis_is_unavailable():
    class Unavailable:
        def check_and_increment(self, **kwargs):
            assert kwargs["bucket"] == BUCKET
            return RateLimitDecision(
                allowed=False, remaining=0, reset_in_seconds=0,
                backend_unavailable=True,
            )
    with patch("vault_private_media_budget.get_rate_limit_backend",
               return_value=Unavailable()):
        with pytest.raises(HTTPException) as exc:
            enforce_private_media_provider_budget("vault-one")
        assert exc.value.status_code == 503


def test_production_rejects_process_local_budget(monkeypatch):
    monkeypatch.setenv("VAULTAI_ENV", "production")
    backend = InMemoryRateLimitBackend()
    with patch("vault_private_media_budget.get_rate_limit_backend",
               return_value=backend):
        with pytest.raises(HTTPException) as exc:
            enforce_private_media_provider_budget("vault-one")
        assert exc.value.status_code == 503
        assert exc.value.detail == "private_media_budget_unavailable"
