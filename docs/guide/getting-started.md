# Getting Started

Get a working Swarm agent in under a minute.

## Installation

### Swift Package Manager

::: warning
These docs describe 0.7.0, which isn't released yet, so the examples use `main`. In
the latest release, 0.6.6, a `@Tool` with a required `@Parameter` doesn't compile in
an app.
:::

Add Swarm to your `Package.swift`:

```swift
// Lean default (core + Foundation Models). No Integrations trait.
dependencies: [
    .package(url: "https://github.com/christopherkarani/Swarm.git", branch: "main")
],
targets: [
    .target(name: "YourApp", dependencies: ["Swarm"])
]
```

### Upgrading / Integrations trait

The **`Integrations`** SwiftPM trait is **off by default**. A trait-free
`.package(...)` is the lean link: core Swarm + on-device Foundation Models.

Enable Integrations when you need any of:

| Capability | Without Integrations (lean) | With `traits: ["Integrations"]` |
|------------|----------------------------|----------------------------------|
| Default agent memory (in process) | `SlidingWindowMemory` | `ContextCoreMemory` |
| Memory that survives a restart | Your own `Memory` or `Session` | `DefaultAgentMemory` (ContextCore + Wax) at a store URL you choose |
| Durable Hive checkpoint/resume (or `traits: ["Durable"]` alone) | Configuration type-checks; factories warn immediately; execute with checkpoint/resume configured throws | Full durable engine |
| Membrane adapters | No-op / unavailable backends | Real Membrane session adapters (`import Swarm`) |
| Web helpers (`websearch`, page fetch/HTML parse) | Not injected / gated | Full web tool support |

```swift
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["Integrations"]
)
```

HiveCore, Membrane, and ContextCore are native in-tree modules under Swarm
`Sources/` (internal targets, not separate products). Wax remains an external
package and is linked only with Integrations. Omitting the trait does **not**
link Integrations modules into your app. Lean resolve never pulls
Hive/Membrane/ContextCore/Conduit **package identities**, and trait-gated
product edges also keep Wax, MetalANNS→GRDB, swift-crypto, swift-mutex,
SwiftSoup, the MCP Swift SDK, and OpenTelemetry off the lean pin list. Default
remotes are **swift-syntax** (via the default-on **Macros** trait) and
**swift-log**. Enable `traits: ["MCP"]` for `SwarmMCP`, or
`traits: ["OpenTelemetry"]` for `SwarmOpenTelemetry`. The root-only
`SWARM_OMIT_INTEGRATION_TARGETS=1` helper also removes the in-tree integration
targets and their package-dependency block for lean root-package verification.
Disable Macros with `traits: []` to drop swift-syntax. `SWARM_CORE_ONLY=1`
drops the integration package block entirely.

**Platform note:** ContextCore and the full Membrane session stack link on
all platforms with Integrations. Linux uses portable CPU scoring/compression
engines, the brute-force vector index, hash embeddings, and
passthrough/in-memory Membrane backends. Apple builds
accelerate the same stack with Metal/CoreML/Accelerate and MetalANNS. On Linux,
Integrations also needs the lz4 and zlib headers (`apt-get install liblz4-dev
zlib1g-dev` on Ubuntu) because Wax compiles a small C compression shim.

**Embeddings:** the CoreML MiniLM model is not bundled with Swarm. Call
`SemanticEmbeddingAvailability.ensureModelAvailable()` to download it on
demand (SHA-256 verified, compiled into `~/Library/Application Support/Swarm/Embeddings/`).
Without it, `ContextCoreMemory` and `DefaultAgentMemory` use deterministic
pseudo-embeddings, log a once-per-process warning naming that API, and
`DefaultAgentMemory.isSemanticMemoryAvailable` is `false`. Set
`downloadsEmbeddingModelAutomatically` on the memory configuration to opt in
to auto-download (default `off`). A failed auto-download logs a warning and
starts the session with fallback embeddings; call `ensureModelAvailable()` to
retry. Simulator uses CoreML CPU inference; it is not a special-case fallback.

### Disabling the Macros trait

