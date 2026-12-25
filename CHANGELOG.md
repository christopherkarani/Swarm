# Changelog

All notable changes to Swarm are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Releases before 0.6.0 are recorded only in git tags and GitHub releases.

## [Unreleased]

### Added

- Durable workflow inspection and replay: checkpoint history reads,
  `DurableWorkflow.inspect()` / `inspect(run:)`, and fork-from-checkpoint
  resume (#262).
- Explicit turn-step boundary API on `AgentTurnKernel` (#265).
- `ToolFailureCause` factory for turn-path errors (#267).
- `SwarmAppIntents` product: an App Intents bridge. `@IntentTool` generates an
  `AppIntent` from a `@Tool` struct, `@AgentIntent` exposes an agent to Siri
  and Shortcuts, and `SwarmAgentEntity` / `AskSwarmAgentIntent` expose agents
  registered in `SwarmAgentDirectory` as App Entities. Bridged tools run
  through `ToolRegistry`, so guardrails still apply. See
  `docs/guide/app-intents.md`.
- `SwarmTesting`, a library product for your test targets. Its
  `ScriptedProvider` gives scripted replies and records what the model was asked.
- `Memory.recordsConversationTurns`: return `true` to have the agent store every
  finished turn in your memory.
- `Agent.withToolApproval(_:)` asks your app before a tool with
  `approvalRequirement: .always` runs. The waiting time doesn't count against the
  agent's timeout.
- `Agent.run(_:attachments:)` and `stream(_:attachments:)` send images or audio
  with the input.
- `AgentResult.finishReason`. It is `.maxTokens` when the answer was cut off at
  the output token limit.
- `InferenceProviderCapabilities.emptyToolLists`, for providers whose
  `generateWithToolCalls` accepts an empty tool list. An agent without tools then
  reports token usage and the finish reason.
- `OpenAICompatibleProviderConfiguration.tokenLimitField` chooses between
  `max_tokens` and `max_completion_tokens`. OpenAI requests now use the latter,
  which its reasoning models require.
- A `Durable` package trait for workflows that checkpoint and resume. It adds
  swift-crypto and swift-mutex instead of the 16 packages of `Integrations`, which
  still includes it.
- `USING_SWARM.md`, a one-page guide for developers and coding agents who build an
  app with Swarm.
- `Examples/ChatScreen`, a SwiftUI chat for iOS and macOS. The command-line examples
  now build on Linux.
- `SwarmTool`, another name for the `Tool` protocol. Use it in files that also
  import Apple's `FoundationModels`, where `Tool` alone is ambiguous.
- `@Tool` structs can hold dependencies: a stored property without `@Parameter`
  and without a default becomes an argument of the generated initializer.
- `@ToolBuilder` accepts any `AnyJSONTool`, one or an array, so
  `agent.asTool()`, `WebSearchTool`, MCP tools and custom dynamic tools work in
  the `Agent` initializer.
- `FoundationModelsInferenceProvider.unavailability` and `unavailability(of:)` say
  why the Apple model can't be used: the device isn't eligible, Apple Intelligence
  is off, or the model isn't ready. `FoundationModelsUnavailability.message` tells
  what the app can do.

### Changed

- Conversation history rendering goes through one unified renderer (#266).
- With the `Integrations` trait, an agent's default memory stays in the process.
  Before, every agent shared one file in Application Support. Pass a
  `DefaultAgentMemory` with your own store URL to keep turns on disk.
- Recalled memory reaches the model as a separate user message instead of being
  part of the system message, so tool output and earlier turns no longer carry
  the authority of the agent's instructions.
- With a session, an agent copies only turns that no longer fit in the prompt
  window into memory, and never those of a second session.
- Calls to `send`, `stream` and `streamText` on one `Conversation` run one at a
  time, in order.
- `FailoverProvider` reports `.privateInference` only when every provider in the
  chain has it. An agent with `privacyRequired` now refuses an on-device provider
  with a cloud fallback instead of sending the prompt to the cloud.
- The `strict4k` profile keeps tool descriptions. It used to replace each one with
  the tool's name.
- An optional tool argument sent as `null` counts as missing.
- A tool with `approvalRequirement: .always` no longer runs unasked outside a
  durable workflow. Without `withToolApproval(_:)` the run throws
  `AgentError.toolApprovalUnavailable(toolName:)`.
- The model sees a handoff by the target's `AgentConfiguration.name`, such as
  `handoff_to_billing_support`, instead of `handoff_to_agent`. Two named agents no
  longer collide.
- `HandoffHistory.nested` and `.summarized` leave out the source agent's
  instructions, and `.summarized(maxTokens:)` keeps to its budget.
- `MCPClient` puts the server's name in front of a colliding tool name with `_`
  instead of `.`, and replaces characters that model providers reject.
- With Foundation Models, the agent's instructions reach Apple's session as
  `Instructions` instead of prompt text. The provider's own `instructions:` come
  first, then the agent's, then the profile's. None replaces another.
- An unavailable Apple model throws
  `AgentError.inferenceProviderUnavailable(reason:)` with Apple's reason instead of
  `modelNotAvailable`.

- The `@Environment` property wrapper is now `@AgentEnvironmentValue`. The old name
  clashed with SwiftUI's in files that import both.
- `Profile`, `DynamicProfile` and `DynamicInstructions` are now `AgentProfile`,
  `DynamicAgentProfile` and `AgentInstructions`. The old names clashed with Apple's in
  files that also import `FoundationModels` on OS 27.
- `AgentConfiguration` has one place for each setting. `temperature`, `maxTokens` and
  `stopSequences` live in `modelSettings`; the builder methods of the same names still
  work. `contextMode(.strict4k)` is now `contextProfile(.strict4k)`.
- To continue from an earlier response, pass its id to
  `Agent.runWithResponse(_:continuing:)`. It applies to that run only and replaces
  `AgentConfiguration.previousResponseId`.
- Log messages and trace events say "Agent" instead of "LegacyAgent".

### Removed

- Five `Agent` initializers: the ones that start with a provider, `name:` or typed
  `tools:`, and those with `provider:` or `handoffAgents:`. Use
  `Agent("…") { tools }`, or `Agent(tools:instructions:)` for an array of tools.
- `ResponseTracker`, `SessionMetadata`, `ToolCallLoopDetector` and `ToolCallLoop` are
  no longer public. Agents use them internally.
- `@Traceable`. It never compiled as documented. Agents already trace every tool
  call through the agent's `tracer`.

### Fixed

- On Linux, ids of stored web pages and hashes of workflow state are SHA-256, as on
  Apple platforms. They used to change with every launch.
- `@Tool` with a required `@Parameter` compiles outside Swarm's own tests. The
  generated initializer left required properties unset.
- `@Tool` compiles in files that import Apple's `FoundationModels`.
- `#Tool` accepts its closure argument. Before, no use of it compiled.
- `Conversation` remembers earlier turns when the agent has a `memory:`, and
  conversations that share an agent no longer see each other's messages.
- `Conversation.stream(_:)` updates `messages` and calls the conversation's
  observer. `streamText(_:)` returns the final answer, without text from before a
  tool call or a retried request.
- A turn that fails after a tool ran is kept in the session, so the next turn
  knows about the tool call.
- A history window never starts in the middle of a turn.
- A large tool result no longer pushes the user's question or the tool call out of
  the prompt. Swarm shortens tool results first, drops whole older turns, and
  keeps every result next to its call.
- A tool call with incomplete or invalid JSON arguments no longer runs with default
  values. The model gets an error and can try again. No tool runs from a reply
  that hit the output token limit.
- A whole number too large for `Int` in a tool argument is an error instead of a
  crash.
- An OpenAI-compatible stream that stops in the middle, or that has a chunk Swarm
  can't read, throws an error instead of ending as a complete answer.
- Two agents with the `Integrations` trait no longer block each other on the same
  store file. Opening one Wax store twice in a process throws after 5 seconds
  instead of waiting forever.
- Foundation Models: a turn with tools ends as soon as the model asked for them.
  Before, the model wrote an extra answer, and with `ToolChoice.required` the
  request never ended. In the provider-owned loop, `.required` now forces only the
  first tool call.
- An Apple `FoundationModels.Tool` in a Swarm agent gets its arguments. Swarm used
  to show the model a single empty object instead of the tool's real parameters.
- Foundation Models: Swarm leaves room for the answer and for tool schemas in the
  context window. If the model still reports an overflow, Swarm tries once more
  with about half of the prompt, unless text was streamed or a tool ran.
- `stop()` on the HTTP and ElevenLabs voice adapters no longer deadlocks on
  Linux when it races a response that is finishing, and streamed ElevenLabs
  synthesis now ends with `VoiceError.cancelled` on Linux instead of
  completing normally. Already-cancelled callers now fail with
  `VoiceError.cancelled` before any request is sent.

- `VoiceSession.stop()` ends the turn even when the recognizer or synthesizer had
  not started yet. Before, the call could wait forever.
- `AppleSpeechToText` no longer opens the microphone when `stop()` came before
  listening began: right after `start()`, while speech assets were being prepared,
  during the permission prompt or while the audio engine was starting.
- After a barge-in, a slow `TextToSpeech.stop()` no longer cancels the replacement
  turn's agent run.
- A resumed durable chat run could still report the interruption that was just
  answered, and then refuse new writes with `interruptPending`.
- Voice turns with audio attachments go through the agent. Before, they skipped
  its instructions, tools, guardrails and session.
- `FileSession` files are readable by their owner only, and encrypted until the
  first unlock on iOS. A failed write no longer leaves the session ahead of its file.
- MCP tool and resource lists that span several pages are read completely.
- `agent.asTool()` gives an agent with spaces or punctuation in its name a valid
  tool name.
- `CalculatorTool` returns a readable error for input such as `1 / 0` or `(2 + 3`
  instead of crashing. `SemanticCompactorTool` rejects a `maxLength` below 1, and
  `TruncatingSummarizer` treats a negative budget as zero.
- `SendableValue.decode()` works on a single string, number, bool or null. It used to
  stop the process.
- The numbers 0 and 1 in a tool call stay numbers. They used to become `false` and
  `true`, so number parameters rejected them.
- A typed tool can return an enum, `URL`, `Date`, `Int64`, `nil` or `SendableValue`.
  Such a tool used to run and then be reported as failed.
- A `Retry-After` that is infinite or longer than a year is ignored, and
  `recoverySuggestion` no longer crashes on one.
- A stdio MCP server that closed its input makes the request fail instead of ending
  the host app. Cancelling a request to a server that never answers returns at once,
  and on Linux short replies arrive instead of timing out.
- `HTTPMCPServer` reads event streams that hold several messages and picks the
  response with the request's id.
- `SwarmMCPServerService` no longer sends the text of ordinary errors thrown by
  registry tools or guardrails to remote clients. They get a generic message with a
  reference ID, and the details stay in the server log.
- A streamed run that hands off has one `.started` and one terminal event. Text that
  an output guardrail blocked no longer reaches the stream, and `Conversation`
  stores the reply once.
- A run without a session no longer reads an earlier session's messages from a
  workspace agent's memory in the same process.
- OpenAI requests without tools leave out `parallel_tool_calls`, which OpenAI rejects,
  and `runStructured` on an agent with tools asks for JSON.
- `@AgentActor` keeps multi-line, escaped and raw instructions whole. Interpolated or
  non-literal instructions are a compile error; they used to be dropped silently.
- `FailoverProvider` no longer moves to the next provider after a tool ran, so the
  tool doesn't run twice.
- A Foundation Models profile's history policy keeps the tool calls and results of the
  turn in progress.
- With `Integrations`, the model can always open a shortened tool result, sees the
  names of tools that are not loaded yet, and always sees handoffs. Sessions and
  memory keep the full result.
- `SemanticEmbeddingAvailability.ensureModelAvailable()` fails at once with setup
  advice while no default embedding model is published, and the docs say so.
- `WaxMemory` reloads long messages in full, also from existing stores.
- Agent runs honor `persistFetchedArtifacts` and the other `WebSearchTool` settings
  when the model leaves those arguments out.
- A web store that another process has open fails after 5 seconds with an error that
  names it, instead of blocking forever. Agents that make their first web call at the
  same time share one store.
- Long durable workflows no longer hang after about 8,000 internal events, and a
  blocked run can be cancelled.
- An approved tool call doesn't run again when the resume fails in a later step, is
  cancelled or times out. A call that was interrupted is reported to the model with an
  unknown outcome, and running it again takes a new approval.
- SwiftData memory and sessions can hold the same message in several conversations.
  Saving it in one used to remove it from the other.

## [0.6.6] - 2026-09-26

### Added

- Streaming voice synthesis, including streamed ElevenLabs audio and
  cancellable network adapters (#244).

### Changed

- CI runs a fast lane on pull requests; the deep suite runs on `main`, tags,
  and releases.

### Fixed

- Tool call IDs are preserved when results are projected into responses.

## [0.6.5] - 2026-09-26

### Added

- `Job` composition: a shared notes box, app-owned sequential steps, and one
  fan-out of named helpers (#218, #214).
- Apple voice sessions (#240, #241).
- OS 27 Foundation Models support: `LanguageModel` factory, reasoning-level
  mapping, and `Transcript` rehydration for owned-loop and capture sessions
  (#245).
- Keychain-backed secrets, secret redaction, and owner-only (`0600`)
  checkpoint and memory files (#253).
- Sandboxed stdio MCP transport (#248).

### Changed

- Membrane and ContextCore ported to Linux and modularized; Wax 0.1.47 (#258).
- The agent tool loop is driven by `AgentTurnKernel`, and parallel tool
  execution is unified on `ToolExecutionEngine` (#210, #212, #213, #254).
- Durable workflow configuration requires an ID and a store together (#217).
- Retry `maxAttempts` counts total attempts and rejects values below 1 (#251).
- Typed, fail-closed decoding at the model and OpenAI-compatible wire
  boundaries (#256, #259, #260).
- God files split and complexity lint gates re-enabled as warnings (#252).

### Fixed

- Crash sites in batch collection, `Strict4kTemplate` validation, and MCP
  debug output (#249).
- Sentence-buffer scan-past and durable router error distinction (#247).
- `AgentResponse` join no longer traps on duplicate keys (#239).
- Colliding handoff tool names are rejected at `Agent` init (#227).

## [0.6.4] - 2026-08-29

### Changed

- MCP and OpenTelemetry are opt-in SwiftPM traits (`MCP`, `OpenTelemetry`).

## [0.6.3] - 2026-08-28

### Changed

- Agent internals split around `AgentTurnKernel`, with explicit `TurnMode`,
  typed `AgentContext` keys, and shared direct/durable workflow transitions
  (#142, #145, #156, #164, #186).
- `GuardrailResult` is a closed enum (#141).

### Removed

- Legacy aliases, initializers, and marker protocols (#189 to #206).

### Fixed

- `StdioMCPServer` compiles on iOS without `Foundation.Process` (#184).
- Documentation freshness contracts restored (#208).

## [0.6.2] - 2026-08-14

### Added

- OpenAI-compatible remote provider with streaming, tools, and structured
  outputs (#135).
- OTLP/HTTP export and W3C trace propagation for `SwarmOpenTelemetry` (#130).
- Resilience policies wired into `Agent.run` (#129).
- Opt-in native Foundation Models session mode (experimental) (#127).
- Download-on-demand embedding delivery and a unified `EmbeddingProvider`
  (#125).

### Changed

- `Integrations` trait is off by default; lean consumers no longer resolve
  Hive, Membrane, ContextCore, or Wax (#115).
- Macros trait on by default, relaxed dependency pins (#132).
- MCP client modernized (#131).

### Fixed

- Durable checkpoint pruning and stable workflow signatures (#134).
- Workflow environment propagation and merge semantics (#122).
- Conversation history fidelity and token usage population (#123).
- `@Tool` macro emits compile errors for unsupported types (#124).
- Unbounded SSE buffer in the OpenAI-compatible provider (#136).

## [0.6.1] - 2026-06-04

### Fixed

- Removed a stale `import MembraneHive`.

## [0.6.0] - 2026-06-03

### Added

- OpenTelemetry tracing support (#77).
- Default memory retrieval policy honored by built-in memories.

### Fixed

- Workspace memory layering and tool allowlist union (#85, #86).
- Oversized memory context gaps (#87).
- Workflow resume signatures hardened (#92).
- Swift 6 `async let` actor-isolation crash (#79).

[Unreleased]: https://github.com/christopherkarani/Swarm/compare/0.6.6...HEAD
[0.6.6]: https://github.com/christopherkarani/Swarm/compare/0.6.5...0.6.6
[0.6.5]: https://github.com/christopherkarani/Swarm/compare/0.6.4...0.6.5
[0.6.4]: https://github.com/christopherkarani/Swarm/compare/0.6.3...0.6.4
[0.6.3]: https://github.com/christopherkarani/Swarm/compare/0.6.2...0.6.3
[0.6.2]: https://github.com/christopherkarani/Swarm/compare/0.6.1...0.6.2
[0.6.1]: https://github.com/christopherkarani/Swarm/compare/0.6.0...0.6.1
[0.6.0]: https://github.com/christopherkarani/Swarm/compare/0.5.1...0.6.0
