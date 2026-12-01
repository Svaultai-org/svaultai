"""The old authenticated name preflight must not reveal account membership."""

import asyncio
import inspect
from unittest import mock

import pytest
from fastapi import HTTPException

from main import VaultNameCheck, check_vault_name_available


@pytest.mark.parametrize("lookup", ["A" * 43, "B" * 43])
def test_name_preflight_is_retired_without_database_lookup(lookup):
    route = inspect.unwrap(check_vault_name_available)
    with mock.patch("main.get_db", side_effect=AssertionError("database queried")):
        with pytest.raises(HTTPException) as caught:
            asyncio.run(route(
                request=None,
                payload=VaultNameCheck(username_lookup=lookup),
                principal={"vault_id": "synthetic"},
            ))
    assert caught.value.status_code == 410
    assert caught.value.detail == "Name preflight retired."
