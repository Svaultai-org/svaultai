from vault_provider_tool_boundary import offered_tool_names, tool_result_stays_local


def test_provider_tool_must_be_in_this_turns_offered_schemas():
    offered = [{"type": "function", "function": {"name": "find_in_vault"}}]
    assert offered_tool_names(offered) == frozenset({"find_in_vault"})
    assert "delete_file" not in offered_tool_names(offered)
    assert offered_tool_names(None) == frozenset()
    assert offered_tool_names([{"function": {"name": 123}}, None]) == frozenset()


def test_decrypted_credential_result_is_local_only():
    assert tool_result_stays_local("retrieve_secret")
    assert not tool_result_stays_local("find_in_vault")
