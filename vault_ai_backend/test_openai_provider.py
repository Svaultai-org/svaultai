

from __future__ import annotations

import asyncio
import inspect
import io
import json
import logging
import os
import re
import unittest
from unittest import mock

from vault_ai_provider import (
    ChatCompletionResult,
    DEFAULT_MAX_RETRIES,
    DEFAULT_TIMEOUT_SECONDS,
    PROVIDER_OPENAI,
    PROVIDERS,
    ProviderConfigurationError,
    active_fallback_provider_name,
    active_provider_name,
    chat_complete_with_fallback,
    chat_completion_compat_kwargs,
    completion_token_limit_kwargs,
    get_chat_client,
    get_chat_client_sync,
    is_valid_provider,
    check_provider_readiness,
    safe_provider_error_category,
    safe_provider_request_id,
)


def _run(coro):
    return asyncio.new_event_loop().run_until_complete(coro)


class ClosedSetProviderTests(unittest.TestCase):
    def test_only_openai_is_in_the_closed_set(self):
        self.assertEqual(PROVIDERS, (PROVIDER_OPENAI,))
        self.assertEqual(PROVIDER_OPENAI, "openai")

    def test_is_valid_provider_accepts_openai(self):
        self.assertTrue(is_valid_provider(PROVIDER_OPENAI))

    def test_is_valid_provider_rejects_everything_else(self):
        for v in ("hermes", "vendor_x", "", None, 0, ["openai"]):
            self.assertFalse(is_valid_provider(v))

    def test_active_provider_is_always_openai(self):
        self.assertEqual(active_provider_name(), PROVIDER_OPENAI)
        self.assertEqual(active_fallback_provider_name(), PROVIDER_OPENAI)


