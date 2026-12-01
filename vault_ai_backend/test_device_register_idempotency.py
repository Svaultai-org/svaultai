# Single-active-device idempotency contract (2026-07-20).
#
# Credential-verified login alone trusts a device and revokes prior devices.
# /devices/register refreshes metadata only for an already trusted device;
# a stolen session and device identifier cannot cause a second takeover.
# The tests below lock in the new contract at the
# unit level; the DB-shape end-to-end assertions live in
# ``test_single_active_device_2026_07_20.py``.

from __future__ import annotations

import re
import unittest

import device_monitor


class _FakeCursor:
    # Minimal DB replay of the new two-statement primitive:
    #   1. INSERT ... ON CONFLICT DO UPDATE  (upsert to 'trusted')
    #   2. UPDATE ... SET status='revoked' WHERE device_id <> current
    # The cursor doesn't need to model row storage; it only needs to
    # record the SQL for assertions and return sensible fetchall/one
    # values.

    def __init__(self, sql_log, revoked_ids, prior_row, session_device_id=None):
        self.sql_log = sql_log
        self._revoked_ids = revoked_ids
        self._prior_row = prior_row
        self._session_device_id = session_device_id
        self._pending: list = []
        self.rowcount = 0

    def execute(self, sql, _params=None):
        self.sql_log.append(sql)
        stripped = sql.strip().upper()
        if "RETURNING DEVICE_ID" in stripped and stripped.startswith("UPDATE"):
            self._pending = [{"device_id": d} for d in self._revoked_ids]
        elif "SELECT STATUS FROM TRUSTED_DEVICES" in stripped:
            # The peek query inside register_or_refresh checks whether
            # a prior row exists for the given (vault_id, device_id).
            self._pending = [self._prior_row] if self._prior_row else []
        elif stripped.startswith("SELECT VAULT_ID FROM VAULTS"):
            self._pending = [{"vault_id": "fixture-vault"}]
        elif stripped.startswith("SELECT DEVICE_ID, REVOKED_AT, REVOKED_REASON"):
            self._pending = [{
                "device_id": self._session_device_id, "revoked_at": None,
                "revoked_reason": None, "unexpired": True,
            }]
        else:
            self._pending = []
        self.rowcount = (
            1 if stripped.startswith("UPDATE TRUSTED_DEVICES")
            and "SET LAST_SEEN_AT" in stripped
            and self._prior_row is not None
            and self._prior_row.get("status") == "trusted"
            else 0
        )

    def fetchall(self):
        rows = list(self._pending)
        self._pending.clear()
        return rows

    def fetchone(self):
        return self._pending.pop(0) if self._pending else None


class FakeConnection:
    def __init__(self, revoked_ids=None, prior_row=None, session_device_id=None):
        self._revoked_ids = revoked_ids or []
        self._prior_row = prior_row
        self.sql_log: list[str] = []
        self.committed = False
        self.rolled_back = False
        self._cursor = _FakeCursor(
            self.sql_log, self._revoked_ids, self._prior_row,
            session_device_id,
        )

    def cursor(self, *_args, **_kwargs):
        return self._cursor

    def commit(self):
        self.committed = True

    def rollback(self):
        self.rolled_back = True

    def close(self):
        pass


def _swap_get_db(conn):
    original = device_monitor.get_db
    device_monitor.get_db = lambda: conn
    return original