The **`Macros`** SwiftPM trait is **on by default**. It pulls `swift-syntax` so
`@Tool`, `@Parameter`, `#Tool`, and `#Prompt` work. Specifying traits on
the package dependency replaces defaults, so `traits: ["Integrations"]` still
keeps macros (Integrations enables Macros). To drop `swift-syntax` entirely:

```swift
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: []
)
```

You lose `@Tool`, `@Parameter`, `#Tool`, and `#Prompt`. Everything else
stays: agents, workflows, memory, and ``FunctionTool``.

```swift
import Swarm

let echo = FunctionTool(
    name: "echo",
    description: "Echoes a message",
    parameters: [
        ToolParameter(name: "message", description: "Text to echo", type: .string)
    ]
) { args in
    let message = try args.require("message", as: String.self)
    return .string(message)
}

let agent = try Agent(
    "Repeat the user's text.",
    inferenceProvider: .foundationModels()
) {
    echo
}
```

### MCP and OpenTelemetry traits

The **`MCP`** and **`OpenTelemetry`** SwiftPM traits are **off by default**.
Unchecking those products in Xcode does not drop their remotes — only the
traits do. Swarm's built-in MCP *client* (`MCPClient`, `HTTPMCPServer`) stays
in the `Swarm` product and does not need the MCP trait.

```swift
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["MCP"]
)

.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    branch: "main",
    traits: ["OpenTelemetry"]
)
```

Specifying traits replaces defaults, so both of those keep macros (each trait
enables Macros). Combine with Integrations as
`traits: ["Integrations", "MCP", "OpenTelemetry"]`.

### Xcode

Building for Apple platforms needs Xcode 27: the Foundation Models provider uses
types from the OS 27 SDK. Your app can still run on OS 26.

**File → Add Package Dependencies →** `https://github.com/christopherkarani/Swarm.git`

Select only the `Swarm` product for a lean app. Enable package traits under
the dependency's traits inspector if you need `MCP` or `OpenTelemetry`.

## Your First Agent

The primary way to create an agent is with the `Agent` struct initializer. The canonical init takes an unlabeled instructions string and a `@ToolBuilder` trailing closure for tools.

### On-device (recommended on Apple platforms)

```swift
import Swarm

@Tool("Looks up a canned stock price")
struct PriceTool {
    @Parameter("Ticker symbol") var ticker: String

    func execute() async throws -> String { "182.50" }
}

// No API key. Requires macOS/iOS 26+ with Apple Intelligence available.
// Parameter order: configuration → memory → inferenceProvider → guardrails → tools
let agent = try Agent(
    "Answer finance questions using tools when needed.",
    configuration: .default.name("Analyst"),
    memory: .conversation(maxMessages: 50),
    inferenceProvider: .foundationModels(),
    inputGuardrails: [InputGuard.maxLength(5000), InputGuard.notEmpty()]
) {
    PriceTool()
}

let result = try await agent.run("What is AAPL trading at?")
print(result.output)
```

The system model can be missing: the device may not support Apple Intelligence, the
user may have turned it off, or the model may still be downloading. Check before you
create the agent:

<!-- not compiled on Linux -->
```swift
if let problem = FoundationModelsInferenceProvider.unavailability {
    // .deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady or .unknown
    print(problem.message)
}
```

`FoundationModelsInferenceProvider.ifAvailable()` returns `nil` in the same cases.

### OpenAI-compatible remote provider (Linux / no Apple Intelligence)

Same agent loop, `URLSession` only. Prompt content is sent to `baseURL` —
contrast with on-device Foundation Models.

```swift
let agent = try Agent(
    "Answer finance questions using real data.",
    configuration: .default.name("Analyst"),
    memory: .conversation(maxMessages: 50),
    inferenceProvider: .openAICompatible(.ollama(model: "llama3.2")),
    inputGuardrails: [InputGuard.maxLength(5000), InputGuard.notEmpty()]
) {
    PriceTool()
}
```

Factories: `.openAI(apiKey:model:)`, `.azureOpenAI(resource:deployment:apiKey:)`,
`.openRouter(apiKey:model:)`, `.ollama(model:)`, `.lmStudio(model:)`. See
[Remote Providers](remote-providers.md).

### Custom `InferenceProvider`

For non–Foundation Models / non–OpenAI-compatible backends, implement or inject
any type that conforms to `InferenceProvider` and pass it explicitly (or via
`await Swarm.configure(provider:)`). [Custom Providers](custom-providers.md) has a
complete one:

