

from __future__ import annotations

import logging
import os
import json
from dataclasses import dataclass
from typing import Any, Optional

from openai import AsyncOpenAI


logger = logging.getLogger(__name__)


PROVIDER_OPENAI: str = "openai"

PROVIDERS: tuple[str, ...] = (PROVIDER_OPENAI,)


DEFAULT_TIMEOUT_SECONDS: float = 60.0
DEFAULT_MAX_RETRIES: int = 2


class ProviderConfigurationError(RuntimeError):
    pass


def completion_token_limit_kwargs(model: str, limit: int) -> dict[str, int]:
    """Return the token-limit parameter accepted by the model family."""
    normalized = str(model or "").strip().lower()
    key = (
        "max_completion_tokens"
        if normalized.startswith(("gpt-5", "gpt-6", "o1", "o3", "o4"))
        else "max_tokens"
    )
    return {key: int(limit)}


def chat_completion_compat_kwargs(
    model: str,
    *,
    max_tokens: Optional[int] = None,
    temperature: Optional[float] = None,
    tools: bool = False,
) -> dict[str, Any]:
    """Build Chat Completions sampling args for the selected model family.

    GPT-5.4+ and GPT-6 Luna/Sol can call functions on Chat Completions only
    at effort none. Other GPT-6 tool workflows require a separate Responses
    implementation; fail before sending content instead of retrying it on a
    different model. Reasoning tokens count toward the existing output caps.
    """
    normalized = str(model or "").strip().lower()
    kwargs: dict[str, Any] = {}
    if max_tokens is not None:
        kwargs.update(completion_token_limit_kwargs(model, max_tokens))
    if normalized.startswith("gpt-6"):
        supports_chat_tools = any(
            normalized == name or normalized.startswith(name + "-")
            for name in ("gpt-6-luna", "gpt-6-sol")
        )
        if tools and not supports_chat_tools:
            raise ProviderConfigurationError(
                "Configured model needs Responses API for tool calling"
            )
        needs_reasoning = normalized.startswith((
            "gpt-6.2-", "gpt-6.1-sol", "gpt-6-astra",
        ))
        kwargs["reasoning_effort"] = "low" if needs_reasoning else "none"
        return kwargs
    if normalized.startswith(("gpt-5.4", "gpt-5.5", "gpt-5.6")):
        kwargs["reasoning_effort"] = "none"
        if temperature is not None:
            kwargs["temperature"] = temperature
        return kwargs
    if normalized.startswith(("gpt-5", "o1", "o3", "o4")):
        # Older reasoning families may reject temperature and none effort.
        # Keep their existing request shape until separately validated.
        return kwargs
    if temperature is not None:
        kwargs["temperature"] = temperature
    return kwargs


def safe_provider_error_category(exc: BaseException) -> str:
    """Classify provider failures without serializing prompts or secrets."""
    name = type(exc).__name__.lower()
    status = getattr(exc, "status_code", None)
    error_code = _safe_provider_error_code(exc)
    if error_code in {"billing_not_active", "billing_hard_limit_reached"}:
        return "provider_billing_inactive"
    if error_code in {
        "insufficient_quota", "quota_exceeded", "credits_exhausted",
    }:
        return "provider_quota_exhausted"
    if status == 401 or "authentication" in name:
        return "provider_authentication"
    if status == 429 or "ratelimit" in name:
        return "provider_rate_limit"
    if "timeout" in name:
        return "provider_timeout"
    if status == 404 or "notfound" in name or error_code in {
        "model_not_found", "unsupported_model",
    }:
        return "provider_unsupported_model"
    if status == 400 or "badrequest" in name:
        return "provider_bad_request"
    if isinstance(exc, ProviderConfigurationError):
        return "provider_configuration"
    if status is not None and int(status) >= 500:
        return "provider_unavailable"
    if any(token in name for token in ("connection", "apierror")):
        return "provider_unavailable"
    return "provider_unavailable"


