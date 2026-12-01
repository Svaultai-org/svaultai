"""Synthetic proof that strict cutover reads no legacy request body."""

from __future__ import annotations

import asyncio
import json

import pytest
from fastapi import HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from unittest import mock

import main
from routes import auth_zk_routes
from routes.chunked_upload_routes import router as chunked_upload_router
from strict_raw_pin_ingress_gate import (
    FLAG_NAME, LEGACY_LOGIN_FLAG_NAME, LEGACY_ROUTES_FLAG_NAME,
    LEGACY_BENEFICIARY_FLAG_NAME, BENEFICIARY_PIN_ROUTES,
    LEGACY_PIN_ROUTES, RETIRED_PIN_SENDING_ROUTES,
    RETIRED_RAW_NAME_ROUTES,
    StrictRawPinIngressGate,
    is_legacy_pin_route, require_strict_private_client,
    legacy_pin_login_disabled, legacy_pin_routes_disabled,
    legacy_beneficiary_pin_routes_disabled,
    strict_raw_pin_ingress_enabled,
)


def _registered_pin_routes(routes) -> set[tuple[str, str]]:
    found = set()
    for route in routes:
        body_field = getattr(route, "body_field", None)
        model = getattr(body_field, "type_", None)
        if "pin" not in getattr(model, "model_fields", {}):
            continue
        found.update(
            (method, route.path)
            for method in getattr(route, "methods", ())
            if method in {"POST", "PATCH", "DELETE", "PUT"}
        )
    return found


def _concrete_path(template: str) -> str:
    return (template.replace("{file_id}", "synthetic-file")
            .replace("{import_id}", "synthetic-import")
            .replace("{job_id}", "synthetic-job"))


async def _probe(app, method: str, path: str, *, headers=(), query_string=b"",
                 body_payload=b'{"pin":"synthetic-pin"}'):
    reads = []
    starts = []
    bodies = []

    async def receive():
        reads.append(True)
        return {"type": "http.request", "body": body_payload,
                "more_body": False}

    async def send(message):
        if message["type"] == "http.response.start":
            starts.append(message)
        elif message["type"] == "http.response.body":
            bodies.append(message.get("body", b""))

    scope = {
        "type": "http", "method": method, "path": path,
        "root_path": "", "scheme": "https", "http_version": "1.1",
        "server": ("synthetic.example", 443), "client": ("127.0.0.1", 12345),
        "query_string": query_string, "headers": list(headers),
    }
    await app(scope, receive, send)
    return reads, starts, b"".join(bodies)


async def _inner(scope, receive, send):
    await receive()
    await send({"type": "http.response.start", "status": 200,
                "headers": []})
    await send({"type": "http.response.body", "body": b"passed"})


def test_manifest_matches_all_registered_pin_fields_and_form_parameters():
    actual = _registered_pin_routes(main.app.routes)
    actual |= _registered_pin_routes(chunked_upload_router.routes)
    assert len(LEGACY_PIN_ROUTES) == 64
    assert actual == LEGACY_PIN_ROUTES


def test_retired_signup_wire_is_fenced_before_body_read(monkeypatch):
    assert RETIRED_PIN_SENDING_ROUTES == {("POST", "/auth/signup")}
    monkeypatch.setenv(FLAG_NAME, "true")
    for path in ("/auth/signup", "/auth/signup/"):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), "POST", path,
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


def test_retired_readable_name_wire_is_fenced_before_body_read(monkeypatch):
    assert RETIRED_RAW_NAME_ROUTES == {("PATCH", "/vault/name")}
    monkeypatch.setenv(FLAG_NAME, "true")
    for path in ("/vault/name", "/vault/name/"):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), "PATCH", path,
            body_payload=b'{"vault_name":"private synthetic name"}',
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


@pytest.mark.parametrize("query,headers", [
    (b"vault_name=synthetic-name", ()),
    (b"input_vault%4Eame=synthetic-name", ()),
    (b"", ((b"x-vault-name", b"synthetic-name"),)),
    (b"", ((b"x-vaultname", b"synthetic-name"),)),
])
def test_strict_scope_rejects_structural_raw_name_before_body(
    monkeypatch, query, headers,
):
    monkeypatch.setenv(FLAG_NAME, "true")
    reads, starts, body = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/auth/zk-login-init",
        query_string=query, headers=headers,
        body_payload=b'{"opaque_message":"synthetic"}',
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]
    assert b"synthetic-name" not in body
    assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