class TrustCurrentAndRevokeOthersTests(unittest.TestCase):
    # apply_login_device_takeover is the cursor-only primitive; flow tests
    # against a live DB live in test_single_active_device_2026_07_20.

    def test_upsert_uses_on_conflict_do_update(self):
        conn = FakeConnection(revoked_ids=[])
        original = _swap_get_db(conn)
        try:
            device_monitor.apply_login_device_takeover(
                conn.cursor(),
                vault_id="00000000-0000-4000-8000-0000000000a1",
                device_id="dev-current",
                label=None,
                user_agent_brand=None,
                ip_prefix=None,
            )
        finally:
            device_monitor.get_db = original

        insert_stmts = [
            s for s in conn.sql_log if s.strip().upper().startswith("INSERT")
        ]
        self.assertTrue(
            insert_stmts, msg="expected the trust UPSERT INSERT statement",
        )
        for sql in insert_stmts:
            up = sql.upper()
            self.assertIn(
                "ON CONFLICT", up,
                msg="trust primitive must use UPSERT (ON CONFLICT DO UPDATE)",
            )
            self.assertIn(
                "DO UPDATE", up,
                msg="trust primitive must UPDATE the row on conflict",
            )
            # And the target status must be literal 'trusted' — a
            # pending default would let a stale check-constraint hide
            # a regression.
            self.assertIn(
                "'TRUSTED'", up,
                msg="upsert must set status='trusted' explicitly",
            )

    def test_revoke_others_matches_all_other_devices(self):
        conn = FakeConnection(revoked_ids=["dev-old-1", "dev-old-2"])
        original = _swap_get_db(conn)
        try:
            outcome = device_monitor.apply_login_device_takeover(
                conn.cursor(),
                vault_id="00000000-0000-4000-8000-0000000000a2",
                device_id="dev-current",
                label=None,
                user_agent_brand=None,
                ip_prefix=None,
            )
        finally:
            device_monitor.get_db = original

        self.assertEqual(outcome["status"], "trusted")
        self.assertEqual(outcome["revoked_other_count"], 2)
        self.assertEqual(
            set(outcome["revoked_other_device_ids"]),
            {"dev-old-1", "dev-old-2"},
        )

        update_stmts = [
            s for s in conn.sql_log
            if s.strip().upper().startswith("UPDATE")
               and "SET STATUS" in s.upper()
        ]
        self.assertTrue(
            update_stmts,
            msg="expected the revoke-others UPDATE statement",
        )
        for sql in update_stmts:
            normalized = re.sub(r"\s+", " ", sql).lower()
            self.assertIn(
                "device_id <> %s", normalized,
                msg="revoke UPDATE must exclude the current device_id",
            )
            self.assertIn(
                "set status = 'revoked'", normalized,
                msg="revoke UPDATE must set status to 'revoked'",
            )

    def test_primitive_does_not_commit_issuers_transaction(self):
        conn = FakeConnection(revoked_ids=["dev-old"])
        original = _swap_get_db(conn)
        try:
            device_monitor.apply_login_device_takeover(
                conn.cursor(),
                vault_id="00000000-0000-4000-8000-0000000000a3",
                device_id="dev-current",
                label=None,
                user_agent_brand=None,
                ip_prefix=None,
            )
        finally:
            device_monitor.get_db = original

        self.assertFalse(
            conn.committed,
            msg="only the authenticated issuer or revalidated register commits",
        )
        self.assertFalse(conn.rolled_back)


class RegisterOrRefreshDelegatesToPrimitiveTests(unittest.TestCase):
    # /devices/register may refresh an existing trusted device, but it must
    # never call the credential-verified login takeover primitive.

    def test_missing_device_cannot_become_trusted(self):
        conn = FakeConnection(revoked_ids=[], prior_row=None,
                              session_device_id="dev-new")
        original = _swap_get_db(conn)
        try:
            with self.assertRaisesRegex(Exception, "device_reauth_required"):
                device_monitor.register_or_refresh(
                    session_token_id="fixture-current-session",
                    vault_id="00000000-0000-4000-8000-0000000000b1",
                    device_id="dev-new",
                    label="fresh",
                    user_agent_brand="Chrome",
                    ip_prefix="203.0.113",
                )
        finally:
            device_monitor.get_db = original

        self.assertFalse(conn.committed)
        self.assertTrue(conn.rolled_back)
        self.assertFalse(any("INSERT INTO TRUSTED_DEVICES" in s.upper()
                             for s in conn.sql_log))

    def test_existing_device_still_returns_trusted(self):
        conn = FakeConnection(revoked_ids=[], prior_row={"status": "trusted"},
                              session_device_id="dev-existing")
        original = _swap_get_db(conn)
        try:
            result = device_monitor.register_or_refresh(
                session_token_id="fixture-current-session",
                vault_id="00000000-0000-4000-8000-0000000000b2",
                device_id="dev-existing",
                label="refreshed-label",
                user_agent_brand="Chrome",
                ip_prefix="203.0.113",
            )
        finally:
            device_monitor.get_db = original

        self.assertEqual(result["status"], "trusted")
        self.assertFalse(result["created"])
        self.assertFalse(result["is_first_device"])
        self.assertFalse(any("SET STATUS" in s.upper() for s in conn.sql_log))
        self.assertFalse(any("INSERT INTO TRUSTED_DEVICES" in s.upper()
                             for s in conn.sql_log))

    def test_no_row_ever_returned_as_pending(self):
        # A missing or pending row requires a fresh login; it cannot be
        # promoted through a bearer-only request.
        for prior in (None, {"status": "pending"}, {"status": "trusted"}):
            with self.subTest(prior=prior):
                conn = FakeConnection(revoked_ids=[], prior_row=prior,
                                      session_device_id="dev-any")
                original = _swap_get_db(conn)
                try:
                    call = lambda: device_monitor.register_or_refresh(
                        session_token_id="fixture-current-session",
                        vault_id="00000000-0000-4000-8000-0000000000b3",
                        device_id="dev-any",
                        label=None,
                        user_agent_brand=None,
                        ip_prefix=None,
                    )
                    if prior is None or prior["status"] == "pending":
                        with self.assertRaises(Exception):
                            call()
                    else:
                        result = call()
                        self.assertEqual(result["status"], "trusted")
                finally:
                    device_monitor.get_db = original


if __name__ == "__main__":
    unittest.main()