def _safe_provider_error_code(exc: BaseException) -> str:
    """Extract only a provider's closed-set error code, never its message."""
    candidates = [getattr(exc, "code", None), getattr(exc, "type", None)]
    body = getattr(exc, "body", None)
    if isinstance(body, dict):
        error = body.get("error", body)
        if isinstance(error, dict):
            candidates.extend((error.get("code"), error.get("type")))
    for candidate in candidates:
        value = str(candidate or "").strip().lower()
        if value:
            return value[:64]
    return ""


def safe_provider_request_id(exc: BaseException) -> str:
    """Return a bounded request identifier without inspecting response text."""
    value = getattr(exc, "request_id", None)
    if not value:
        response = getattr(exc, "response", None)
        headers = getattr(response, "headers", {}) or {}
        value = headers.get("x-request-id") or headers.get("request-id")
    return str(value or "").strip()[:128]


@dataclass(frozen=True)
class ProviderReadinessResult:
    provider_configured: bool
    model_configured: str
    credential_present: bool
    provider_reachable: bool
    provider_authentication_status: str
    billing_rate_limit_category: str
    request_id: str = ""

    def to_dict(self) -> dict[str, Any]:
        return {
            "provider_configured": self.provider_configured,
            "model_configured": self.model_configured,
            "credential_present": self.credential_present,
            "provider_reachable": self.provider_reachable,
            "provider_authentication_status": self.provider_authentication_status,
            "billing_rate_limit_category": self.billing_rate_limit_category,
            "request_id": self.request_id,
        }


async def check_provider_readiness(
    *, model: Optional[str] = None, timeout: float = 10.0,
    generation_probe: bool = True,
) -> ProviderReadinessResult:
    """Probe readiness without sending user content or logging probe content."""
    resolved_model = str(model or _resolve_model_name("chat") or "").strip()
    credential_present = bool(os.environ.get("OPENAI_API_KEY", "").strip())
    if not credential_present:
        return ProviderReadinessResult(
            True, resolved_model, False, False, "not_configured",
            "provider_configuration",
        )
    try:
        client = get_chat_client(timeout=timeout, max_retries=0)
        await client.models.retrieve(resolved_model)
        if generation_probe:
            kwargs: dict[str, Any] = {
                "model": resolved_model,
                "messages": [{"role": "user", "content": "OK"}],
            }
            kwargs.update(chat_completion_compat_kwargs(
                resolved_model, max_tokens=16, temperature=0,
            ))
            await client.chat.completions.create(**kwargs)
        return ProviderReadinessResult(
            True, resolved_model, True, True, "authenticated", "ready",
        )
    except Exception as exc:
        category = safe_provider_error_category(exc)
        reachable = category not in {"provider_timeout", "provider_unavailable"}
        auth = (
            "invalid" if category == "provider_authentication"
            else "authenticated" if reachable else "unknown"
        )
        logger.warning(
            "[PROVIDER-READINESS] category=%s reachable=%s auth=%s "
            "request_id=%s model=%s",
            category, str(reachable).lower(), auth,
            safe_provider_request_id(exc) or "none", resolved_model,
        )
        return ProviderReadinessResult(
            True, resolved_model, True, reachable, auth, category,
            safe_provider_request_id(exc),
        )


async def _provider_readiness_cli() -> None:
    print(json.dumps((await check_provider_readiness()).to_dict(), sort_keys=True))


def is_valid_provider(name: Any) -> bool:
    return isinstance(name, str) and name in PROVIDERS


def active_provider_name() -> str:


    return PROVIDER_OPENAI


def active_fallback_provider_name() -> str:

    return PROVIDER_OPENAI


def _openai_client(
    *,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    max_retries: int = DEFAULT_MAX_RETRIES,
) -> AsyncOpenAI:


    api_key = os.environ.get("OPENAI_API_KEY")
    if not api_key:
        raise ProviderConfigurationError(
            "OpenAI provider selected but OPENAI_API_KEY is not set"
        )
    return AsyncOpenAI(
        api_key=api_key,
        timeout=timeout,
        max_retries=max_retries,
    )