class ClientConstructionTests(unittest.TestCase):
    def setUp(self):
        self._prev_key = os.environ.get("OPENAI_API_KEY")

    def tearDown(self):
        if self._prev_key is None:
            os.environ.pop("OPENAI_API_KEY", None)
        else:
            os.environ["OPENAI_API_KEY"] = self._prev_key

    def test_openai_client_constructs_with_key(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        client = get_chat_client()
        self.assertIsNotNone(client)

    def test_openai_client_raises_without_key(self):
        os.environ.pop("OPENAI_API_KEY", None)
        with self.assertRaises(ProviderConfigurationError):
            get_chat_client()

    def test_explicit_unknown_provider_rejected(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        for v in ("hermes", "vendor_x", "nous"):
            with self.subTest(v=v):
                with self.assertRaises(ProviderConfigurationError):
                    get_chat_client(provider=v)

    def test_sync_client_factory_constructs(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        client = get_chat_client_sync()
        self.assertIsNotNone(client)

    def test_sync_client_factory_rejects_unknown_provider(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        with self.assertRaises(ProviderConfigurationError):
            get_chat_client_sync(provider="hermes")


class ChatCompletionResultShapeTests(unittest.TestCase):
    def test_to_dict_does_not_leak_content(self):
        r = ChatCompletionResult(
            provider_used="openai",
            model="gpt-4o-mini",
            content="this would leak the response if to_dict were naive",
            finish_reason="stop",
        )
        d = r.to_dict()
                                             
        self.assertEqual(d["provider_used"], "openai")
        self.assertEqual(d["model"], "gpt-4o-mini")
        self.assertEqual(d["finish_reason"], "stop")
        self.assertEqual(d["used_fallback"], False)
                                                
        self.assertIn("content_len", d)
        self.assertNotIn("content", d)
        self.assertNotIn("messages", d)
        for v in d.values():
            self.assertNotIn(
                "leak the response", str(v),
                "to_dict() must NEVER include the response content",
            )


class ChatCompleteTests(unittest.TestCase):
    def setUp(self):
        self._prev_key = os.environ.get("OPENAI_API_KEY")
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"

    def tearDown(self):
        if self._prev_key is None:
            os.environ.pop("OPENAI_API_KEY", None)
        else:
            os.environ["OPENAI_API_KEY"] = self._prev_key

    def test_chat_complete_returns_typed_result(self):
                                                                
        fake_response = mock.MagicMock()
        fake_response.choices = [
            mock.MagicMock(
                message=mock.MagicMock(content="hi from the vault"),
                finish_reason="stop",
            )
        ]
        fake_client = mock.MagicMock()
        fake_client.chat.completions.create = mock.AsyncMock(
            return_value=fake_response,
        )
        with mock.patch(
            "vault_ai_provider.get_chat_client",
            return_value=fake_client,
        ):
            result = _run(chat_complete_with_fallback(
                messages=[{"role": "user", "content": "hello"}],
                model="gpt-4o-mini",
            ))
        self.assertIsInstance(result, ChatCompletionResult)
        self.assertEqual(result.provider_used, "openai")
        self.assertEqual(result.model, "gpt-4o-mini")
        self.assertEqual(result.content, "hi from the vault")
        self.assertEqual(result.finish_reason, "stop")
        self.assertFalse(result.used_fallback)

    def test_luna_wrapper_uses_compatible_parameters_without_replay(self):
        fake_response = mock.MagicMock()
        fake_response.choices[0].message.content = "synthetic answer"
        fake_response.choices[0].finish_reason = "stop"
        client = mock.MagicMock()
        client.chat.completions.create = mock.AsyncMock(
            return_value=fake_response,
        )
        with mock.patch("vault_ai_provider.get_chat_client", return_value=client):
            result = _run(chat_complete_with_fallback(
                messages=[{"role": "user", "content": "synthetic prompt"}],
                model="gpt-6-luna", temperature=0.3, max_tokens=900,
            ))
        sent = client.chat.completions.create.await_args.kwargs
        self.assertEqual(sent["model"], "gpt-6-luna")
        self.assertEqual(sent["max_completion_tokens"], 900)
        self.assertEqual(sent["reasoning_effort"], "none")
        self.assertNotIn("max_tokens", sent)
        self.assertNotIn("temperature", sent)
        self.assertEqual(client.chat.completions.create.await_count, 1)
        self.assertEqual(result.content, "synthetic answer")

    def test_gpt54_wrapper_preserves_tool_compatible_effort_and_cap(self):
        fake_response = mock.MagicMock()
        fake_response.choices[0].message.content = "synthetic answer"
        fake_response.choices[0].finish_reason = "stop"
        client = mock.MagicMock()
        client.chat.completions.create = mock.AsyncMock(
            return_value=fake_response,
        )
        with mock.patch("vault_ai_provider.get_chat_client", return_value=client):
            result = _run(chat_complete_with_fallback(
                messages=[{"role": "user", "content": "synthetic prompt"}],
                model="gpt-5.4-mini", temperature=0.3, max_tokens=900,
            ))
        sent = client.chat.completions.create.await_args.kwargs
        self.assertEqual(sent["model"], "gpt-5.4-mini")
        self.assertEqual(sent["max_completion_tokens"], 900)
        self.assertEqual(sent["reasoning_effort"], "none")
        self.assertEqual(sent["temperature"], 0.3)
        self.assertNotIn("max_tokens", sent)
        self.assertEqual(client.chat.completions.create.await_count, 1)
        self.assertEqual(result.content, "synthetic answer")


class ModelFamilyCompatibilityTests(unittest.TestCase):
    def test_sdk_serializes_new_model_parameters_without_network(self):
        import httpx
        from openai import AsyncOpenAI

        async def request_for(model, *, tools=False):
            recorded = []

            def respond(request):
                recorded.append(json.loads(request.content))
                return httpx.Response(200, json={
                    "id": "chatcmpl-synthetic", "object": "chat.completion",
                    "created": 0, "model": model,
                    "choices": [{"index": 0, "finish_reason": "stop",
                                 "message": {"role": "assistant",
                                             "content": "OK"}}],
                })

            async with httpx.AsyncClient(
                transport=httpx.MockTransport(respond),
            ) as http_client:
                client = AsyncOpenAI(
                    api_key="sk-test-synthetic", http_client=http_client,
                    base_url="https://synthetic.invalid/v1",
                )
                options = chat_completion_compat_kwargs(
                    model, max_tokens=120, tools=tools,
                )
                if tools:
                    options["tools"] = [{
                        "type": "function",
                        "function": {
                            "name": "synthetic_lookup",
                            "description": "Synthetic local test function",
                            "parameters": {"type": "object", "properties": {}},
                        },
                    }]
                await client.chat.completions.create(
                    model=model,
                    messages=[{"role": "user", "content": "synthetic"}],
                    **options,
                )
            return recorded

        for model, with_tools in (
            ("gpt-5.4-mini", True), ("gpt-6-luna", False),
        ):
            with self.subTest(model=model):
                sent = asyncio.run(request_for(model, tools=with_tools))
                self.assertEqual(len(sent), 1)
                self.assertEqual(sent[0]["model"], model)
                self.assertEqual(sent[0]["reasoning_effort"], "none")
                self.assertEqual(sent[0]["max_completion_tokens"], 120)
                self.assertNotIn("max_tokens", sent[0])
                self.assertEqual(bool(sent[0].get("tools")), with_tools)

    def test_gpt54_chat_tools_use_none_effort(self):
        self.assertEqual(
            chat_completion_compat_kwargs(
                "gpt-5.4-mini", max_tokens=500,
                temperature=0.2, tools=True,
            ),
            {"max_completion_tokens": 500, "reasoning_effort": "none",
             "temperature": 0.2},
        )

    def test_luna_tool_calls_use_none_and_completion_tokens(self):
        self.assertEqual(
            chat_completion_compat_kwargs(
                "gpt-6-luna", max_tokens=500,
                temperature=0.2, tools=True,
            ),
            {"max_completion_tokens": 500, "reasoning_effort": "none"},
        )

    def test_legacy_model_keeps_existing_sampling_parameters(self):
        self.assertEqual(
            chat_completion_compat_kwargs(
                "gpt-4o-mini", max_tokens=500, temperature=0.2,
            ),
            {"max_tokens": 500, "temperature": 0.2},
        )

    def test_unsupported_gpt6_tool_models_fail_before_request(self):
        for model in ("gpt-6.1-terra", "gpt-6.1-sol", "gpt-6.2-sol"):
            with self.subTest(model=model):
                with self.assertRaises(ProviderConfigurationError):
                    chat_completion_compat_kwargs(model, tools=True)

    def test_newer_non_tool_families_do_not_send_temperature(self):
        cases = (
            ("gpt-6-luna", "none"),
            ("gpt-6.1-terra", "none"),
            ("gpt-6.2-sol", "low"),
            ("gpt-6-astra", "low"),
        )
        for model, effort in cases:
            with self.subTest(model=model):
                self.assertEqual(
                    chat_completion_compat_kwargs(
                        model, max_tokens=400, temperature=0.0,
                    ),
                    {"max_completion_tokens": 400,
                     "reasoning_effort": effort},
                )
        self.assertEqual(
            completion_token_limit_kwargs("gpt-6-luna", 321),
            {"max_completion_tokens": 321},
        )


class ProviderReadinessTests(unittest.TestCase):
    def setUp(self):
        self._prev_key = os.environ.get("OPENAI_API_KEY")

    def tearDown(self):
        if self._prev_key is None:
            os.environ.pop("OPENAI_API_KEY", None)
        else:
            os.environ["OPENAI_API_KEY"] = self._prev_key

    def test_missing_credential_is_reported_without_a_probe(self):
        os.environ.pop("OPENAI_API_KEY", None)
        result = _run(check_provider_readiness(model="gpt-test"))
        self.assertFalse(result.credential_present)
        self.assertEqual(result.provider_authentication_status, "not_configured")
        self.assertNotIn("key", result.to_dict())

    def test_successful_metadata_probe_sends_no_prompt(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        client = mock.MagicMock()
        client.models.retrieve = mock.AsyncMock(return_value=object())
        client.chat.completions.create = mock.AsyncMock(return_value=object())
        with mock.patch("vault_ai_provider.get_chat_client", return_value=client):
            result = _run(check_provider_readiness(model="gpt-test"))
        client.models.retrieve.assert_awaited_once_with("gpt-test")
        self.assertEqual(client.chat.completions.create.await_count, 1)
        self.assertTrue(result.provider_reachable)
        self.assertEqual(result.billing_rate_limit_category, "ready")

    def test_billing_inactive_is_distinct_and_request_id_is_safe(self):
        os.environ["OPENAI_API_KEY"] = "sk-test-dummy"
        exc = RuntimeError("secret provider message")
        exc.status_code = 429
        exc.body = {"error": {"code": "billing_not_active"}}
        exc.request_id = "req_safe_123"
        client = mock.MagicMock()
        client.models.retrieve = mock.AsyncMock(return_value=object())
        client.chat.completions.create = mock.AsyncMock(side_effect=exc)
        with mock.patch("vault_ai_provider.get_chat_client", return_value=client):
            result = _run(check_provider_readiness(model="gpt-test"))
        self.assertEqual(result.billing_rate_limit_category,
                         "provider_billing_inactive")
        self.assertEqual(result.request_id, "req_safe_123")
        self.assertNotIn("secret provider message", str(result.to_dict()))

    def test_closed_error_categories(self):
        cases = (
            (401, {}, "provider_authentication"),
            (429, {}, "provider_rate_limit"),
            (404, {}, "provider_unsupported_model"),
            (500, {}, "provider_unavailable"),
        )
        for status, body, expected in cases:
            exc = RuntimeError("must remain private")
            exc.status_code = status
            exc.body = body
            self.assertEqual(safe_provider_error_category(exc), expected)

    def test_timeout_and_header_request_id(self):
        exc = TimeoutError("private")
        exc.response = mock.MagicMock(headers={"x-request-id": "req_header"})
        self.assertEqual(safe_provider_error_category(exc), "provider_timeout")
        self.assertEqual(safe_provider_request_id(exc), "req_header")


class SourceGuardTests(unittest.TestCase):
    def test_provider_module_has_no_hermes_references(self):
        with open("vault_ai_provider.py", "r", encoding="utf-8") as f:
            src = f.read()
        for needle in (
            "PROVIDER_HERMES",
            "hermes_chat_model",
            "hermes_intent_model",
            "hermes_base_url",
            "hermes_api_key_env",
            "NOUS_API_KEY",
            "_hermes_client",
            "nousresearch",
        ):
            self.assertNotIn(needle, src, f"vault_ai_provider.py must "
                             f"not contain {needle!r}")

    def test_module_only_owns_async_openai_construction(self):
        with open("vault_ai_provider.py", "r", encoding="utf-8") as f:
            src = f.read()
        self.assertIn("AsyncOpenAI(", src)


if __name__ == "__main__":
    unittest.main()
