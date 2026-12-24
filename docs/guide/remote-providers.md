# Remote Providers

Swarm's built-in **on-device** path is Apple Foundation Models. When that is
unavailable — Linux, CI, or a machine without Apple Intelligence — use
``OpenAICompatibleProvider``. It speaks the OpenAI Chat Completions wire format
over `URLSession` (no extra package dependencies).

## Privacy

Prompt text, tool schemas, tool results, and structured-output schemas are
**sent to `baseURL`**. That is the opposite of
``FoundationModelsInferenceProvider``, which keeps inference on-device when
Apple Intelligence is available.

Use Foundation Models when the data must stay on the device. Use the
OpenAI-compatible provider when you need a remote or local HTTP model.

## Configuration

Every host is `baseURL` + optional `apiKey` + `model` + extra headers:

```swift
import Swarm

let provider: any InferenceProvider = .openAICompatible(
    baseURL: URL(string: "https://api.openai.com/v1")!,
    model: "gpt-4o",
    apiKey: ProcessInfo.processInfo.environment["OPENAI_API_KEY"]
)

let agent = try Agent("Be helpful.", inferenceProvider: provider)
```

Convenience factories fill those fields for common hosts.

### OpenAI

```swift
let provider: any InferenceProvider = .openAICompatible(
    .openAI(apiKey: "sk-...", model: "gpt-4o")
)
```

`baseURL` is `https://api.openai.com/v1`. Auth is `Authorization: Bearer`.
Structured outputs use native `response_format` (`source: .providerNative`).

### Azure OpenAI

```swift
let provider: any InferenceProvider = .openAICompatible(
    .azureOpenAI(
        resource: "contoso",
        deployment: "gpt-4o",
        apiKey: "azure-key",
        apiVersion: "2024-10-21"
    )
)
```

`baseURL` is `https://{resource}.openai.azure.com/openai/deployments/{deployment}`.
Auth is the `api-key` header. `api-version` is a query item.

For a deployment of a reasoning model, set `tokenLimitField` on the configuration
to `.maxCompletionTokens`. Those models reject `max_tokens`, which Swarm sends to
every host except `api.openai.com`.

### OpenRouter

```swift
let provider: any InferenceProvider = .openAICompatible(
    .openRouter(
        apiKey: "sk-or-...",
        model: "openai/gpt-4o-mini",
        httpHeaders: [
            "HTTP-Referer": "https://example.com",
            "X-Title": "Swarm",
        ]
    )
)
```

`baseURL` is `https://openrouter.ai/api/v1`. Auth is Bearer. Extra headers are
optional but recommended by OpenRouter.

### Ollama (local)

```swift
let provider: any InferenceProvider = .openAICompatible(
    .ollama(model: "llama3.2")
)
```

`baseURL` defaults to `http://127.0.0.1:11434/v1`. No API key. Structured
outputs use labeled prompt-parse fallback (`source: .promptFallback`) because
Ollama does not reliably honor `response_format.json_schema`.

### LM Studio (local)

```swift
let provider: any InferenceProvider = .openAICompatible(
    .lmStudio(model: "local-model")
)
```

`baseURL` defaults to `http://127.0.0.1:1234/v1`. API key is optional. Structured
outputs default to prompt-parse fallback; switch
``OpenAICompatibleStructuredOutputMode/nativeJSONSchema`` if your build
supports it.

## API key storage

Keep raw keys out of persisted configuration. Set `apiKeyReference` instead
of `apiKey` and pass a store; the inline key wins when non-empty, otherwise
the reference resolves on every request:

```swift
let reference = SecretReference(service: "com.example.app", account: "openai-api-key")
let configuration = OpenAICompatibleProviderConfiguration(
    baseURL: URL(string: "https://api.openai.com/v1")!,
    apiKeyReference: reference,
    model: "gpt-4o"
)
let store: any SecretStore
#if canImport(Security)
store = KeychainSecretStore()
#else
store = EnvironmentSecretStore()
#endif
let provider: any InferenceProvider = .openAICompatible(
    configuration,
    secretStore: store
)
```

Use ``KeychainSecretStore`` on Apple platforms and
``EnvironmentSecretStore`` on Linux and CI. Debug descriptions render keys
as `[redacted]`. See the [Secret Storage guide](secret-storage.md) for the
full contract, including MCP and web-search wiring.

## Images

`agent.run(_:attachments:)` sends images to a model that can read them. `.openAI(…)`
has this on. For another host, turn it on when the model supports it:

