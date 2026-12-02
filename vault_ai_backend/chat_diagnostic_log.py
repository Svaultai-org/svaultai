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
from contextvars import ContextVar
from typing import Any, Awaitable, Callable


_SAFE_EXCEPTION_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,63}\Z")
_SAFE_TRACE = re.compile(r"[0-9a-f]{16}\Z")
_CHAT_LOG_SCOPE: ContextVar[bool] = ContextVar(
    "svaultai_private_chat_log_scope", default=False,
)
_SAFE_DIAGNOSTIC_FORMAT = (
    "chat_diagnostic event=%s trace=%s site=%d error_type=%s"
)
_DIRECT_PRIVATE_MODULES = frozenset({
    "vault_answer_planner", "vault_complete_search", "vault_credential_command",
    "vault_exact_name_resolver", "vault_followup_classifier",
    "vault_inspection_tools", "vault_pending_draft_state",
    "vault_person_document_lookup", "vault_result_context",
    "vault_secure_item_results_followup",
})


def _is_direct_private_logger(name: str) -> bool:
    module = name.rsplit(".", 1)[-1]
    return module.startswith("vault_chat_") or module in _DIRECT_PRIVATE_MODULES


def _is_value_free_diagnostic(record: logging.LogRecord) -> bool:
    """Allow only the adapter's generated, closed-shape failure marker."""
    if (
        record.module != "chat_diagnostic_log"
        or record.funcName != "_emit"
        or type(record.msg) is not str
        or record.msg != _SAFE_DIAGNOSTIC_FORMAT
    ):
        return False
    args = record.args
    if type(args) is not tuple or len(args) != 4:
        return False
    event, trace, site, error_type = args
    return (
        type(event) is str
        and event in {"warning", "error", "exception"}
        and type(trace) is str
        and _SAFE_TRACE.fullmatch(trace) is not None
        and type(site) is int and site >= 0
        and type(error_type) is str
        and (error_type == "none" or
             _SAFE_EXCEPTION_NAME.fullmatch(error_type) is not None)
    )


def install_private_chat_log_guard() -> None:
    """Redact chat logs before handlers format messages or tracebacks.

    A root-logger filter does not run for propagated child records, including
    the many lazy-imported chat modules.  A record factory does, regardless of
    the handler a module uses. Direct chat modules remain guarded when invoked
    outside /chat (for example, by a file-delete endpoint).
    """
    previous = logging.getLogRecordFactory()
    if getattr(previous, "_svaultai_private_chat_guard", False):
        return

    def guarded_factory(*args: Any, **kwargs: Any) -> logging.LogRecord:
        record = previous(*args, **kwargs)
        private = _CHAT_LOG_SCOPE.get() or _is_direct_private_logger(record.name)
        if private and not _is_value_free_diagnostic(record):
            record.name = "private_chat"
            record.msg = "chat_diagnostic event=redacted"
            record.args = ()
            record.exc_info = None
            record.exc_text = None
            record.stack_info = None
        return record

    guarded_factory._svaultai_private_chat_guard = True  # type: ignore[attr-defined]
    logging.setLogRecordFactory(guarded_factory)


class PrivateChatUnhandledError(RuntimeError):
    """Value-free exception for the outer ASGI error handler and server log."""

    def __init__(self, original_error_class: str) -> None:
        super().__init__("Private chat request failed")
        self.original_error_class = (
            original_error_class
            if _SAFE_EXCEPTION_NAME.fullmatch(original_error_class)
            else "Exception"
        )


def response_error_class(error: Exception) -> str:
    """Preserve the existing 500 response's class without retaining an error."""
    if isinstance(error, PrivateChatUnhandledError):
        return error.original_error_class
    return type(error).__name__


class PrivateChatLogScopeMiddleware:
    """Carry the log guard through the full async /chat request graph."""

    def __init__(self, app: Callable[..., Awaitable[None]]) -> None:
        self.app = app

    async def __call__(self, scope: dict, receive: Callable, send: Callable) -> None:
        if scope.get("type") != "http" or scope.get("path") != "/chat":
            await self.app(scope, receive, send)
            return
        token = _CHAT_LOG_SCOPE.set(True)
        safe_error: PrivateChatUnhandledError | None = None
        try:
            await self.app(scope, receive, send)
        except Exception as error:
            # ServerErrorMiddleware and Uvicorn log exceptions only after this
            # scope unwinds. Never let the original exception, whose message
            # or traceback may carry decrypted chat, escape to those loggers.
            ChatDiagnosticLogger(logging.getLogger(__name__)).exception()
            safe_error = PrivateChatUnhandledError(type(error).__name__)
        finally:
            _CHAT_LOG_SCOPE.reset(token)
        if safe_error is not None:
            # Raise outside the except block. ``raise ... from None`` hides
            # the original from Python's formatter but still retains it in
            # __context__, where other telemetry could inspect it.
            raise safe_error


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