```swift
let agent = try Agent(
    "Answer finance questions using real data.",
    configuration: .default.name("Analyst"),
    memory: .conversation(maxMessages: 50),
    inferenceProvider: myCustomProvider,
    inputGuardrails: [InputGuard.maxLength(5000), InputGuard.notEmpty()]
) {
    PriceTool()
    CalculatorTool()
}
```

### Working example apps

```bash
cd Examples/OnDeviceChat && swift run OnDeviceChat --demo
cd Examples/MultiAgentPipeline && swift run MultiAgentPipeline --demo
```

## Creating Tools

### `@Tool` macro (recommended)

Define a struct with `@Tool` and annotate parameters with `@Parameter`:

```swift
@Tool("Searches the web for information")
struct WebSearchTool {
    @Parameter("The search query") var query: String
    @Parameter("Max results to return") var limit: Int = 5

    func execute() async throws -> String {
        // Your search implementation
        "Results for \(query)"
    }
}
```

Supported parameter types are `String`, `Int`, `Double`/`Float`, `Bool`, arrays of those, and `Optional` thereof. Dictionaries and other types are compile errors — use `FunctionTool` for `.any` or object schemas.

#### Tools that need something from your app

A stored property without `@Parameter` is a dependency. Declare it with `let` and
no default, and pass it when you create the tool. The model never sees it:

```swift
@Tool("Saves a note")
struct SaveNoteTool {
    let store: NoteStore

    @Parameter("The note's text")
    var text: String

    func execute() async throws -> String {
        try await store.add(text)
        return "Saved."
    }
}

let agent = try Agent("Help me keep notes.") {
    SaveNoteTool(store: noteStore)
}
```

The dependency has to be `Sendable`. An actor is the usual choice.

### `FunctionTool` (one-off closures)

For quick inline tools that do not need a full struct:

```swift
let reverse = FunctionTool(
    name: "reverse",
    description: "Reverses a string",
    parameters: [
        ToolParameter(name: "s", description: "String to reverse", type: .string, isRequired: true)
    ]
) { args in
    let s = try args.require("s", as: String.self)
    return .string(String(s.reversed()))
}
```

Use `FunctionTool` inside a `@ToolBuilder` closure:

```swift
let agent = try Agent("You are a helpful text utility.",
    inferenceProvider: .foundationModels()
) {
    FunctionTool(
        name: "reverse",
        description: "Reverses a string",
        parameters: [
            ToolParameter(name: "s", description: "String to reverse", type: .string, isRequired: true)
        ]
    ) { args in
        let s = try args.require("s", as: String.self)
        return .string(String(s.reversed()))
    }
    FunctionTool(
        name: "uppercase",
        description: "Uppercases a string",
        parameters: [
            ToolParameter(name: "s", description: "String to uppercase", type: .string, isRequired: true)
        ]
    ) { args in
        let s = try args.require("s", as: String.self)
        return .string(s.uppercased())
    }
}
```

### Ask before a tool runs

Mark a tool that sends, buys or deletes something with
`approvalRequirement: .always`, and give the agent a handler that asks the user:

```swift
let deleteNote = FunctionTool(
    name: "delete_note",
    description: "Deletes a note",
    parameters: [ToolParameter(name: "id", description: "The note's id", type: .string)],
    executionSemantics: ToolExecutionSemantics(
        sideEffectLevel: .externalMutation,
        approvalRequirement: .always
    )
) { arguments in
    let id = try arguments.require("id", as: String.self)
    return .string("Deleted \(id)")
}

let agent = try Agent("Manage the user's notes.") { deleteNote }
    .withToolApproval { request in
        let arguments = SendableValue.dictionary(request.call.arguments)
        let confirmed = await confirmWithUser("Allow \(request.call.toolName) with \(arguments)?")
        return confirmed ? .approve : .deny()
    }
```

The run waits for the answer, and the wait doesn't count against the agent's
timeout. After a denial the tool doesn't run, the model learns that the user
declined, and the run goes on. A stream gets `.tool(.denied(call:reason:))` instead of
`.tool(.started(call:))`. The handler also answers for agents that this agent uses as
tools or hands off to. Without a handler, the run fails with
`AgentError.toolApprovalUnavailable` and the tool doesn't run either.

