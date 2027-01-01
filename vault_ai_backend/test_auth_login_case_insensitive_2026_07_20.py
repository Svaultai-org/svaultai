# Legacy sign-in must match the original vault name regardless of case.

from __future__ import annotations

import base64
import os
import unittest
import uuid
from datetime import datetime, timezone
from typing import Any, Optional
from unittest.mock import patch

# Test-only env before importing app code so module import succeeds.
os.environ.setdefault("VAULT_SESSION_SECRET", "x" * 48)
os.environ.setdefault("VAULTAI_ENV", "dev")
os.environ.setdefault("VAULTAI_DEVICE_GATE_DEV_DISABLE", "true")
# Force the auth-login rate limit backend to allow everything during
# tests. The default in-memory backend also allows plenty of hits,
# but explicit is better than relying on defaults.
os.environ.setdefault("VAULTAI_AUTH_LOGIN_LIMIT", "10000")

from fastapi import FastAPI
from fastapi.testclient import TestClient

import auth_local
from routes.auth_routes import router as auth_router, verify_session_token
from vault_handle import derive_username_lookup_v1, to_display as vault_handle_to_display
from vault_core import (
    KDF_LEGACY_ITERATIONS,
    PIN_VERIFIER_PLAINTEXT,
    derive_key,
    encrypt_message,
    generate_pin_salt,
)


class _FakeCursor:
    def __init__(self, db):
        self.db = db

    def execute(self, sql, params=()):
        query = " ".join(sql.lower().split())
        if query.startswith("select now()"):
            self.result = {"now": datetime.now(timezone.utc)}
        elif query.endswith("where username_lookup_v1 = %s"):
            lookup, = params
            assert isinstance(lookup, bytes) and len(lookup) == 32
            self.result = next((r for r in self.db.rows.values()
                                if r["username_lookup_v1"] == lookup), None)
        elif query.startswith("select vault_id, vault_handle, created_at from vaults where vault_id = %s"):
            self.result = self.db.rows.get(params[0])
        elif query.startswith("update vaults") and query.endswith("returning vault_id"):
            self.result = self.db.rows.get(params[0])
        else:
            raise AssertionError(f"Unexpected query: {query}")

    def fetchone(self):
        return self.result


class _FakeConn:
    def __init__(self, db: "_InMemoryVaults") -> None:
        self.db = db
        self._cursor = _FakeCursor(db)

    def cursor(self, *_args, **_kwargs) -> _FakeCursor:
        return self._cursor

    def commit(self) -> None: pass
    def rollback(self) -> None: pass
    def close(self) -> None: pass


class _InMemoryVaults:
    def __init__(self) -> None:
        self.rows: dict[str, dict[str, Any]] = {}

    def add_vault(
        self, *, vault_name: str, pin: str,
        iterations: int = KDF_LEGACY_ITERATIONS,
        display_username: Optional[str] = None,
        must_reset: bool = False,
        vault_handle: Optional[bytes] = None,
    ) -> str:
        pin_salt = generate_pin_salt()
        key = derive_key(pin, pin_salt, iterations=iterations)
        pin_verifier = encrypt_message(PIN_VERIFIER_PLAINTEXT, key)
        vault_id = str(uuid.uuid4())
        lookup = derive_username_lookup_v1(vault_name)
        if any(r["username_lookup_v1"] == lookup for r in self.rows.values()):
            raise ValueError("duplicate username lookup")
        self.rows[vault_id] = {
            "username_lookup_v1": lookup,
            "created_at": datetime.now(timezone.utc),
            "vault_id":            vault_id,
            "vault_name":          vault_name,
            "pin_salt":            pin_salt,
            "pin_verifier":        pin_verifier,
            "kdf_iterations":      iterations,
            "failed_pin_attempts": 0,
            "locked_until":        None,
            "must_reset":          must_reset,
            "display_username":    display_username,
            "vault_handle":        vault_handle,
            "created_at":          datetime.now(timezone.utc),
        }
        return vault_id


# TestClient harness


def _make_client(db: _InMemoryVaults) -> TestClient:
    app = FastAPI()
    app.include_router(auth_router)
    return TestClient(app)


class _AuthLoginTestBase(unittest.TestCase):
    def setUp(self) -> None:
        auth_local.reset_secret_for_tests()
        self.db = _InMemoryVaults()
        self.client = _make_client(self.db)
        def _fake_issue(*, vault_id, vault_name, device_id=None,
                        client_label, file_v2_reader_capable, ttl_hours=None):
            return {
                "token":      "test-token-" + vault_id[:8],
                "vault_id":   vault_id,
                "vault_name": vault_name,
                "expires_at": datetime.now(timezone.utc),
            }
        self._patches = [
            patch("routes.auth_routes.get_db", lambda: _FakeConn(self.db)),
            patch("vault_core.get_db", lambda: _FakeConn(self.db)),
            patch("routes.auth_routes.issue_session_token",
                  side_effect=_fake_issue),
        ]
        for p in self._patches:
            p.start()

    def tearDown(self) -> None:
        for p in self._patches:
            p.stop()


