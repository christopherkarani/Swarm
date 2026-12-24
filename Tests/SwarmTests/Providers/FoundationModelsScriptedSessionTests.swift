import Foundation
@testable import Swarm
import Testing

#if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)
import FoundationModels

/// Runs the provider against a real `LanguageModelSession` with a scripted model.
@Suite("Foundation Models scripted session")
struct FoundationModelsScriptedSessionTests {
    private static let lookup = ToolSchema(
        name: "lookup",
        description: "Look up",
        parameters: [ToolParameter(name: "query", description: "Query", type: .string)]
    )
    private static let weather = ToolSchema(
        name: "weather",
        description: "Weather",
        parameters: [ToolParameter(name: "city", description: "City", type: .string)]
    )

    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    private static var overflow: LanguageModelError {
        .contextSizeExceeded(.init(contextSize: 4096, tokenCount: 9000, debugDescription: "too long"))
    }

    /// Apps built for OS 26 get Apple's older error type, which has no counts.
    private static func isOverflow(_ error: any Error) -> Bool {
        if case .contextWindowExceeded = error as? AgentError { true } else { false }
    }

    // MARK: - Instructions

    @Test("Agent instructions reach Apple as Instructions, after the provider's own and before the profile's")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func instructionsAreJoined() async throws {
        let model = ScriptedAppleModel(.text("Hello"))
        let provider = FoundationModelsInferenceProvider(
            model: model,
            configuration: .init(instructions: "Provider rules."),
            profile: StaticDynamicProfile(AgentProfile(id: "p", instructions: "Profile rules."))
        )
        _ = try await provider.generate(
            messages: [.system("Agent rules."), .user("Memory: likes tea"), .user("Hi")],
            options: .default
        )
        let request = try #require(model.script.requests.first)
        #expect(request.instructionTexts == ["Provider rules.\n\nAgent rules.\n\nProfile rules."])
        #expect(request.promptTexts == ["Memory: likes tea", "Hi"])
    }

    @Test("A flattened tool history does not repeat the instructions in the prompt")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func flattenedPromptOmitsInstructions() async throws {
        let model = ScriptedAppleModel(.text("Done"))
        let provider = FoundationModelsInferenceProvider(model: model)
        _ = try await provider.generateWithToolCalls(
            messages: [
                .system("Agent rules."),
                .user("Find swift"),
                .assistant("", toolCalls: [.init(id: "1", name: "lookup", arguments: ["query": .string("swift")])]),
                .tool(name: "lookup", content: "a language", toolCallID: "1"),
            ],
            tools: [Self.lookup],
            options: .default
        )
        let request = try #require(model.script.requests.first)
        #expect(request.instructionTexts == ["Agent rules."])
        let prompt = try #require(request.promptTexts.first)
        #expect(prompt.contains("a language"))
        #expect(!prompt.contains("Agent rules."))
    }

