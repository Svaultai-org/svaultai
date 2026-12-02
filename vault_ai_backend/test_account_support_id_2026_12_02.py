from pathlib import Path
from unittest import mock


def test_billing_me_returns_support_id_only_from_authenticated_account():
    import asyncio
    from routes import billing_routes

    entitlement = mock.Mock()
    entitlement.status = "none"
    entitlement.block_count = 0
    entitlement.purchased_bytes = 0
    entitlement.effective_limit_bytes = 1024
    entitlement.conflict_reason_code = None

    with (
        mock.patch("billing.ensure_account_for_vault", return_value="account-1"),
        mock.patch("billing.get_account_support_id",
                   return_value="SV-1234-5678-9ABC-DEF0"),
        mock.patch("billing.get_entitlement", return_value=entitlement),
        mock.patch("routes.billing_routes.asdict", return_value={}),
        mock.patch("routes.billing_routes._read_last_webhook_event", return_value=None),
        mock.patch("routes.billing_routes._count_recent_global_webhooks", return_value=0),
    ):
        result = asyncio.run(billing_routes.billing_me(
            principal={"vault_id": "vault-1"},
        ))

    assert result["support_id"] == "SV-1234-5678-9ABC-DEF0"
    assert "pin" not in result
    assert "vault_name" not in result


def test_support_id_is_not_accepted_by_auth_or_deletion_contracts():
    root = Path(__file__).parent
    auth = (root / "routes/auth_routes.py").read_text()
    zk = (root / "routes/auth_zk_routes.py").read_text()
    delete = (root / "routes/vault_delete_routes.py").read_text()
    for source in (auth, zk, delete):
        assert "support_id" not in source


def test_support_id_migration_has_unique_format_and_random_backfill():
    migration = (
        Path(__file__).parent
        / "migrations/versions/0090_account_support_id.py"
    ).read_text()
    assert "GEN_RANDOM_BYTES" in migration
    assert "accounts_support_id_uniq" in migration
    assert "^SV-[0-9A-F]{4}" in migration
