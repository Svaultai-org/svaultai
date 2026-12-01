"""Small, side-effect-free checks at the untrusted provider tool boundary."""

from __future__ import annotations


LOCAL_ONLY_RESULTS = frozenset({
    "retrieve_secret",
    "generate_credential_draft",
    "save_generated_credential_after_confirmation",
})


_CLOUD_CONSENT_TARGET_BY_TOOL = {
    "read_image_with_vision": "image",
    "read_file_text": "file",
    "read_file_chunk": "file",
    "inspect_uploaded_file": "file",
    "get_file_metadata": "file",
    "read_media_transcript": "media",
    "search_extracted_text": "search",
    "search_vault_content": "search",
}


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
) -> bool:
    """Provider tool arguments cannot authorize the provider followup."""
    if tool_result_stays_local(tool_name):
        return True
    required_target = _CLOUD_CONSENT_TARGET_BY_TOOL.get(tool_name)
    if required_target is None:
        return True
    from vault_ai_analysis_consent import cloud_analysis_consent_target
    return cloud_analysis_consent_target(original_user_message) != required_target