# 1. Reproduction test — FAILS on the buggy code, PASSES on the fixed code.


class PrivateLookupTests(_AuthLoginTestBase):
    def login(self, name, pin="123456"):
        lookup = base64.urlsafe_b64encode(derive_username_lookup_v1(name)).decode().rstrip("=")
        return self.client.post("/auth/login", json={"username_lookup": lookup, "pin": pin})

    def check_login(self, original, entered):
        vault_id = self.db.add_vault(vault_name=original, pin="123456")
        response = self.login(entered)
        self.assertEqual(response.status_code, 200)
        data = response.json()
        self.assertEqual(data["vault_id"], vault_id)
        self.assertTrue(data["session_token"])
        self.assertIsNone(data["vault_name"])
        self.assertIsNone(data["display_username"])

    def test_mixed_case_login_succeeds(self):
        self.check_login("Example", "Example")

    def test_lowercase_legacy_account_still_succeeds(self):
        self.check_login("example", "example")

    def test_case_variant_of_lowercase_account_succeeds(self):
        self.check_login("example", " EXAMPLE ")

    def test_mixed_case_wrong_pin_still_401(self):
        self.db.add_vault(vault_name="Example", pin="123456")
        self.assertEqual(self.login("example", "999999").status_code, 401)

    def test_nonexistent_vault_still_401(self):
        self.assertEqual(self.login("missing").status_code, 401)

    def test_adopted_vault_rejects_legacy_login(self):
        self.db.add_vault(vault_name="Example", pin="123456", vault_handle=bytes(range(15)))
        self.assertEqual(self.login("Example").status_code, 401)

    def test_plaintext_name_cannot_select_a_vault(self):
        self.db.add_vault(vault_name="Example", pin="123456")
        result = self.client.post("/auth/login", json={"vault_name": "Example", "pin": "123456"})
        self.assertEqual(result.status_code, 422)

    def test_case_collision_cannot_redirect_login(self):
        # Migration 0030 makes non-null lookups unique. Names alone are not keys.
        first = self.db.add_vault(vault_name="Example", pin="123456")
        self.db.rows[first]["username_lookup_v1"] = None
        second = self.db.add_vault(vault_name="example", pin="999999")
        self.assertEqual(self.login("Example").status_code, 401)
        self.assertEqual(self.login("Example", "999999").json()["vault_id"], second)

    def test_ambiguous_unindexed_names_are_not_searchable(self):
        for name in ("Example", "EXAMPLE"):
            key = self.db.add_vault(vault_name=name, pin="123456")
            self.db.rows[key]["username_lookup_v1"] = None
        self.assertEqual(self.login("example").status_code, 401)

    def test_plaintext_signup_is_retired(self):
        result = self.client.post("/auth/signup", json={"vault_name": "Example", "pin": "123456"})
        self.assertEqual(result.status_code, 410)
        self.assertEqual(result.json()["detail"]["code"], "private_signup_required")

    def test_auth_me_returns_vault_handle_for_authenticated_zk_row(self) -> None:
        handle = bytes(range(15))
        expected = vault_handle_to_display(handle)
        vault_id = self.db.add_vault(
            vault_name="Chosen",
            pin="123456",
            vault_handle=handle,
        )
        self.client.app.dependency_overrides[verify_session_token] = lambda: {
            "vault_id": vault_id,
            "vault_name": "Chosen",
        }

        try:
            resp = self.client.get(
                "/auth/me",
                headers={"Authorization": "Bearer test-token"},
            )
        finally:
            self.client.app.dependency_overrides.clear()

        self.assertEqual(resp.status_code, 200, resp.text)
        body = resp.json()
        self.assertEqual(body["vault_handle"], expected)
        self.assertTrue(body["zk"])


    def test_zk_signup_normalizer_preserves_case(self) -> None:
        # ZK signup uses tools.normalize_vault_name which preserves
        # case. Combined with the case-sensitive UNIQUE(vault_name)
        # index this MEANS: two rows can differ by case ONLY IF a
        # legacy account was created first ("alice") AND a ZK signup
        # then created "Alice" (or vice versa). ZK signup's own
        # ``username_lookup_v1`` uniqueness collides both, so two
        # ZK-signed-up rows cannot case-collide. But legacy + ZK
        # cross-collision IS reachable and is what the ambiguous-
        # lookup guard protects against.
        from tools import normalize_vault_name
        self.assertEqual(normalize_vault_name("Alexa"), "Alexa")
        self.assertEqual(normalize_vault_name("  Alexa  "), "Alexa")
        self.assertEqual(normalize_vault_name("alice"), "alice")


if __name__ == "__main__":
    unittest.main()
