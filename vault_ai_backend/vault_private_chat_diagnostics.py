"""Keep private chat diagnostics out of production process logs."""

from __future__ import annotations

import builtins
import logging
import os


_PRIVATE_PREFIXES = (
    "[CHAT-", "[BRAIN-TRACE", "[VAULT-DEBUG", "[UPLOAD-TIMING]",
    "[INSPECT]",
    "Chat request from vault:",
)


def private_diagnostics_enabled() -> bool:
    environment = os.getenv("VAULTAI_ENV", "production").strip().lower()
    return (
        environment in {"development", "dev", "local", "test", "ci"}
        and os.getenv("VAULTAI_CHAT_PRIVATE_DIAGNOSTICS", "false")
        .strip().lower() in {"1", "true", "yes", "on"}
    )


class PrivateChatDiagnosticFilter(logging.Filter):
    def filter(self, record: logging.LogRecord) -> bool:
        if private_diagnostics_enabled():
            return True
        # Some callers use logger.info("%s", private_trace), so inspect the
        # formatted text before the logging handler writes it.
        try:
            message = record.getMessage()
        except Exception:
            return False
        return not message.startswith(_PRIVATE_PREFIXES)


def private_diagnostic_print(*args: object, **kwargs: object) -> None:
    if args and isinstance(args[0], str):
        if args[0].startswith(_PRIVATE_PREFIXES):
            if not private_diagnostics_enabled():
                return
    builtins.print(*args, **kwargs)
