from unittest.mock import patch

import extractor
import vault_file_read_composer
import vault_memory_answer_composer


def test_redaction_rule_failure_never_returns_original_secret():
    class BrokenRule:
        def sub(self, replacement, text):
            raise RuntimeError("redactor failed")

    with patch.object(extractor, "_COMPILED_RULES", [(BrokenRule(), "x")]):
        assert extractor.redact_message("private canary") == "[private text omitted]"


def test_composers_fail_closed_if_redactor_import_or_call_fails():
    with patch.object(extractor, "redact_message", side_effect=RuntimeError()):
        assert vault_file_read_composer._redact_text("private canary") == (
            "[private text omitted]"
        )
        assert vault_memory_answer_composer._redact_text("private canary") == (
            "[private text omitted]"
        )
