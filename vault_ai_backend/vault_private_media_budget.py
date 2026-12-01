"""A vault-wide, fail-closed budget for approved private provider calls."""

from __future__ import annotations

from fastapi import HTTPException

from rate_limit_backend import get_rate_limit_backend


BUCKET = "private_media_provider"
CALLS_PER_HOUR = 12
WINDOW_SECONDS = 3600


def enforce_private_media_provider_budget(vault_id: str) -> None:
    """Count only valid, spent approvals; never key the budget by source IP."""
    if not vault_id:
        raise HTTPException(401, detail="session_required")
    try:
        decision = get_rate_limit_backend().check_and_increment(
            user_id=f"private_media:{vault_id}", bucket=BUCKET,
            limit_per_window=CALLS_PER_HOUR, window_seconds=WINDOW_SECONDS,
        )
    except Exception:
        raise HTTPException(
            503, detail="private_media_budget_unavailable",
            headers={"Retry-After": "2"},
        ) from None
    if decision.backend_unavailable:
        raise HTTPException(
            503, detail="private_media_budget_unavailable",
            headers={"Retry-After": "2"},
        )
    if not decision.allowed:
        retry = max(1, int(decision.reset_in_seconds))
        raise HTTPException(
            429, detail="private_media_budget_exceeded",
            headers={"Retry-After": str(retry)},
        )


__all__ = ["enforce_private_media_provider_budget"]
