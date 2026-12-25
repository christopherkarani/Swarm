// FailoverProviderTests.swift
// SwarmTests
//
// Tests for ordered provider failover.

import Foundation
@testable import Swarm
import Testing

@Suite("FailoverProvider")
struct FailoverProviderTests {
    @Test("Primary success never touches fallbacks")
    func primarySuccessSkipsFallbacks() async throws {
        let primary = MockInferenceProvider(responses: ["primary wins"])
        let fallback = MockInferenceProvider(responses: ["fallback wins"])
        let failovers = TestRecorder<Int>()
        let provider = FailoverProvider(
            primary: primary,
            fallbacks: [fallback],
            onFailover: { index, _ in await failovers.append(index) }
        )

        let text = try await provider.generate(messages: [.user("hi")], options: .default)

        #expect(text == "primary wins")
        #expect(await primary.recordedInferenceCallCount == 1)
        #expect(await fallback.recordedInferenceCallCount == 0)
        #expect(await failovers.count() == 0)
    }

    @Test("Retryable primary failure advances to the fallback")
    func retryableFailureAdvances() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setErrorSequence([AgentError.rateLimitExceeded(retryAfter: nil)])
        let fallback = MockInferenceProvider(responses: ["fallback wins"])
        let failovers = TestRecorder<Int>()
        let provider = FailoverProvider(
            primary: primary,
            fallbacks: [fallback],
            onFailover: { index, _ in await failovers.append(index) }
        )

        let text = try await provider.generate(messages: [.user("hi")], options: .default)

