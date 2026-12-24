# Using Swarm in an app

For developers and coding agents who add Swarm to an app. To change Swarm itself,
read [AGENTS.md](AGENTS.md) and [CLAUDE.md](CLAUDE.md) instead.

Every Swift block on this page is compiled in CI.

## Install

```swift
.package(url: "https://github.com/christopherkarani/Swarm.git", branch: "main")
```

This page describes 0.7.0, which isn't released yet. In the latest release, 0.6.6, a
`@Tool` with a required `@Parameter` doesn't compile in an app.

Swarm needs iOS 26, macOS 26, tvOS 26 or Linux, and Swift 6.2.

## Build a chat

This is the way to build an agent that talks to a person. Create one agent, and one
`Conversation` per chat.

```swift
import Foundation
import Swarm

actor NoteBook {
    private(set) var notes: [String] = []

    func add(_ note: String) {
        notes.append(note)
    }
}

@Tool("Saves a note for the user")
struct SaveNoteTool {
    let notebook: NoteBook

    @Parameter("The text of the note")
    var text: String

    func execute() async throws -> String {
        await notebook.add(text)
        return "Saved."
    }
}

func makeAssistant(
    provider: any InferenceProvider,
    notebook: NoteBook
) throws -> Agent {
    try Agent(
        "You help the user keep notes. Use save_note to save one.",
        configuration: .default.name("Notes"),
        inferenceProvider: provider
    ) {
        SaveNoteTool(notebook: notebook)
    }
}

let assistant = try makeAssistant(provider: .foundationModels(), notebook: NoteBook())
let conversation = Conversation(with: assistant)

for try await event in conversation.stream("Remember to buy milk.") {
    switch event {
    case .output(.token(let text)):
        print(text, terminator: "")
    case .tool(.started(let call)):
        print("[\(call.toolName)]")
    case .lifecycle(.completed(let result)):
        print("\n\(result.output)")
    default:
        break
    }
}
```

- `inferenceProvider` takes `.foundationModels()` on Apple devices, or
  `.openAICompatible(…)` for a server. `.foundationModels()` doesn't exist on Linux.
- A stored property without `@Parameter` is a dependency. It becomes an argument of
  the tool's initializer, and the model never sees it.
- `@Tool` makes the tool's name from the type's name: `SaveNoteTool` is `save_note`
  and `SearchFAQTool` is `search_faq`. To choose it, write `@Tool("…", name: "search")`.
- `execute()` returns a `String`, a number, a `Bool`, or your own `Codable` struct.
- On Linux, flush streamed text with `fflush(nil)`. Swift 6 rejects `fflush(stdout)`.
- `.lifecycle(.completed)` has the final text. Use it as the message to keep, and
  tokens only to show progress.

## Handle errors

<!-- continues -->
```swift
do {
    let reply = try await conversation.send("What did I save?")
    print(reply.output)
} catch AgentError.cancelled {
    // The user stopped the reply.
} catch AgentError.timeout {
    // The run took longer than `AgentConfiguration.timeout`, 60 seconds by default.
} catch AgentError.rateLimitExceeded(let retryAfter) {
    print("Try again in \(Int(retryAfter ?? 60)) seconds")
} catch AgentError.inferenceProviderUnavailable(let reason) {
    print("No model is available: \(reason)")
} catch let error as GuardrailError {
    print("Blocked: \(error.localizedDescription)")
} catch {
    print(error.localizedDescription)
}
```

A turn that fails before a tool ran isn't kept in the history, so you can send the
same message again.

Agents don't retry by themselves. Turn it on, and give slow models more time:

```swift
let configuration = AgentConfiguration.default
    .timeout(.seconds(180))
    .resilience(ResilienceConfiguration(retryPolicy: .standard))
```

`.standard` tries three times and honors the server's `Retry-After`. After the last
attempt, the run throws the provider's own error.

## Test it without a model

Add the `SwarmTesting` product of the Swarm package to your test target:
`.product(name: "SwarmTesting", package: "Swarm")`. `ScriptedProvider` gives the
replies you list and records what the agent sent.

<!-- not compiled here: Tests/SwarmConsumerTests/UsingSwarmTests.swift has the same test -->
```swift
import SwarmTesting
import Testing

@Test func savesANote() async throws {
    let notebook = NoteBook()
    let model = ScriptedProvider(
        .toolCall("save_note", ["text": "Buy milk"]),
        .text("Saved it.")
    )
    let agent = try makeAssistant(provider: model, notebook: notebook)

    let reply = try await Conversation(with: agent).send("Remember to buy milk.")

    #expect(reply.output == "Saved it.")
    #expect(await notebook.notes == ["Buy milk"])
    #expect(await model.requests.first?.text.contains("buy milk") == true)
}
```