    @Test("Stream, structured output and the owned loop send the agent's instructions too")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func everyPathSendsInstructions() async throws {
        let messages: [InferenceMessage] = [.system("Agent rules."), .user("Hi")]

        let streamModel = ScriptedAppleModel(.text("Hello"))
        for try await _ in FoundationModelsInferenceProvider(model: streamModel)
            .stream(messages: messages, options: .default) {}
        #expect(streamModel.script.requests.first?.instructionTexts == ["Agent rules."])

        let structuredModel = ScriptedAppleModel(.text(#"{"city":"Paris"}"#))
        let request = StructuredOutputRequest(format: .jsonSchema(
            name: "City",
            schemaJSON: #"{"type":"object","properties":{"city":{"type":"string"}},"required":["city"]}"#
        ))
        let result = try await FoundationModelsInferenceProvider(model: structuredModel)
            .generateStructured(messages: messages, request: request, options: .default)
        #expect(result.value.dictionaryValue?["city"]?.stringValue == "Paris")
        #expect(structuredModel.script.requests.first?.instructionTexts == ["Agent rules."])

        let ownedModel = ScriptedAppleModel(.text("Hello"))
        _ = try await FoundationModelsInferenceProvider(model: ownedModel, ownsToolLoop: true)
            .generateWithToolCalls(
                messages: messages,
                tools: [Self.lookup],
                options: .default,
                toolExecutor: ToolCallExecutor { _, _ in .string("unused") }
            )
        #expect(ownedModel.script.requests.first?.instructionTexts == ["Agent rules."])
    }

    // MARK: - Capture

    @Test("Capture ends the turn at the first group and keeps every parallel call", arguments: [
        ToolChoice.auto, .required,
    ])
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func captureKeepsParallelCalls(choice: ToolChoice) async throws {
        let model = ScriptedAppleModel(
            .toolCalls([
                (name: "lookup", json: #"{"query":"swift"}"#),
                (name: "weather", json: #"{"city":"Tokyo"}"#),
                (name: "lookup", json: #"{"query":"rust"}"#),
            ]),
            .text("Must not be asked for.")
        )
        let response = try await FoundationModelsInferenceProvider(model: model).generateWithToolCalls(
            messages: [.user("Go")],
            tools: [Self.lookup, Self.weather],
            options: InferenceOptions(toolChoice: choice)
        )
        #expect(response.finishReason == .toolCall)
        #expect(response.toolCalls.map(\.name) == ["lookup", "weather", "lookup"])
        #expect(response.toolCalls.map(\.id) == ["call-1", "call-2", "call-3"])
        #expect(response.toolCalls.last?.arguments["query"]?.stringValue == "rust")
        #expect(response.usage?.inputTokens == 10)
        #expect(model.script.requests.count == 1)
    }

    @Test("An empty tool list gives a plain answer, with and without an owned loop", arguments: [true, false])
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func emptyToolList(ownsToolLoop: Bool) async throws {
        let model = ScriptedAppleModel(.text("Hello"))
        let provider = FoundationModelsInferenceProvider(model: model, ownsToolLoop: ownsToolLoop)
        #expect(provider.capabilities.contains(.emptyToolLists))
        let response = try await provider.generateWithToolCalls(
            messages: [.user("Hi")],
            tools: [],
            options: InferenceOptions(toolChoice: .required),
            toolExecutor: nil
        )
        #expect(response.content == "Hello")
        #expect(response.finishReason == .completed)
        #expect(model.script.requests.first?.generationOptions.toolCallingMode != .required)
    }

    // MARK: - Owned loop

    @Test("In the owned loop, required forces only the first tool call")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func ownedLoopRequiredThenAllowed() async throws {
        let model = ScriptedAppleModel(
            .toolCalls([(name: "lookup", json: #"{"query":"swift"}"#)]),
            .text("A language.")
        )
        let response = try await FoundationModelsInferenceProvider(model: model, ownsToolLoop: true)
            .generateWithToolCalls(
                messages: [.user("What is Swift?")],
                tools: [Self.lookup],
                options: InferenceOptions(toolChoice: .required),
                toolExecutor: ToolCallExecutor { _, _ in .string("a language") }
            )
        #expect(response.content == "A language.")
        #expect(model.script.requests.map(\.generationOptions.toolCallingMode) == [.required, .allowed])
    }

    // MARK: - Context overflow

    private static var longHistory: [InferenceMessage] {
        [
            .system("Agent rules."),
            .user("Old question"),
            .assistant("Old answer"),
            .user(String(repeating: "word ", count: 400) + "END"),
        ]
    }

    @Test("An overflow is retried once with a clearly smaller prompt")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func overflowRetriesSmaller() async throws {
        let model = ScriptedAppleModel(.failure(Self.overflow), .text("Short answer"))
        let answer = try await FoundationModelsInferenceProvider(model: model)
            .generate(messages: Self.longHistory, options: .default)
        #expect(answer == "Short answer")
        let lengths = model.script.requests.map { $0.promptTexts.joined().count }
        try #require(lengths.count == 2)
        #expect(lengths[1] < lengths[0] * 6 / 10)
        #expect(model.script.requests[1].instructionTexts == ["Agent rules."])
    }

    @Test("A second overflow is reported, not retried again")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func secondOverflowIsReported() async {
        let model = ScriptedAppleModel(.failure(Self.overflow), .failure(Self.overflow), .text("no"))
        await #expect {
            try await FoundationModelsInferenceProvider(model: model)
                .generate(messages: Self.longHistory, options: .default)
        } throws: { Self.isOverflow($0) }
        #expect(model.script.requests.count == 2)
    }

    @Test("A stream is retried only before it gave any text")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func streamRetriesOnlyBeforeText() async throws {
        let early = ScriptedAppleModel(.failure(Self.overflow), .text("Hello"))
        var text = ""
        for try await chunk in FoundationModelsInferenceProvider(model: early)
            .stream(messages: Self.longHistory, options: .default)
        {
            text += chunk
        }
        #expect(text == "Hello")

        let late = ScriptedAppleModel(.failure(Self.overflow, after: "Partial"), .text("Hello"))
        let stream = FoundationModelsInferenceProvider(model: late)
            .stream(messages: Self.longHistory, options: .default)
        var lateText = ""
        await #expect {
            for try await chunk in stream {
                lateText += chunk
            }
        } throws: { Self.isOverflow($0) }
        #expect(lateText.hasPrefix("Partial"))
        #expect(late.script.requests.count == 1)
    }

    @Test("The owned loop is retried only before a tool ran")
    @available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
    func ownedLoopRetriesOnlyBeforeTools() async throws {
        let calls = ProfileMode(0)
        let executor = ToolCallExecutor { _, _ in
            calls.current += 1
            return .string("a language")
        }
        func run(_ model: ScriptedAppleModel) async throws -> InferenceResponse {
            try await FoundationModelsInferenceProvider(model: model, ownsToolLoop: true).generateWithToolCalls(
                messages: Self.longHistory,
                tools: [Self.lookup],
                options: .default,
                toolExecutor: executor
            )
        }

        let early = ScriptedAppleModel(.failure(Self.overflow), .text("Hello"))
        #expect(try await run(early).content == "Hello")
        #expect(early.script.requests.count == 2)

        let late = ScriptedAppleModel(
            .toolCalls([(name: "lookup", json: #"{"query":"swift"}"#)]),
            .failure(Self.overflow),
            .text("Must not be asked for.")
        )
        await #expect {
            _ = try await run(late)
        } throws: { Self.isOverflow($0) }
        #expect(late.script.requests.count == 2)
        #expect(calls.current == 1)
    }
}
#endif
