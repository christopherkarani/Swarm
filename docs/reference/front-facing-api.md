# Front-Facing API Reference

This document describes the V3 public API surface of Swarm.

## Durable and Integrations traits

Default package consumption is **lean** (both off): core Swarm + Apple
Foundation Models. `Durable` adds checkpoint and resume, with swift-crypto and
swift-mutex. `Integrations` adds ContextCore and Wax memory, Membrane adapters and
web helpers, and includes `Durable`:

```swift
.package(
    url: "https://github.com/christopherkarani/Swarm.git",
    from: "0.6.6",
    traits: ["Integrations"]
)
```

| Surface | Lean default | With Integrations |
|---------|--------------|-------------------|
| `Agent.makeDefaultMemory()` | `SlidingWindowMemory` | `ContextCoreMemory` (in process). Pass `waxStoreURL:` for `DefaultAgentMemory` (ContextCore + Wax) |
| `DurableWorkflow` execute / resume | Warns at checkpoint factories; throws `durableRuntimeUnavailable` | Full Hive durable engine (also with `Durable` alone) |
| Membrane / web helpers | Unavailable or no-op; `WebSearchTool` warns at init and throws on execute | Linked and active |
| Default semantic embeddings | n/a (lean uses `SlidingWindowMemory`) | `DefaultAgentMemory.isSemanticMemoryAvailable` is `false` until you supply a model: `SemanticEmbeddingAvailability.ensureModelAvailable(configuration:)` with your own source URL and SHA-256, or a bundled MiniLM. No default model is published yet |

HiveCore, Membrane, and ContextCore are native in-tree `Sources/` targets
(internal modules, not separate products), linked only with Integrations.
Wax remains a remote package + trait-gated product. Lean resolve never pulls
Hive/Membrane/ContextCore/Conduit package identities, and trait-gated product
edges also keep Wax, MetalANNS→GRDB, swift-crypto, swift-mutex, SwiftSoup,
the MCP Swift SDK, and OpenTelemetry off the lean pin list. Default remotes
are **swift-syntax** (via the default-on **Macros** trait) and **swift-log**.
Enable `traits: ["MCP"]` for `SwarmMCP`, or `traits: ["OpenTelemetry"]` for
`SwarmOpenTelemetry`. Disable Macros with `traits: []` to drop swift-syntax
and use ``FunctionTool`` instead of `@Tool`.
`SWARM_CORE_ONLY=1` drops the integration package block. ContextCore and the
full Membrane session stack link on all platforms with Integrations: Linux
uses portable CPU scoring/compression engines, the brute-force vector index,
hash embeddings, and passthrough/in-memory Membrane backends, while Apple
builds accelerate with Metal/CoreML/Accelerate and MetalANNS. On Apple,
`DefaultAgentMemory` (ContextCore + Wax) uses fallback pseudo-embeddings when
MiniLM is not cached or bundled, logs a once-per-process warning that explains
how to supply a model (no default one is published yet), and exposes
`DefaultAgentMemory.isSemanticMemoryAvailable`. See README Install.

## 1) Entry point and global configuration

<!-- not compiled: signatures only -->
```swift
import Swarm

public enum Swarm {
    public static let version: String
    public static let minimumMacOSVersion: String
    public static let minimumiOSVersion: String
}

await Swarm.configure(provider: some InferenceProvider)
await Swarm.reset()

let defaultProvider = await Swarm.defaultProvider
```

## 2) Core runtime protocol

```swift
public protocol AgentRuntime: Sendable {
    var name: String { get }
    var tools: [any AnyJSONTool] { get }
    var instructions: String { get }
    var configuration: AgentConfiguration { get }
    var memory: (any Memory)? { get }
    var inferenceProvider: (any InferenceProvider)? { get }
    var tracer: (any Tracer)? { get }
    var handoffs: [AnyHandoffConfiguration] { get }
    var inputGuardrails: [any InputGuardrail] { get }
    var outputGuardrails: [any OutputGuardrail] { get }

    func run(_ input: String, session: (any Session)?, observer: (any AgentObserver)?) async throws -> AgentResult
    nonisolated func stream(_ input: String, session: (any Session)?, observer: (any AgentObserver)?) -> AsyncThrowingStream<AgentEvent, Error>

    func cancel() async

    func handleHandoff(
        _ request: HandoffRequest,
        context: AgentContext,
        session: (any Session)?,
        observer: (any AgentObserver)?
    ) async throws -> AgentResult
}
```

Convenience extensions:

<!-- not compiled: signatures only -->
```swift
run(_ input: String, observer: (any AgentObserver)? = nil)
stream(_ input: String, observer: (any AgentObserver)? = nil)
observed(by: some AgentObserver) -> some AgentRuntime
environment(_ keyPath:, _ value:) -> EnvironmentAgent
```

## 3) Agent (struct, primary init)

The concrete agent type. Creates an immutable configuration; execution state lives in `run()`.

<!-- not compiled: signatures only -->
```swift
public struct Agent: AgentRuntime
```

`Agent` has exactly two public initializers: the canonical init in section 4
(use it by default) and one advanced init for tool lists assembled at runtime.

### Advanced initializer (runtime tool lists)

Use this when you already have the tools in an `[any AnyJSONTool]` array, for
example from an MCP server or a registry. To combine such an array with other
tools, use the canonical init's `@ToolBuilder` closure, which accepts both.

<!-- not compiled: signatures only -->
```swift
try Agent(
    tools: [any AnyJSONTool] = [],
    instructions: String = "",
    configuration: AgentConfiguration = .default,
    memory: (any Memory)? = nil,
    inferenceProvider: (any InferenceProvider)? = nil,
    tracer: (any Tracer)? = nil,
    inputGuardrails: [any InputGuardrail] = [],
    outputGuardrails: [any OutputGuardrail] = [],
    guardrailRunnerConfiguration: GuardrailRunnerConfiguration = .default,
    handoffs: [AnyHandoffConfiguration] = []
)
```

Removed in 0.7.0: `Agent(_ provider:)`, `Agent(tools: [some Tool])`,
`Agent(name:...)`, `handoffAgents:`, and `Agent(_:provider:tools:)`. See
`docs/migration/0.7.0.md`.

Effective handoff tool names must be unique among themselves and must not equal a registered tool `name` (enabled or not). Two `Agent` values without a configured name, passed as `handoffs: [a.asHandoff(), b.asHandoff()]`, collide as `handoff_to_agent` and throw `AgentError.duplicateHandoffToolName`. A colliding tool throws `AgentError.handoffToolNameCollidesWithTool`. The same checks run on `withHandoffs` and `withTools`. Give each target its own `AgentConfiguration.name`, or each handoff a distinct name with `asHandoff { $0.name("...") }`.

## 4) Agent (V3 canonical init with @ToolBuilder)

The recommended path for creating agents in V3. Takes an unlabeled instructions string and a `@ToolBuilder` trailing closure for tools. All other parameters are init arguments, not modifier methods.

<!-- not compiled: signatures only -->
```swift
try Agent(
    _ instructions: String,
    configuration: AgentConfiguration = .default,
    memory: (any Memory)? = nil,
    inferenceProvider: (any InferenceProvider)? = nil,
    tracer: (any Tracer)? = nil,
    inputGuardrails: [any InputGuardrail] = [],
    outputGuardrails: [any OutputGuardrail] = [],
    guardrailRunnerConfiguration: GuardrailRunnerConfiguration = .default,
    handoffs: [AnyHandoffConfiguration] = [],
    @ToolBuilder tools: () -> ToolCollection = { .empty }
)
```

### Example usage

```swift
let agent = try Agent("You are a helpful assistant.") {
    WeatherTool()
    CalculatorTool()
}
```

### With additional init parameters

```swift
let agent = try Agent(
    "You are a helpful assistant.",
    configuration: .default.name("Assistant"),
    memory: .conversation(maxMessages: 50),
    inferenceProvider: .foundationModels(),
    inputGuardrails: [InputGuard.maxLength(5000)],
    handoffs: [AnyHandoffConfiguration(targetAgent: supportAgent)]
) {
    WeatherTool()
    CalculatorTool()
}
```

### Init parameters

