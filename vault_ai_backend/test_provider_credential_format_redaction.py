"""Synthetic credentials must not survive legacy provider prompt redaction."""

import pytest

from extractor import redact_message


@pytest.mark.parametrize(
    "secret",
    [
        "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.c2lnbmF0dXJlLXRlc3Q",
        "AKIA1234567890ABCDEF",
        "Bearer abcdefghijklmnopqrstuvwxyz0123456789",
        "-----BEGIN RSA PRIVATE KEY-----\nsynthetic-only-key\n-----END RSA PRIVATE KEY-----",
        "password is blue forest echo",
        "seed phrase: maple river orbit cloud",
    ],
)
def test_credential_formats_are_omitted_from_provider_prompt(secret):
    redacted = redact_message("Please explain this: " + secret)
    assert secret not in redacted
    assert "Please explain this:" in redacted


def test_multiline_key_is_removed_without_deleting_neighboring_text():
    redacted = redact_message(
        "Before\n-----BEGIN OPENSSH PRIVATE KEY-----\n"
        "synthetic-only-key\n-----END OPENSSH PRIVATE KEY-----\nAfter"
    )
    assert "synthetic-only-key" not in redacted
    assert "Before" in redacted
    assert "After" in redacted


def test_separate_secret_fields_and_following_clause_are_preserved():
    redacted = redact_message(
        "password is blue forest echo, pin: 123456; show my photos"
    )
    assert "blue forest echo" not in redacted
    assert "123456" not in redacted
    assert "password=***" in redacted
    assert "pin=***" in redacted
    assert "show my photos" in redacted


def test_ordinary_vault_search_remains_usable():
    query = "Find my passport and photos from the beach"
    assert redact_message(query) == query