def test_strict_scope_allows_name_words_in_user_values(monkeypatch):
    monkeypatch.setenv(FLAG_NAME, "true")
    reads, starts, body = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/vault/ciphertext/list",
        query_string=b"prompt=explain+vault_name+fields",
        headers=((b"x-description", b"a vault name in text"),),
        body_payload=b'{"question":"what is a vault_name field?"}',
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [200]
    assert body == b"passed"


def test_name_scope_fence_is_default_off_for_transition(monkeypatch):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    reads, starts, body = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/auth/zk-login-init",
        query_string=b"vaultName=synthetic-name",
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [200]
    assert body == b"passed"


@pytest.mark.parametrize(
    "method,template",
    sorted(LEGACY_PIN_ROUTES | RETIRED_PIN_SENDING_ROUTES |
           RETIRED_RAW_NAME_ROUTES),
)
def test_route_only_gate_rejects_old_pin_routes_without_reading_body(
    monkeypatch, method, template,
):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_LOGIN_FLAG_NAME, raising=False)
    monkeypatch.setenv(LEGACY_ROUTES_FLAG_NAME, "true")
    assert legacy_pin_routes_disabled() is True
    for suffix in ("", "/"):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method,
            _concrete_path(template) + suffix,
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


def test_route_only_gate_preserves_current_opaque_finalize(monkeypatch):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_LOGIN_FLAG_NAME, raising=False)
    monkeypatch.setenv(LEGACY_ROUTES_FLAG_NAME, "true")
    for headers in ((), ((b"x-svaultai-strict-pin-free-client", b"v1"),)):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), "POST",
            "/auth/zk-login-finalize", headers=headers,
        ))
        assert reads == [True]
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"
    require_strict_private_client(Request({
        "type": "http", "method": "POST", "path": "/auth/zk-login-finalize",
        "headers": [],
    }))


def test_integrated_route_only_gate_preserves_opaque_finalize(monkeypatch):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_LOGIN_FLAG_NAME, raising=False)
    monkeypatch.setenv(LEGACY_ROUTES_FLAG_NAME, "true")
    headers = (
        (b"origin", b"https://synthetic.example"),
        (b"content-type", b"application/json"),
    )
    reads, starts, body = asyncio.run(_probe(
        main.app, "POST", "/auth/login", headers=headers,
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]
    assert (b"access-control-allow-origin", b"https://synthetic.example") \
        in starts[0]["headers"]
    assert json.loads(body)["detail"]["code"] == "client_upgrade_required"

    # Invalid synthetic JSON reaches FastAPI validation and returns 422.
    # No database or OPAQUE cryptography is invoked in this test.
    reads, starts, _ = asyncio.run(_probe(
        main.app, "POST", "/auth/zk-login-finalize", headers=headers,
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [422]


def test_login_only_gate_blocks_pre_opaque_login_and_nothing_else(monkeypatch):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_ROUTES_FLAG_NAME, raising=False)
    monkeypatch.setenv(LEGACY_LOGIN_FLAG_NAME, "true")
    assert legacy_pin_login_disabled() is True
    for path in ("/auth/login", "/auth/login/"):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), "POST", path,
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
    for method, path in (
        ("POST", "/auth/zk-login-finalize"),
        ("POST", "/update-secure-item"),
        ("POST", "/auth/signup"),
        ("GET", "/auth/login"),
        ("POST", "/auth/login-extra"),
    ):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method, path,
        ))
        assert reads == [True]
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"


def test_new_flags_are_default_off_and_leave_strict_flag_unchanged(monkeypatch):
    for flag in (FLAG_NAME, LEGACY_ROUTES_FLAG_NAME, LEGACY_LOGIN_FLAG_NAME,
                 LEGACY_BENEFICIARY_FLAG_NAME):
        monkeypatch.delenv(flag, raising=False)
    assert strict_raw_pin_ingress_enabled() is False
    assert legacy_pin_routes_disabled() is False
    assert legacy_pin_login_disabled() is False
    assert legacy_beneficiary_pin_routes_disabled() is False
    reads, starts, _ = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/auth/login",
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [200]
    monkeypatch.setenv(FLAG_NAME, "true")
    monkeypatch.setenv(LEGACY_ROUTES_FLAG_NAME, "true")
    reads, starts, _ = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/auth/zk-login-finalize",
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]


