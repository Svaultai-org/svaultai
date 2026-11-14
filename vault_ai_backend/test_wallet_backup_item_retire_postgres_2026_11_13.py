"""Disposable Postgres proof for an old sensitive backup's in-place cutover.

Run only with SVA_SYNTHETIC_PG_DSN pointing at a dedicated loopback database
whose name begins svaultai_wallet_backup_retire_qa_. The caller applies the
current migrations first. This test never uses a real vault or wallet.
"""

import os
from urllib.parse import urlparse
from uuid import uuid4

import psycopg2
from psycopg2.extras import RealDictCursor
import pytest
from fastapi import HTTPException

os.environ.setdefault("DATABASE_URL", "postgresql://synthetic:synthetic@127.0.0.1:1/never_connect")

from legacy_source_snapshot import source_snapshot
from routes import legacy_ciphertext_migration_routes as migration


DSN = os.getenv("SVA_SYNTHETIC_PG_DSN", "")
_url = urlparse(DSN)
pytestmark = pytest.mark.skipif(
    _url.hostname != "127.0.0.1" or
    not _url.path.lstrip("/").startswith("svaultai_wallet_backup_retire_qa_"),
    reason="requires a dedicated synthetic wallet-backup Postgres DB",
)


@pytest.mark.parametrize("item_type,secret_type", [
    ("crypto_seed_phrase", "seed_phrase"),
    ("crypto_private_key", "private_key"),
    ("crypto_recovery_phrase", "recovery_phrase"),
])
def test_sensitive_backup_retirement_keeps_item_links_alerts_and_tags(
    monkeypatch, item_type, secret_type,
):
    vault_id, token_id = str(uuid4()), str(uuid4())
    principal = {"vault_id": vault_id, "token_id": token_id}
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
            cur.execute(
                "INSERT INTO vault_items(vault_id,item_type,service,encrypted_data) "
                "VALUES (%s,%s,'Synthetic backup','old-sealed-bytes') "
                "RETURNING id", (vault_id, item_type),
            )
            backup_item_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO vault_items(vault_id,item_type,service,encrypted_data) "
                "VALUES (%s,'note','Synthetic related note','old-note') "
                "RETURNING id", (vault_id,),
            )
            related_item_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO vault_relationships(vault_id,source_kind,source_item_id,"
                "target_kind,target_item_id,relation_type) "
                "VALUES (%s,'vault_item',%s,'vault_item',%s,'security_related') "
                "RETURNING id", (vault_id, backup_item_id, related_item_id),
            )
            relationship_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO vault_relationships(vault_id,source_kind,source_item_id,"
                "target_kind,target_item_id,relation_type) "
                "VALUES (%s,'vault_item',%s,'vault_item',%s,'inheritance_related') "
                "RETURNING id", (vault_id, related_item_id, backup_item_id),
            )
            reverse_relationship_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO vault_expiry_alerts(vault_id,source_kind,source_item_id,"
                "expiry_type,expiry_date,alert_window_days,severity) "
                "VALUES (%s,'vault_item',%s,'custom','2035-01-01',30,'info') "
                "RETURNING id", (vault_id, backup_item_id),
            )
            alert_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO vault_asset_tags(vault_id,source_kind,vault_item_id,tag) "
                "VALUES (%s,'vault_item',%s,'security') RETURNING id",
                (vault_id, backup_item_id),
            )
            tag_id = cur.fetchone()[0]
            cur.execute(
                "INSERT INTO wallet_backup_v2_records(vault_id,backup_record_id,"
                "secret_type,payload_ciphertext,envelope_version) "
                "VALUES (%s,%s,%s,%s,'client_mvk_v2')",
                (vault_id, f"wb2_{'a' * 43}", secret_type,
                 b"synthetic-mvk-ciphertext"),
            )
            cur.execute(
                "SELECT encrypted_data,item_type,service,item_type_ciphertext,"
                "service_ciphertext FROM vault_items WHERE id=%s", (backup_item_id,),
            )
            source = dict(zip(("encrypted_data", "item_type", "service",
                               "item_type_ciphertext", "service_ciphertext"),
                              cur.fetchone()))

    monkeypatch.setattr(migration, "get_db", lambda: psycopg2.connect(DSN))
    monkeypatch.setattr(migration, "require_content_write", lambda _: None)
    monkeypatch.setattr(migration, "_get_secret", lambda: b"synthetic-only-secret" * 3)
    monkeypatch.setattr(migration, "consume_recent_zk_proof", lambda *_: None)
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MIGRATION_STAGE_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_ITEM_RETIRE_ENABLED", "true")
    monkeypatch.delenv("VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED",
                       raising=False)

    original_snapshot = source_snapshot(
        "item", source, vault_id=vault_id, record_id=backup_item_id,
    )
    staged = migration.stage_legacy_item(
        migration.ItemStageRequest(
            item_id=backup_item_id,
            item_type_ciphertext=migration._b64(b"v2-type"),
            service_ciphertext=migration._b64(b"v2-title"),
            payload_ciphertext=migration._b64(b"v2-secret-payload"),
            source_snapshot=original_snapshot,
        ), principal,
    )
    assert staged["item_id"] == backup_item_id
    readback = migration.readback_staged_item(backup_item_id, principal)
    request = migration.ItemRetireRequest(
        item_id=backup_item_id,
        source_snapshot=readback["source_snapshot"],
        readback_receipt=readback["readback_receipt"],
        zk_proof_token="synthetic-one-time-proof",
    )
    with pytest.raises(HTTPException) as disabled:
        migration.retire_legacy_item(request, principal)
    assert disabled.value.status_code == 404

    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT encrypted_data FROM vault_items WHERE id=%s",
                        (backup_item_id,))
            assert cur.fetchone()[0] == "old-sealed-bytes"

    monkeypatch.setenv("VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED",
                       "true")
    retired = migration.retire_legacy_item(request, principal)
    assert retired == {"item_id": backup_item_id, "retired": True,
                       "already_retired": False}

    with psycopg2.connect(DSN) as conn:
        with conn.cursor(cursor_factory=RealDictCursor) as cur:
            cur.execute(
                "SELECT id,item_type,service,encrypted_data,item_type_ciphertext,"
                "service_ciphertext,payload_ciphertext FROM vault_items WHERE id=%s",
                (backup_item_id,),
            )
            row = cur.fetchone()
            assert row["id"] == backup_item_id
            assert row["item_type"] is None
            assert row["service"] is None
            assert row["encrypted_data"] is None
            assert bytes(row["item_type_ciphertext"]) == b"v2-type"
            assert bytes(row["service_ciphertext"]) == b"v2-title"
            assert bytes(row["payload_ciphertext"]) == b"v2-secret-payload"
            cur.execute(
                "SELECT id,source_item_id,target_item_id FROM vault_relationships "
                "WHERE id=%s", (relationship_id,),
            )
            assert dict(cur.fetchone()) == {
                "id": relationship_id, "source_item_id": backup_item_id,
                "target_item_id": related_item_id,
            }
            cur.execute(
                "SELECT id,source_item_id,target_item_id FROM vault_relationships "
                "WHERE id=%s", (reverse_relationship_id,),
            )
            assert dict(cur.fetchone()) == {
                "id": reverse_relationship_id,
                "source_item_id": related_item_id,
                "target_item_id": backup_item_id,
            }
            cur.execute("SELECT id,source_item_id FROM vault_expiry_alerts WHERE id=%s",
                        (alert_id,))
            assert dict(cur.fetchone()) == {
                "id": alert_id, "source_item_id": backup_item_id,
            }
            cur.execute("SELECT id,vault_item_id FROM vault_asset_tags WHERE id=%s",
                        (tag_id,))
            assert dict(cur.fetchone()) == {
                "id": tag_id, "vault_item_id": backup_item_id,
            }
            cur.execute(
                "SELECT count(*) AS n FROM wallet_backup_v2_records "
                "WHERE vault_id=%s", (vault_id,),
            )
            assert cur.fetchone()["n"] == 1

    assert migration.retire_legacy_item(request, principal)["already_retired"] is True


