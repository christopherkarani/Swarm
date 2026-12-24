# Swarm

### Build production AI agents in Swift.

Swarm is a Swift-native agent runtime for type-safe tools, on-device Apple
Foundation Models, composable workflows, memory, guardrails, and streaming.
Build for iOS, macOS, and Linux with the same agent loop.

[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-orange.svg)](https://swift.org)
[![Platforms](https://img.shields.io/badge/Platforms-iOS%2026%2B%20%7C%20macOS%2026%2B%20%7C%20Linux-blue.svg)](https://swift.org)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
[![SPM](https://img.shields.io/badge/SPM-compatible-brightgreen.svg)](https://swift.org/package-manager/)

[Get started](docs/guide/getting-started.md) · [Browse examples](Examples) ·
[For coding agents](USING_SWARM.md) ·
[⭐ Star on GitHub](https://github.com/christopherkarani/Swarm)

```swift
import Swarm

@Tool("Looks up a stock price")
struct PriceTool {
    @Parameter("Ticker symbol") var ticker: String

    func execute() async throws -> String {
        "AAPL: $182.50"
    }
}

let agent = try Agent(
    "Answer finance questions using available tools.",
    configuration: .default.name("Analyst"),
    inferenceProvider: .foundationModels()
) {
    PriceTool()
}

let result = try await agent.run("What is AAPL trading at?")
print(result.output)
```

The example uses Apple Foundation Models on supported devices. Use an
OpenAI-compatible provider, Ollama, a mock provider, or the deterministic
examples when Foundation Models is unavailable.

## Install

Add Swarm with Swift Package Manager:

```swift
dependencies: [
    .package(
        url: "https://github.com/christopherkarani/Swarm.git",
        branch: "main"
    )
]
```

> [!IMPORTANT]
> These docs describe 0.7.0, which isn't released yet, so the example above uses
> `main`. In the latest release, 0.6.6, a `@Tool` with a required `@Parameter`
> doesn't compile in an app, and `SwarmTesting` is missing.

The default package is lean: core Swarm, Foundation Models, and macros.
Lean resolve pins **swift-syntax** (via the default-on Macros trait) and
**swift-log** only — not the MCP Swift SDK or OpenTelemetry. Add traits for
optional surfaces:

```swift
// Workflows that checkpoint and resume
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["Durable"]
)

// ContextCore/Wax memory, Membrane, web helpers. Includes Durable.
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["Integrations"]
)

// MCP server adapter (SwarmMCP + MCP Swift SDK). Also enables Macros.
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["MCP"]
)

// OpenTelemetry wrappers (SwarmOpenTelemetry). Also enables Macros.
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["OpenTelemetry"]
)
```

Macros are enabled by default. If you want a macro-free build, use
`traits: []` and define tools with `FunctionTool`. Specifying traits replaces
defaults, so combine as needed — for example
`traits: ["Integrations", "MCP", "OpenTelemetry"]`.

## Why Swarm

Swarm uses Swift 6.2 strict concurrency, so values crossing actor boundaries
must pass compiler checks.

Apple Foundation Models gives supported devices an on-device inference path.
When you need a local HTTP model or a cloud API, the same agent loop works with
Ollama, LM Studio, OpenAI-compatible providers, or your own provider.

The `@Tool` macro generates tool schemas from Swift types at compile time.
`FunctionTool` is available when you do not want macros.

`Workflow` lets you chain, parallelize, route, repeat, and time out agent work.
`Job` is the other composition tool: a shared notes box and helpers that each
get their own brief, including when you only know how many helpers you need
after an earlier step.

| Need | Use |
| --- | --- |
| Last agent's answer becomes the next agent's input | `Workflow` |
| Shared notes, different briefs, N decided after a step | `Job` |

Job-as-product adds tasks with an expected-output contract
(`JobTask`), results keyed by task name plus a merged summary
(`Job.run(_:tasks:merge:observer:)`), observer forwarding into helpers,
and a manager-delegation recipe (`Job.delegate`, where a manager drafts
briefs from notes before one fan-out). See
[Job as Product](docs/guide/job-as-product.md).

Add memory, guardrails, retries, fallbacks, streaming, tracing, MCP, and
optional checkpoint/resume as your application grows.

## Build a workflow

Agents compose into sequential, parallel, and routed workflows:

```swift
let researcher = try Agent(
    "Research the topic and extract key facts.",
    inferenceProvider: .foundationModels()
)

let writer = try Agent(
    "Write a concise summary from the research.",
    inferenceProvider: .foundationModels()
)

let result = try await Workflow()
    .step(researcher)
    .step(writer)
    .run("Latest advances in on-device ML")
```

For fan-out and routing:

```swift
let result = try await Workflow()
    .parallel([bullAgent, bearAgent, analystAgent], merge: .structured)
    .run("Evaluate Apple's Q4 earnings.")

let routed = try await Workflow()
    .route { input in
        input.contains("$") ? mathAgent : generalAgent
    }
    .run("What is 15% of $240?")
```

## Providers

Every agent uses a pluggable `InferenceProvider`. The agent loop stays the
same when you change models or deployment environments. Set a process-wide
default with `await Swarm.configure(provider:)` when you do not want to pass
a provider on every agent.

| Provider | Use it when |
|---|---|
| Apple Foundation Models | You want on-device inference, OS 27 PCC via `.privateCloudCompute()`, image attachments, native profile sessions, owned-loop `reasoningLevel`, Swarm profile history seeded onto `Transcript`, or capture `Transcript` rehydration |
| Ollama or LM Studio | You want a local HTTP model for development or private deployments |
| OpenAI, Azure, or OpenRouter | You want a cloud model through an OpenAI-compatible API |
| [Custom provider](docs/guide/custom-providers.md) | You need another model backend or an internal service |

```swift
let local = try Agent(
    "Be helpful.",
    inferenceProvider: .openAICompatible(.ollama(model: "llama3.2"))
)
```

See [Remote Providers](docs/guide/remote-providers.md) for configuration and
privacy details.

## Examples

Copy a complete example, or run one in deterministic demo mode without API
keys or Apple Intelligence:

| Example | Shows |
|---|---|
| [`OnDeviceChat`](Examples/OnDeviceChat) | Tools, streaming, and multi-turn conversation |
| [`MultiAgentPipeline`](Examples/MultiAgentPipeline) | Sequential and parallel workflows plus checkpoint/resume |
| [`WaxChat`](Examples/WaxChat) | Durable memory and web search with Integrations |
| [`CodeReviewer`](Examples/CodeReviewer) | A small CLI built on Swarm |
| [`ChatScreen`](Examples/ChatScreen) | A SwiftUI chat for iOS and macOS, with Stop, Try again and history |

```bash
cd Examples/OnDeviceChat
swift run OnDeviceChat --demo
```

## More capabilities

| Capability | What it does |
|---|---|
| Conversation and memory | Preserve multi-turn state with `Conversation`; choose conversation, sliding-window, vector, summary, or hybrid memory. Sessions snapshot to portable JSON or `FileSession` files. |
| Resilience | Retry provider calls with backoff and `Retry-After` (`maxAttempts` counts total attempts), circuit breakers, rate limits, `FailoverProvider` chains, and tool-loop detection. |
| Guardrails | Validate inputs, outputs, and tool arguments before they reach your application. |
| Streaming | Observe lifecycle, tool, thinking, and output events through `AsyncThrowingStream`. With Apple Foundation Models, an agent that has tools gets its answer in one piece. |
| Durable execution | Checkpoint workflow progress and resume after a process restart when the `Durable` trait is enabled. Approval-required tools pause for human review. |
| Tool approval | Ask the user before a tool that sends, buys or deletes something runs, with `withToolApproval(_:)`. |
| MCP | Discover and bridge Model Context Protocol tools. |
| Observability | Export agent and inference traces with OpenTelemetry or Swift logging. |

## Requirements

| Platform | Minimum |
|---|---|
| Swift | 6.2+ |
| iOS / macOS / tvOS | 26.0+ |
| Linux | Ubuntu 22.04+ with Swift 6.2 |
| Xcode (to build for Apple platforms) | 27, for the OS 27 SDK |

Foundation Models and some platform integrations are Apple-only. The
Integrations memory/Membrane stack builds on Linux with portable CPU/hash
backends (Metal/CoreML/MetalANNS accelerate on Apple). On Linux, Integrations
also needs the lz4 and zlib headers (`apt-get install liblz4-dev zlib1g-dev`
on Ubuntu).
The default Swarm graph is CI-tested on Ubuntu with Swift 6.2. Apple-only features such as Foundation Models, SwiftData, OSLog, and some built-in tool behavior are unavailable or different on Linux; use an OpenAI-compatible provider, inject a mock, or run the deterministic examples.

To configure one provider globally for the default graph:

```swift
await Swarm.configure(provider: myProvider)
```

## Documentation

| Guide | Covers |
|---|---|
| [Using Swarm in an app](USING_SWARM.md) | One page for developers and coding agents: a chat, a tool, a test and common mistakes |
| [Getting Started](docs/guide/getting-started.md) | Installation and first agent |
| [Why Swarm?](docs/guide/why-swarm.md) | Design choices and architecture |
| [Remote Providers](docs/guide/remote-providers.md) | OpenAI, Azure, OpenRouter, Ollama, and LM Studio |
| [Custom Providers](docs/guide/custom-providers.md) | Connect any other model |
| [Secret Storage](docs/guide/secret-storage.md) | Keychain-backed API keys, redaction, checkpoint file permissions |
| [Foundation Models](docs/guide/foundation-models.md) | Capture and native session modes |
| [Voice](docs/guide/voice.md) | Turn-based `VoiceSession` around an existing Agent |
| [Durable Execution](docs/guide/durable-execution.md) | Checkpoint and resume semantics, run inspection, fork-from-checkpoint, tool approvals |
| [OpenTelemetry Tracing](docs/guide/opentelemetry-tracing.md) | Traces and propagation |
| [Front-Facing API](docs/reference/front-facing-api.md) | Public API overview |
| [API Catalog](docs/reference/api-catalog.md) | Complete symbol reference |

## Contributing

```bash
./scripts/ci/lean-build-test.sh
swiftformat Sources Tests --lint --config .swiftformat
```

All public types are expected to be `Sendable`. Bug reports and feature
requests belong in [GitHub Issues](https://github.com/christopherkarani/Swarm/issues).

If Swarm helps you ship, [star the repository](https://github.com/christopherkarani/Swarm)
and share what you built.

## Community and license

[Discussions](https://github.com/christopherkarani/Swarm/discussions) ·
[@ckarani7](https://x.com/ckarani7) · [MIT License](LICENSE)