def test_beneficiary_only_gate_blocks_old_routes_before_body_read(monkeypatch):
    for flag in (FLAG_NAME, LEGACY_ROUTES_FLAG_NAME, LEGACY_LOGIN_FLAG_NAME):
        monkeypatch.delenv(flag, raising=False)
    monkeypatch.setenv(LEGACY_BENEFICIARY_FLAG_NAME, "true")
    assert BENEFICIARY_PIN_ROUTES == {
        ("POST", f"/beneficiary/{action}") for action in (
            "create", "link", "list-mine", "list-inheritances",
            "request-transfer", "cancel-transfer", "claim-transfer", "delete",
        )
    }
    assert legacy_beneficiary_pin_routes_disabled() is True
    for method, path in sorted(BENEFICIARY_PIN_ROUTES):
        for suffix in ("", "/"):
            reads, starts, body = asyncio.run(_probe(
                StrictRawPinIngressGate(_inner), method, path + suffix,
            ))
            assert reads == []
            assert [start["status"] for start in starts] == [426]
            assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
            assert b"synthetic-pin" not in body
            assert (b"cache-control", b"no-store") in starts[0]["headers"]


def test_beneficiary_only_gate_preserves_private_routes_and_old_other_routes(
    monkeypatch,
):
    for flag in (FLAG_NAME, LEGACY_ROUTES_FLAG_NAME, LEGACY_LOGIN_FLAG_NAME):
        monkeypatch.delenv(flag, raising=False)
    monkeypatch.setenv(LEGACY_BENEFICIARY_FLAG_NAME, "true")
    for method, path in (
        ("POST", "/beneficiary/zk-create"),
        ("POST", "/beneficiary/zk-link"),
        ("POST", "/beneficiary/proof/list-mine"),
        ("POST", "/beneficiary/proof/delete"),
        ("POST", "/inheritance/access/request"),
        ("POST", "/memory/list"),
        ("POST", "/auth/login"),
        ("GET", "/beneficiary/create"),
        ("POST", "/beneficiary/create-extra"),
    ):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method, path,
        ))
        assert reads == [True]
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"


def test_beneficiary_gate_is_default_off_and_integrated_cors_stays_available(
    monkeypatch,
):
    for flag in (FLAG_NAME, LEGACY_ROUTES_FLAG_NAME, LEGACY_LOGIN_FLAG_NAME,
                 LEGACY_BENEFICIARY_FLAG_NAME):
        monkeypatch.delenv(flag, raising=False)
    reads, starts, body = asyncio.run(_probe(
        StrictRawPinIngressGate(_inner), "POST", "/beneficiary/claim-transfer",
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [200]
    assert body == b"passed"

    monkeypatch.setenv(LEGACY_BENEFICIARY_FLAG_NAME, "true")
    reads, starts, body = asyncio.run(_probe(
        main.app, "POST", "/beneficiary/claim-transfer", headers=(
            (b"origin", b"https://synthetic.example"),
            (b"content-type", b"application/json"),
        ),
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]
    assert (b"access-control-allow-origin", b"https://synthetic.example") \
        in starts[0]["headers"]
    assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


@pytest.mark.parametrize("method,path", sorted(BENEFICIARY_PIN_ROUTES))
def test_integrated_beneficiary_gate_blocks_unoffered_session_before_body(
    monkeypatch, method, path,
):
    """An older link can suppress the signed offer, but never reopen old PINs."""
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_ROUTES_FLAG_NAME, raising=False)
    monkeypatch.setenv(LEGACY_BENEFICIARY_FLAG_NAME, "true")
    reads, starts, body = asyncio.run(_probe(
        main.app, method, path, headers=(
            (b"authorization", b"Bearer synthetic-unoffered-session"),
            (b"content-type", b"application/json"),
        ),
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]
    assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
    assert b"synthetic-pin" not in body


@pytest.mark.parametrize("method,template", sorted(LEGACY_PIN_ROUTES))
def test_enabled_gate_rejects_each_route_before_body_read(
    monkeypatch, method, template,
):
    monkeypatch.setenv(FLAG_NAME, "true")
    for suffix in ("", "/"):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method,
            _concrete_path(template) + suffix,
            headers=(
                (b"content-type", b"multipart/form-data; boundary=synthetic")
                if template in ("/upload-file", "/name-file") else
                (b"content-type", b"application/json"),
                (b"authorization", b"Bearer invalid-one"),
                (b"authorization", b"Bearer invalid-two"),
            ),
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
        assert b"synthetic-pin" not in body
        assert (b"cache-control", b"no-store") in starts[0]["headers"]


def test_flag_is_default_off_and_preserves_all_legacy_route_dispatch(
    monkeypatch,
):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    assert strict_raw_pin_ingress_enabled() is False
    for method, template in sorted(LEGACY_PIN_ROUTES):
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method,
            _concrete_path(template),
        ))
        assert len(reads) == 1
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"


def test_gate_does_not_intercept_private_routes_or_other_methods(monkeypatch):
    monkeypatch.setenv(FLAG_NAME, "true")
    for method, path in (
        ("POST", "/vault/ciphertext/vault-items"),
        ("POST", "/chat/zk/general"),
        ("GET", "/auth/login"),
        ("OPTIONS", "/upload-file"),
    ):
        assert not is_legacy_pin_route(method, path)
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), method, path,
        ))
        assert len(reads) == 1
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"