A `@Tool` struct sets the same thing with a property:
`var executionSemantics: ToolExecutionSemantics { .init(approvalRequirement: .always) }`.

## Running Agents

### Single-turn `run()`

Returns an `AgentResult` with the agent's final output, tool call records, duration,
and optional token usage. `tokenUsage` is populated only when the inference provider
reports it on ``InferenceResponse/usage``. On OS 27, Apple Foundation Models fills
that from `LanguageModelSession.Response.usage`. On OS 26 the field is absent, so
usage stays `nil` — Swarm does not fabricate counts. After a handoff, the parent
`AgentResult` still reports the combined cost;
`MetricsCollector` attributes tokens per agent span so nested runs are not counted twice.

`AgentResponse.asResult` is a lossy compatibility projection: it keeps output,
metadata, usage, and iteration count, but drops `responseId`, `agentName`, and
the response timestamp, mints new tool-call IDs, and sets `duration` to the sum
of recorded tool-call durations (`.zero` when no tools ran). Prefer `Agent.run`
when you need the canonical execution result.

```swift
let result = try await agent.run("What is 2 + 2?")
print(result.output)       // "4"
print(result.duration)     // Duration
print(result.tokenUsage)   // TokenUsage(...) when the provider reports usage; else nil
```

### Streaming with `stream()`

`Agent.stream` runs the same loop as `run` and forwards `AgentEvent` values
through an observer — lifecycle, tool, and output events as they occur.

`.output(.token)` is an incremental text chunk when the provider streams
(Foundation Models does). If the provider only has a completion API, that
event is the full response in one chunk. This is not a separate token-level
decoder sitting in front of `run`.

```swift
for try await event in agent.stream("Tell me about Swift concurrency.") {
    switch event {
    case .output(.token(let token)):
        print(token, terminator: "")
    case .tool(.started(let call)):
        print("\n[tool: \(call.toolName)]")
    case .lifecycle(.completed(let result)):
        print("\nDone in \(result.duration)")
    default:
        break
    }
}
```

### Multi-turn `Conversation`

`Conversation` wraps an agent for stateful multi-turn chat:

```swift
let conversation = Conversation(with: agent)

let first = try await conversation.send("What is Swift?")
let followUp = try await conversation.send("How does its concurrency model work?")

// Full transcript
for message in await conversation.messages {
    print("\(message.role): \(message.text)")
}
```

Each conversation keeps its own history, so you can create one agent and open a
conversation per chat. To continue a chat after a restart, pass a session that
is stored on disk:

```swift
let session = FileSession(sessionId: chatID, directory: chatsFolder)
let conversation = Conversation(with: agent, session: session)
```

`stream(_:)` sends a message the same way and gives you the events for a live
display. Calls on one conversation run one after another.

| You want | Use |
|---|---|
| The agent to follow a chat | `Conversation` (or pass the same `session:` to every `run`) |
| A single answer with no history | `agent.run(_:)` |
| Facts or documents the agent can look up | `memory:` |
| Recall of past chats after a restart | `DefaultAgentMemory` with a store URL per person (`Integrations` trait) |

An agent without a session keeps its recent runs in its own default memory. Don't
use session-less runs of one shared agent for different people.

### Voice (`VoiceSession`)

`VoiceSession` wraps an existing agent for one spoken (or injected) turn.
VoiceSession sends text to `agent.stream`; audio attachments are opt-in and
capability-gated, and they go through the agent too. Output sentences go through a `TextToSpeech` adapter.

```swift
let voice = VoiceSession(
    agent: agent,
    speechToText: mySpeechToText,
    textToSpeech: myTextToSpeech
)
let turn = try await voice.respond(to: "What's 2 plus 2?")
```

See [Voice](voice.md) for listen/respond, sentence buffering, and live-mic
plist requirements.

## Multi-Agent Workflows

### Sequential pipeline

Compose multi-agent execution with `Workflow`:

```swift
let result = try await Workflow()
    .step(researchAgent)
    .step(analyzeAgent)
    .step(writerAgent)
    .run("Summarize the WWDC session on Swift concurrency.")
```

### Parallel fan-out

