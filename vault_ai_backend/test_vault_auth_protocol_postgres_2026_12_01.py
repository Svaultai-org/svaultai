"""Authentication protocol transition on an explicit disposable PostgreSQL DB."""

from __future__ import annotations

import os
from uuid import uuid4

import psycopg2
from psycopg2.errors import CheckViolation
import pytest


DSN = os.getenv("VAULTAI_TEST_DATABASE_URL", "")
pytestmark = pytest.mark.skipif(not DSN, reason="requires synthetic PostgreSQL")


def test_opaque_auth_marker_cannot_be_downgraded():
    parsed = psycopg2.extensions.parse_dsn(DSN)
    assert parsed.get("host") == "127.0.0.1"
    assert parsed.get("dbname") == "svault_auth_protocol_qa"
    assert DSN == os.environ["DATABASE_URL"]
    vault_id = str(uuid4())
    opaque_name = f"vault-{vault_id.replace('-', '')}"
    conn = psycopg2.connect(DSN)
    try:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, opaque_name),
            )
            cur.execute("SELECT auth_protocol FROM vaults WHERE vault_id=%s", (vault_id,))
            assert cur.fetchone()[0] == "legacy_pin_v1"
            cur.execute(
                "UPDATE vaults SET vault_handle=%s, "
                "opaque_registration_record=%s, wrapped_mvk=%s "
                "WHERE vault_id=%s",
                (b"h" * 15, b"synthetic-record", b"wrapped-key", vault_id),
            )
            cur.execute("SELECT auth_protocol FROM vaults WHERE vault_id=%s", (vault_id,))
            assert cur.fetchone()[0] == "opaque_v1"
            cur.execute("SAVEPOINT before_downgrade")
            with pytest.raises(CheckViolation, match="opaque_auth_downgrade_forbidden"):
                cur.execute(
                    "UPDATE vaults SET vault_handle=NULL, "
                    "opaque_registration_record=NULL, wrapped_mvk=NULL "
                    "WHERE vault_id=%s",
                    (vault_id,),
                )
            cur.execute("ROLLBACK TO SAVEPOINT before_downgrade")
            cur.execute("SELECT auth_protocol FROM vaults WHERE vault_id=%s", (vault_id,))
            assert cur.fetchone()[0] == "opaque_v1"
    finally:
        conn.rollback()
        conn.close()