def test_old_opaque_finalize_is_rejected_before_body_read(monkeypatch):
    monkeypatch.setenv(FLAG_NAME, "true")
    for path in ("/auth/zk-login-finalize", "/auth/zk-register-finalize"):
        for values in ((), (b"other",), (b"v1", b"v1")):
            reads, starts, body = asyncio.run(_probe(
                StrictRawPinIngressGate(_inner), "POST", path,
                headers=tuple(
                    (b"x-svaultai-strict-pin-free-client", value)
                    for value in values
                ),
            ))
            assert reads == []
            assert [start["status"] for start in starts] == [426]
            assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
        reads, starts, body = asyncio.run(_probe(
            StrictRawPinIngressGate(_inner), "POST", path,
            headers=((b"x-svaultai-strict-pin-free-client", b"v1"),),
        ))
        assert len(reads) == 1
        assert [start["status"] for start in starts] == [200]
        assert body == b"passed"


def test_integrated_middleware_order_keeps_cors_outside_strict_fence():
    classes = [entry.cls for entry in main.app.user_middleware]
    assert classes.index(CORSMiddleware) < classes.index(StrictRawPinIngressGate)


def test_integrated_body_limit_stays_inside_prebody_pin_fence(monkeypatch):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_ROUTES_FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_LOGIN_FLAG_NAME, raising=False)
    monkeypatch.setattr(main, "MAX_JSON_BODY_BYTES", 8)
    reads, starts, _ = asyncio.run(_probe(
        main.app, "POST", "/synthetic-unregistered-route",
        body_payload=b"synthetic-more-than-eight-bytes",
    ))
    assert reads == [True]
    assert [start["status"] for start in starts] == [413]

    monkeypatch.setenv(FLAG_NAME, "true")
    reads, starts, body = asyncio.run(_probe(
        main.app, "POST", "/auth/login",
        body_payload=b"synthetic-more-than-eight-bytes",
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [426]
    assert json.loads(body)["detail"]["code"] == "client_upgrade_required"


@pytest.mark.parametrize(("path", "feature_flag", "media_limit"), [
    ("/chat/zk/media", "VAULTAI_ZK_PRIVATE_MEDIA_ENABLED",
     "MAX_PRIVATE_MEDIA_BODY_BYTES"),
    ("/chat/zk/audio-video", "VAULTAI_ZK_PRIVATE_AUDIO_VIDEO_ENABLED",
     "MAX_PRIVATE_AV_BODY_BYTES"),
])
def test_disabled_media_route_rejects_large_body_before_route(
    monkeypatch, path, feature_flag, media_limit,
):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    monkeypatch.delenv(LEGACY_ROUTES_FLAG_NAME, raising=False)
    monkeypatch.delenv(feature_flag, raising=False)
    monkeypatch.setattr(main, "MAX_JSON_BODY_BYTES", 8)

    for headers, expected_reads in (
        (((b"content-length", b"9"),), []),
        ((), [True]),
    ):
        reads, starts, _ = asyncio.run(_probe(
            main.app, "POST", path, headers=headers, body_payload=b"123456789",
        ))
        assert reads == expected_reads
        assert [start["status"] for start in starts] == [413]

    monkeypatch.setenv(feature_flag, "true")
    assert main._request_body_limit(path) == getattr(main, media_limit)


def test_browser_preflight_accepts_strict_client_signal(monkeypatch):
    monkeypatch.setenv(FLAG_NAME, "true")
    reads, starts, _ = asyncio.run(_probe(
        main.app, "OPTIONS", "/auth/zk-login-finalize",
        headers=(
            (b"origin", b"https://synthetic.example"),
            (b"access-control-request-method", b"POST"),
            (b"access-control-request-headers",
             b"content-type,x-svaultai-strict-pin-free-client"),
        ),
    ))
    assert reads == []
    assert [start["status"] for start in starts] == [200]
    assert (b"access-control-allow-origin", b"https://synthetic.example") \
        in starts[0]["headers"]


def test_integrated_app_rejects_before_body_and_keeps_browser_upgrade_visible(
    monkeypatch,
):
    monkeypatch.setenv(FLAG_NAME, "true")
    for method, path, content_type in (
        ("POST", "/auth/login", b"application/json"),
        ("POST", "/auth/signup", b"application/json"),
        ("POST", "/auth/zk-login-finalize", b"application/json"),
        ("POST", "/auth/zk-register-finalize", b"application/json"),
        ("POST", "/upload-file", b"multipart/form-data; boundary=synthetic"),
        ("PATCH", "/manage/file", b"application/json"),
        ("DELETE", "/delete-file", b"application/json"),
        ("POST", "/files/synthetic-file/related", b"application/json"),
    ):
        reads, starts, body = asyncio.run(_probe(
            main.app, method, path,
            headers=((b"origin", b"https://synthetic.example"),
                     (b"content-type", content_type)),
        ))
        assert reads == []
        assert [start["status"] for start in starts] == [426]
        assert json.loads(body)["detail"]["code"] == "client_upgrade_required"
        assert (b"access-control-allow-origin", b"https://synthetic.example") \
            in starts[0]["headers"]


def _finalize_request(*values: bytes) -> Request:
    return Request({
        "type": "http", "method": "POST", "path": "/auth/zk-login-finalize",
        "headers": [(b"x-svaultai-strict-pin-free-client", value)
                    for value in values],
    })


def test_old_opaque_finalize_is_rejected_before_session_supersession(
    monkeypatch,
):
    monkeypatch.setenv(FLAG_NAME, "true")
    payload = auth_zk_routes.ZkLoginFinalizeRequest(
        slot_id="synthetic-slot", ke3="c3ludGhldGlj",
    )
    with mock.patch.object(auth_zk_routes, "_zk_login_connection") as db, \
         mock.patch.object(auth_zk_routes, "issue_session_token") as issue, \
         mock.patch.object(auth_zk_routes, "enforce_login_finalize_rate_limit") as rate:
        with pytest.raises(HTTPException) as exc:
            auth_zk_routes._zk_login_finalize_sync(
                payload, _finalize_request(),
            )
        assert exc.value.status_code == 426
        assert exc.value.detail["code"] == "client_upgrade_required"
        db.assert_not_called()
        issue.assert_not_called()
        rate.assert_not_called()
    # A duplicate or malformed client claim cannot pass the gate either.
    for values in ((b"v1", b"v1"), (b"other",), (b"V1",)):
        with pytest.raises(HTTPException) as exc:
            require_strict_private_client(_finalize_request(*values))
        assert exc.value.status_code == 426


def test_capable_client_header_is_only_checked_when_strict_flag_is_on(
    monkeypatch,
):
    monkeypatch.delenv(FLAG_NAME, raising=False)
    require_strict_private_client(_finalize_request())
    monkeypatch.setenv(FLAG_NAME, "true")
    require_strict_private_client(_finalize_request(b"v1"))

