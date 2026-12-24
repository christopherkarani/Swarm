import Foundation
@testable import Swarm
import Testing

@Suite("Foundation Models context budget")
struct FoundationModelsContextBudgetTests {
    private func inputTokens(_ size: Int, max: Int? = nil, schemas: Int = 0) -> Int {
        FoundationModelsContextBudget.profile(
            contextSize: size,
            maxResponseTokens: max,
            schemaTokens: schemas
        ).budget.maxInputTokens
    }

    @Test("Room for the answer and the schemas is kept free")
    func reservesAnswerAndSchemas() {
        #expect(inputTokens(4096) == 3072)
        #expect(inputTokens(4096, max: 500) == 3596)
        #expect(inputTokens(4096, max: 500, schemas: 600) == 2996)
    }

    @Test("A huge answer limit or schema still leaves room for the question")
    func keepsAFloor() {
        #expect(inputTokens(4096, max: 100_000) == 2048)
        #expect(inputTokens(4096, schemas: 100_000) == 512)
    }

    @Test("An unknown window size falls back to the documented size")
    func unknownSize() {
        #expect(inputTokens(0) == inputTokens(FoundationModelsContextBudget.fallbackContextSize))
    }

    @Test("Tool and output schemas are counted")
    func countsSchemas() async {
        let tool = ToolSchema(
            name: "lookup",
            description: String(repeating: "Finds things. ", count: 20),
            parameters: [ToolParameter(name: "query", description: "Query", type: .string)]
        )
        #expect(await FoundationModelsContextBudget.schemaTokens(tools: []) == 0)
        let one = await FoundationModelsContextBudget.schemaTokens(tools: [tool])
        #expect(one > 60)
        #expect(await FoundationModelsContextBudget.schemaTokens(tools: [tool, tool]) == one * 2)
        let output = StructuredOutputRequest(format: .jsonSchema(name: "A", schemaJSON: #"{"type":"object"}"#))
        #expect(await FoundationModelsContextBudget.schemaTokens(tools: [], structuredOutput: output) > 0)
    }

    @Test("An overflow is retried once with at most half of the prompt")
    func retriesWithHalf() async throws {
        var sizes: [Int] = []
        let result = try await FoundationModelsContextBudget.withOverflowRetry(
            messages: [.system("Rules."), .user(String(repeating: "word ", count: 800))],
            profile: FoundationModelsContextBudget.profile(contextSize: 4096)
        ) { fitted in
            sizes.append(await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(fitted)))
            #expect(fitted.first?.content == "Rules.")
            if sizes.count == 1 { throw Overflow() }
            return "ok"
        }
        #expect(result == "ok")
        try #require(sizes.count == 2)
        #expect(sizes[1] <= sizes[0] / 2)
    }

    @Test("Other errors and turns that can't be repeated are not retried")
    func doesNotRetry() async {
        var attempts = 0
        await #expect(throws: Overflow.self) {
            try await FoundationModelsContextBudget.withOverflowRetry(
                messages: [.user("hi")],
                profile: FoundationModelsContextBudget.profile(contextSize: 4096),
                canRetry: { false },
                attempt: { _ in
                    attempts += 1
                    throw Overflow()
                }
            )
        }
        await #expect(throws: CancellationError.self) {
            try await FoundationModelsContextBudget.withOverflowRetry(
                messages: [.user("hi")],
                profile: FoundationModelsContextBudget.profile(contextSize: 4096)
            ) { _ in
                attempts += 1
                throw CancellationError()
            }
        }
        #expect(attempts == 2)
    }
}

private struct Overflow: LocalizedError {
    var errorDescription: String? { "exceeded context window" }
}
