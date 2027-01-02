# Changelog

All notable changes to Swarm are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).
Releases before 0.6.0 are recorded only in git tags and GitHub releases.

## [Unreleased]

Swarm written again from the start. Nothing from 0.7 carries over, and there is no compatibility layer.
0.7 stays on `main`.

### Added

- `#Agent`: ordinary Swift, checked by the compiler and kept as data. `ask`, `pursue`, `collect`, `improve`, `attempt`, `require`.
- Ordinary functions as steps, for sums, sorting and formatting.
- `Tool`: a promise about what an agent can do, without code. A `World` supplies the code, the models and the store.
- One question that lists every change an agent is about to make. A yes covers exactly those.
- Runs saved after every step in memory, in files or in Postgres (`SwarmServer`), carried on by any other process.
- `World.check` and `World.facts`: problems, changes, reads and what leaves the device, before a run.
- `Claude` and `OpenAICompatible` models. `Claude` lets Anthropic answer with another model when the chosen one
  declines a request. Pass `fallback: false` to turn that off.
- `SwarmApple` with `OnDevice`, Apple's model on the device, for text, types, tools and pictures.
- Chats: `reply`, `World.chat`, text while it is written, one saved run for each answer, `agents chat`, and `Talk` for tests.
- `World.asking(_:of:)` asks someone else, `World.limiting` limits messages and cost, and `wait` pauses an agent for days.
- Memory: `Memory`, `recall`, `remember`, `forget` and `World.learning` keep typed facts about a person. Nothing that came from an email or a web page is remembered without a yes, and forgetting clears the chats and runs that hold a fact.
- Every request is made to fit its model: old tool results are shortened, and older chat messages become a list of facts. `ask(…, long: .inPieces)` reads long material in parts.
- `SwarmBots`: Telegram bots with approval buttons, answers that appear while they are written, voice notes, pictures, limits, "Delete my data", and an owner who can answer in the agent's place. `swarm-cli new Shop --bot telegram` writes one with Docker and Postgres. `TelegramStandIn` tests it without a token.
- WhatsApp: the same bot with `WhatsApp(…)`, behind a web address of yours. Questions and answers for someone who didn't write for 24 hours wait until they do. `swarm-cli new Shop --bot whatsapp`, and `WhatsAppStandIn` for tests.
- Phone calls: `Phone(…)` lets OpenAI's voice answer calls while your agent does the work, and the owner decides about changes in writing.
- iPhone and Mac apps: `runAgent` in an App Intent with Apple's question card, progress and stop, `LiveRun` and `RunStatus` for SwiftUI, `Spotlight` search for agents, and `DeviceCheck` for tests on a real device. `agents intents` writes the App Intents, and `check` notices when one no longer fits. `swarm-cli new Letters --app` writes a whole app.
- Custom Siri tools, from iOS 27.3: `agents siri` lets Siri choose the agents by itself, `check` finds what would confuse it, and `agents siri --requests` writes a test that asks the real Siri. Not yet run with iOS 27.3.
- Voice: `VoiceChat` speaks each sentence as it is written, stops when the person talks and keeps only what they heard, ignores its own voice, and takes a spoken yes only for changes you list. `AppleEars`, `AppleMouth`, `LiveVoice` and `VoiceButton` on an iPhone or Mac, `VoiceStandIn` for tests, `swarm-cli new Kitchen --app --voice`.
- `World.telling` reports each question, result, failure and long pause of a run at least once, such as by email. `agents answer … --only-save` leaves the rest to a server.
- `World.clearRuns(endedBefore:)` deletes old runs, `Model.failingAtOnce()` lets `attempt` go on without a model that is away, and `Failure.saidNo` tells a no from a mistake.
- `VoiceChat.say` speaks by itself, such as for a timer, and `AppleEars.words(in:)` writes down a recording.
- `Chat.clear` deletes one chat with its runs, and `World.forget` says whether an open answer still holds the fact.
- `LiveRun.reset` clears a result from the screen.
- `World.requiring` looks at a change before anyone is asked about it. A bot's owner hears when a change they agreed to failed.
- `World.startOnce` carries on with the run that is still open for the same input.
- `afterCrash: .sendAgain` for changes that do no harm twice.
- `SwarmTesting`, `SwarmCommands` (`check`, `run`, `why`, `replay`, `mcp`) and `swarm-cli new`.

### Not here yet

- Instruments.

### Removed

- Everything in 0.7, including workflows, memory backends, voice, Hive, ContextCore, Wax and Membrane.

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
