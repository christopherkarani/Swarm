import Foundation
import Testing
@testable import Swarm

@Suite("InferenceProvider capability dispatch", .ephemeralDefaultStores)
struct InferenceProviderCapabilityDispatchTests {

    @Test("Agent uses InferenceProvider.promptTokenCounter directly")
    func agentUsesProviderPromptTokenCounterProperty() async throws {
        let providerCounter = RecordingPromptTokenCounter()
        let environmentCounter = RecordingPromptTokenCounter()
        let provider = TokenPropertyProvider(counter: providerCounter)
        let agent = try Agent(
            instructions: "Reply briefly.",
            configuration: AgentConfiguration(contextProfile: .strict4k, defaultTracingEnabled: false),
            inferenceProvider: provider
        ).promptTokenCounter(environmentCounter)

        _ = try await agent.run("Hello")

        #expect(await providerCounter.callCount > 0)
        #expect(await environmentCounter.callCount == 0)
    }

    @Test("Agent keeps the environment heuristic counter when promptTokenCounter is nil")
    func agentKeepsEnvironmentCounterWhenProviderHasNone() async throws {
        let environmentCounter = RecordingPromptTokenCounter()
        let provider = TextStubProvider()
        let agent = try Agent(
            instructions: "Reply briefly.",
            configuration: AgentConfiguration(contextProfile: .strict4k, defaultTracingEnabled: false),
            inferenceProvider: provider
        ).promptTokenCounter(environmentCounter)

        _ = try await agent.run("Hello")

        #expect(await environmentCounter.callCount > 0)
    }

    @Test("Advertising structuredOutputs without an override still uses prompt fallback")
    func structuredBitWithoutOverrideUsesPromptFallback() async throws {
        let provider = StructuredBitWithoutOverrideProvider()
        let agent = try Agent(
            instructions: "Return structured JSON.",
            inferenceProvider: provider
        )
        let request = StructuredOutputRequest(format: .jsonObject)

        let result = try await agent.runStructured("Return a JSON answer.", request: request)

        #expect(result.structuredOutput.source == .promptFallback)
    }

    @Test("Lying streamingToolCalls bit still generate-then-emits without partials")
    func streamingBitWithoutOverrideGenerateThenEmits() async throws {
        let provider = StreamingBitWithoutOverrideProvider(generateResponses: Self.echoThenDoneResponses)
        let agent = try Agent(
            tools: [CapabilityDispatchEchoTool()],
            configuration: .default.maxIterations(3),
            inferenceProvider: provider
        )

        var sawPartial = false
        var completedOutput: String?
        for try await event in agent.stream("Hi") {
            if case .tool(.partial) = event {
                sawPartial = true
            }
            if case let .lifecycle(.completed(result: result)) = event {
                completedOutput = result.output
            }
        }

        #expect(sawPartial == false)
        #expect(completedOutput == "All done")
        #expect(provider.generateCallCount() == 2)
    }

    private static let echoThenDoneResponses: [InferenceResponse] = [
        InferenceResponse(
            content: nil,
            toolCalls: [
                .init(id: "call_1", name: "echo", arguments: ["text": .string("hi")]),
            ],
            finishReason: .toolCall
        ),
        InferenceResponse(content: "All done", finishReason: .completed),
    ]
}

private struct CapabilityDispatchEchoTool: AnyJSONTool, Sendable {
    let name = "echo"
    let description = "Echoes the input text"
    let parameters: [ToolParameter] = [
        ToolParameter(name: "text", description: "Text to echo", type: .string),
    ]

    func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        .string(try requiredString("text", from: arguments))
    }
}

private actor RecordingPromptTokenCounter: PromptTokenCounter {
    private(set) var callCount = 0

    func countTokens(in text: String) async throws -> Int {
        callCount += 1
        return max(1, text.count)
    }
}

private struct TextStubProvider: InferenceProvider, MessagesFromPromptInference {
    func generate(prompt _: String, options _: InferenceOptions) async throws -> String {
        "ok"
    }

    func stream(prompt _: String, options _: InferenceOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield("ok")
            continuation.finish()
        }
    }
}

private struct TokenPropertyProvider: InferenceProvider, MessagesFromPromptInference {
    let counter: RecordingPromptTokenCounter

    var promptTokenCounter: (any PromptTokenCounter)? { counter }

    func generate(prompt _: String, options _: InferenceOptions) async throws -> String {
        "ok"
    }

    func stream(prompt _: String, options _: InferenceOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield("ok")
            continuation.finish()
        }
    }
}

private struct StructuredBitWithoutOverrideProvider: InferenceProvider, MessagesFromPromptInference {
    var capabilities: InferenceProviderCapabilities { [.structuredOutputs] }

    func generate(prompt _: String, options _: InferenceOptions) async throws -> String {
        #"{"answer":"ok"}"#
    }

    func stream(prompt _: String, options _: InferenceOptions) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(#"{"answer":"ok"}"#)
            continuation.finish()
        }
    }
}

private final class GenerateScriptBox: @unchecked Sendable {
    private let lock = NSLock()
    private var generateResponses: [InferenceResponse]
    private var generateIndex = 0

    init(generateResponses: [InferenceResponse]) {
        self.generateResponses = generateResponses
    }

    func nextGenerateResponse() -> InferenceResponse {
        lock.lock()
        defer { lock.unlock() }
        let response = generateResponses[min(generateIndex, generateResponses.count - 1)]
        generateIndex += 1
        return response
    }

    func generateCallCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generateIndex
    }
}

private struct StreamingBitWithoutOverrideProvider: InferenceProvider, MessagesFromPromptInference {
    nonisolated let capabilities: InferenceProviderCapabilities = [.streamingToolCalls]
    private let script: GenerateScriptBox

    init(generateResponses: [InferenceResponse]) {
        script = GenerateScriptBox(generateResponses: generateResponses)
    }

    func generate(prompt _: String, options _: InferenceOptions) async throws -> String {
        throw AgentError.generationFailed(reason: "Unexpected generate()")
    }

    func stream(prompt _: String, options _: InferenceOptions) -> AsyncThrowingStream<String, Error> {
        StreamHelper.makeTrackedStream { continuation in
            continuation.finish(throwing: AgentError.generationFailed(reason: "Unexpected stream()"))
        }
    }

    func generateWithToolCalls(
        messages _: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions
    ) async throws -> InferenceResponse {
        script.nextGenerateResponse()
    }

    func generateCallCount() -> Int {
        script.generateCallCount()
    }
}
