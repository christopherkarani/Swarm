import Foundation
@testable import Swarm
import Testing

/// Regression tests for Codex review fixes:
/// 1. privacyRequired never routes through non-private defaults; private defaults
///    are used when Foundation Models are unavailable.
@Suite("Codex Review Fixes", .ephemeralDefaultStores)
struct AgentCodexReviewFixesTests {

    // MARK: - Fix #1: private resolver consults Swarm.defaultProvider

    @Test("privacyRequired never invokes a non-private Swarm.defaultProvider")
    func privacyRequiredNeverInvokesNonPrivateDefaultProvider() async throws {
        let nonPrivate = MockInferenceProvider(
            responses: ["leaked"],
            capabilities: [] // no .privateInference
        )

        let configuration = AgentConfiguration.default
            .inferencePolicy(InferencePolicy(privacyRequired: true))

        do {
            let agent = try Agent(
                instructions: "Keep this private.",
                configuration: configuration,
                runEnvironment: AgentRunEnvironment(defaultProvider: { nonPrivate })
            )
            // May succeed via Foundation Models when available; must not use nonPrivate.
            _ = try await agent.run("hello")
        } catch let error as AgentError {
            if case .inferenceProviderUnavailable = error {
                // Expected when Foundation Models are unavailable and no private provider exists.
            } else {
                Issue.record("Unexpected AgentError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(await nonPrivate.generateCallCount == 0)
        #expect(await nonPrivate.toolCallCalls.isEmpty)
        #expect(await nonPrivate.generateMessageCalls.isEmpty)
        #expect(await nonPrivate.toolCallMessageCalls.isEmpty)
    }

    @Test("privacyRequired uses Swarm.defaultProvider when it is privacy-capable and FM is unavailable")
    func privacyRequiredUsesPrivateDefaultProvider() async throws {
        // When Foundation Models are available, the privacy resolver returns
        // the on-device provider before consulting defaultProvider — so this
        // branch only locks the defaultProvider fallback path.
        if DefaultInferenceProviderFactory.makeFoundationModelsProviderIfAvailable() != nil {
            return
        }

        let privateDefault = MockInferenceProvider(
            responses: ["private default response"],
            capabilities: [.privateInference]
        )

        let configuration = AgentConfiguration.default
            .inferencePolicy(InferencePolicy(privacyRequired: true))
        let agent = try Agent(
            instructions: "Keep this private.",
            configuration: configuration,
            runEnvironment: AgentRunEnvironment(defaultProvider: { privateDefault })
        )

        let result = try await agent.run("hello")
        #expect(result.output == "private default response")
        #expect(await privateDefault.generateMessageCalls.count == 1)
    }

    @Test("privacyRequired throws when default lacks privateInference and FM is unavailable")
    func privacyRequiredSkipsNonPrivateDefaultProviderWhenFMUnavailable() async throws {
        if DefaultInferenceProviderFactory.makeFoundationModelsProviderIfAvailable() != nil {
            return
        }

        let nonPrivate = MockInferenceProvider(
            responses: ["leaked"],
            capabilities: [] // no .privateInference
        )

        let configuration = AgentConfiguration.default
            .inferencePolicy(InferencePolicy(privacyRequired: true))

        do {
            let agent = try Agent(
                instructions: "Keep this private.",
                configuration: configuration,
                runEnvironment: AgentRunEnvironment(defaultProvider: { nonPrivate })
            )
            _ = try await agent.run("hello")
            Issue.record("Expected inferenceProviderUnavailable when default provider is not privacy-capable")
        } catch let error as AgentError {
            if case .inferenceProviderUnavailable = error {
                // expected
            } else {
                Issue.record("Unexpected AgentError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        // The non-private default provider must never have been called.
        #expect(await nonPrivate.generateCallCount == 0)
        #expect(await nonPrivate.toolCallCalls.isEmpty)
    }
}
