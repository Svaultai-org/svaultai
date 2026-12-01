# SVaultAI model migration candidate (2026-12-01)

This patch proposes `gpt-5.4-mini` for ordinary chat, `gpt-6-luna` for
intent/planning, and retains `gpt-4o-mini` for approved image/PDF analysis.
It does not change the provider, consent rules, prompt contents, or embeddings.
The deployment owner must verify model access and representative vault behavior
before allowing the new defaults into production. No real vault content is
needed for that evaluation.

| Workload | Previous | Proposed | Reason |
| --- | --- | --- | --- |
| Chat and tool stream | `gpt-4o-mini` | `gpt-5.4-mini` | OpenAI calls it its strongest mini model; this is a quality candidate, not a measured SVaultAI improvement. |
| Intent/planner | `gpt-4o-mini` | `gpt-6-luna` | Focused, frequent classification work at lower token prices. |
| Approved vision | `gpt-4o-mini` | unchanged | Keep the reviewed media behavior until separate QA. |

List prices per one million input/output text tokens are $0.15/$0.60 for
`gpt-4o-mini`, $0.75/$4.50 for `gpt-5.4-mini`, and $0.10/$0.50 for
`gpt-6-luna`. Chat is therefore about 5x input and 7.5x output token price
before any differences in actual token usage. Source: [GPT-4o mini](https://developers.openai.com/api/docs/models/gpt-4o-mini),
[GPT-5.4 mini](https://developers.openai.com/api/docs/models/gpt-5.4-mini),
[GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna).

The current transport is Chat Completions. Tool calls with `gpt-5.4-mini`
or `gpt-6-luna` require `reasoning_effort="none"`; newer GPT-6 tool models
such as Terra and GPT-6.2 Sol require a separate Responses implementation.
The compatibility helper sets `max_completion_tokens` for newer models and
rejects an unsupported Chat Completions tool model before the request.
Source: [Responses migration guide](https://developers.openai.com/api/docs/guides/migrate-to-responses),
[GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna).

Rollback is explicit and does not replay a prompt on another model:

```text
VAULTAI_CHAT_MODEL=gpt-4o-mini
VAULTAI_INTENT_MODEL=gpt-4o-mini
VAULTAI_VISION_MODEL=gpt-4o-mini
```

Before a production switch: run synthetic tool-call, structured-output,
multilingual, and follow-up tests; check provider access and rate limits
without real vault data; compare quality, latency, and token cost; and verify
the selected model under the actual production account. This branch has no
credential probe or live model quality evaluation.
