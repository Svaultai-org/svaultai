from vault_provider_tool_boundary import (
    offered_tool_names, provider_safe_tool_result, tool_result_stays_local,
)


def test_provider_tool_must_be_in_this_turns_offered_schemas():
    offered = [{"type": "function", "function": {"name": "find_in_vault"}}]
    assert offered_tool_names(offered) == frozenset({"find_in_vault"})
    assert "delete_file" not in offered_tool_names(offered)
    assert offered_tool_names(None) == frozenset()
    assert offered_tool_names([{"function": {"name": 123}}, None]) == frozenset()


def test_decrypted_credential_result_is_local_only():
    assert tool_result_stays_local("retrieve_secret")
    assert not tool_result_stays_local("find_in_vault")


def test_provider_file_projection_rejects_extra_and_nested_fields():
    result = provider_safe_tool_result(
        "read_file_text",
        '{"file_id":"internal-id","folder":"/private",'
        '"text":"Approved excerpt","file_name":"notes.txt"}',
    )
    assert "Approved excerpt" in result
    assert "internal-id" not in result
    assert "/private" not in result
    assert provider_safe_tool_result(
        "read_file_text", '{"text":{"hidden":"secret"}}',
    ) == '{"error":"private_result_unavailable"}'
    assert provider_safe_tool_result(
        "search_vault_content", '{"hits":[{"text":"secret"}]}',
    ) == '{"error":"private_result_unavailable"}'