| Reply | The model |
|---|---|
| `.text("…")`, or just a string | answers |
| `.toolCall("name", ["argument": "value"])` | calls one tool |
| `.toolCalls([…])` | calls several tools at once |
| `.failure(AgentError.rateLimitExceeded(retryAfter: 1))` | fails, to test retries and error messages |
| `.response(InferenceResponse(…))` | answers with token usage or a finish reason |

## Choose what to use

| You want | Use |
|---|---|
| A chat that remembers | `Conversation` |
| The chat back after a restart | `Conversation(with: agent, session: FileSession(sessionId: id, directory: folder))` |
| One answer without history | `agent.run(_:)` |
| A tool | A struct with `@Tool`; `FunctionTool` for a closure or a parameter type that `@Tool` rejects |
| To ask the user before a tool runs | `approvalRequirement: .always` on the tool and `withToolApproval(_:)` on the agent |
| An answer as a Swift value | `agent.runStructured(_:_:request:)` |
| An agent that another agent can call | `agent.asTool(name:description:)` among the other agent's tools. Its one argument is `input`. |
| Token counts and tool durations | `agent.run(_:observer:)` or `Conversation(with:observer:)` with an `AgentObserver` |
| Another model | [Custom Providers](docs/guide/custom-providers.md) |
| Facts the agent can look up | `memory:` |
| A fixed order of agents | `Workflow` |
| An agent that passes the user on to another | `handoffs:` |
| To limit what goes in or comes out | `inputGuardrails:` and `outputGuardrails:` |

## Avoid these mistakes

- **Wrong argument order.** `Agent` takes the instructions, then `configuration`,
  `memory`, `inferenceProvider`, `tracer`, `inputGuardrails`, `outputGuardrails`,
  `guardrailRunnerConfiguration`, `handoffs`, then the tools in the closure. If the
  compiler crashes or reports an ambiguous type at the call, check this order first.
- **`Tool` is ambiguous** in a file that also imports `FoundationModels`. Both modules
  have a `Tool`. Write `SwarmTool`. `@Tool` works in such a file.
- **A new `Conversation` for every message.** It starts a new history each time. Keep
  one per chat.
- **`agent.run` in a chat.** It has no history of its own. Use `Conversation`.
- **Memory instead of a session.** A session is the transcript of one chat. Memory is
  for looking things up.
- **One session for two people.** Give each person and each chat its own session id.
- **A guardrail for empty input.** A blank message throws `AgentError.invalidInput`
  before guardrails run.
- **`messages` after a restart.** `conversation.messages` has this object's messages.
  Read older ones with `session.getAllItems()`.
- **A cut-off answer.** Check `result.finishReason`. `.maxTokens` means the model hit
  its output limit.
- **Durable workflows without the `Durable` trait.** They compile, and fail when
  they run.
- **`execute` to continue a durable workflow.** It starts over. Call `resume` first,
  and `execute` when that throws `WorkflowError.checkpointNotFound`.

## On a phone

- Don't rely on a run finishing in the background. iOS suspends the app, and the
  agent's timeout keeps counting. A suspended run usually fails with
  `AgentError.timeout` or a provider error when the app returns. Offer to try again.
- Cancel the task when the user leaves the screen. Cancelling the task that runs
  `send` or reads `stream` stops the model and the tools.
- The on-device model has a small context window. Keep instructions and tool
  descriptions short, and offer few tools per agent. Swarm drops the oldest turns when
  the window is full.
- Read `FoundationModelsInferenceProvider.unavailability` before you show the chat. It
  is `nil` when the on-device model can be used. Otherwise its `message` says why not
  and what to do.
- [`Examples/ChatScreen`](Examples/ChatScreen) is a SwiftUI chat that does all this.

## Read more

- [Getting started](docs/guide/getting-started.md)
- [Foundation Models](docs/guide/foundation-models.md)
- [Remote providers](docs/guide/remote-providers.md) and [custom providers](docs/guide/custom-providers.md)
- [Public API](docs/reference/front-facing-api.md)
- [Moving to 0.7.0](docs/migration/0.7.0.md)
- [Examples](Examples)