```swift
var configuration = OpenAICompatibleProviderConfiguration.ollama(model: "llava")
configuration.supportsMultimodalImages = true

let agent = try Agent("Describe pictures.", inferenceProvider: .openAICompatible(configuration))
let photo = InferenceMessage.Attachment(
    kind: .image,
    mimeType: "image/jpeg",
    fileURL: URL(fileURLWithPath: "/tmp/photo.jpg")
)
let result = try await agent.run("What is in this picture?", attachments: [photo])
```

Pass `data:` instead of `fileURL:` for an image in memory.

## Timeouts

A request may take as long as `AgentConfiguration.timeout` allows, 60 seconds by
default. Raise it for models that think for minutes. To give up on a silent server
earlier, so that a retry or a `FailoverProvider` can take over, set `requestTimeout`:

```swift
var configuration = OpenAICompatibleProviderConfiguration.openAI(apiKey: key, model: "gpt-4o")
configuration.requestTimeout = .seconds(20)

let agent = try Agent(
    "Think it through.",
    configuration: .default.timeout(.seconds(300)),
    inferenceProvider: .openAICompatible(configuration)
)
```

A timeout that you set on your own `URLSession` stays as it is.

## When to use which provider

| Provider | Use when | Data leaves the device? |
|---|---|---|
| ``FoundationModelsInferenceProvider`` | Apple platforms with Apple Intelligence | No |
| OpenAI / Azure / OpenRouter | Cloud models, Linux, or no Apple Intelligence | Yes — to that host |
| Ollama / LM Studio | Local HTTP models, Linux CI, offline labs | Yes — to `localhost` (still HTTP) |
| [Your own `InferenceProvider`](custom-providers.md) | A non–OpenAI-compatible backend | Depends on the implementation |

## Capabilities

The provider implements the conversation seams the agent loop prefers:

- Chat Completions with roles, `tool_calls`, and `tool_call_id`
- SSE streaming (`data:` lines, `[DONE]`, multi-event deltas)
- Token usage from `usage.prompt_tokens` / `usage.completion_tokens`
- W3C `traceparent` / `tracestate` via ``TraceContextHeaders``
- HTTP errors classified for ``InferenceRetryability`` (429 / 5xx / network
  retryable; 400 / 402 / quota-exhausted not). 401 / 403 surface as
  ``AgentError/authenticationFailed``; 402 and `insufficient_quota` are
  non-retryable billing errors. `Retry-After` headers (delay-seconds and
  HTTP-date forms) feed ``RetryPolicy`` backoff.
- Gemini thought signatures (`extra_content.google.thought_signature`)
  round-trip on tool calls so thinking-model follow-ups are accepted.

## Replies that stop early

- ``AgentResult/finishReason`` is `.maxTokens` when the answer was cut off at the
  output token limit.
- Swarm never runs a tool call from a cut-off reply, or one with arguments that
  aren't valid JSON. The model gets an error as the tool's result and can try again.
- A stream that ends without a finish reason or `[DONE]` throws
  ``AgentError/generationFailed(reason:)``.

## When a request fails

| Error | Usual cause |
|---|---|
| `invalidInput`, "endpoint not found (404)" | A wrong `baseURL`. Most servers expect it to end in `/v1`. |
| `modelNotAvailable` | The server doesn't have the model. With Ollama, run `ollama pull` first. |
| `authenticationFailed` | A missing or wrong API key |
| `rateLimitExceeded(retryAfter:)` | Too many requests. A `RetryPolicy` waits for `retryAfter`. |
| `contextWindowExceeded` | The prompt is longer than the model accepts |
| `URLError.cannotConnectToHost` | The server isn't running |

## Failover

Wrap providers in ``FailoverProvider`` to try a backup when the primary
fails retryably (rate limits, 5xx, network). Permanent failures —
including ``AgentError/authenticationFailed`` — rethrow immediately.

```swift
let provider = FailoverProvider(
    primary: .openAICompatible(.openAI(apiKey: key, model: "gpt-4o")),
    fallbacks: [.openAICompatible(.ollama(model: "llama3.2"))]
)
let agent = try Agent("Be concise.", inferenceProvider: provider)
```

The chain counts as private only when every provider in it is. An agent with
`privacyRequired` refuses Foundation Models with a cloud fallback.

## Live Ollama tests

Gated behind `SWARM_OLLAMA_LIVE_TESTS=1`. They are skipped in CI.

```bash
# Install: https://ollama.com
ollama pull llama3.2
ollama serve   # listens on 127.0.0.1:11434

SWARM_OLLAMA_LIVE_TESTS=1 \
SWARM_OLLAMA_MODEL=llama3.2 \
swift test --filter OpenAICompatibleOllamaLiveTests
```

Optional: `SWARM_OLLAMA_BASE_URL` (default `http://127.0.0.1:11434/v1`).