Run multiple agents in parallel and merge their results:

```swift
let result = try await Workflow()
    .parallel([bullAgent, bearAgent, analystAgent], merge: .structured)
    .run("Evaluate Apple's Q4 earnings.")
```

### An agent as a tool

`asTool` lets one agent ask another and go on with the answer. The tool has one
argument, `input`:

```swift
let editor = try Agent("Write articles. Ask the researcher for facts.") {
    researchAgent.asTool(name: "research", description: "Researches a topic")
}
let article = try await editor.run("Write about solar power")
print(article.tokenUsage?.totalTokens ?? 0) // includes the researcher's tokens
```

The observer of `editor` sees the call to `research`, but not what happens inside. To
see that too, use `researchAgent.observed(by: observer).asTool(…)`.

### Routing

Route to different agents based on input content:

```swift
let result = try await Workflow()
    .route { input in
        if input.contains("$") { return mathAgent }
        if input.contains("weather") { return weatherAgent }
        return generalAgent
    }
    .run("What is 15% of $240?")
```

### Shared notes (`Job`)

`Workflow` passes the last answer along. Use `Job` when helpers share notes
and each one needs a different brief — including when you only know N after
an earlier step.

| Need | Use |
| --- | --- |
| Last agent's answer becomes the next agent's input | `Workflow` |
| Shared notes, different briefs, N decided after a step | `Job` |

```swift
let sections = try await Job().run("Write an essay about rivers") { session in
    await session.ingest(JobRecord(kind: "note", text: "alpha: source"))
    await session.ingest(JobRecord(kind: "note", text: "beta: mouth"))
    let alpha = await session.window(query: "alpha", tokenLimit: 400)
    let beta = await session.window(query: "beta", tokenLimit: 400)
    return try await session.fanOut([
        JobChild(name: "alpha", agent: writerA, brief: alpha),
        JobChild(name: "beta", agent: writerB, brief: beta),
    ])
}
```

`JobSession.window` searches those notes (case-insensitive substring of kind
or text). A custom `JobStore` only has to hold records (`ingest`,
`records()` in ingest order, `records(kind:)` as an exact kind match).

### Durable: checkpoint and resume

Checkpoint/resume requires the **`Durable`** SwiftPM trait
(`--traits Durable` or `.package(..., traits: ["Durable"])`), new in 0.7.0.
`Integrations` includes it.

Without it:

- `.durable.configured(id:store:policy:)` and `WorkflowCheckpointing.*` still
  type-check (configuration-only APIs) and emit a once-per-process warning
  naming the missing trait and the rebuild remedy
  (`--traits Durable` / `traits: ["Durable"]`).
- `DurableWorkflow.execute` / `resume` **throw**
  `WorkflowError.durableRuntimeUnavailable`, with the same remedy in the error
  message.
- Bare workflow `run` **without** durable configuration still runs as a
  non-durable workflow.

```swift
// Requires the Durable trait for checkpoint/resume at execute time.
// Lean builds warn at `.configured` and throw on execute.
let result = try await Workflow()
    .step(fetchAgent)
    .step(analyzeAgent)
    .durable
    .configured(
        id: WorkflowCheckpointID("report-v1"),
        store: .fileSystem(directory: checkpointsURL),
        policy: .everyStep
    )
    .execute("Summarize the WWDC session")
```

See [Durable Execution](./durable-execution.md) for step-granularity semantics
(a mid-step crash re-runs the whole step), signature stability rules, and
file-store pruning (keep-latest-16 per run by default).

## Choosing a Provider

Swarm has two built-in providers: Apple Foundation Models, and
``OpenAICompatibleProvider`` for servers that speak the OpenAI Chat Completions
format. Pass one as `inferenceProvider:`, or implement ``InferenceProvider`` for
another backend:

```swift
// On-device Apple Foundation Models (private, native tool calling)
let onDevice = try Agent("You are helpful.", inferenceProvider: .foundationModels())

// A local or remote server
let remote = try Agent(
    "You are helpful.",
    inferenceProvider: .openAICompatible(.ollama(model: "llama3.2"))
)

// Your own backend
let custom = try Agent("You are helpful.", inferenceProvider: myCustomProvider)
```

