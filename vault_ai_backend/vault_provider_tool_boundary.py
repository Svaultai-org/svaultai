"""Small, side-effect-free checks at the untrusted provider tool boundary."""

from __future__ import annotations

LOCAL_ONLY_RESULTS = frozenset({
    "retrieve_secret",
    "generate_credential_draft",
    "save_generated_credential_after_confirmation",
})


def provider_safe_tool_result(tool_name: str, raw_result: object) -> str:
    """Never echo a private tool result in a provider followup.

    A filename, transcript, or `summary_short` is free-form private data;
    filtering field names does not make its value safe. File analysis uses
    the separate exact-packet preview and one-use approval path.
    """
    del tool_name, raw_result
    return '{"error":"private_result_unavailable"}'


def offered_tool_names(schemas: object) -> frozenset[str]:
    """Only names in the tool list sent for this turn may be dispatched."""
    if not isinstance(schemas, (list, tuple)):
        return frozenset()
    names: set[str] = set()
    for schema in schemas:
        if not isinstance(schema, dict):
            continue
        function = schema.get("function")
        if not isinstance(function, dict):
            continue
        name = function.get("name")
        if isinstance(name, str) and name:
            names.add(name)
    return frozenset(names)


def tool_result_stays_local(tool_name: str) -> bool:
    return tool_name in LOCAL_ONLY_RESULTS


def should_keep_tool_result_local(
    tool_name: str, original_user_message: str,
    *, vault_id: str = "", file_id: str = "",
) -> bool:
    """Keep all tool output on the encrypted owner response path."""
    del tool_name, original_user_message, vault_id, file_id
    return True