def test_unclassified_old_item_cannot_bypass_sensitive_backup_gate(monkeypatch):
    vault_id, token_id = str(uuid4()), str(uuid4())
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute(
                "INSERT INTO vaults(vault_id,vault_name,pin_salt,pin_verifier) "
                "VALUES (%s,%s,'synthetic-salt','synthetic-verifier')",
                (vault_id, f"vault-{vault_id.replace('-', '')}"),
            )
            cur.execute(
                "INSERT INTO vault_items(vault_id,item_type,service,encrypted_data,"
                "item_type_ciphertext,service_ciphertext,payload_ciphertext) "
                "VALUES (%s,NULL,'Unknown old type','old-sealed-bytes',%s,%s,%s) "
                "RETURNING id",
                (vault_id, b"encrypted-type", b"encrypted-title",
                 b"encrypted-payload"),
            )
            item_id = cur.fetchone()[0]
    principal = {"vault_id": vault_id, "token_id": token_id}
    monkeypatch.setattr(migration, "get_db", lambda: psycopg2.connect(DSN))
    monkeypatch.setattr(migration, "_get_secret", lambda: b"synthetic-only-secret" * 3)
    monkeypatch.setattr(migration, "require_content_write", lambda _: None)
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_MIGRATION_STAGE_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_LEGACY_ITEM_RETIRE_ENABLED", "true")
    monkeypatch.setenv("VAULTAI_ZK_SENSITIVE_WALLET_BACKUP_ITEM_RETIRE_ENABLED",
                       "true")
    readback = migration.readback_staged_item(item_id, principal)
    with pytest.raises(HTTPException) as unclassified:
        migration.retire_legacy_item(
            migration.ItemRetireRequest(
                item_id=item_id,
                source_snapshot=readback["source_snapshot"],
                readback_receipt=readback["readback_receipt"],
                zk_proof_token="synthetic-one-time-proof",
            ), principal,
        )
    assert unclassified.value.status_code == 409
    assert unclassified.value.detail == "legacy_item_type_unclassified"
    with psycopg2.connect(DSN) as conn:
        with conn.cursor() as cur:
            cur.execute("SELECT encrypted_data FROM vault_items WHERE id=%s",
                        (item_id,))
            assert cur.fetchone()[0] == "old-sealed-bytes"
