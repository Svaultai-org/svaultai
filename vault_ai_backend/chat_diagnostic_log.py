"""Value-free diagnostics for the legacy server-side chat paths.

Chat handles decrypted text and credential drafts.  Call sites may still pass
values to the logger, so this adapter deliberately ignores the format string,
arguments, and traceback.  The source line is a stable code-path marker; the
trace is generated on the server and cannot be chosen by a client.
"""

from __future__ import annotations

import logging
import re
import secrets
import sys


_SAFE_EXCEPTION_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,63}\Z")


class ChatDiagnosticLogger:
    def __init__(self, sink: logging.Logger) -> None:
        self._sink = sink
        self._trace = secrets.token_hex(8)

    def _emit(self, level: int, event: str, *, with_exception: bool = False) -> None:
        try:
            site = sys._getframe(2).f_lineno
        except (AttributeError, ValueError):
            site = 0
        exception_name = "none"
        if with_exception:
            exc = sys.exc_info()[1]
            if exc is not None:
                candidate = type(exc).__name__
                if _SAFE_EXCEPTION_NAME.fullmatch(candidate):
                    exception_name = candidate
        self._sink.log(
            level,
            "chat_diagnostic event=%s trace=%s site=%d error_type=%s",
            event,
            self._trace,
            site,
            exception_name,
        )

    def debug(self, *_args: object, **_kwargs: object) -> None:
        # The old per-turn debug stream is unnecessary in production.
        return None

    def info(self, *_args: object, **_kwargs: object) -> None:
        # Previous production filtering dropped verbose CHAT-TRACE lines.
        # Do not reintroduce one log line per branch under a new prefix.
        return None

    def warning(self, *_args: object, **_kwargs: object) -> None:
        self._emit(logging.WARNING, "warning", with_exception=True)

    def error(self, *_args: object, **_kwargs: object) -> None:
        self._emit(logging.ERROR, "error", with_exception=True)

    def exception(self, *_args: object, **_kwargs: object) -> None:
        # Never use Logger.exception here: it prints a traceback whose text
        # can include decrypted chat, vault metadata, or provider bodies.
        self._emit(logging.ERROR, "exception", with_exception=True)


def discard_legacy_chat_print(*_args: object, **_kwargs: object) -> None:
    """Suppress old stdout diagnostics, including already formatted values."""
    return None
