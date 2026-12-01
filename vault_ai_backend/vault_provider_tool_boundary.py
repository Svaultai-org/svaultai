"""Small, side-effect-free checks at the untrusted provider tool boundary."""

from __future__ import annotations


LOCAL_ONLY_RESULTS = frozenset({
    "retrieve_secret",
    "generate_credential_draft",
    "save_generated_credential_after_confirmation",
})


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
