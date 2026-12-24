# Custom Providers

Use a custom `InferenceProvider` when your model speaks neither Apple's Foundation
Models nor the OpenAI Chat Completions format. For a server that speaks the OpenAI
format, use [`.openAICompatible(…)`](remote-providers.md) instead.

## What to implement

| Your model can | Implement | Advertise in `capabilities` |
|---|---|---|
| Answer with text | `generate(messages:options:)` | nothing |
| Stream text | `stream(messages:options:)` | nothing |
| Call tools itself | `generateWithToolCalls(messages:tools:options:)` | `.nativeToolCalling` |
| Stream replies that may call tools | `streamWithToolCalls(messages:tools:options:)` | `.streamingToolCalls` |
| Accept a request with an empty tool list | nothing more | `.emptyToolLists` |
| Read images or audio | read `message.attachments` | `.multimodalImages`, `.multimodalAudio` |
| Run without sending the prompt anywhere | nothing more | `.privateInference` |

Only `generate(messages:options:)` is required. Without `generateWithToolCalls`,
Swarm describes the tools in the prompt and parses the reply, which works less
reliably than native tool calls.

Your provider never runs a tool. It returns the calls the model asked for. The agent
runs them and calls the provider again with the results in `messages`.

Leave the methods with a `toolExecutor:` parameter alone. They are for providers that
run the whole tool loop themselves.

## A complete provider

`ModelClient` stands for your own networking code.

```swift
import Foundation
import Swarm

/// What your model's API returns.
struct ModelReply: Sendable {
    struct Call: Sendable {
        var id: String
        var name: String
        var arguments: [String: SendableValue]
    }

    var text: String
    var calls: [Call] = []
    var wasCutOff = false
    var inputTokens = 0
    var outputTokens = 0
}

protocol ModelClient: Sendable {
    func send(_ messages: [InferenceMessage], tools: [ToolSchema]) async throws -> ModelReply
    func streamText(_ messages: [InferenceMessage], tools: [ToolSchema]) -> AsyncThrowingStream<String, Error>
    /// The complete reply, once `streamText` has finished.
    func finishedReply() async throws -> ModelReply
}

struct MyProvider: InferenceProvider {
    let client: any ModelClient

    var capabilities: InferenceProviderCapabilities {
        [.conversationMessages, .nativeToolCalling, .streamingToolCalls, .emptyToolLists]
    }

    func generate(messages: [InferenceMessage], options: InferenceOptions) async throws -> String {
        try await generateWithToolCalls(messages: messages, tools: [], options: options).content ?? ""
    }

    func generateWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) async throws -> InferenceResponse {
        response(for: try await client.send(messages, tools: tools))
    }

    func streamWithToolCalls(
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions
    ) -> AsyncThrowingStream<InferenceStreamUpdate, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await text in client.streamText(messages, tools: tools) {
                        continuation.yield(.outputChunk(text))
                    }
                    let response = response(for: try await client.finishedReply())
                    // The agent stops reading at `toolCallsCompleted`, so usage comes first.
                    if let usage = response.usage {
                        continuation.yield(.usage(usage))
                    }
                    if response.finishReason == .maxTokens {
                        continuation.yield(.finishedTurn(response))
                    } else if !response.toolCalls.isEmpty {
                        continuation.yield(.toolCallsCompleted(response.toolCalls))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            // Stops the request when the user cancels.
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func response(for reply: ModelReply) -> InferenceResponse {
        InferenceResponse(
            content: reply.text,
            toolCalls: reply.calls.map { .init(id: $0.id, name: $0.name, arguments: $0.arguments) },
            finishReason: reply.wasCutOff ? .maxTokens : reply.calls.isEmpty ? .completed : .toolCall,
            usage: TokenUsage(inputTokens: reply.inputTokens, outputTokens: reply.outputTokens)
        )
    }
}
```

## Rules the agent relies on

- **Read every message.** `content` has the text and `role` says who wrote it. A `.tool` message is the result of a call. Its `toolCallID`
  is the `id` you returned for that call. An `.assistant` message has the calls in
  `toolCalls`.
- **Report cut-off replies.** Return `.maxTokens` when the model hit its output limit.
  Swarm then doesn't run a half-written tool call.
- **Don't guess arguments.** When the model's arguments aren't valid JSON, set
  `invalidReason` on the `ParsedToolCall`. The model gets the reason and can try again.
- **Throw `AgentError` where one fits.** Retries, `FailoverProvider` and the app all
  decide by the error:

  | What happened | Throw | Retried |
  |---|---|---|
  | Too many requests | `.rateLimitExceeded(retryAfter:)` | yes, not before `retryAfter` |
  | The server failed | `.generationFailed(reason:)` | yes |
  | The prompt is too long | `.contextWindowExceeded(tokenCount:limit:)` | no |
  | The key is wrong | `.authenticationFailed(reason:)` | no |
  | The model doesn't exist | `.modelNotAvailable(model:)` | no |

  `URLError` values for lost connections and timeouts are retried as they are.
- **Stop when cancelled.** The agent cancels the task that called you when its timeout
  passes or the user stops the run.

## Typed answers

`runStructured` works without extra code: Swarm puts the JSON Schema in the messages.
If your service can enforce a schema, advertise `.structuredOutputs` and implement
`generateStructured(messages:request:options:)`. Then also pass on
`options.structuredOutput` in `generateWithToolCalls` and `streamWithToolCalls`,
because Swarm leaves the schema out of the messages.

## Use it

<!-- continues -->
```swift
func makeAgent(client: any ModelClient) throws -> Agent {
    try Agent("Be helpful.", inferenceProvider: MyProvider(client: client))
}
```

To make it the default for every agent, call
`await Swarm.configure(provider: MyProvider(client: client))` at launch.
