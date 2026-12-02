"""The online OPAQUE budget is bound to the resolved account identity."""

import pytest
from fastapi import HTTPException

import rate_limit_auth as auth
from rate_limit_backend import InMemoryRateLimitBackend, RateLimitDecision


VAULT = "11111111-1111-1111-1111-111111111111"
OTHER = "22222222-2222-2222-2222-222222222222"


def test_account_init_budget_survives_alias_and_source_rotation(monkeypatch):
    backend = InMemoryRateLimitBackend()
    monkeypatch.setattr(auth, "get_rate_limit_backend", lambda: backend)
    monkeypatch.setattr(auth, "LOGIN_ACCOUNT_LIMIT", 3)
    # Any handle or lookup alias that resolves to this vault calls the same
    # account check. Source address is deliberately absent from the key.
    for _ in range(3):
        auth.enforce_login_account_rate_limit(VAULT, phase="init")
    with pytest.raises(HTTPException) as caught:
        auth.enforce_login_account_rate_limit(VAULT, phase="init")
    assert caught.value.status_code == 429
    auth.enforce_login_account_rate_limit(OTHER, phase="init")


def test_finalize_budget_is_independent_and_rejects_distributed_guesses(monkeypatch):
    backend = InMemoryRateLimitBackend()
    monkeypatch.setattr(auth, "get_rate_limit_backend", lambda: backend)
    monkeypatch.setattr(auth, "LOGIN_ACCOUNT_LIMIT", 2)
    auth.enforce_login_account_rate_limit(VAULT, phase="init")
    auth.enforce_login_account_rate_limit(VAULT, phase="init")
    auth.enforce_login_account_rate_limit(VAULT, phase="finalize")
    auth.enforce_login_account_rate_limit(VAULT, phase="finalize")
    with pytest.raises(HTTPException) as caught:
        auth.enforce_login_account_rate_limit(VAULT, phase="finalize")
    assert caught.value.status_code == 429


def test_account_budget_fails_closed_if_redis_is_unavailable(monkeypatch):
    class Unavailable:
        def check_and_increment(self, **_kwargs):
            return RateLimitDecision(
                allowed=False, remaining=0, reset_in_seconds=2,
                backend_unavailable=True,
            )

    monkeypatch.setattr(auth, "get_rate_limit_backend", lambda: Unavailable())
    with pytest.raises(HTTPException) as caught:
        auth.enforce_login_account_rate_limit(VAULT, phase="finalize")
    assert caught.value.status_code == 503
    assert caught.value.detail["code"] == "auth_temporarily_unavailable"


@pytest.mark.parametrize("phase,vault_id", (("other", VAULT), ("init", "")))
def test_invalid_account_identity_never_reaches_backend(monkeypatch, phase, vault_id):
    monkeypatch.setattr(
        auth, "get_rate_limit_backend",
        lambda: (_ for _ in ()).throw(AssertionError("backend accessed")),
    )
    with pytest.raises(ValueError):
        auth.enforce_login_account_rate_limit(vault_id, phase=phase)
