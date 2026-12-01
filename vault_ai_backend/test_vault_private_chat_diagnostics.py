import logging
from unittest.mock import patch

from vault_private_chat_diagnostics import (
    PrivateChatDiagnosticFilter, private_diagnostic_print,
)


def test_production_filters_private_chat_logs_and_stdout(capsys):
    with patch.dict("os.environ", {"VAULTAI_ENV": "production",
                                   "VAULTAI_CHAT_PRIVATE_DIAGNOSTICS": "true"}):
        log_filter = PrivateChatDiagnosticFilter()
        record = logging.LogRecord("main", logging.INFO, "", 1,
                                   "[CHAT-DEBUG] service=%s", ("canary",), None)
        assert not log_filter.filter(record)
        formatted = logging.LogRecord("main", logging.INFO, "", 1,
                                      "%s", ("[CHAT-TRACE] vault=canary",), None)
        assert not log_filter.filter(formatted)
        private_diagnostic_print("[BRAIN-TRACE-DXR] vault=canary")
        assert capsys.readouterr().out == ""
        private_diagnostic_print("startup ready")
        assert capsys.readouterr().out == "startup ready\n"


def test_local_diagnostics_need_explicit_opt_in(capsys):
    with patch.dict("os.environ", {"VAULTAI_ENV": "local",
                                   "VAULTAI_CHAT_PRIVATE_DIAGNOSTICS": "true"}):
        private_diagnostic_print("[CHAT-DEBUG] test")
        assert capsys.readouterr().out == "[CHAT-DEBUG] test\n"
