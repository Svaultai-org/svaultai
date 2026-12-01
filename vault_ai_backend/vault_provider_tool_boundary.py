"""Small, side-effect-free checks at the untrusted provider tool boundary."""

from __future__ import annotations

import json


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
}

_PROVIDER_FIELDS_BY_TOOL = {
    "read_file_text": frozenset({
        "file_name", "asset_type", "text", "truncated",
        "extracted_text_status",
    }),
    "read_file_chunk": frozenset({
        "file_name", "chunk_index", "text", "truncated",
    }),
    "read_media_transcript": frozenset({
        "file_name", "transcript", "text", "truncated",
    }),
    "inspect_uploaded_file": frozenset({
        "file_name", "content_type", "asset_type", "document_purpose",
        "summary_short", "analysis_status",
    }),
    "get_file_metadata": frozenset({
        "file_name", "content_type", "asset_type", "analysis_status",
    }),
    "read_image_with_vision": frozenset({
        "file_name", "analysis", "model", "truncated",
    }),
}


def provider_safe_tool_result(tool_name: str, raw_result: object) -> str:
    """Send only fields needed for an explicitly consented file followup."""
    allowed = _PROVIDER_FIELDS_BY_TOOL.get(tool_name)
    if allowed is None:
        return '{"error":"private_result_unavailable"}'
    try:
        payload = json.loads(raw_result) if isinstance(raw_result, str) else raw_result
    except (TypeError, ValueError):
        return '{"error":"private_result_unavailable"}'
    if not isinstance(payload, dict):
        return '{"error":"private_result_unavailable"}'
    if payload.get("error"):
        return '{"error":"file_read_unavailable"}'
    projected = {}
    for key in sorted(allowed):
        if key not in payload:
            continue
        value = payload[key]
        if not isinstance(value, (str, int, bool)) or (
            isinstance(value, str) and len(value) > 12_000
        ):
            return '{"error":"private_result_unavailable"}'
        projected[key] = value
    return json.dumps(
        projected,
        ensure_ascii=False,
    )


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
    """Only the authenticated turn's trusted context may authorize followup."""
    del original_user_message  # Untrusted text is never proof at this sink.
    if tool_result_stays_local(tool_name):
        return True
    required_target = _CLOUD_CONSENT_TARGET_BY_TOOL.get(tool_name)
    if required_target is None:
        return True
    from vault_ai_analysis_consent import (
        file_cloud_analysis_allowed,
        trusted_cloud_analysis_consented,
    )
    return not (
        trusted_cloud_analysis_consented(required_target)
        and file_cloud_analysis_allowed(vault_id, file_id)
    )
