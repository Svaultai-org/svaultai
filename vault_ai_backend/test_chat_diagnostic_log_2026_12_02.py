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

from chat_diagnostic_log import ChatDiagnosticLogger, discard_legacy_chat_print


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


if __name__ == "__main__":
    unittest.main()
