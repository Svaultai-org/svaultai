"""Explicit, per-action consent for sending private vault evidence to OpenAI.

General user-authored chat has a separate product contract. This gate is only
for decrypted file/search/image evidence that the backend would otherwise add
to an OpenAI request without a separate instruction from the vault owner.
"""

from __future__ import annotations

import re


_COMMAND = re.compile(
    r"^send\s+(?:this|the|my|these)\s+"
    r"(?:file|document|photo|image|video|recording|vault\s+content|"
    r"vault\s+search\s+results|search\s+results|files)\s+"
    r"to\s+openai\b(?:\s+(?:to\s+analy[sz]e|for\s+analysis|"
    r"to\s+summari[sz]e|for\s+summari[sz]ation|to\s+inspect).*)?$",
    re.IGNORECASE | re.DOTALL,
)


def explicit_cloud_analysis_consent(user_message: str) -> bool:
    """Only an affirmative command at the start of this turn opts in."""
    if not isinstance(user_message, str):
        return False
    message = user_message.strip()
    if len(message) > 500 or re.search(
        r"\b(?:not|never|don't|do\s+not|without)\b",
        message, re.IGNORECASE,
    ):
        return False
    return bool(_COMMAND.fullmatch(message))


def cloud_analysis_instruction(
    item: str, *, command: str = "Send this file to OpenAI to analyze it."
) -> str:
    return (
        f"To have OpenAI analyze {item}, ask: "
        f"“{command}” "
        "That sends the selected data to OpenAI for this request."
    )
