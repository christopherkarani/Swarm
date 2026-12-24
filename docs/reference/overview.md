# API Reference

This reference covers the `main` branch, which will become 0.7.0. Some of it isn't in
0.6.6, the latest release. The [migration guide](/migration/0.7.0) lists what changed.
For the docs of 0.6.6, open the `0.6.6` tag on GitHub.

Prefer the front-facing API page for user-facing examples and the API catalog for source-derived symbol lookup.

## By Topic

| Topic | Description |
|---|---|
| [Agents](/reference/front-facing-api) | Agent types, configuration, and the canonical initializer |
| [Tools](/reference/front-facing-api) | `@Tool` macro, `FunctionTool`, and `ToolCollection` |
| [Workflow](/guide/getting-started) | Fluent last-answer chain: sequential, parallel, routed execution |
| [Job](/reference/front-facing-api) | Shared notes, per-helper briefs, late N fan-out |
| [Durable execution](/guide/durable-execution) | Checkpoint/resume, signatures, pruning, inspection, fork, tool approvals |
| [Handoffs](/reference/front-facing-api) | Agent handoffs and routing between runtime agents |
| [Memory](/reference/front-facing-api) | Package default (`Agent.makeDefaultMemory()`), Conversation, Vector, Summary, SwiftData backends; file sessions and snapshots |
| [Streaming](/reference/front-facing-api) | `AgentEvent` streaming and text output |
| [Guardrails](/reference/front-facing-api) | Input/output validation, tripwires |
| [Resilience](/reference/api-catalog) | Retry (`maxAttempts` counts total attempts, minimum 1), circuit breakers, fallback, timeouts |
| [Observability](/guide/opentelemetry-tracing) | Tracing, OpenTelemetry, `OSLogTracer`, `SwiftLogTracer`, metrics |
| [MCP](/reference/api-catalog) | Model Context Protocol client and server |
| [Providers](/reference/front-facing-api) | Foundation Models (on-device plus OS 27 `LanguageModel` / PCC), OpenAI-compatible remote, `InferenceProvider`, text-only backend wrap, `MultiProvider` routing, `FailoverProvider` chains |
| [Remote providers](/guide/remote-providers) | OpenAI / Azure / OpenRouter / Ollama / LM Studio |
| [Custom providers](/guide/custom-providers) | A complete `InferenceProvider` for any other model, and the errors to throw |
| [Secret storage](/guide/secret-storage) | Keychain-backed API keys, redaction, checkpoint file permissions |
| [Foundation Models modes](/guide/foundation-models) | Capture vs provider-owned tool loop; OS 27 PCC via `.foundationModels(model:)` / `.privateCloudCompute()`; owned-loop `reasoningLevel` and native profile sessions; image attachments; Swarm profile / history → `Transcript`; capture `Transcript` rehydration; `.specific` tool-choice stays prompt-only |
| [Voice](/guide/voice) | Turn-based `VoiceSession` coordinator; `SpeechToText` / `TextToSpeech` adapters |
| [Removed in 0.7.0](/reference/front-facing-api) | APIs removed in 0.7.0 (see the migration guide); public-log redaction |
| [Job as product](/guide/job-as-product) | `JobTask` output contracts, keyed `JobProduct`, manager delegation |
