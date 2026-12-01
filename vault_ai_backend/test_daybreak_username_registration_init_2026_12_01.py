"""Registration-init cannot serve as a cheap username-membership oracle."""

from __future__ import annotations

import base64

import pytest
from fastapi import HTTPException

from routes import auth_zk_routes as zk
from vault_handle import to_display


def _b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).decode("ascii").rstrip("=")


def _payload(*, lookup: bytes = b"l" * 32) -> zk.ZkRegisterInitRequest:
    return zk.ZkRegisterInitRequest(
        vault_handle=to_display(b"h" * 15),
        ke1=_b64(b"client-registration-message"),
        username_lookup=_b64(lookup),
    )


def test_existing_and_unused_name_take_identical_init_path(monkeypatch):
    events = []
    monkeypatch.setattr(
        zk, "enforce_signup_rate_limit", lambda _request: events.append("rate"),
    )
    monkeypatch.setattr(
        zk, "get_db",
        lambda: (_ for _ in ()).throw(AssertionError("membership lookup at init")),
    )

    def opaque_start(ke1, credential_id):
        events.append(("opaque", ke1, credential_id))
        return b"same-opaque-response"

    monkeypatch.setattr(zk, "opaque_registration_start", opaque_start)
    paths = []
    for prior_account_exists in (False, True):
        events.clear()
        # An existing account is deliberately irrelevant to init: there is
        # no database read that can branch on this condition.
        response = zk._zk_register_init_sync(_payload(), object())
        paths.append((prior_account_exists, response.model_dump(), list(events)))
    assert paths[0][1:] == paths[1][1:]
    assert paths[0][1] == {"ke2": _b64(b"same-opaque-response")}
    assert paths[0][2] == [
        "rate",
        ("opaque", b"client-registration-message", _b64(b"h" * 15).encode()),
    ]


def test_malformed_lookup_is_rejected_before_opaque(monkeypatch):
    monkeypatch.setattr(zk, "enforce_signup_rate_limit", lambda _request: None)
    monkeypatch.setattr(
        zk, "opaque_registration_start",
        lambda *_args: (_ for _ in ()).throw(AssertionError("must not start")),
    )
    with pytest.raises(HTTPException) as error:
        zk._zk_register_init_sync(_payload(lookup=b"short"), object())
    assert error.value.status_code == 400
