"""Synthetic stolen-session and valid-owner ZK repair regression tests.

No production database, vault, PIN, or network access is used.
"""

from __future__ import annotations

import base64
import copy
from datetime import datetime, timedelta, timezone
from unittest import TestCase, mock

from fastapi import HTTPException

from routes import auth_zk_routes as zk
from vault_handle import to_display


VAULT = "11111111-1111-1111-1111-111111111111"
SESSION = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
OTHER_SESSION = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
HANDLE_BYTES = bytes(range(15))
HANDLE = to_display(HANDLE_BYTES)
PRINCIPAL = {"vault_id": VAULT, "token_id": SESSION, "device_id": "device-1"}
SECRET = b"synthetic-zk-repair-proof-key-32-bytes"


def b64(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def payload(**changes: str) -> zk.ZkRepairFinalizeRequest:
    data = {
        "vault_handle": HANDLE,
        "ke3": b64(b"synthetic-registration-upload"),
        "wrapped_mvk": b64(b"synthetic-wrapped-mvk"),
        "wrapped_sk_vault": b64(b"synthetic-wrapped-sk"),
        "pk_vault_public": b64(b"\x07" * 32),
        "display_name_ciphertext": b64(b"synthetic-display-ciphertext"),
        "repair_branch": zk.ZK_REPAIR_BRANCH_PRESERVE,
        "zk_proof_token": None,
    }
    data.update(changes)
    return zk.ZkRepairFinalizeRequest(**data)


class Request:
    headers = {"x-device-id": "device-1"}


class FakeDb:
    def __init__(self) -> None:
        self.vault = {
            "vault_id": VAULT,
            "vault_handle": HANDLE_BYTES,
            "pk_vault_public": b"\x07" * 32,
            "opaque_registration_record": b"old-record",
        }
        self.slots: dict[str, tuple[str, bytes, datetime]] = {}
        self.events: list[str] = []

    def connection(self) -> "FakeConn":
        return FakeConn(self)


class FakeCursor:
    def __init__(self, db: FakeDb) -> None:
        self.db = db
        self.result = None

    def execute(self, sql: str, params=None) -> None:
        query = " ".join(sql.lower().split())
        self.result = None
        if query.startswith("select 1 from auth_sessions"):
            # This represents a stolen but still fresh, device-bound bearer.
            self.result = {"ok": 1}
        elif query.startswith("select vault_id, vault_handle, pk_vault_public"):
            self.result = copy.copy(self.db.vault)
        elif query.startswith("delete from vault_zk_login_slots"):
            token, vault = params[:2]
            slot = self.db.slots.get(token)
            if slot and slot[0] == vault and slot[2] > datetime.now(timezone.utc):
                if "server_state = %s" not in query or slot[1] == params[2]:
                    self.db.events.append("consume")
                    del self.db.slots[token]
                    self.result = (
                        {"server_state": slot[1]}
                        if "returning server_state" in query
                        else {"slot_id": token}
                    )
        elif query.startswith("insert into vault_zk_login_slots"):
            token, vault, state, expiry = params
            self.db.slots[token] = (vault, bytes(state), expiry)
        elif query.startswith("update vaults set opaque_registration_record"):
            self.db.events.append("update")
            self.db.vault["opaque_registration_record"] = params[0]
            self.db.vault["pk_vault_public"] = params[3]
        else:
            raise AssertionError(f"unexpected synthetic SQL: {query[:120]}")

    def fetchone(self):
        return self.result


class FakeConn:
    def __init__(self, db: FakeDb) -> None:
        self.db = db

    def cursor(self, cursor_factory=None):
        return FakeCursor(self.db)

    def commit(self) -> None:
        pass

    def rollback(self) -> None:
        pass

    def close(self) -> None:
        pass


class RepairProofTests(TestCase):
    def setUp(self) -> None:
        self.db = FakeDb()
        self.patches = [
            mock.patch.object(zk, "get_db", side_effect=self.db.connection),
            mock.patch.object(zk, "_get_secret", return_value=SECRET),
            mock.patch.object(zk, "opaque_registration_finish", return_value=b"new-record"),
            mock.patch.object(zk, "opaque_login_finish"),
            mock.patch.object(zk, "enforce_login_finalize_rate_limit"),
        ]
        for patch in self.patches:
            patch.start()
            self.addCleanup(patch.stop)

    def proof_for(self, repair: zk.ZkRepairFinalizeRequest) -> str:
        slot = zk._new_verify_slot_id(PRINCIPAL)
        self.db.slots[slot] = (
            VAULT, b"synthetic-opaque-server-state",
            datetime.now(timezone.utc) + timedelta(minutes=1),
        )
        response = zk._zk_verify_finalize_sync(
            zk.ZkVerifyFinalizeRequest(
                slot_id=slot,
                ke3=b64(b"opaque-finalize"),
                repair_transcript_sha256=b64(zk._repair_transcript_digest(repair)),
            ),
            Request(), PRINCIPAL,
        )
        self.assertTrue(response.verified)
        self.assertTrue(response.proof_token.startswith("rp1."))
        self.assertEqual(
            self.db.slots[response.proof_token][1],
            zk._repair_transcript_digest(repair),
        )
        return response.proof_token

    def finalize(self, repair: zk.ZkRepairFinalizeRequest, principal=PRINCIPAL):
        return zk._zk_repair_finalize_sync(repair, Request(), principal)

    def test_transcript_hash_matches_flutter_protocol_vector(self):
        vector = zk.ZkRepairFinalizeRequest(
            vault_handle="TESTHANDLE", ke3="a2Uz", wrapped_mvk="bXZr",
            wrapped_sk_vault="c2s", pk_vault_public="cGs",
            display_name_ciphertext="ZGlzcGxheQ",
            repair_branch=zk.ZK_REPAIR_BRANCH_PRESERVE,
        )
        self.assertEqual(
            b64(zk._repair_transcript_digest(vector)),
            "QVr90NXl2sI0l1iXR1mX4mgI-FiyYsVL-k3j23RHVtg",
        )

    def test_stolen_fresh_bearer_without_owner_proof_cannot_replace_credential(self):
        with self.assertRaises(HTTPException) as caught:
            self.finalize(payload())
        self.assertEqual(caught.exception.status_code, 409)
        self.assertEqual(self.db.vault["opaque_registration_record"], b"old-record")
        self.assertNotIn("update", self.db.events)

    def test_generic_or_other_session_proof_cannot_authorize_repair(self):
        repair = payload()
        generic, _ = zk._new_recent_proof(PRINCIPAL)
        repair.zk_proof_token = generic
        with self.assertRaises(HTTPException) as caught:
            self.finalize(repair)
        self.assertEqual(caught.exception.status_code, 401)

        other = dict(PRINCIPAL, token_id=OTHER_SESSION)
        foreign, _ = zk._new_repair_proof(other)
        repair.zk_proof_token = foreign
        with self.assertRaises(HTTPException) as caught:
            self.finalize(repair)
        self.assertEqual(caught.exception.status_code, 401)
        self.assertEqual(self.db.vault["opaque_registration_record"], b"old-record")
        self.assertNotIn("update", self.db.events)

    def test_repair_proof_cannot_authorize_a_generic_sensitive_action(self):
        repair = payload()
        proof = self.proof_for(repair)
        self.assertFalse(zk._recent_proof_belongs_to_session(proof, PRINCIPAL))
        self.assertIn(proof, self.db.slots)

    def test_failed_opaque_recheck_never_issues_repair_proof(self):
        repair = payload()
        slot = zk._new_verify_slot_id(PRINCIPAL)
        self.db.slots[slot] = (
            VAULT, b"synthetic-opaque-server-state",
            datetime.now(timezone.utc) + timedelta(minutes=1),
        )
        with mock.patch.object(zk, "opaque_login_finish", side_effect=zk.OpaqueError("bad ke3")):
            with self.assertRaises(HTTPException) as caught:
                zk._zk_verify_finalize_sync(
                    zk.ZkVerifyFinalizeRequest(
                        slot_id=slot, ke3=b64(b"wrong-ke3"),
                        repair_transcript_sha256=b64(
                            zk._repair_transcript_digest(repair),
                        ),
                    ),
                    Request(), PRINCIPAL,
                )
        self.assertEqual(caught.exception.status_code, 401)
        self.assertFalse(any(token.startswith("rp1.") for token in self.db.slots))

    def test_each_transcript_field_is_bound_and_wrong_digest_does_not_consume(self):
        original = payload()
        proof = self.proof_for(original)
        changes = {
            "vault_handle": to_display(b"\x01" * 15),
            "ke3": b64(b"other-registration-upload"),
            "wrapped_mvk": b64(b"other-mvk"),
            "wrapped_sk_vault": b64(b"other-sk"),
            "pk_vault_public": b64(b"\x08" * 32),
            "display_name_ciphertext": b64(b"other-display"),
            "repair_branch": zk.ZK_REPAIR_BRANCH_ROTATE,
        }
        for field, value in changes.items():
            with self.subTest(field=field):
                tampered = payload(**{field: value, "zk_proof_token": proof})
                with self.assertRaises(HTTPException):
                    self.finalize(tampered)
                self.assertIn(proof, self.db.slots)
                self.assertEqual(
                    self.db.vault["opaque_registration_record"], b"old-record",
                )
                self.assertNotIn("update", self.db.events)

    def test_valid_owner_proof_consumes_once_before_credential_update(self):
        repair = payload()
        repair.zk_proof_token = self.proof_for(repair)
        result = self.finalize(repair)
        self.assertTrue(result.repaired)
        self.assertFalse(result.pk_rotated)
        self.assertEqual(self.db.vault["opaque_registration_record"], b"new-record")
        self.assertEqual(self.db.events[-2:], ["consume", "update"])
        self.assertNotIn(repair.zk_proof_token, self.db.slots)
        with self.assertRaises(HTTPException) as caught:
            self.finalize(repair)
        self.assertEqual(caught.exception.status_code, 401)
        self.assertEqual(self.db.events.count("update"), 1)

    def test_valid_rotate_repair_retains_reencryption_signal(self):
        repair = payload(
            pk_vault_public=b64(b"\x08" * 32),
            repair_branch=zk.ZK_REPAIR_BRANCH_ROTATE,
        )
        repair.zk_proof_token = self.proof_for(repair)
        with mock.patch.object(
            zk, "_mark_inherited_packages_need_reencryption", return_value=2,
        ) as mark:
            result = self.finalize(repair)
        self.assertTrue(result.pk_rotated)
        self.assertTrue(result.requires_owner_reencryption)
        self.assertEqual(result.reencryption_required_count, 2)
        mark.assert_called_once()
        self.assertEqual(self.db.events[-2:], ["consume", "update"])

    def test_expired_proof_cannot_replace_credential(self):
        repair = payload()
        repair.zk_proof_token = self.proof_for(repair)
        self.db.slots[repair.zk_proof_token] = (
            VAULT, zk._repair_transcript_digest(repair),
            datetime.now(timezone.utc) - timedelta(seconds=1),
        )
        with self.assertRaises(HTTPException) as caught:
            self.finalize(repair)
        self.assertEqual(caught.exception.status_code, 401)
        self.assertNotIn("update", self.db.events)


if __name__ == "__main__":
    from unittest import main
    main()
