"""Legacy file accounting changes the account total once and releases bytes."""

from types import SimpleNamespace

import billing
import main


def test_negative_account_delta_reaches_conflict_update(monkeypatch):
    executed = []

    class Cursor:
        def execute(self, sql, params):
            executed.append((" ".join(sql.lower().split()), params))

    class Db:
        def cursor(self):
            return Cursor()

        def commit(self):
            pass

        def close(self):
            pass

    monkeypatch.setattr(billing, "get_db", lambda: Db())
    billing.bump_account_total_bytes("account-1", -35)
    assert len(executed) == 1
    sql, params = executed[0]
    assert "on conflict (account_id) do update" in sql
    assert "account_storage_totals.encrypted_bytes + %s" in sql
    assert params == ("account-1", -35, -35)


def test_legacy_upload_reserves_file_in_insert_transaction(monkeypatch):
    import storage_quota

    operations = []

    class Db:
        def cursor(self, **_kwargs):
            return self

        def execute(self, sql, params):
            operations.append((" ".join(sql.split()), params))

        def fetchone(self):
            return {"account_id": "account-1", "total_bytes": 0}

        def commit(self):
            operations.append(("commit", None))

        def close(self):
            pass

    monkeypatch.setattr(main, "ensure_vault_exists", lambda _vault: None)
    monkeypatch.setattr(main, "_validate_import_id_for_upload", lambda *_args: None)
    monkeypatch.setattr(billing, "get_account_id_for_vault", lambda _vault: "account-1")
    monkeypatch.setattr(
        billing, "get_entitlement",
        lambda _account: SimpleNamespace(effective_limit_bytes=1_000, used_bytes=0),
    )
    monkeypatch.setattr(storage_quota, "account_usage_for_update",
                        lambda _cursor, _account: (1_000, 0))
    monkeypatch.setattr(storage_quota, "sync_account_storage_total",
                        lambda _cursor, account: operations.append(("sync", account)))
    monkeypatch.setattr(main, "list_uploaded_files", lambda _vault: [])
    monkeypatch.setattr(main, "encrypt_bytes", lambda data, _key: b"encrypted:" + data)
    monkeypatch.setattr(main, "_should_analyze_upload", lambda *_args: False)
    monkeypatch.setattr(main, "get_db", lambda: Db())
    monkeypatch.setattr(main, "kickoff_analysis_for_uploaded_file", lambda **_kwargs: None)
    monkeypatch.setattr(main, "_bump_import_batch_on_upload_success", lambda **_kwargs: None)
    monkeypatch.setattr(main, "_run_post_upload_processing", lambda **_kwargs: None)
    monkeypatch.setattr(main, "_ulog", lambda *_args, **_kwargs: None)

    result = main.save_uploaded_file(
        vault_id="vault-1", file_name="test.bin",
        content_type="application/octet-stream", file_bytes=b"abc",
        key=b"synthetic-key",
    )
    assert result["status"] == "uploaded"
    sql = [statement for statement, _ in operations]
    reserve = next(i for i, statement in enumerate(sql)
                   if statement.startswith("UPDATE vaults SET total_bytes"))
    insert = next(i for i, statement in enumerate(sql)
                  if statement.startswith("INSERT INTO uploaded_files"))
    assert reserve < insert < sql.index("commit")
    assert operations[reserve][1] == (3, "vault-1")
    assert operations.count(("sync", "account-1")) == 1