On OS 27, pass any Apple `LanguageModel`. `ifAvailable(model:)` returns `nil` when
that model is off, and doesn't fall back to the on-device model:

<!-- not compiled: needs the OS 27 SDK -->
```swift
let agent = try Agent(
    "You are helpful.",
    inferenceProvider: .foundationModels(model: PrivateCloudComputeLanguageModel())
)
```

Swarm's ``DynamicProfile`` switches instructions, tools and history for each capture
turn. It isn't Apple's `LanguageModelSession.DynamicProfile`:

```swift
enum Phase { case brainstorm, review }
let mode = ProfileMode(Phase.brainstorm)
let profile = ModeSwitchingDynamicProfile(mode: mode) { phase in
    switch phase {
    case .brainstorm:
        Profile(
            id: "brainstorm",
            instructions: "Ideate freely.",
            generation: .init(temperature: 1.0)
        )
    case .review:
        Profile(
            id: "review",
            instructions: "Be precise and concise.",
            generation: .init(temperature: 0.2),
            history: .dropToolTranscriptAndKeepLast(count: 12)
        )
    }
}
let profiled = try Agent(
    "You are helpful.",
    inferenceProvider: .foundationModels(profile: profile)
)
// Later, from a handoff tool or UI: mode.current = .review
```

Or using the `.environment()` modifier on any `AgentRuntime`:

```swift
agent.environment(\.inferenceProvider, myCustomProvider)
```

### Capture vs provider-owned tool loop (experimental)

By default Swarm **captures** Foundation Models tool calls (including a parallel
group in one turn) and executes them in the agent loop (guardrails, checkpoints,
per-iteration memory). Construct ``InferenceProvider/foundationModelsOwningToolLoop()``
for a provider-owned tool loop — Agent reads Capabilities and does not type-cast
the provider. On OS 27, pass
`FoundationModelsProviderConfiguration(reasoningLevel: .deep)` to that factory
for Apple `ContextOptions`. ``ToolChoice/specific(toolName:)`` is still a
prompt sentence — Foundation Models has no `.specific` tool-calling mode.
Owned-loop applies Swarm ``ProfileHistoryPolicy`` (for example
``.dropToolTranscript``) before seeding Apple `Transcript` when history is
text-only. Capture rehydrates Apple `Transcript` from representable
user/assistant/tool history and flattens only when it cannot. See
[Foundation Models](foundation-models.md) for the trade-off table.

```swift
let agent = try Agent(
    "Be helpful.",
    inferenceProvider: .foundationModelsOwningToolLoop()
) {
    WeatherTool()
}
```

### Resilience (opt-in)

By default agents do not retry inference. Attach policies through configuration:

```swift
let config = AgentConfiguration.default
    .resilience(ResilienceConfiguration(
        retryPolicy: .standard,
        circuitBreaker: CircuitBreakerSettings(failureThreshold: 5)
    ))
```

Retries wrap **provider calls only** (not tools), share the run's remaining timeout, and skip permanent failures such as guardrail rejection. See ``InferenceRetryability``. When the last attempt fails, the run throws the provider's own error, such as `AgentError.rateLimitExceeded(retryAfter:)`.

Choose your own delays with a `BackoffStrategy`: `.fixed`, `.linear`, `.exponential`, `.exponentialWithJitter`, `.decorrelatedJitter`, `.immediate` or `.custom`.

```swift
let patient = RetryPolicy(
    maxAttempts: 5,
    backoff: .exponentialWithJitter(base: 0.5, multiplier: 2, maxDelay: 20)
)
```

`maxAttempts` counts total attempts including the initial attempt and must be at least 1 (`noRetry` is 1, `standard` is 3 total). The same budget applies to `AsyncThrowingStream.retry` and `HiveRetryPolicy`; values below 1 throw `ResilienceError.invalidMaxAttempts`.

### Structured output

`runStructured` returns a value of your own `Decodable` type. Describe it with a JSON
Schema:

```swift
struct Plan: Decodable, Sendable {
    var title: String
    var steps: [String]
}

let schema = """
{
  "type": "object",
  "properties": {
    "title": { "type": "string" },
    "steps": { "type": "array", "items": { "type": "string" } }
  },
  "required": ["title", "steps"]
}
"""

let planner = try Agent("Plan the work.", inferenceProvider: myProvider)
let answer = try await planner.runStructured(
    Plan.self,
    "Plan a birthday party",
    request: StructuredOutputRequest(format: .jsonSchema(name: "plan", schemaJSON: schema))
)
print(answer.output.steps)
```