| Parameter | Type | Default | Purpose |
|-----------|------|---------|---------|
| `_ instructions` | `String` | (required) | System instructions defining agent behavior |
| `configuration` | `AgentConfiguration` | `.default` | Agent configuration (name, max iterations, etc.) |
| `memory` | `(any Memory)?` | `nil` | Memory strategy for conversation history |
| `inferenceProvider` | `(any InferenceProvider)?` | `nil` | LLM provider (resolved via provider chain if nil) |
| `tracer` | `(any Tracer)?` | `nil` | Observability tracer |
| `inputGuardrails` | `[any InputGuardrail]` | `[]` | Input validation guardrails |
| `outputGuardrails` | `[any OutputGuardrail]` | `[]` | Output validation guardrails |
| `guardrailRunnerConfiguration` | `GuardrailRunnerConfiguration` | `.default` | Guardrail runner settings |
| `handoffs` | `[AnyHandoffConfiguration]` | `[]` | Handoff targets for multi-agent orchestration |
| `tools` | `@ToolBuilder () -> ToolCollection` | `{ .empty }` | Trailing closure producing the agent's tools |

### AgentConfiguration

`AgentConfiguration` controls the agent loop and provider options. The default
is conservative: streaming is enabled, tool failures are collected instead of
immediately thrown, and capture-path tool calls are sequential. Set
`parallelToolCalls(true)` only when same-turn tools are independent; Swarm then
executes regular capture-path calls concurrently while preserving their input
order in `AgentResult.toolCalls` and `AgentResult.toolResults`. Handoffs and
membrane-internal calls remain ordered.

Each concern has one source of truth:

- **Sampling** lives in `modelSettings: ModelSettings` (non-optional; unset
  fields fall back to provider defaults). `.temperature(_:)`, `.maxTokens(_:)`,
  and `.stopSequences(_:)` are shorthands that write into `modelSettings`.
- **Context budget** lives in `contextProfile` (use `.strict4k` for the 4K
  Foundation Models window). There is no separate context mode.
- **Response continuation** is per run:
  `agent.runWithResponse(_:continuing:)` sends one previous response ID to
  providers advertising `.responseContinuation`;
  `autoPreviousResponseId(true)` chains IDs per session.

```swift
let config = AgentConfiguration.default
    .modelSettings(.precise.toolChoice(.required))
    .maxTokens(500)
    .contextProfile(.strict4k)

let first = try await agent.runWithResponse("Plan a trip to Lisbon")
let next = try await agent.runWithResponse("Make it 3 days", continuing: first.responseId)
```

`includeToolCallDetails` and `includeReasoning` are retained compatibility
settings and currently have no effect. Tool details are always represented by
`AgentResult.toolCalls` / `AgentResult.toolResults`; provider-emitted reasoning
uses `AgentEvent.output(.thinking(...))` or `.thinkingPartial(...)`.

### Resilience (inference only)

`AgentConfiguration.resilience` is additive and defaults to ``ResilienceConfiguration/disabled`` (``RetryPolicy/noRetry``, no breaker, no limiter). That default is a no-op.

When configured, ``Agent/run`` applies **rate-limit acquire → circuit-breaker → retry** around **provider inference** only. Tool execution is never retried. Retries consume the remaining ``AgentConfiguration/timeout`` budget and cannot outlive the run. Circuit-breaker and rate-limiter actors are scoped **per Agent instance**, shared across that instance's runs.

```swift
let config = AgentConfiguration.default
    .resilience(ResilienceConfiguration(
        retryPolicy: .standard,
        circuitBreaker: CircuitBreakerSettings(failureThreshold: 5),
        rateLimit: RateLimitSettings(maxRequestsPerMinute: 60)
    ))
```

Retryability is ``InferenceRetryability/isRetryable(_:)`` **and** the policy's `shouldRetry` (default: always). Permanent failures in that table are never retried. A server `Retry-After` hint carried by ``AgentError/rateLimitExceeded(retryAfter:)`` extends the policy backoff (never shortens it).

For provider fallback, compose ``FailoverProvider`` and pass it as the agent's inference provider — it advances across `primary` + `fallbacks` on retryable failures only, rethrows the last error when exhausted, and stays out of `Agent`'s own retry wrapper. ``FallbackChain`` remains the escape hatch for custom operations.

### Loop safety

The tool loop fingerprints every tool-call batch (tool names plus canonical arguments) and stops the run with ``AgentError/toolCallLoopDetected(toolNames:repetitions:)`` after ``AgentConfiguration/maxConsecutiveToolRepeats`` (default: 3) consecutive identical batches, before executing the repeat again. Tune with `.maxConsecutiveToolRepeats(_:)` (floor: 2).

`RetryPolicy.maxAttempts` counts total attempts including the initial attempt and must be at least 1 (`noRetry` is 1; `standard` is 3 total; `aggressive` is 5 total). The same budget is shared by `AsyncThrowingStream.retry(maxAttempts:delay:factory:)` and `HiveRetryPolicy`. Values below 1 throw `ResilienceError.invalidMaxAttempts` from `RetryPolicy.execute` (or fail the stream) without invoking the operation.

### Runtime wrappers (on AgentRuntime)

Core runtime wrappers are provided by `AgentRuntime` extensions:

```swift
agent.environment(\.inferenceProvider, myProvider)      // returns EnvironmentAgent
agent.memory(.conversation(maxMessages: 50))            // returns EnvironmentAgent
agent.promptTokenCounter(myCounter)                     // returns EnvironmentAgent
agent.webSearch(WebSearchTool.Configuration(enabled: false))
agent.observed(by: myObserver)                          // returns some AgentRuntime
```

### Structured output

`Agent.runStructured` has an untyped path and an additive typed overload.
`StructuredAgentResult` is unchanged. Pass an `Output.Type` to decode
`structuredOutput.rawJSON` once inside Swarm:

<!-- not compiled: signatures only -->
```swift
public struct StructuredAgentResult: Sendable, Equatable {
    public let agentResult: AgentResult
    public let structuredOutput: StructuredOutputResult
}

public struct DecodedStructuredAgentResult<Output: Sendable>: Sendable {
    public let agentResult: AgentResult
    public let structuredOutput: StructuredOutputResult
    public let output: Output
}

public func runStructured(
    _ input: String,
    request: StructuredOutputRequest,
    session: (any Session)? = nil,
    observer: (any AgentObserver)? = nil
) async throws -> StructuredAgentResult

public func runStructured<Output: Decodable & Sendable>(
    _ type: Output.Type,
    _ input: String,
    request: StructuredOutputRequest,
    session: (any Session)? = nil,
    observer: (any AgentObserver)? = nil
) async throws -> DecodedStructuredAgentResult<Output>
```

`StructuredOutputRequest.required` defaults to `true` (throw on JSON parse
failure). When `required` is `false`, the non-generic path does not throw:
`structuredOutput.value` is `.null` and `rawJSON` is the assistant text. The
generic `runStructured<Output>` overload still throws
`AgentError.structuredOutputDecodingFailed` if `Output` cannot be decoded.

`MultiProvider` overrides both `generateStructured` overloads and forwards to
the routed child with the same resolve rules as `generate(messages:)`.

## 5) Tool and FunctionTool

### `@Tool` macro (recommended)

```swift
@Tool("Looks up the current stock price")
struct PriceTool {
    @Parameter("Ticker symbol") var ticker: String

    func execute() async throws -> String { "182.50" }
}
```

Parameter types map from Swift: `String`, `Int`, `Double`/`Float`, `Bool`, arrays of those (`[T]` or `Array<T>`), and `Optional` thereof. Unsupported types — including `[String: T]` dictionaries — are compile errors. Use `@Parameter(oneOf:)` for string enums, or `FunctionTool` for objects, dictionaries, and `.any`.

### `FunctionTool` (closure shorthand)

```swift
let greet = FunctionTool(
    name: "greet",
    description: "Greets a user",
    parameters: [ToolParameter(name: "name", description: "User name", type: .string, isRequired: true)]
) { args in
    let name = try args.require("name", as: String.self)
    return .string("Hello, \(name)!")
}
```

`ToolArguments.require`, `optional`, and `optionalValue` extract
`ToolArgumentValue` types. The built-in lattice is `String`, `Int`, `Double`,
and `Bool`, and it is open: any `Sendable` type (such as `URL`) can conform by
implementing `extract(from:)`. Extraction is exact-case with no coercion, so
apply schema-driven coercion first with `normalizeArguments(_:)`, then extract.
`require` throws when a key is missing or mistyped, `optional` returns `nil` in
both cases, and `optionalValue` returns `nil` only when the key is missing.
`SendableValue.decode()` remains unconstrained for `Decodable` payloads.

