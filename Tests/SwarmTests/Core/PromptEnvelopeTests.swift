import Foundation
@testable import Swarm
import Testing

@Suite("PromptEnvelope")
struct PromptEnvelopeTests {
    @Test("strict4k keeps a non-empty system when the latest user exceeds the input budget")
    func enforceKeepsSystemWhenLatestUserExceedsBudget() async {
        let maxTokens = ContextProfile.strict4k.budget.maxInputTokens
        let system = InferenceMessage.system("You are the system prompt. Keep this.")
        let hugeUser = String(repeating: "u", count: (maxTokens + 200) * 4)
        let messages = [system, .user(hugeUser)]

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.first?.role == .system)
        #expect(result.contains(where: { $0.role == .system && !$0.content.isEmpty }))
        #expect(result.contains(where: { $0.role == .user }))
        #expect(result.last?.role == .user)
        let tokens = await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(result))
        #expect(tokens <= maxTokens)
    }

    @Test("strict4k first-turn overflow does not drop the leading system")
    func enforceFirstTurnOverflowKeepsSystem() async {
        let maxTokens = ContextProfile.strict4k.budget.maxInputTokens
        let system = InferenceMessage.system(String(repeating: "S", count: 80))
        let user = InferenceMessage.user(String(repeating: "U", count: maxTokens * 4))
        let result = await PromptEnvelope.enforce(messages: [system, user], profile: .strict4k)

        #expect(result.count == 2)
        #expect(result[0].role == .system)
        #expect(!result[0].content.isEmpty)
        #expect(result[1].role == .user)
    }

    @Test("strict4k drops oldest history but keeps the leading system and last turn")
    func enforceDropsMiddleKeepsSystemAndLast() async {
        let padding = String(repeating: "x", count: 200)
        var messages: [InferenceMessage] = [.system("Stay concise.")]
        for index in 0 ..< 80 {
            messages.append(.user("old-user-\(index) \(padding)"))
            messages.append(.assistant("old-assistant-\(index) \(padding)"))
        }
        messages.append(.user("needle-latest"))

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.first?.role == .system)
        #expect(result.first?.content == "Stay concise.")
        #expect(result.last?.role == .user)
        #expect(result.last?.content == "needle-latest")
        #expect(!result.contains(where: { $0.content.contains("old-user-0") }))
        let tokens = await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(result))
        #expect(tokens <= ContextProfile.strict4k.budget.maxInputTokens)
    }

    @Test("every profile fits the assembled prompt to its input budget")
    func enforceFitsNonStrictProfiles() async {
        let profile = ContextProfile.platformDefault
        let maxTokens = profile.budget.maxInputTokens
        let system = InferenceMessage.system("You are the system prompt. Keep this.")
        let hugeUser = String(repeating: "u", count: (maxTokens + 200) * 4)
        let messages = [system, .user(hugeUser)]

        let result = await PromptEnvelope.enforce(messages: messages, profile: profile)

        #expect(result.first?.role == .system)
        #expect(result.contains(where: { $0.role == .system && !$0.content.isEmpty }))
        #expect(result.last?.role == .user)
        let tokens = await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(result))
        #expect(tokens <= maxTokens)
    }

    @Test("over-budget tool results are stubbed before the last two")
    func enforceStubsOlderToolResults() async {
        let profile = ContextProfile.lite(maxContextTokens: 400)
        let padding = String(repeating: "p", count: 800)
        let messages: [InferenceMessage] = [
            .system("Stay."),
            .tool(name: "websearch", content: "old-search \(padding)"),
            .tool(name: "fetch_url", content: "old-page \(padding)"),
            .tool(name: "websearch", content: "recent-search \(padding)"),
            .tool(name: "fetch_url", content: "recent-page \(padding)"),
            .user("needle-latest"),
        ]

        let result = await PromptEnvelope.enforce(messages: messages, profile: profile)

        #expect(result.contains(where: { $0.content.contains("old-search") }) == false)
        #expect(result.contains(where: { $0.content.contains("old-page") }) == false)
        #expect(result.last?.content == "needle-latest")
        let tokens = await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(result))
        #expect(tokens <= profile.budget.maxInputTokens)
    }

    @Test("compactForRetry keeps leading system and the last turn")
    func compactForRetryKeepsSystemAndLast() {
        let compacted = PromptEnvelope.compactForRetry([
            .system("Stay."),
            .tool(name: "websearch", content: "huge dump"),
            .user("needle-latest"),
        ])
        #expect(compacted.map(\.role) == [.system, .user])
        #expect(compacted.map(\.content) == ["Stay.", "needle-latest"])
    }

    // MARK: - Tool results in the current turn

    @Test("A huge tool result keeps the question, the call and the start of the result")
    func enforceKeepsQuestionWithHugeToolResult() async throws {
        let page = "PRICE: $42. " + String(repeating: "filler ", count: 20_000)
        let messages: [InferenceMessage] = [
            .system("Answer from the page."),
            .user("What does it cost?"),
            .assistant("", toolCalls: [.init(id: "c1", name: "fetch", arguments: ["url": "https://example.com"])]),
            .tool(name: "fetch", content: page, toolCallID: "c1"),
        ]

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.map(\.role) == [.system, .user, .assistant, .tool])
        #expect(result[1].content == "What does it cost?")
        #expect(result[2].toolCalls.map(\.id) == ["c1"])
        #expect(result[3].toolCallID == "c1")
        #expect(result[3].content.hasPrefix("PRICE: $42."))
        #expect(result[3].content.hasSuffix(ContextWindow.clippedToolResultNote))
        #expect(await tokens(in: result) <= ContextProfile.strict4k.budget.maxInputTokens)
    }

    @Test("Several large results in one turn all keep their call and a share of the room")
    func enforceSharesRoomBetweenToolResults() async throws {
        let calls = (0 ..< 6).map { InferenceMessage.ToolCall(id: "c\($0)", name: "fetch", arguments: [:]) }
        let results = (0 ..< 6).map { index in
            InferenceMessage.tool(
                name: "fetch",
                content: "page-\(index) " + String(repeating: "filler ", count: 5_000),
                toolCallID: "c\(index)"
            )
        }
        let messages = [.system("Compare."), .user("Which is best?"), .assistant("", toolCalls: calls)] + results

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.contains { $0.content == "Which is best?" })
        #expect(result.filter { $0.role == .tool }.map(\.toolCallID) == calls.map(\.id))
        #expect(result.last?.content.hasPrefix("page-5") == true)
        #expect(await tokens(in: result) <= ContextProfile.strict4k.budget.maxInputTokens)
    }

    @Test("A long tool loop drops its oldest calls together with their results")
    func enforceDropsOldestCallsWithTheirResults() async throws {
        var messages: [InferenceMessage] = [.system("Search."), .user("Find the needle.")]
        for index in 0 ..< 400 {
            messages.append(.assistant("", toolCalls: [
                .init(id: "c\(index)", name: "search", arguments: ["query": .string("attempt number \(index)")]),
            ]))
            messages.append(.tool(name: "search", content: "nothing in \(index)", toolCallID: "c\(index)"))
        }

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.prefix(2).map(\.content) == ["Search.", "Find the needle."])
        let called = result.flatMap(\.toolCalls).map(\.id)
        #expect(called == result.filter { $0.role == .tool }.map(\.toolCallID))
        #expect(called.last == "c399")
        #expect(called.count < 400)
        #expect(await tokens(in: result) <= ContextProfile.strict4k.budget.maxInputTokens)
    }

    @Test("Older turns are dropped whole, so no result loses its call")
    func enforceDropsWholeOlderTurns() async throws {
        var messages: [InferenceMessage] = [.system("Stay.")]
        for index in 0 ..< 60 {
            messages += [
                .user("question \(index)"),
                .assistant("", toolCalls: [.init(id: "c\(index)", name: "search", arguments: [:])]),
                .tool(name: "search", content: "result \(index) " + String(repeating: "x", count: 300), toolCallID: "c\(index)"),
                .assistant("answer \(index) " + String(repeating: "y", count: 300)),
            ]
        }
        messages.append(.user("latest"))

        let result = await PromptEnvelope.enforce(messages: messages, profile: .strict4k)

        #expect(result.last?.content == "latest")
        #expect(result.dropFirst().first?.role == .user)
        #expect(result.flatMap(\.toolCalls).map(\.id) == result.filter { $0.role == .tool }.map(\.toolCallID))
        #expect(result.contains { $0.content.hasPrefix("answer 59 ") })
        #expect(!result.contains { $0.content.hasPrefix("answer 0 ") })
    }

    @Test("compactForRetry keeps the current question with its tool calls")
    func compactForRetryKeepsCurrentTurn() {
        let current: [InferenceMessage] = [
            .user("now"),
            .assistant("", toolCalls: [.init(id: "c1", name: "fetch", arguments: [:])]),
            .tool(name: "fetch", content: "page", toolCallID: "c1"),
        ]
        let compacted = PromptEnvelope.compactForRetry(
            [.system("Stay."), .user("before"), .assistant("earlier answer")] + current
        )
        #expect(compacted == [.system("Stay.")] + current)
    }

    private func tokens(in messages: [InferenceMessage]) async -> Int {
        await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(messages))
    }
}