`runStructured` uses Foundation Models guided generation when the JSON Schema
maps onto `GenerationSchema` (result `source` is `.providerNative`). `.jsonObject`
and unmappable schemas stay prompt-instruction + parse (`.promptFallback`).

An OpenAI-compatible provider sends the schema as `response_format`. For Ollama and LM
Studio, and for any agent with tools, the schema goes in the prompt and Swarm parses the
reply. A reply that isn't valid JSON throws `AgentError.generationFailed`. JSON that
doesn't fit your type throws `AgentError.structuredOutputDecodingFailed`.

### Provider resolution order

1. When `inferencePolicy.privacyRequired` is true: Foundation Models first, then only providers that report `privateInference` (explicit → environment → `Swarm.defaultProvider`); otherwise `AgentError.inferenceProviderUnavailable`
2. Explicit provider on the agent  
3. Task-local / environment override  
4. `Swarm.defaultProvider` from `await Swarm.configure(provider:)`  
5. Foundation Models when the system model is available  
6. Else `AgentError.inferenceProviderUnavailable`

## See what an agent does

Swarm logs retries, tool failures and run errors through
[swift-log](https://github.com/apple/swift-log). To log every step, give the agent a
tracer. To leave runs out of the log, turn the default off:

```swift
let verbose = agent.withTracer(SwiftLogTracer(minimumLevel: .debug))
let silent = agent.withConfiguration(.default.defaultTracingEnabled(false))
```

To act on what happens, pass an `AgentObserver`. Every method is optional:

```swift
struct UsageLog: AgentObserver {
    func onToolEnd(context: AgentContext?, agent: any AgentRuntime, invocation: ToolInvocation) async {
        print("\(invocation.call.toolName) took \(invocation.result.duration)")
    }

    func onLLMEnd(context: AgentContext?, agent: any AgentRuntime, response: String, usage: TokenUsage?) async {
        print("\(usage?.totalTokens ?? 0) tokens")
    }
}

let result = try await agent.run("What is 2 + 2?", observer: UsageLog())
```

For a chat, pass it once: `Conversation(with: agent, observer: UsageLog())`.

A run with an observer streams from the provider, like `agent.stream(_:)`. Without
one, `agent.run(_:)` waits for complete replies.

For traces in a backend such as Grafana or Honeycomb, see
[OpenTelemetry Tracing](opentelemetry-tracing.md).

## Requirements

| | Minimum |
|---|---|
| Swift | 6.2+ |
| iOS | 26.0+ |
| macOS | 26.0+ |
| Linux | Ubuntu 22.04+ with Swift 6.2 |

::: tip
The default Swarm graph is CI-tested on Ubuntu with Swift 6.2. Apple-only features such as Foundation Models, SwiftData, OSLog, and some built-in tool behavior are unavailable or different on Linux; use ``OpenAICompatibleProvider`` or inject a mock.
:::

## Next Steps

- **[Agents](../reference/front-facing-api.md#3-agent-struct-primary-init)** -- Agent types, configuration, tool calling
- **[Foundation Models](foundation-models.md)** -- Capture vs provider-owned tool loop
- **[Voice](voice.md)** -- Turn-based `VoiceSession` around an existing Agent
- **[Remote Providers](remote-providers.md)** -- OpenAI-compatible HTTP (OpenAI, Azure, OpenRouter, Ollama, LM Studio)
- **[Custom Providers](custom-providers.md)** -- Connect any other model
- **[Tools](../reference/front-facing-api.md#5-tool-and-functiontool)** -- `@Tool` macro, `FunctionTool`, `ToolCollection`, and `@ToolBuilder`
- **[Workflow](../reference/front-facing-api.md#7-workflow)** -- Sequential, parallel, and routed last-answer chain
- **[Job](../reference/front-facing-api.md#7b-job)** -- Shared notes, per-helper briefs, late N fan-out
- **[Memory](../reference/front-facing-api.md#9-memory-factories)** -- Conversation, vector, summary, persistent