        #expect(text == "fallback wins")
        #expect(await primary.recordedInferenceCallCount == 1)
        #expect(await fallback.recordedInferenceCallCount == 1)
        #expect(await failovers.getAll() == [0])
    }

    @Test("Non-retryable primary failure rethrows without failover")
    func nonRetryableFailureRethrows() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(AgentError.authenticationFailed(reason: "bad key"))
        let fallback = MockInferenceProvider(responses: ["fallback wins"])
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        await #expect(throws: AgentError.authenticationFailed(reason: "bad key")) {
            try await provider.generate(messages: [.user("hi")], options: .default)
        }
        #expect(await primary.recordedInferenceCallCount == 1)
        #expect(await fallback.recordedInferenceCallCount == 0)
    }

    @Test("Exhausted chain rethrows the last error")
    func exhaustedChainRethrowsLastError() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(AgentError.rateLimitExceeded(retryAfter: nil))
        let fallback = MockInferenceProvider(responses: ["unused"])
        await fallback.setError(AgentError.generationFailed(reason: "down"))
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        await #expect(throws: AgentError.generationFailed(reason: "down")) {
            try await provider.generate(messages: [.user("hi")], options: .default)
        }
        #expect(await primary.recordedInferenceCallCount == 1)
        #expect(await fallback.recordedInferenceCallCount == 1)
    }

    @Test("Cancellation never advances, even under a permissive predicate")
    func cancellationNeverAdvances() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(CancellationError())
        let fallback = MockInferenceProvider(responses: ["fallback wins"])
        let provider = FailoverProvider(
            primary: primary,
            fallbacks: [fallback],
            shouldFailover: { _ in true }
        )

        await #expect(throws: CancellationError.self) {
            try await provider.generate(messages: [.user("hi")], options: .default)
        }
        #expect(await fallback.recordedInferenceCallCount == 0)
    }

    @Test("Tool calls fail over to the next provider")
    func toolCallsFailOver() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(AgentError.inferenceProviderUnavailable(reason: "down"))
        let fallback = MockInferenceProvider()
        let expected = InferenceResponse(
            content: "done",
            toolCalls: [],
            finishReason: .completed,
            usage: nil
        )
        await fallback.setToolCallResponses([expected])
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        let response = try await provider.generateWithToolCalls(
            messages: [.user("hi")],
            tools: [],
            options: .default
        )

        #expect(response.content == "done")
        #expect(await fallback.recordedInferenceCallCount == 1)
    }

    @Test("Structured output fails over to the next provider")
    func structuredOutputFailsOver() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(AgentError.inferenceProviderUnavailable(reason: "down"))
        let fallback = MockInferenceProvider(responses: [#"{"ok":true}"#])
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        let result = try await provider.generateStructured(
            messages: [.user("hi")],
            request: StructuredOutputRequest(format: .jsonObject),
            options: .default
        )

        #expect(result.rawJSON.contains("true"))
        #expect(await primary.recordedInferenceCallCount == 1)
        #expect(await fallback.recordedInferenceCallCount == 1)
    }

    @Test("Streams inherit failover through generate")
    func streamsInheritFailover() async throws {
        let primary = MockInferenceProvider(responses: ["unused"])
        await primary.setError(AgentError.inferenceProviderUnavailable(reason: "down"))
        let fallback = MockInferenceProvider(responses: ["streamed fallback"])
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        var chunks: [String] = []
        for try await chunk in provider.stream(messages: [.user("hi")], options: .default) {
            chunks.append(chunk)
        }

        #expect(chunks.joined() == "streamed fallback")
    }

    @Test("A failure after a tool ran rethrows instead of running the tool again", arguments: [false, true])
    func failureAfterToolRunRethrows(streams: Bool) async throws {
        let toolRuns = TestRecorder<String>()
        let failovers = TestRecorder<Int>()
        let provider = FailoverProvider(
            primary: OwnedLoopProvider(failure: .generationFailed(reason: "dropped")),
            fallbacks: [OwnedLoopProvider(failure: nil)],
            shouldFailover: { _ in true },
            onFailover: { index, _ in await failovers.append(index) }
        )
        let executor = ToolCallExecutor { name, _ in
            await toolRuns.append(name)
            return .string("paid")
        }

        await #expect(throws: AgentError.generationFailed(reason: "dropped")) {
            if streams {
                for try await _ in provider.streamWithToolCalls(
                    messages: [.user("pay")], tools: [], options: .default, toolExecutor: executor
                ) {}
            } else {
                _ = try await provider.generateWithToolCalls(
                    messages: [.user("pay")], tools: [], options: .default, toolExecutor: executor
                )
            }
        }

        #expect(await toolRuns.getAll() == ["pay"])
        #expect(await failovers.count() == 0)
    }

    @Test("A provider that runs tools still fails over before the first tool")
    func failureBeforeToolRunAdvances() async throws {
        let toolRuns = TestRecorder<String>()
        let provider = FailoverProvider(
            primary: OwnedLoopProvider(failure: .generationFailed(reason: "dropped"), runsTool: false),
            fallbacks: [OwnedLoopProvider(failure: nil)]
        )

        let response = try await provider.generateWithToolCalls(
            messages: [.user("pay")],
            tools: [],
            options: .default,
            toolExecutor: ToolCallExecutor { name, _ in
                await toolRuns.append(name)
                return .string("paid")
            }
        )

        #expect(response.content == "done")
        #expect(await toolRuns.getAll() == ["pay"])
    }

    @Test("Capabilities come from the primary provider")
    func capabilitiesComeFromPrimary() async throws {
        let primary = MockInferenceProvider(capabilities: [.conversationMessages, .structuredOutputs])
        let fallback = MockInferenceProvider(capabilities: [])
        let provider = FailoverProvider(primary: primary, fallbacks: [fallback])

        #expect(provider.capabilities == [.conversationMessages, .structuredOutputs])
    }

    // MARK: - Privacy

    private static let onDevice = ScriptedCapabilities([.conversationMessages, .nativeToolCalling, .privateInference])
    private static let cloud = ScriptedCapabilities([.conversationMessages, .nativeToolCalling])

    @Test("A chain is private only when every provider is")
    func privateOnlyWhenEveryProviderIs() {
        #expect(FailoverProvider(primary: Self.onDevice, fallbacks: [Self.onDevice]).capabilities.contains(.privateInference))
        let mixed = FailoverProvider(primary: Self.onDevice, fallbacks: [Self.onDevice, Self.cloud])
        #expect(!mixed.capabilities.contains(.privateInference))
        #expect(mixed.capabilities.contains(.nativeToolCalling))
        #expect(!FailoverProvider(primary: Self.cloud, fallbacks: [Self.onDevice]).capabilities.contains(.privateInference))
    }

    @Test("privacyRequired refuses an on-device provider with a cloud fallback")
    func privacyRequiredRefusesCloudFallback() {
        // Asks the resolver directly: an agent run on a Mac with Apple
        // Intelligence would use the on-device model and never reach the chain.
        let query = AgentTurnDependencyQuery(
            configuration: .default.inferencePolicy(InferencePolicy(privacyRequired: true)),
            explicitProvider: FailoverProvider(primary: Self.onDevice, fallbacks: [Self.cloud]),
            foundationModelsProvider: nil
        )
        #expect(throws: AgentError.self) {
            try AgentTurnDependencyResolver.resolve(query)
        }
    }

    @Test("MultiProvider reports privacy for the provider it will use")
    func multiProviderReportsSelectedProvider() async throws {
        let provider = MultiProvider(defaultProvider: Self.onDevice)
        try await provider.register(prefix: "cloud", provider: Self.cloud)
        #expect(provider.capabilities.contains(.privateInference))
        await provider.setModel("cloud/large")
        #expect(!provider.capabilities.contains(.privateInference))
        await provider.setModel("local")
        #expect(provider.capabilities.contains(.privateInference))
    }
}

private struct ScriptedCapabilities: InferenceProvider {
    let capabilities: InferenceProviderCapabilities

    init(_ capabilities: InferenceProviderCapabilities) {
        self.capabilities = capabilities
    }

    func generate(messages _: [InferenceMessage], options _: InferenceOptions) async throws -> String {
        "sent"
    }
}

/// Runs the `pay` tool itself, then fails or finishes the turn.
private struct OwnedLoopProvider: InferenceProvider {
    let capabilities: InferenceProviderCapabilities = [.conversationMessages, .providerOwnedToolLoop]
    let failure: AgentError?
    var runsTool = true

    func generate(messages _: [InferenceMessage], options _: InferenceOptions) async throws -> String {
        throw AgentError.generationFailed(reason: "Unexpected generate() call")
    }

    func generateWithToolCalls(
        messages _: [InferenceMessage],
        tools _: [ToolSchema],
        options _: InferenceOptions,
        toolExecutor: ToolCallExecutor?
    ) async throws -> InferenceResponse {
        if runsTool {
            _ = try await toolExecutor?.executeTool(named: "pay", arguments: [:])
        }
        if let failure {
            throw failure
        }
        return InferenceResponse(content: "done", finishReason: .completed)
    }
}
