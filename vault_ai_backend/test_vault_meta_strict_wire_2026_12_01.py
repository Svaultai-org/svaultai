"""A bare, session-bound vault-meta request must survive strict ingress."""

from fastapi.testclient import TestClient

import main
from strict_raw_pin_ingress_gate import FLAG_NAME


def test_bare_vault_meta_uses_session_under_strict_ingress(monkeypatch):
    vault_id = "11111111-1111-4111-8111-111111111111"
    executions = []

    class Cursor:
        def execute(self, sql, params):
            assert "FROM vaults" in sql
            assert "WHERE vault_id = %s" in sql
            assert params == (vault_id,)
            executions.append(params)

        def fetchone(self):
            return {"vault_id": vault_id, "pin_salt": "synthetic-salt",
                    "total_bytes": 0, "created_at": None,
                    "kdf_iterations": 600000}

    class Connection:
        def cursor(self, **_kwargs):
            return Cursor()

        def close(self):
            pass

    monkeypatch.setenv(FLAG_NAME, "true")
    monkeypatch.setattr(main, "get_db", Connection)
    previous = main.app.dependency_overrides.get(main.verify_trusted_device)
    main.app.dependency_overrides[main.verify_trusted_device] = (
        lambda: {"vault_id": vault_id}
    )
    try:
        client = TestClient(main.app)
        rejected = client.get("/vault-meta?vault_name=")
        assert rejected.status_code == 426
        assert executions == []
        accepted = client.get("/vault-meta")
        assert accepted.status_code == 200
        assert accepted.json()["vault_id"] == vault_id
        assert accepted.json()["vault_name"] is None
        assert executions == [(vault_id,)]
    finally:
        if previous is None:
            main.app.dependency_overrides.pop(main.verify_trusted_device, None)
        else:
            main.app.dependency_overrides[main.verify_trusted_device] = previous