def get_chat_client(
    provider: Optional[str] = None,
    *,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
    max_retries: int = DEFAULT_MAX_RETRIES,
) -> AsyncOpenAI:


    if provider is not None and provider != PROVIDER_OPENAI:
        raise ProviderConfigurationError(
            f"unsupported provider {provider!r}; only "
            f"{PROVIDER_OPENAI!r} is supported"
        )
    return _openai_client(timeout=timeout, max_retries=max_retries)


@dataclass(frozen=True)
class ChatCompletionResult:


    provider_used: str
    model:         str
    content:       str
    finish_reason: Optional[str] = None
    used_fallback: bool = False

    def to_dict(self) -> dict:


        return {
            "provider_used": str(self.provider_used),
            "model":         str(self.model),
            "finish_reason": str(self.finish_reason or ""),
            "used_fallback": bool(self.used_fallback),
            "content_len":   len(self.content or ""),
        }


async def chat_complete_with_fallback(
    *,
    messages: list[dict],
    model: Optional[str] = None,
    model_kind: str = "chat",
    temperature: float = 0.2,
    max_tokens: Optional[int] = None,
    response_format: Optional[dict] = None,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
) -> ChatCompletionResult:


    resolved_model = model if model is not None else \
        _resolve_model_name(model_kind)
    return await _do_chat_complete(
        model=resolved_model,
        messages=messages,
        temperature=temperature, max_tokens=max_tokens,
        response_format=response_format, timeout=timeout,
    )


def _resolve_model_name(model_kind: str) -> str:

    from vault_config import ai as _ai_cfg
    cfg = _ai_cfg()
    if model_kind == "chat":
        return cfg.openai_chat_model
    if model_kind == "intent":
        return cfg.openai_intent_model
    raise ValueError(
        f"unknown model_kind {model_kind!r} "
        "(expected 'chat' or 'intent')"
    )


async def _do_chat_complete(
    *,
    model: str,
    messages: list[dict],
    temperature: float,
    max_tokens: Optional[int],
    response_format: Optional[dict],
    timeout: float,
) -> ChatCompletionResult:


    client = get_chat_client(timeout=timeout)
    kwargs: dict = {
        "model":    model,
        "messages": messages,
    }
    kwargs.update(chat_completion_compat_kwargs(
        model, max_tokens=max_tokens, temperature=temperature,
    ))
    if response_format is not None:
        kwargs["response_format"] = response_format
    response = await client.chat.completions.create(**kwargs)
    content = (response.choices[0].message.content or "")
    finish = getattr(response.choices[0], "finish_reason", None)
    return ChatCompletionResult(
        provider_used=PROVIDER_OPENAI,
        model=model,
        content=content,
        finish_reason=str(finish) if finish else None,
        used_fallback=False,
    )


def get_chat_client_sync(
    provider: Optional[str] = None,
    *,
    timeout: float = DEFAULT_TIMEOUT_SECONDS,
):


    if provider is not None and provider != PROVIDER_OPENAI:
        raise ProviderConfigurationError(
            f"unsupported provider {provider!r}; only "
            f"{PROVIDER_OPENAI!r} is supported"
        )
    from openai import OpenAI
    api_key = os.environ.get("OPENAI_API_KEY")
    if not api_key:
        raise ProviderConfigurationError(
            "OpenAI provider selected but OPENAI_API_KEY is not set"
        )
    return OpenAI(api_key=api_key, timeout=timeout)


__all__ = [
                
    "PROVIDER_OPENAI",
    "PROVIDERS",
    "DEFAULT_TIMEOUT_SECONDS",
    "DEFAULT_MAX_RETRIES",
             
    "ProviderConfigurationError",
    "completion_token_limit_kwargs",
    "chat_completion_compat_kwargs",
    "safe_provider_error_category",
    "safe_provider_request_id",
    "ProviderReadinessResult",
    "check_provider_readiness",
                 
    "is_valid_provider",
    "active_provider_name",
    "active_fallback_provider_name",
                       
    "get_chat_client",
    "get_chat_client_sync",
                            
    "ChatCompletionResult",
    "chat_complete_with_fallback",
]


if __name__ == "__main__":
    import asyncio
    asyncio.run(_provider_readiness_cli())
