import Foundation

/// Context envelope for Apple Foundation Models prompts.
///
/// Apple counts instructions, tool schemas, the conversation and the answer
/// against one window. The input budget is what the window leaves for messages
/// (the leading system message included) after the answer and the schemas.
enum FoundationModelsContextBudget: Sendable {
    /// Documented back-deployed size on OS 26.0…26.3.
    static let fallbackContextSize = 4096

    /// Documented `PrivateCloudComputeLanguageModel` context size (OS 27).
    static let privateCloudComputeContextSize = 32768

    /// - Parameters:
    ///   - contextSize: The model's window. `SystemLanguageModel` can report 0
    ///     until it loaded; ``fallbackContextSize`` stands in then.
    ///   - maxResponseTokens: The answer limit the caller set. Without one, a
    ///     quarter of the window is kept free. At most half is ever reserved.
    ///   - schemaTokens: Size of the tool and output schemas sent along.
    static func profile(
        contextSize: Int,
        maxResponseTokens: Int? = nil,
        schemaTokens: Int = 0
    ) -> ContextProfile {
        let size = contextSize > 0 ? contextSize : fallbackContextSize
        let reserve = min(max(maxResponseTokens ?? size / 4, 0), size / 2)
        // Keep room for the question even when the schemas are huge. Apple then
        // reports the overflow, which is clearer than sending an empty prompt.
        return .balanced(maxContextTokens: max(size - reserve - schemaTokens, size / 8, 1))
    }

    /// Estimated tokens of the schemas Apple adds to the prompt.
    static func schemaTokens(
        tools: [ToolSchema],
        structuredOutput: StructuredOutputRequest? = nil
    ) async -> Int {
        var texts = tools.map { tool in
            let parameters = OpenAICompatibleCodec.parametersSchema(for: tool)
            let json = (try? JSONEncoder().encode(parameters)).map { String(decoding: $0, as: UTF8.self) }
            return [tool.name, tool.description, json ?? ""].joined(separator: "\n")
        }
        if case let .jsonSchema(_, schemaJSON) = structuredOutput?.format {
            texts.append(schemaJSON)
        }
        var total = 0
        for text in texts {
            total += await PromptTokenBudgeting.countTokens(in: text)
        }
        return total
    }

    /// Fits the messages and runs `attempt`. If the model still reports a context
    /// overflow, runs it once more with about half of the prompt.
    ///
    /// - Parameter canRetry: Return false once a second attempt would repeat
    ///   something the caller can see, such as streamed text or a tool call.
    static func withOverflowRetry<Output>(
        messages: [InferenceMessage],
        profile: ContextProfile,
        canRetry: () -> Bool = { true },
        attempt: ([InferenceMessage]) async throws -> Output
    ) async throws -> Output {
        let fitted = await PromptEnvelope.enforce(messages: messages, profile: profile)
        do {
            return try await attempt(fitted)
        } catch {
            guard FoundationModelsContextOverflow.matches(error), canRetry() else {
                throw error
            }
            // The estimate can be far too low, so halve what was really sent
            // and not only the limit it was measured against.
            let sent = await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(fitted))
            let half = max(min(sent, profile.budget.maxInputTokens) / 2, 1)
            return try await attempt(await PromptEnvelope.enforce(
                messages: PromptEnvelope.compactForRetry(fitted),
                profile: .balanced(maxContextTokens: half)
            ))
        }
    }
}