`ToolExecutionSemantics.runtimePolicy()` is the public derivation of retry,
approval, and parallel eligibility. ``ToolExecutionSemantics/automatic`` stays
approval-free and parallel-eligible. `ParallelToolExecutor` serializes each
explicit `externalMutation` so it does not overlap another call; consecutive
parallel-eligible tools still run concurrently.

### Tool approval

<!-- not compiled: signatures only -->
```swift
agent.withToolApproval(_ handler: @escaping ToolApprovalHandler) -> Agent

public typealias ToolApprovalHandler =
    @Sendable (ToolApprovalRequest) async -> ToolApprovalDecision

public enum ToolApprovalDecision { case approve, deny(reason: String? = nil) }

public struct ToolApprovalRequest {
    public let call: ToolCall
    public let toolDescription: String
    public let sideEffectLevel: ToolSideEffectLevel
    public let agentName: String
}
```

The agent asks the handler before it runs a tool with
`approvalRequirement: .always`. `call` has the arguments the tool will get, with
defaults filled in. One run asks one question at a time, and the waiting time
doesn't count against `AgentConfiguration.timeout`. Agents used as tools and
handoff targets use the same handler unless they have their own.

After `.deny`, the call's result tells the model that the user declined, with
your reason, and the run goes on even with `stopOnToolError`. Without a handler,
the run throws `AgentError.toolApprovalUnavailable(toolName:)` and the tool
doesn't run. In a durable workflow the run pauses instead, see
[Durable tool approvals](#durable-tool-approvals). Calls your app makes itself
through `ToolRegistry` or `ParallelToolExecutor` are not gated.

### `@ToolBuilder` result builder

Used as the trailing closure in the canonical `Agent` init. No brackets, no commas:

```swift
let agent = try Agent("Answer questions.") {
    PriceTool()
    WeatherTool()
}
```

The builder produces an opaque `ToolCollection`; callers supply `Tool` or `AnyJSONTool` values, one at a time or as arrays, and Swarm handles the internal type erasure.

### `AnyJSONTool` (advanced interoperability seam)

`AnyJSONTool` is public because dynamic tools and integrations need a stable
wire-shaped capability. It is the type-erased tool value exchanged by `Agent`,
`ToolRegistry`, and MCP discovery/bridge APIs. Prefer `Tool` and `@Tool` for
application-authored tools; conform directly when a tool is created at runtime,
comes from MCP, or cannot be represented by the typed protocol.

<!-- not compiled: signatures only -->
```swift
public protocol AnyJSONTool: Sendable {
    var name: String { get }
    var description: String { get }
    var parameters: [ToolParameter] { get }
    func execute(arguments: [String: SendableValue]) async throws -> SendableValue
}
```

```swift
let dynamicTool: any AnyJSONTool = FunctionTool(
    name: "greet",
    description: "Greets a person",
    parameters: []
) { _ in .string("Hello") }
```

`Tool.asAnyJSONTool()` and `AnyJSONToolAdapter` bridge typed tools to this seam.
`MCPClient.getAllTools()` and `MCPToolBridge.bridgeTools()` return
`[any AnyJSONTool]` for the same reason.

`WebSearchTool` compiles on lean builds. Query `WebSearchTool.isAvailable` (or
`IntegrationsTrait.isEnabled`) before constructing it; lean inits warn immediately
and `execute` throws with the rebuild remedy.

## 6) Conversation

Stateful multi-turn conversation wrapper.

<!-- not compiled: signatures only -->
```swift
public actor Conversation {
    public struct Message: Sendable, Equatable {
        public enum Role: String, Sendable { case user, assistant }
        public let role: Role
        public let text: String
    }

    public init(with agent: some AgentRuntime, session: (any Session)? = nil, observer: (any AgentObserver)? = nil)
    public var messages: [Message] { get }

    @discardableResult
    public func send(_ input: String) async throws -> AgentResult

    public nonisolated func stream(_ input: String) -> AsyncThrowingStream<AgentEvent, Error>

    @discardableResult
    public func streamText(_ input: String) async throws -> String

    public func branch() async throws -> Conversation
}
```

`send(_:)`, `stream(_:)` and `streamText(_:)` all append the user message and the
final assistant output to the transcript, and they run one at a time in call
order. `stream(_:)` gives you the events; `streamText(_:)` returns the final text.
Without a `session:`, the conversation creates its own `InMemorySession`, so
several conversations can share one agent. `branch()`
creates an isolated conversation with the current transcript and, when supported
by the runtime or session, branched execution state.

## 7) Workflow

Fluent multi-agent pipeline composition.

<!-- not compiled: signatures only -->
```swift
public struct Workflow: Sendable {
    public enum MergeStrategy: Sendable {
        case structured
        case indexed
        case firstCompleted
        case custom(@Sendable ([AgentResult]) -> String)
    }

    public init()

    // Composition
    public func step(_ agent: some AgentRuntime) -> Workflow
    public func parallel(
        _ agents: [any AgentRuntime],
        merge: MergeStrategy = .structured,
        customMergeSignature: String? = nil,
        fileID: StaticString = #fileID,
        line: UInt = #line
    ) -> Workflow
    public func route(
        _ condition: @escaping @Sendable (String) -> (any AgentRuntime)?,
        signature: String? = nil,
        fileID: StaticString = #fileID,
        line: UInt = #line
    ) -> Workflow
    public func route(
        signature: String,
        fileID: StaticString = #fileID,
        line: UInt = #line,
        _ condition: @escaping @Sendable (String) -> (any AgentRuntime)?
    ) -> Workflow
    public func repeatUntil(
        maxIterations: Int = 100,
        _ condition: @escaping @Sendable (AgentResult) -> Bool,
        signature: String? = nil,
        fileID: StaticString = #fileID,
        line: UInt = #line
    ) -> Workflow
    public func repeatUntil(
        maxIterations: Int = 100,
        signature: String,
        fileID: StaticString = #fileID,
        line: UInt = #line,
        _ condition: @escaping @Sendable (AgentResult) -> Bool
    ) -> Workflow
    public func timeout(_ duration: Duration) -> Workflow
    public func observed(by observer: some AgentObserver) -> Workflow

    // Execution (unlabeled input parameter)
    public func run(_ input: String) async throws -> AgentResult
    public func stream(_ input: String) -> AsyncThrowingStream<AgentEvent, Error>

    // Durable namespace
    public var durable: Durable { get }
}
```

### Durable namespace

Requires the **`Durable`** SwiftPM trait (`traits: ["Durable"]` or
`--traits Durable`; `Integrations` includes it) for real checkpoint/resume at **execute** time.

Lean builds warn at `WorkflowCheckpointing.inMemory()` /
`.fileSystem(directory:)` and `.durable.configured(id:store:)`.
`DurableWorkflow.execute` / `resume` / `inspect` / fork-`resume` always throw
`WorkflowError.durableRuntimeUnavailable` with the rebuild remedy on lean
builds because both identity and store are required. A plain `Workflow.run`
still runs as a non-durable workflow. Query `WorkflowCheckpointing.isAvailable`
or `Workflow.Durable.isAvailable` before opting in.

<!-- not compiled: signatures only -->
```swift
public struct WorkflowCheckpointID: Hashable, Sendable, RawRepresentable, Codable {
    public let rawValue: String
    public init(rawValue: String)
    public init(_ rawValue: String)
}

public struct DurableWorkflow: Sendable {
    public func execute(_ input: String) async throws -> AgentResult
    public func resume(_ input: String, from checkpointID: WorkflowCheckpointID) async throws -> AgentResult
    public func inspect() async throws -> DurableWorkflowRunInspection
    public func inspect(run: WorkflowCheckpointID) async throws -> DurableWorkflowRunInspection
    public func resume(_ input: String, from checkpointID: WorkflowCheckpointID, forkingFrom sourceCheckpointID: String) async throws -> AgentResult
}

public enum DurableWorkflowPhase: Sendable, Equatable {
    case running(stepCursor: Int, iterationCursor: Int, lastResult: AgentResult?)
    case completed(AgentResult)
}

public struct DurableWorkflowCheckpointSnapshot: Sendable, Equatable {
    public let checkpointID: String
    public let stepIndex: Int
    public let phase: DurableWorkflowPhase
    public let signatureMatches: Bool
    public var isCompleted: Bool { get }
    public var stepCursor: Int? { get }
    public var iterationCursor: Int? { get }
    public var lastResult: AgentResult? { get }
}

public struct DurableWorkflowRunInspection: Sendable, Equatable {
    public let run: WorkflowCheckpointID
    public let checkpoints: [DurableWorkflowCheckpointSnapshot]
    public var latest: DurableWorkflowCheckpointSnapshot? { get }
    public var isCompleted: Bool { get }
    public var signatureMatches: Bool { get }
}

public extension Workflow {
    struct Durable: Sendable {
        static var isAvailable: Bool { get }
        enum CheckpointPolicy: Sendable { case onCompletion, everyStep }

        func configured(
            id: WorkflowCheckpointID,
            store: WorkflowCheckpointing,
            policy: CheckpointPolicy = .onCompletion
        ) -> DurableWorkflow
    }

    func fallback(
        primary: some AgentRuntime,
        to backup: some AgentRuntime,
        retries: Int = 0
    ) -> Workflow
}

// Configuration-only in lean builds; factories warn immediately.
// Durable engine requires the Durable trait at execute.
WorkflowCheckpointing.isAvailable
WorkflowCheckpointing.inMemory()
WorkflowCheckpointing.fileSystem(directory: URL, retention: WorkflowCheckpointRetention = .default)
WorkflowCheckpointRetention.default // keep-latest 16 per run
```

### Durable tool approvals

A tool with `ToolExecutionSemantics(approvalRequirement: .always)` pauses a
durable run instead of executing. `execute` throws `WorkflowApprovalRequired`;
`resume(decision:from:)` continues from the same or a fresh process sharing the
checkpoint store. `.approve` replays the paused step and lets the approved call
through when the replay regenerates the same call (otherwise it pauses again
with the new call); `.reject` checkpoints a terminal rejection and fails with
`WorkflowError.humanApprovalRejected` without executing. Within one resumed
execution each approval covers one matching call. Concurrent resumes of one checkpoint (same process
or another process sharing the store) execute once; the loser throws
`WorkflowResumeConflict`. The resumed step replays from its start, but tool
calls the step already executed return their journaled result instead of running
again, and their memory writes are not repeated. That also holds when a resume
fails, is cancelled, or times out and the pause is approved again. A replay that keeps diverging
from the approved call throws `WorkflowApprovalReplayDiverged` after
`WorkflowApprovalReplayDiverged.maxAttempts` approve-resumes. No edited-arguments
resume, no approval timeout. Pauses surface on the `AgentEvent` stream as
`AgentEvent.Tool.approvalRequested` via
`AgentObserver.onToolApprovalRequested`.

<!-- not compiled: signatures only -->
```swift
public struct WorkflowApprovalRequired: Error, Sendable, Equatable {
    public let toolName: String
    public let arguments: [String: SendableValue]
    public let stepCursor: Int
    public let checkpointID: WorkflowCheckpointID
    public let interruptID: String
}

public enum WorkflowApprovalDecision: String, Sendable, Equatable, Codable {
    case approve
    case reject
}

public struct DurableWorkflow: Sendable {
    public func resume(decision: WorkflowApprovalDecision, from checkpointID: WorkflowCheckpointID) async throws -> AgentResult
}
```

File-backed stores prune to keep-latest-N per run and load through a directory
manifest. Resume identity is step kind + position + explicit `signature:` —
not `fileID:line`. See [Durable Execution](/guide/durable-execution).

### Inspecting and forking durable runs

`inspect()` returns the run's checkpoints oldest first with cursors, results,
and per-checkpoint signature-match flags; `inspect(run:)` reads another run
from the same store. Both throw `checkpointNotFound` for runs without
decodable checkpoints and `durableRuntimeUnavailable` on lean builds.
`resume(_:from:forkingFrom:)` seeds a new run from an older checkpoint ID taken
from inspection history, then resumes it; the source run is untouched and the
target run must be new.

## 7b) Job

Shared notes box plus one fan-out of helpers. `Workflow` remains the
last-answer chain.

| Need | Use |
| --- | --- |
| Last agent's answer becomes the next agent's input | `Workflow` |
| Shared notes, different briefs, N decided after a step | `Job` |

<!-- not compiled: signatures only -->
```swift
public struct JobRecord: Sendable, Equatable {
    public let kind: String
    public let text: String
    public init(kind: String, text: String)
}

public protocol JobStore: Actor, Sendable {
    func ingest(_ record: JobRecord) async
    func records() async -> [JobRecord]
    func records(kind: String) async -> [JobRecord]
}

public actor InMemoryJobStore: JobStore {
    public init()
}

public struct JobChild: Sendable {
    public let name: String
    public let agent: any AgentRuntime
    public let brief: String
    public init(name: String, agent: some AgentRuntime, brief: String)
}

public struct JobChildResult: Sendable, Equatable {
    public let name: String
    public let result: AgentResult
    public init(name: String, result: AgentResult)
}

public enum JobError: Error, Sendable, Equatable {
    case emptyChildName
    case duplicateChildName(String)
    case emptyFanOut
    case fanOutAlreadyUsed
}

public struct Job: Sendable {
    public init(store: any JobStore = InMemoryJobStore())
    public func run<Output: Sendable>(
        _ input: String,
        body: @Sendable (JobSession) async throws -> Output
    ) async throws -> Output
}

public struct JobSession: Sendable {
    public let input: String
    public func ingest(_ record: JobRecord) async
    public func window(query: String, tokenLimit: Int) async -> String
    public func records(kind: String) async -> [JobRecord]
    public func fanOut(_ children: [JobChild]) async throws -> [JobChildResult]
}
```

`Job.run` is app-owned steps: you ingest notes, retrieve windows, then
`fanOut` once per run. Helpers run concurrently; results come back sorted by
trimmed name. Empty names, duplicate names, and an empty child list fail
closed without consuming the fan-out. Helper output is not auto-ingested.
v1 does not checkpoint.

`JobStore` holds records in ingest order. `records(kind:)` is an exact kind
match. `JobSession.window` always renders from `store.records()` with a
case-insensitive substring of kind or text; the store does not implement
`window`.

### Job as product (JobTask, JobProduct, delegation)

Tasks add an expected-output contract to the brief; the product convenience
returns results keyed by task name plus a summary merged with
`Workflow.MergeStrategy`. `fanOut` and both conveniences forward an optional
`AgentObserver` to every child `agent.run`.

<!-- not compiled: signatures only -->
```swift
public struct JobTask: Sendable {
    public let name: String
    public let agent: any AgentRuntime
    public let brief: String
    public let expectedOutput: String
    public init(name: String, agent: some AgentRuntime, brief: String, expectedOutput: String = "")
}

public struct JobProduct: Sendable, Equatable {
    public let results: [String: AgentResult]
    public let summary: String
    public init(results: [String: AgentResult], summary: String)
}

public struct JobAssignment: Sendable {
    public let name: String
    public let agent: any AgentRuntime
    public let notesQuery: String
    public let expectedOutput: String
    public init(name: String, agent: some AgentRuntime, notesQuery: String, expectedOutput: String = "")
}

public extension Job {
    func run(
        _ input: String,
        tasks: [JobTask],
        merge: Workflow.MergeStrategy = .structured,
        observer: (any AgentObserver)? = nil
    ) async throws -> JobProduct
    func delegate(
        _ input: String,
        manager: some AgentRuntime,
        assignments: [JobAssignment],
        merge: Workflow.MergeStrategy = .structured,
        observer: (any AgentObserver)? = nil,
        tokenLimit: Int = 4000,
        prepare: @Sendable (JobSession) async throws -> Void = { _ in }
    ) async throws -> JobProduct
}
```

`Job.delegate` is the manager-delegation recipe: the manager drafts one
brief per assignment from the shared notes, then a single fan-out runs every
helper. The one-fan-out gate still holds per run; for multi-round work,
reuse the same `Job` or store so rounds share the notes box, and decide each
round's N after seeing the previous round's product. See
[Job as Product](/guide/job-as-product).

## 8) InputGuard and OutputGuard

Concrete guardrails with static factories. Used as init parameters on `Agent`.

<!-- not compiled: signatures only -->
```swift
public struct InputGuard: InputGuardrail, Sendable {
    public static func maxLength(_ maxLength: Int, name: String = "MaxLengthGuardrail") -> InputGuard
    public static func notEmpty(name: String = "NotEmptyGuardrail") -> InputGuard
    public static func custom(_ name: String, _ validate: @escaping @Sendable (String) async throws -> GuardrailResult) -> InputGuard
}

public struct OutputGuard: OutputGuardrail, Sendable {
    public static func maxLength(_ maxLength: Int, name: String = "MaxOutputLengthGuardrail") -> OutputGuard
    public static func custom(_ name: String, _ validate: @escaping @Sendable (String) async throws -> GuardrailResult) -> OutputGuard
}
```

`GuardrailResult` is a closed enum: `.passed(...)` or `.tripwire(message:)` (a tripwire always has a message). Compatibility accessors `tripwireTriggered`, `message`, `outputInfo`, and `metadata` remain for observers. `GuardrailRunner` switches on the enum cases and `GuardrailError` tripwire cases carry a required `message: String`.

### Guardrail protocols (for advanced use)

```swift
public protocol InputGuardrail: Sendable {
    func validate(_ input: String, context: AgentContext?) async throws -> GuardrailResult
}

public protocol OutputGuardrail: Sendable {
    func validate(_ output: String, agent: any AgentRuntime, context: AgentContext?) async throws -> GuardrailResult
}
```

`AgentContext` orchestration slots (`originalInput`, `previousOutput`,
`currentAgentName`, `executionPath`, `startTime`) are typed `ContextKey`
statics. Use `set(.originalInput, "…")` / `get(.originalInput)`. Typed
`ContextKey` writes live in the slot store introduced with the unified
context; `snapshot` still projects those names. Store custom values with
``ContextKey`` (`ContextKey<Value>`) and the `setTyped(_:value:)` /
`getTyped(_:)` accessors. `AgentContextKey` and `AgentContextProviding` were
removed in 0.7.0.

## 9) Memory factories

Dot-syntax memory factories are contextual. Use them where Swift can infer a
specific memory type, such as the `memory:` init parameter, or assign to the
concrete memory actor type. Do not call these as static members on the
`Memory` protocol.

### Package default (`Agent.makeDefaultMemory()`)

When an agent is created without an explicit `memory:` argument, Swarm uses
`Agent.makeDefaultMemory()`:

<!-- not compiled: signatures only -->
```swift
// Trait-aware package default (prefer over constructing integration types yourself)
public static func makeDefaultMemory(waxStoreURL: URL? = nil) throws -> any Memory
// Integrations on  → ContextCoreMemory, or DefaultAgentMemory at waxStoreURL
// Integrations off → SlidingWindowMemory
// Query DefaultAgentMemory.isSemanticMemoryAvailable when using that memory.
// No default embedding model is published yet. Pass your own source URL and SHA-256 to
// SemanticEmbeddingAvailability.ensureModelAvailable(configuration:); without them it throws.
// downloadsEmbeddingModelAutomatically (default false) logs and continues on failure.
```

The default memory lives in the process and nothing is written to disk. With a
session it only supplies turns that are too old for the prompt window
(`AgentConfiguration.sessionHistoryLimit`).

A memory you pass to an agent is yours: Swarm copies a session's older turns into
it only when it starts out empty, and then only for that one session. Recalled
text reaches the model as a separate message, not as instructions.

To recall past conversations after a restart, opt in to a store and give each
person their own:

<!-- not compiled: needs the Integrations trait -->
```swift
let memory = try DefaultAgentMemory(configuration: .init(waxStoreURL: storeURL))
let agent = try Agent("You are a health coach.", memory: memory)
```

Pass an explicit factory when you want a fixed backend regardless of traits:

```swift
let agent = try Agent(
    "Remember recent context.",
    memory: .conversation(maxMessages: 100)
)

let sliding: SlidingWindowMemory = .slidingWindow(maxTokens: 4000)
let summary: SummaryMemory = .summary(configuration: .default, summarizer: TruncatingSummarizer.shared)
let hybrid: HybridMemory = .hybrid(configuration: .default, summarizer: TruncatingSummarizer.shared)
let persistent: PersistentMemory = .persistent(
    backend: InMemoryBackend(),
    conversationId: UUID().uuidString,
    maxMessages: 0
)
let vector: VectorMemory = .vector(
    embeddingProvider: myEmbeddingProvider,
    similarityThreshold: 0.7,
    maxResults: 10
)
```

### Optional memory capabilities (`Memory` protocol)

Custom `Memory` conformers opt into optional runtime behaviors by implementing
defaulted `Memory` requirements. Marker protocols are neither required for
runtime dispatch nor consulted. Implementing the member is the opt-in:

```swift
public protocol Memory: Actor, Sendable {
    // ...required members...

    // Session lifecycle (defaults: no-op)
    func beginMemorySession() async
    func endMemorySession() async

    // Item-aware retrieval (default: falls back to context(for:tokenLimit:))
    func context(for query: MemoryQuery) async -> String

    // Session-history replay (default: appends each message via add(_:))
    func importSessionHistory(_ messages: [MemoryMessage]) async

    // Seed gate (default: isEmpty — only fresh memories accept seeding)
    func shouldImportSessionHistory() async -> Bool

    // Composite session layer (default: nil)
    nonisolated var trackedSessionMemory: (any Memory)? { get }

    // Automatic seeding policy (default: true)
    nonisolated var allowsAutomaticSessionSeeding: Bool { get }

    // Store every finished turn here (default: false)
    nonisolated var recordsConversationTurns: Bool { get }

    // Prompt labels for retrieved context (default: nil)
    nonisolated var memoryPromptMetadata: MemoryPromptMetadata? { get }
}
```

`MemoryPromptMetadata(title:guidance:priority:)` labels memory context; `nil`
renders under the generic "Relevant Context from Memory" heading with no guidance
text. The title and the recalled text go into their own user message. Only the
guidance, which your app wrote, is added to the system message.

Memory lifecycle, retrieval, seeding, and prompt metadata are direct
requirements on `Memory` with defaults; implement them on the memory type
itself: `beginMemorySession()` / `endMemorySession()`,
`importSessionHistory(_:)`, `context(for: MemoryQuery)`,
`allowsAutomaticSessionSeeding`, and `memoryPromptMetadata`. The 0.6 marker
protocols that mirrored these requirements were removed in 0.7.0.

## 10) HandoffTool

Agents passed via the `handoffs` init parameter (for example `[billing.asHandoff()]`) are automatically wrapped as tool calls. The LLM can invoke them to delegate control.

Default names come from the target's `AgentConfiguration.name`: "Billing Support" becomes `handoff_to_billing_support`. A target without a name uses its type, so an unnamed `Agent` is `handoff_to_agent`. `Agent` initialization, `withHandoffs`, and `withTools` reject duplicate effective names (`AgentError.duplicateHandoffToolName`) and names that collide with a registered tool (`AgentError.handoffToolNameCollidesWithTool`), including disabled tools. After that check, the in-loop handoff map keeps the first entry if a name were ever repeated.

`AnyHandoffConfiguration` and `HandoffConfiguration` store a ``HandoffHistory`` value (`none`, `nested`, or `summarized(maxTokens:)`) so history strategy survives type erasure. ``nestHandoffHistory`` is a read-only boolean projection of `history`.

```swift
// Via V3 canonical init
let agent = try Agent("Route requests to the right specialist.") {
    // tools
}

// Or choose the tool names yourself
let triage = try Agent(
    "Route requests.",
    handoffs: [
        billingAgent.asHandoff { $0.name("handoff_to_billing") },
        supportAgent.asHandoff { $0.name("handoff_to_support") },
        salesAgent.asHandoff { $0.name("handoff_to_sales") },
    ]
)

// Carry over the newest 600 tokens of the conversation
let specialist = supportAgent.asHandoff {
    $0.policy(.strict) // .summarized(maxTokens: 600) by default for strict
}
```

Use ``HandoffOptions/history(_:)`` or ``HandoffConfiguration``'s `history:` parameter to choose the history strategy. `nested` passes the conversation without the source agent's instructions. `summarized(maxTokens:)` passes only the newest part that fits the budget: it drops older turns and shortens long tool results. No model writes a summary.

Coordinator and in-loop dispatch always call ``AgentRuntime/handleHandoff(_:context:session:observer:)``. The default implementation filters reserved request-context prefixes (`auth`, `user_id`, `authorization`, `session`, `internal.`), writes `handoff_source` and optional `handoff_reason`, records execution, and runs the target with the supplied session and observer. `HandoffHistory.nested` and `.summarized` pass a nested session; `.none` passes `nil`. Override `handleHandoff` on any `AgentRuntime`.

## 11) Inference providers

```swift
public protocol InferenceProvider: Sendable {
    var capabilities: InferenceProviderCapabilities { get }
    var promptTokenCounter: (any PromptTokenCounter)? { get }

    func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String

    func stream(
        messages: [InferenceMessage],
        options: InferenceOptions
    ) -> AsyncThrowingStream<String, Error>

    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse

    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) async throws -> InferenceResponse

    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error>

    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error>

    func generateStructured(
        messages: [InferenceMessage],
        request: StructuredOutputRequest,
        options: InferenceOptions
    ) async throws -> StructuredOutputResult

    // Prompt-string methods remain for one minor so existing backends compile.
    // Agent and tests call the messages methods only.
    // Prompt-string methods default to wrapping `prompt` as a user message.
}
```

### InferenceMessage

<!-- not compiled: signatures only -->
```swift
public struct InferenceMessage: Sendable, Equatable {
    public enum Role: String, Sendable, Codable {
        case system
        case user
        case assistant
        case tool
    }

    public enum Body: Sendable, Equatable {
        case system(String)
        case user(String)
        case assistant(String, toolCalls: [ToolCall] = [])
        case tool(name: String, content: String, toolCallID: String?)
    }

    /// Provider-native tool call on an assistant body. Not the host `ToolCall`
    /// (`id: UUID`, `toolName`) used by `AgentEvent.Tool` and `ToolInvocation`.
    public struct ToolCall: Sendable, Equatable {
        public let id: String?
        public let name: String
        public let arguments: [String: SendableValue]
        public let thoughtSignature: String?
    }

    public let body: Body
    public var role: Role { get }
    public var content: String { get }
    public var name: String? { get }
    public var toolCallID: String? { get }
    public var toolCalls: [ToolCall] { get }

    public init(body: Body)

    public static func system(_ content: String) -> InferenceMessage
    public static func user(_ content: String) -> InferenceMessage
    public static func assistant(_ content: String, toolCalls: [ToolCall] = []) -> InferenceMessage
    public static func tool(name: String, content: String, toolCallID: String? = nil) -> InferenceMessage
}
```

Use `InferenceMessage(body:)` or the role factories (`system`, `user`, `assistant`, `tool`). The payload is a closed `Body`: a user or system message cannot store tool calls, and a tool result always has a name. Historical `role`, `content`, `name`, `toolCallID`, and `toolCalls` remain as computed projections of `body`. Assistant `toolCalls` are `InferenceMessage.ToolCall` values, not host `ToolCall` records.

Agent reads ``InferenceProviderCapabilities`` and ``InferenceProvider/promptTokenCounter``
directly from ``InferenceProvider``. Capability bits and the structured-message
methods are the single provider integration seam.

Use ``InferenceProviderCapabilities/resolved(for:)`` for canonical capability
resolution.

### Provider factories (dot-syntax)

Built-in inference is Apple Foundation Models (on-device) and
``OpenAICompatibleProvider`` (remote / local HTTP). Other backends implement
``InferenceProvider`` and are passed explicitly (or via
`await Swarm.configure(provider:)`).

Prompt-string methods remain for one minor so existing backends compile. Agent
and tests call the messages methods only. Prompt-string methods default to
wrapping `prompt` as a user message. Capability bits and the structured-message
methods are the live dispatch surface.

<!-- not compiled: signatures only -->
```swift
.foundationModels()                 // On-device first-class provider
.foundationModels(model: .default)  // Apple SystemLanguageModel (not Swarm AgentProfile)
.foundationModels(profile: profile) // Swarm DynamicAgentProfile re-resolved each turn
.foundationModels(model: pcc)       // OS 27 Apple LanguageModel / PCC
.privateCloudCompute()              // OS 27 PCC convenience (quota-aware IfAvailable variant)
.openAICompatible(.ollama(model: "llama3.2"))
.openAICompatible(.openAI(apiKey: "sk-...", model: "gpt-4o"))
.textOnly(stringBackend)            // TextOnlyBackend → flatten adapter
// Custom: pass any InferenceProvider value
```

| Factory family | Return type | Notes |
|----------------|-------------|-------|
| `.foundationModels()` | `FoundationModelsInferenceProvider` | Built-in on-device path; Agent-owned tool loop (capture). Optional `model:` is Apple `SystemLanguageModel`. |
| `.foundationModelsOwningToolLoop()` | `FoundationModelsInferenceProvider` | Same type; advertises a provider-owned tool loop |
| `.foundationModels(profile:)` | `FoundationModelsInferenceProvider` | Capture adapter driven by Swarm ``DynamicAgentProfile`` (not Apple's OS 27 `LanguageModelSession.DynamicProfile`) |
| `.foundationModels(model:)` | `FoundationModelsInferenceProvider` | OS 27+ Apple `LanguageModel`, including `PrivateCloudComputeLanguageModel`. `ifAvailable(model:)` does not fall back to on-device. |
| `.privateCloudCompute()` | `FoundationModelsInferenceProvider` | OS 27+ PCC convenience. `.privateCloudComputeIfAvailable()` returns nil when PCC is unavailable or its daily quota is exhausted; neither falls back to on-device. PCC-backed providers do not advertise `.privateInference`. |
| `.openAICompatible(_:)` | `OpenAICompatibleProvider` | OpenAI / Azure / OpenRouter / Ollama / LM Studio over Chat Completions; Linux-first |
| `.textOnly(_:)` | `TextOnlyConversationInferenceProviderAdapter` | Wraps a ``TextOnlyBackend``; only flatten site |
| Custom `InferenceProvider` | your type | Implement the protocol for other backends |

`FoundationModelsInferenceProvider.unavailability` says why the on-device model can't be used, or is `nil` when it can.

Opt in to a provider-owned tool loop with
``InferenceProvider/foundationModelsOwningToolLoop()``. Agent reads
``InferenceProviderCapabilities/providerOwnedToolLoop`` and always calls
``InferenceProvider/generateWithToolCalls(messages:tools:options:toolExecutor:)``
(or the streaming counterpart). It never type-casts the adapter. Choose the
loop by constructing ``InferenceProvider/foundationModelsOwningToolLoop()``.
Capture remains the default. Structured outputs use guided generation when
the JSON Schema maps; otherwise prompt+parse.
OS 27 owned-loop can set ``FoundationModelsProviderConfiguration/reasoningLevel``
(Swarm ``FoundationModelsReasoningLevel``, not Apple `ContextOptions`).
``ToolChoice/specific(toolName:)`` has no Apple `ToolCallingMode` case and
stays a prompt sentence.
Owned-loop applies Swarm ``ProfileHistoryPolicy`` before seeding a text-only
Apple `Transcript`. It does not rename Swarm ``DynamicAgentProfile`` to Apple's
`LanguageModelSession.DynamicProfile`. It does build the Apple session from
a native `LanguageModelSession(profile:history:)` on OS 27, so the resolved
instructions, tools, and knobs flow through one Apple session.
Capture rehydrates a `Transcript` from user/assistant/tool messages when it
can; flattening is the fallback for assistant tool-call metadata or extra
system text.
On OS 27, ``InferenceMessage`` image ``InferenceMessage/Attachment`` sidecars
ride `Transcript` attachment segments (history) and multimodal `Prompt`
attachments (pending turn). The provider advertises
``InferenceProviderCapabilities/multimodalImages`` only on OS 27.
See the [Foundation Models guide](/guide/foundation-models).

You can register a user-authored `FoundationModels.Tool` in `@ToolBuilder`
(wrapped as ``FoundationModelsNativeTool``).

### Failover composition

``FailoverProvider`` wraps an ordered `primary` + `fallbacks` chain behind
the ``InferenceProvider`` protocol. Capabilities come from `primary`;
prompt, streaming, and prompt-structured calls inherit failover through
the protocol defaults.

```swift
let provider = FailoverProvider(
    primary: .openAICompatible(.openAI(apiKey: key, model: "gpt-4o")),
    fallbacks: [.openAICompatible(.ollama(model: "llama3.2"))],
    onFailover: { index, error in print("provider \(index) failed: \(error)") }
)
let agent = try Agent("Be concise.", inferenceProvider: provider)
```

## 11b) Secret storage

``SecretReference`` points at an API key held in a ``SecretStore`` so
persisted configuration never embeds the raw key. ``KeychainSecretStore``
(Apple platforms), ``EnvironmentSecretStore`` (Linux, CI), and
``InMemorySecretStore`` (tests) implement the protocol. The inline key wins
when non-empty; otherwise the reference resolves at request time:

```swift
let reference = SecretReference(service: "com.example.app", account: "openai-api-key")
let configuration = OpenAICompatibleProviderConfiguration(
    baseURL: URL(string: "https://api.openai.com/v1")!,
    apiKeyReference: reference,
    model: "gpt-4o"
)
let provider: OpenAICompatibleProvider = .openAICompatible(
    configuration,
    secretStore: EnvironmentSecretStore() // KeychainSecretStore() on Apple platforms
)
```

The same `apiKeyReference` + store shape wires into
``WebSearchTool/Configuration`` (via
`WebSearchTool(configuration:secretStore:)`) and ``HTTPMCPServer`` (via
`init(url:name:apiKeyReference:secretStore:)`). Configuration debug
descriptions render keys as `[redacted]`; ``SecretRedaction`` scrubs custom
payloads. File-system checkpoints, ContextCore checkpoints, Wax memory
stores, and the web memory plane are written owner-only (`0600` files;
store-created directories are `0700`, pre-existing directories keep their
permissions); migrate a pre-existing checkpoint directory with
``WorkflowCheckpointing/hardenFilePermissions(in:)``. See the
[Secret Storage guide](/guide/secret-storage).

## 12) Events and results

<!-- not compiled: signatures only -->
```swift
public enum AgentEvent: Sendable {
    case lifecycle(Lifecycle)
    case tool(Tool)
    case output(Output)
    case handoff(Handoff)
    case observation(Observation)

    public enum Lifecycle: Sendable {
        case started(input: String)
        case completed(result: AgentResult)
        case failed(error: AgentError)
        case cancelled
        case guardrailFailed(error: GuardrailError)
        case iterationStarted(number: Int)
        case iterationCompleted(number: Int)
    }

    public enum Tool: Sendable {
        case started(call: ToolCall)
        case partial(update: PartialToolCallUpdate)
        case completed(call: ToolCall, result: ToolResult)
        case failed(call: ToolCall, error: AgentError)

        public static func completed(_ invocation: ToolInvocation) -> Self
    }

    public enum Output: Sendable {
        case token(String)
        case chunk(String)
        case thinking(thought: String)
        case thinkingPartial(String)
    }

    public enum Handoff: Sendable {
        case requested(from: String, to: String, reason: String?)
        case completed(from: String, to: String)
        case started(from: String, to: String, input: String)
        case completedWithResult(from: String, to: String, result: AgentResult)
        case skipped(from: String, to: String, reason: String)
    }

    public enum Observation: Sendable {
        case decision(String, options: [String]?)
        case planUpdated(String, stepCount: Int)
        case guardrailStarted(name: String, type: GuardrailType)
        case guardrailPassed(name: String, type: GuardrailType)
        case guardrailTriggered(name: String, type: GuardrailType, message: String?)
        case memoryAccessed(operation: MemoryOperation, count: Int)
        case llmStarted(model: String?, promptTokens: Int?)
        case llmCompleted(model: String?, promptTokens: Int?, completionTokens: Int?, duration: TimeInterval)
        case inferenceRetry(attempt: Int, message: String)
    }
}

public struct ToolInvocation: Sendable, Equatable {
    public let call: ToolCall
    public let result: ToolResult
}

public protocol AgentObserver: Sendable {
    func onToolEnd(context: AgentContext?, agent: any AgentRuntime, result: ToolResult) async
    func onToolEnd(context: AgentContext?, agent: any AgentRuntime, invocation: ToolInvocation) async
    // ... other requirements ...
}

public struct AgentResult: Sendable {
    public let output: String
    public let invocations: [ToolInvocation]
    public var toolCalls: [ToolCall] { get }
    public var toolResults: [ToolResult] { get }
    public let iterationCount: Int
    public let duration: Duration
    /// Provider-reported token usage, or `nil` when the backend does not expose counts
    /// (including Apple Foundation Models on the current SDK).
    public let tokenUsage: TokenUsage?
    public let metadata: [String: SendableValue]
}

public struct AgentResponse: Sendable {
    public let responseId: String
    public let output: String
    public let agentName: String
    public let timestamp: Date
    public let metadata: [String: SendableValue]
    public let toolCalls: [ToolCallRecord]
    public let usage: TokenUsage?
    public let iterationCount: Int
    /// Lossy compatibility projection onto `AgentResult`.
    /// Drops `responseId`, `agentName`, and response `timestamp`.
    /// Reuses each `ToolCallRecord.callId` for stable tool identity.
    /// `duration` is the sum of recorded tool-call durations (`.zero` when no tools ran).
    public var asResult: AgentResult { get }
}

public struct ToolResult: Sendable {
    public enum Outcome: Sendable {
        case success(SendableValue)
        case failure(message: String)
    }

    public let callId: UUID
    public let duration: Duration
    public let outcome: Outcome
    public var isSuccess: Bool { get }
    public var output: SendableValue { get }       // `.null` on failure
    public var errorMessage: String? { get }      // `nil` on success
}

public struct ToolCallRecord: Sendable {
    public enum Outcome: Sendable {
        case success(SendableValue)
        case failure(message: String)
    }

    public let callId: UUID
    public let toolName: String
    public let arguments: [String: SendableValue]
    public let duration: Duration
    public let timestamp: Date
    public let outcome: Outcome
    public var result: SendableValue { get }      // `.null` on failure
    public var isSuccess: Bool { get }
    public var errorMessage: String? { get }      // `nil` on success
}
```

Construct values with `ToolResult.success` / `.failure` and `ToolCallRecord.success` / `.failure`. Codable still decodes the historical boolean + optional JSON shape and encodes those same keys from the closed outcome.

`AgentEvent.Tool.completed(_ invocation:)` yields `.completed(call:result:)` from a paired `ToolInvocation`. The enum associated values stay `call` and `result`.

Production writers call `onToolEnd(context:agent:invocation:)` so observers can name the tool without a side store. The protocol-extension default forwards `invocation.result` to the result-only `onToolEnd(context:agent:result:)` so existing conformers keep compiling.

### Tool failure errors

Tool failures surface as `AgentError.toolFailure(toolName:message:cause:)`, which keeps the
original error instance reachable through `cause` (`nil` for failures synthesized from
strings alone, such as trait-gate or configuration errors):

<!-- not compiled: signatures only -->
```swift
public case toolFailure(toolName: String, message: String?, cause: (any Error)?)
```

The 0.6 `AgentError.toolExecutionFailed(toolName:underlyingError:)` case was removed in
0.7.0; match `toolFailure` and read `message` for the flattened string.

Handoff identity failures are thrown from `Agent` initialization, not from the tool loop:

<!-- not compiled: signatures only -->
```swift
public case duplicateHandoffToolName(name: String)
public case handoffToolNameCollidesWithTool(name: String)
```

Both cases are `Equatable`, surface the colliding name in `errorDescription`, and are not retryable.

Typed structured-output decode failures keep the original error through
`underlying`, compared in `==` like `toolFailure` `cause`:

<!-- not compiled: signatures only -->
```swift
public case structuredOutputDecodingFailed(reason: String, underlying: (any Error)?)
```

## 12b) Voice

`VoiceSession` is a turn-based actor around `any AgentRuntime`. VoiceSession
sends text to `Agent.stream`; audio attachments are opt-in and
capability-gated, and they go through the agent with the text. Inject `SpeechToText` and `TextToSpeech`. Barge-in is opt-in
via `bargeInEnabled`.

<!-- not compiled: signatures only -->
```swift
public protocol SpeechToText: Sendable {
    func start() -> AsyncThrowingStream<SpeechTranscript, Error>
    func stop() async
}

public protocol TextToSpeech: Sendable {
    func speak(_ text: String) async throws
    func stop() async
}

public protocol VoiceActivityDetector: Sendable {
    func start() -> AsyncThrowingStream<VoiceActivityEvent, Error>
    func stop() async
}

public actor VoiceSession {
    public init(
        agent: any AgentRuntime,
        speechToText: any SpeechToText,
        textToSpeech: any TextToSpeech,
        session: (any Session)? = nil,
        voiceActivityDetector: (any VoiceActivityDetector)? = nil,
        configuration: VoiceSessionConfiguration = .default
    )
    public var events: AsyncStream<VoiceEvent> { get }
    public func listenAndRespond() async throws -> VoiceTurnResult
    public func respond(
        to transcript: String,
        attachments: [InferenceMessage.Attachment] = []
    ) async throws -> VoiceTurnResult
    public func stop() async
}

public struct VoiceTurnRuntime: AgentRuntime {
    public init(voice: VoiceSession, presenting presented: any AgentRuntime)
}

#if canImport(Speech)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
extension VoiceSession {
    public static func appleOnDevice(
        agent: any AgentRuntime,
        session: (any Session)?,
        locale: Locale,
        configuration: VoiceSessionConfiguration,
        installAssetsIfNeeded: Bool
    ) async throws -> VoiceSession
}
#endif
```

`AppleSpeechToText` (`SpeechAnalyzer` + `SpeechTranscriber`) and
`AppleTextToSpeech` (`AVSpeechSynthesizer`) are Apple-only. They are not
available on Linux.

See the [Voice guide](/guide/voice).

## 13) Public macros

| Macro | Applied To | Effect |
|-------|-----------|--------|
| `@Tool("description")` | `struct` | Synthesizes `Tool` and `Sendable` conformance, typed `Input`/`Output`, argument decoding, and JSON schema from `@Parameter` properties |
| `@Parameter("description")` | `var` inside `@Tool` struct | Marks property as a schema parameter with description |
| `#Prompt(...)` | call site | Type-safe interpolated prompt string |
| `#Tool("name", "description")` | call site | Creates an inline `Tool` from a closure with labeled parameters |
| `@Builder` | `struct` | Generates fluent setters for stored `var` properties |

Inline tool example:

```swift
let greet = #Tool("greet", "Greets a person") { (name: String) in
    "Hello, \(name)!"
}
```

## 14) Companion products

The package exports three public library products:

| Product | Source surface | Public entry points |
|---------|----------------|---------------------|
| `Swarm` | `Sources/Swarm` | Agents, tools, workflows, memory, guardrails, providers, MCP client/bridge, workspace, resilience, observability, macros, voice coordinator |
| `SwarmOpenTelemetry` | `Sources/SwarmOpenTelemetry` | Requires `traits: ["OpenTelemetry"]`. `OpenTelemetryInferenceProvider`, `InferenceProvider.instrumentedWithOpenTelemetry(...)`, `AgentRuntime.instrumentedWithOpenTelemetry(...)`, `OTLPHTTPTraceExporter`, `OpenTelemetryTracing`, `OpenTelemetryTracePropagation`, and `SwarmRuntimeTracer` |
| `SwarmMCP` | `Sources/SwarmMCP` | Requires `traits: ["MCP"]`. `SwarmMCPServerService`, `SwarmMCPToolCatalog`, `SwarmMCPToolExecutor`, `SwarmMCPToolExecutionError`, and `SwarmMCPToolRegistryAdapter`. Swarm's MCP *client* stays in the `Swarm` product and does not need this trait. |

### OpenTelemetry wrappers

Requires the **OpenTelemetry** SwiftPM trait (`traits: ["OpenTelemetry"]`).
Selecting the `SwarmOpenTelemetry` product in Xcode without the trait leaves
the module hollow.

```swift
import Swarm
import SwarmOpenTelemetry

OpenTelemetryTracing.configureOTLPHTTPExport()

let tracedAgent = try Agent(
    "Answer briefly.",
    inferenceProvider: .foundationModels()
).instrumentedWithOpenTelemetry()

let tracedProvider = myCustomProvider.instrumentedWithOpenTelemetry()

var request = URLRequest(url: endpoint)
TraceContextHeaders.applyCurrent(to: &request)
```

`OTLPHTTPTraceExporter` posts OTLP/HTTP JSON to
`http://localhost:4318/v1/traces` by default (no gRPC). Built-in Web tool
requests inject W3C `traceparent` from the current span. See
[OpenTelemetry Tracing](../guide/opentelemetry-tracing.md).

`AgentConfiguration.autoAttachMetricsCollector(true)` attaches a
`MetricsCollector` without passing a tracer; read
`agent.metricsCollector?.snapshot()`. Default is off.

### MCP server adapter

The core `Swarm` product includes MCP client-side primitives. The client
connection protocol is `MCPServerConnection`. Built-in transports are streamable HTTP and stdio:

```swift
let http = try HTTPMCPServer(
    url: URL(string: "https://mcp.example.com/api")!,
    name: "example-server",
    apiKey: "sk-..."
)
let stdio = try StdioMCPServer(
    command: "/opt/homebrew/bin/npx",
    arguments: ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
    name: "filesystem"
)

let client = MCPClient()
try await client.addServer(http)
try await client.addServer(stdio)
let tools = try await client.getAllTools()

let bridge = MCPToolBridge(server: http)
let bridgedTools = try await bridge.bridgeTools()
```

`HTTPMCPServer` speaks streamable HTTP (JSON or SSE responses, session id,
`MCP-Protocol-Version`) and negotiates `2024-11-05` through `2025-11-25`.
`StdioMCPServer` launches a child process and uses newline-delimited JSON-RPC.
The launch is sandboxed: `command` must be an absolute path (`PATH` lookup is
disabled), the child inherits only a minimal environment allowlist (plus an
explicit `environment` overlay and `inheritedEnvironmentKeys`), and
`workingDirectory` must be an absolute file URL (existence as a directory
is enforced when `initialize()` launches the child), and must stay inside
`allowedWorkingDirectoryRoot` when that sandbox root is set.
`callTool` unwraps MCP content blocks; `callToolRaw` returns the envelope.
Swarm does not implement prompts or sampling — those capability flags stay
`false` on connections. Lists are read page by page until the server has no
`nextCursor` left. When two servers offer a tool with the same name,
`MCPClient` puts the server's name in front (`github_search`), and it replaces
characters that model providers reject with `_`. `MCPClient` aggregates multiple connections and
`MCPToolBridge` exposes remote MCP tools as Swarm JSON tools.

`SwarmMCPServerService` requires the **MCP** SwiftPM trait
(`traits: ["MCP"]`) and exposes a `SwarmMCPToolCatalog` and
`SwarmMCPToolExecutor` over the MCP Swift SDK transport. For a Swarm
`ToolRegistry`, use `SwarmMCPToolRegistryAdapter` as both catalog and executor:

```swift
import Swarm
import SwarmMCP

let registry = try ToolRegistry(tools: [WeatherTool()])
let adapter = SwarmMCPToolRegistryAdapter(registry: registry)
let service = SwarmMCPServerService(
    toolCatalog: adapter,
    toolExecutor: adapter
)

try await service.startStdio()
await service.waitUntilCompleted()
```

`SwarmMCPServerService` instances are single-use; create a fresh service to
restart after `stop()`.

## 15) Naming guarantees

- Observer APIs use the `observer` label.
- Handoff callback naming is `onTransfer` / `transform` / `when`.
- Every public type conforms to `Sendable`.
- Agent is a struct (value type). Execution state lives in `run()`.
- `Workflow` is the last-answer chain. `Job` is the shared-notes job with per-helper briefs.
- No legacy types: `AgentBuilder`, `AnyAgent`, `AnyTool`, `ClosureInputGuardrail`, `ClosureOutputGuardrail`, `AgentBlueprint`, `AgentLoop`.

## 16) Removed in 0.7.0

Every API deprecated during 0.5–0.6 was removed in 0.7.0, along with the
hollow `SwarmMembrane` product. See the
[0.7.0 migration guide](../migration/0.7.0.md) for the full before/after table.

## 16b) Public-log redaction

Public trace logs (`ConsoleTracer`, `SwiftLogTracer`) redact trace-event
metadata whose key names credentials: API keys, bearer tokens, authorization
headers, session identifiers, and cookies, plus the existing
content-bearing keys. Unrelated counters such as `total_tokens` stay visible.
`WebSearchTool.Configuration` descriptions likewise report only whether a key
is configured, never the key value.
