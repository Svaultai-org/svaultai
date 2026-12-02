"""Leak regressions for production chat diagnostics (no database required)."""

from __future__ import annotations

import ast
import asyncio
import io
import logging
from pathlib import Path
import sys
import types
import unittest
from contextlib import redirect_stdout
from unittest import mock

from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
from starlette.middleware.errors import ServerErrorMiddleware
from starlette.responses import JSONResponse, StreamingResponse

from chat_diagnostic_log import (
    ChatDiagnosticLogger, PrivateChatLogScopeMiddleware,
    PrivateChatUnhandledError,
    discard_legacy_chat_print, install_private_chat_log_guard,
    response_error_class,
)


class TestChatDiagnosticLog(unittest.TestCase):
    def setUp(self) -> None:
        self.output = io.StringIO()
        self.sink = logging.getLogger("chat-diagnostic-private-test")
        self.sink.handlers.clear()
        self.sink.propagate = False
        self.sink.setLevel(logging.DEBUG)
        handler = logging.StreamHandler(self.output)
        handler.setFormatter(logging.Formatter("%(message)s"))
        self.sink.addHandler(handler)
        self.safe = ChatDiagnosticLogger(self.sink)

    def test_info_diagnostic_is_suppressed(self) -> None:
        self.safe.info(
            "[CHAT-TRACE] person_document_lookup vault=%s person=%r "
            "service=%s request=%s",
            "tenant-7cfe-canary",
            "Person-Noah-canary",
            "Service-Atlas-canary",
            "request-header-canary",
        )
        self.assertEqual(self.output.getvalue(), "")

    def test_warning_keeps_only_generated_trace_and_code_site(self) -> None:
        self.safe.warning(
            "[CHAT-TRACE] person_document_lookup vault=%s person=%r "
            "service=%s request=%s",
            "tenant-7cfe-canary",
            "Person-Noah-canary",
            "Service-Atlas-canary",
            "request-header-canary",
        )
        line = self.output.getvalue()
        self.assertRegex(
            line,
            r"chat_diagnostic event=warning trace=[0-9a-f]{16} "
            r"site=\d+ error_type=none",
        )
        for secret in (
            "tenant-7cfe-canary", "Person-Noah-canary",
            "Service-Atlas-canary", "request-header-canary",
        ):
            self.assertNotIn(secret, line)

    def test_exception_discards_message_and_traceback(self) -> None:
        try:
            raise ValueError("secret draft Password-Canary-419")
        except ValueError:
            self.safe.exception(
                "[CHAT-DEBUG] service=%s person=%s",
                "Service-Atlas-canary", "Person-Noah-canary",
            )
        line = self.output.getvalue()
        self.assertIn("event=exception", line)
        self.assertIn("error_type=ValueError", line)
        self.assertNotIn("Password-Canary-419", line)
        self.assertNotIn("Service-Atlas-canary", line)
        self.assertNotIn("Person-Noah-canary", line)
        self.assertNotIn("Traceback", line)

    def test_legacy_print_is_discarded(self) -> None:
        stdout = io.StringIO()
        with redirect_stdout(stdout):
            discard_legacy_chat_print(
                "[CHAT-DEBUG] vault=tenant-7cfe-canary", flush=True,
            )
        self.assertEqual(stdout.getvalue(), "")

    def test_exact_name_resolver_does_not_print_vault_marker(self) -> None:
        from vault_exact_name_resolver import resolve_saved_name

        stdout = io.StringIO()
        with redirect_stdout(stdout):
            resolve_saved_name(
                vault_id="tenant-7cfe-canary",
                decrypted_message="find my private file",
                fetch_saved_names=lambda _vault, _limit: [],
                normalize_key=lambda value: (value or "").lower(),
            )
        self.assertEqual(stdout.getvalue(), "")

    def test_direct_search_and_draft_helpers_do_not_print_private_markers(self) -> None:
        from vault_complete_search import find_in_vault
        from vault_credential_command import extract_credential_command
        from vault_inspection_tools import generate_credential_draft
        from vault_pending_draft_state import apply_to_pending_draft

        stdout = io.StringIO()
        with redirect_stdout(stdout):
            find_in_vault(
                vault_id="tenant-7cfe-canary", key=b"bad",
                query="Person-Noah-canary", doc_kind="private-kind-canary",
            )
            generate_credential_draft(
                vault_id="tenant-7cfe-canary", key=b"bad",
                service_name="Service-Atlas-canary",
                username="private-username-canary",
            )
            extract_credential_command("save private-password-canary")
            apply_to_pending_draft(
                user_message="private-message-canary", draft={},
                generate_password=lambda: "unused",
            )
        self.assertEqual(stdout.getvalue(), "")

    def test_person_lookup_failure_omits_vault_and_exception_body(self) -> None:
        import vault_person_document_lookup as lookup

        fake_db_module = types.ModuleType("main")
        def fail_db() -> None:
            raise ValueError("Person-Noah-canary")
        fake_db_module.get_db = fail_db
        fake_psycopg = types.ModuleType("psycopg2")
        fake_psycopg.__path__ = []
        fake_extras = types.ModuleType("psycopg2.extras")
        fake_extras.RealDictCursor = object
        handler = logging.StreamHandler(self.output)
        lookup.logger.addHandler(handler)
        try:
            with mock.patch.dict(sys.modules, {
                "main": fake_db_module,
                "psycopg2": fake_psycopg,
                "psycopg2.extras": fake_extras,
            }):
                self.assertEqual(
                    lookup._query_matching_files(
                        "tenant-7cfe-canary", ("passport",),
                    ),
                    [],
                )
        finally:
            lookup.logger.removeHandler(handler)
        line = self.output.getvalue()
        self.assertIn("error_type=ValueError", line)
        self.assertNotIn("tenant-7cfe-canary", line)
        self.assertNotIn("Person-Noah-canary", line)
        self.assertNotIn("Traceback", line)

    def test_planner_failure_omits_exception_body(self) -> None:
        import vault_chat_planner_pipeline as pipeline

        handler = logging.StreamHandler(self.output)
        pipeline.logger.addHandler(handler)
        async def embed(_text: str):
            return None
        try:
            with mock.patch.object(
                pipeline, "get_last_assistant_result",
                side_effect=ValueError("Service-Atlas-canary"),
            ):
                decision = asyncio.run(pipeline.run_pipeline(
                    vault_id="tenant-7cfe-canary",
                    message="Person-Noah-canary",
                    embed_fn=embed,
                    coverage_loader=lambda _vault: {},
                    daemon_active_probe=lambda: False,
                ))
        finally:
            pipeline.logger.removeHandler(handler)
        self.assertFalse(decision.handled)
        line = self.output.getvalue()
        self.assertIn("error_type=ValueError", line)
        for canary in (
            "tenant-7cfe-canary", "Person-Noah-canary",
            "Service-Atlas-canary", "Traceback",
        ):
            self.assertNotIn(canary, line)

    def test_chat_entrypoints_bind_scoped_sinks_before_any_diagnostics(self) -> None:
        source = Path(__file__).with_name("main.py").read_text()
        self.assertIn("install_private_chat_log_guard()", source)
        self.assertIn(
            "app.add_middleware(PrivateChatLogScopeMiddleware)", source,
        )
        tree = ast.parse(source)
        for name in ("chat_endpoint", "ai_stream", "handle_tool_call"):
            with self.subTest(name=name):
                fn = next(
                    n for n in tree.body
                    if isinstance(n, ast.AsyncFunctionDef) and n.name == name
                )
                assignments = [
                    n for n in fn.body[:4]
                    if isinstance(n, ast.Assign)
                ]
                bound = {
                    target.id
                    for assignment in assignments
                    for target in assignment.targets
                    if isinstance(target, ast.Name)
                }
                self.assertTrue({"logger", "print"}.issubset(bound))
                self.assertLess(
                    max(n.lineno for n in assignments),
                    min(
                        n.lineno for n in ast.walk(fn)
                        if isinstance(n, ast.Call)
                        and isinstance(n.func, ast.Name)
                        and n.func.id == "print"
                    ),
                )

    def test_chat_scope_redacts_child_logger_values_and_tracebacks(self) -> None:
        old_factory = logging.getLogRecordFactory()
        install_private_chat_log_guard()
        child = logging.getLogger("vault_chat_brain_v2")
        old_level, old_propagate = child.level, child.propagate
        child.setLevel(logging.ERROR)
        child.addHandler(self.sink.handlers[0])
        child.propagate = False

        async def app(scope, receive, send):
            try:
                raise ValueError("private-exception-canary")
            except ValueError:
                child.exception(
                    "private-message-canary request=%s",
                    "private-request-canary\nINJECTED_LINE",
                )

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(_message):
            return None

        try:
            asyncio.run(PrivateChatLogScopeMiddleware(app)(
                {"type": "http", "path": "/chat"}, receive, send,
            ))
            line = self.output.getvalue()
            self.assertIn("chat_diagnostic event=redacted", line)
            for secret in (
                "private-exception-canary", "private-message-canary",
                "private-request-canary", "INJECTED_LINE", "Traceback",
            ):
                self.assertNotIn(secret, line)

            self.output.seek(0)
            self.output.truncate(0)
            asyncio.run(PrivateChatLogScopeMiddleware(app)(
                {"type": "http", "path": "/health"}, receive, send,
            ))
            self.assertIn("chat_diagnostic event=redacted", self.output.getvalue())
            self.assertNotIn("private-message-canary", self.output.getvalue())

            outside = logging.getLogger("outside-chat-test")
            outside.setLevel(logging.ERROR)
            outside.addHandler(self.sink.handlers[0])
            outside.propagate = False
            try:
                self.output.seek(0)
                self.output.truncate(0)
                outside.error("outside-canary")
                self.assertIn("outside-canary", self.output.getvalue())
            finally:
                outside.removeHandler(self.sink.handlers[0])
        finally:
            child.removeHandler(self.sink.handlers[0])
            child.setLevel(old_level)
            child.propagate = old_propagate
            logging.setLogRecordFactory(old_factory)

    def test_chat_scope_keeps_only_closed_shape_adapter_marker(self) -> None:
        old_factory = logging.getLogRecordFactory()
        install_private_chat_log_guard()

        async def app(scope, receive, send):
            try:
                raise ValueError("private-exception-canary")
            except ValueError:
                self.safe.exception("private-message-canary")

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(_message):
            return None

        try:
            asyncio.run(PrivateChatLogScopeMiddleware(app)(
                {"type": "http", "path": "/chat"}, receive, send,
            ))
            line = self.output.getvalue()
            self.assertIn("chat_diagnostic event=exception", line)
            self.assertIn("error_type=ValueError", line)
            self.assertNotIn("private-exception-canary", line)
        finally:
            logging.setLogRecordFactory(old_factory)

    def test_parallel_non_chat_request_keeps_its_own_logs(self) -> None:
        old_factory = logging.getLogRecordFactory()
        install_private_chat_log_guard()
        logger = logging.getLogger("parallel-scope-test")
        old_level, old_propagate = logger.level, logger.propagate
        logger.setLevel(logging.ERROR)
        logger.addHandler(self.sink.handlers[0])
        logger.propagate = False
        ready = asyncio.Event()

        async def app(scope, receive, send):
            if scope["path"] == "/chat":
                await ready.wait()
                logger.error("chat-private-canary")
            else:
                logger.error("health-public-canary")
                ready.set()

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(_message):
            return None

        middleware = PrivateChatLogScopeMiddleware(app)
        try:
            async def run_both():
                await asyncio.gather(
                    middleware({"type": "http", "path": "/chat"}, receive, send),
                    middleware({"type": "http", "path": "/health"}, receive, send),
                )

            asyncio.run(run_both())
            output = self.output.getvalue()
            self.assertIn("health-public-canary", output)
            self.assertIn("chat_diagnostic event=redacted", output)
            self.assertNotIn("chat-private-canary", output)
        finally:
            logger.removeHandler(self.sink.handlers[0])
            logger.setLevel(old_level)
            logger.propagate = old_propagate
            logging.setLogRecordFactory(old_factory)

    def test_stream_failure_reaches_outer_logger_without_private_values(self) -> None:
        old_factory = logging.getLogRecordFactory()
        install_private_chat_log_guard()
        outer_logger = logging.getLogger("uvicorn.error")
        old_level, old_propagate = outer_logger.level, outer_logger.propagate
        outer_logger.setLevel(logging.ERROR)
        outer_logger.addHandler(self.sink.handlers[0])
        outer_logger.propagate = False
        sent = []
        caught = []

        async def app(scope, receive, send):
            async def body():
                logging.getLogger("vault_chat_stream_probe").error(
                    "stream-body-private-canary"
                )
                yield b"data: synthetic\n\n"
                raise ValueError("stream-exception-private-canary")

            await StreamingResponse(body(), media_type="text/event-stream")(
                scope, receive, send,
            )

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(message):
            sent.append(message)

        async def run():
            outer = ServerErrorMiddleware(PrivateChatLogScopeMiddleware(app))
            try:
                await outer(
                    {"type": "http", "path": "/chat", "method": "POST",
                     "headers": [], "asgi": {"version": "3.0", "spec_version": "2.4"}},
                    receive, send,
                )
            except Exception as exc:
                caught.append(exc)
                outer_logger.exception("Exception in ASGI application")

        try:
            asyncio.run(run())
            self.assertEqual(len(caught), 1)
            self.assertIsInstance(caught[0], PrivateChatUnhandledError)
            self.assertIsNone(caught[0].__context__)
            self.assertIsNone(caught[0].__cause__)
            self.assertEqual(response_error_class(caught[0]), "ValueError")
            self.assertEqual(sent[0]["status"], 200)
            self.assertTrue(any(item["type"] == "http.response.body" for item in sent))
            line = self.output.getvalue()
            self.assertIn("Private chat request failed", line)
            self.assertNotIn("stream-body-private-canary", line)
            self.assertNotIn("stream-exception-private-canary", line)
        finally:
            outer_logger.removeHandler(self.sink.handlers[0])
            outer_logger.setLevel(old_level)
            outer_logger.propagate = old_propagate
            logging.setLogRecordFactory(old_factory)

    def test_unhandled_chat_error_retains_http_500_without_private_log(self) -> None:
        old_factory = logging.getLogRecordFactory()
        install_private_chat_log_guard()
        outer_logger = logging.getLogger("uvicorn.error")
        old_level, old_propagate = outer_logger.level, outer_logger.propagate
        outer_logger.setLevel(logging.ERROR)
        outer_logger.addHandler(self.sink.handlers[0])
        outer_logger.propagate = False
        sent = []

        async def app(scope, receive, send):
            raise ValueError("early-exception-private-canary")

        async def receive():
            return {"type": "http.request", "body": b"", "more_body": False}

        async def send(message):
            sent.append(message)

        async def run():
            outer = ServerErrorMiddleware(
                PrivateChatLogScopeMiddleware(app),
                handler=lambda _request, exc: JSONResponse(
                    {"detail": "internal_server_error",
                     "error_class": response_error_class(exc)}, status_code=500,
                ),
            )
            try:
                await outer(
                    {"type": "http", "path": "/chat", "method": "POST",
                     "headers": [], "asgi": {"version": "3.0", "spec_version": "2.4"}},
                    receive, send,
                )
            except Exception:
                outer_logger.exception("Exception in ASGI application")

        try:
            asyncio.run(run())
            self.assertEqual(sent[0]["status"], 500)
            self.assertIn(b'"error_class":"ValueError"', sent[1]["body"])
            line = self.output.getvalue()
            self.assertIn("Private chat request failed", line)
            self.assertNotIn("early-exception-private-canary", line)
        finally:
            outer_logger.removeHandler(self.sink.handlers[0])
            outer_logger.setLevel(old_level)
            outer_logger.propagate = old_propagate
            logging.setLogRecordFactory(old_factory)

    def test_handled_chat_http_error_keeps_its_status_and_detail(self) -> None:
        app = FastAPI()

        @app.get("/chat")
        def denied():
            raise HTTPException(status_code=429, detail="rate_limited")

        app.add_middleware(PrivateChatLogScopeMiddleware)
        response = TestClient(app).get("/chat")
        self.assertEqual(response.status_code, 429)
        self.assertEqual(response.json(), {"detail": "rate_limited"})

    def test_safe_wrapper_rejects_non_class_marker(self) -> None:
        error = PrivateChatUnhandledError("Private token canary")
        self.assertEqual(response_error_class(error), "Exception")
        self.assertNotIn("token", str(error))


if __name__ == "__main__":
    unittest.main()
