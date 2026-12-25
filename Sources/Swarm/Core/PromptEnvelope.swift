import Foundation

/// Package-internal context-window decisions shared by ``PromptEnvelope`` and
/// ``SlidingWindowMemory``.
///
/// Callers inject a token counter so the same fit/truncate policy can run
/// against a provider counter, ``EstimatedPromptTokenCounter``, or a test fake.
/// Roles stay; this is windowing, not flattening to a single user string.
enum ContextWindow {
    struct Policy: Equatable, Sendable {
        let maxTokens: Int
        let protectLeadingSystem: Bool
        let alwaysKeepLast: Bool

        static func fitting(_ profile: ContextProfile) -> Policy {
            Policy(
                maxTokens: profile.budget.maxInputTokens,
                protectLeadingSystem: true,
                alwaysKeepLast: true
            )
        }

        static func strict4k(_ profile: ContextProfile) -> Policy {
            fitting(profile)
        }
    }

    /// Drops whole older turns until the conversation fits `policy.maxTokens`.
    ///
    /// Token counts are measured on ``InferenceMessage/flattenPrompt(_:)``. The injected
    /// counter receives that labeled string, not raw message bodies.
    ///
    /// When `alwaysKeepLast` is true, the current turn is kept: the latest user
    /// message with every tool call and result after it. The question has to stay
    /// with the results that answer it, and a result without its call is invalid
    /// for most providers. A leading `.system` message is kept when
    /// `protectLeadingSystem` is true. If both still overflow, tool results are
    /// clipped first, then the oldest tool calls of the turn go, then the user
    /// message and at last the system text are clipped.
    ///
    /// When `alwaysKeepLast` is false, eviction is drop-oldest only (no truncation).
    /// At least one message is always retained.
    static func fit(
        messages: [InferenceMessage],
        policy: Policy,
        countTokens: @Sendable (String) async -> Int
    ) async -> [InferenceMessage] {
        guard !messages.isEmpty else {
            return messages
        }

        let maxTokens = policy.maxTokens
        if await tokenCount(of: messages, countTokens: countTokens) <= maxTokens {
            return messages
        }

        if !policy.alwaysKeepLast {
            return await dropOldest(
                messages,
                maxTokens: maxTokens,
                protectLeadingSystem: policy.protectLeadingSystem,
                countTokens: countTokens
            )
        }

        let sections = sections(of: messages, protectLeadingSystem: policy.protectLeadingSystem)
        guard !sections.currentTurn.isEmpty else {
            // The system message is all there is.
            return [await truncatedMessage(
                messages[0],
                prefixedBy: [],
                maxTokens: maxTokens,
                keepNonEmpty: true,
                countTokens: countTokens
            )]
        }

        var kept = sections.currentTurn
        if await tokenCount(of: sections.system + kept, countTokens: countTokens) > maxTokens {
            return await fitCurrentTurn(
                kept,
                system: sections.system,
                maxTokens: maxTokens,
                countTokens: countTokens
            )
        }
        for turn in olderTurns(in: sections.older).reversed() {
            let next = turn + kept
            guard await tokenCount(of: sections.system + next, countTokens: countTokens) <= maxTokens else {
                break
            }
            kept = next
        }
        return sections.system + kept
    }

    /// A conversation split at its latest user message.
    struct Sections {
        /// The protected leading system message, or nothing.
        let system: [InferenceMessage]
        let older: [InferenceMessage]
        /// The latest user message and everything after it.
        let currentTurn: [InferenceMessage]
    }

    static func sections(of messages: [InferenceMessage], protectLeadingSystem: Bool = true) -> Sections {
        let systemCount = protectLeadingSystem && messages.first?.role == .system ? 1 : 0
        let rest = messages.dropFirst(systemCount)
        let start = rest.lastIndex { $0.role == .user }
            ?? rest.lastIndex { $0.role != .tool }
            ?? rest.startIndex
        return Sections(
            system: Array(messages.prefix(systemCount)),
            older: Array(rest[rest.startIndex ..< start]),
            currentTurn: Array(rest[start...])
        )
    }

    /// Groups messages into turns that start at a user message.
    private static func olderTurns(in messages: [InferenceMessage]) -> [[InferenceMessage]] {
        var turns: [[InferenceMessage]] = []
        for message in messages {
            let belongsToPrevious = switch turns.last?.first {
            case nil: false
            case let first? where first.role == .user: message.role != .user
            // Without a user message, only results stay with their call.
            case let first?: message.role == .tool && !first.toolCalls.isEmpty
            }
            if belongsToPrevious {
                turns[turns.count - 1].append(message)
            } else {
                turns.append([message])
            }
        }
        return turns
    }

    /// Longest character prefix of `text` whose token count is within `maxTokens`.
    ///
    /// If even `minimum` overflows, `minimum` is returned so callers can keep a
    /// non-empty protected system head.
    static func longestPrefix(
        of text: String,
        maxTokens: Int,
        minimum: String = "",
        countTokens: @Sendable (String) async -> Int
    ) async -> String {
        guard maxTokens > 0 else {
            return minimum
        }

        if await countTokens(text) <= maxTokens {
            return text
        }

        var lower = minimum.count
        var upper = text.count
        var best = minimum

        while lower <= upper {
            let mid = (lower + upper) / 2
            let candidate = String(text.prefix(mid))
            if await countTokens(candidate) <= maxTokens {
                best = candidate
                lower = mid + 1
            } else {
                upper = mid - 1
            }
        }

        return best
    }

    /// Synchronous counterpart of ``longestPrefix(of:maxTokens:minimum:countTokens:)``
    /// for callers that cannot suspend (actor-isolated mutation).
    static func longestPrefix(
        of text: String,
        maxTokens: Int,
        minimum: String = "",
        countTokens: (String) -> Int
    ) -> String {
        guard maxTokens > 0 else {
            return minimum
        }

        if countTokens(text) <= maxTokens {
            return text
        }

        var lower = minimum.count
        var upper = text.count
        var best = minimum

        while lower <= upper {
            let mid = (lower + upper) / 2
            let candidate = String(text.prefix(mid))
            if countTokens(candidate) <= maxTokens {
                best = candidate
                lower = mid + 1
            } else {
                upper = mid - 1
            }
        }

        return best
    }

    /// Keep-newest eviction: drop oldest messages until the additive token sum
    /// fits, always leaving at least one message.
    static func evictOldest<Message: Sendable>(
        from messages: [Message],
        maxTokens: Int,
        tokensOf: @Sendable (Message) async -> Int
    ) async -> [Message] {
        guard !messages.isEmpty else {
            return messages
        }

        var tokenCounts: [Int] = []
        tokenCounts.reserveCapacity(messages.count)
        for message in messages {
            tokenCounts.append(await tokensOf(message))
        }
        return evictOldest(from: messages, maxTokens: maxTokens, tokenCounts: tokenCounts)
    }

    /// Synchronous counterpart of ``evictOldest(from:maxTokens:tokensOf:)`` for
    /// callers that cannot suspend (actor-isolated mutation).
    static func evictOldest<Message>(
        from messages: [Message],
        maxTokens: Int,
        tokensOf: (Message) -> Int
    ) -> [Message] {
        evictOldest(
            from: messages,
            maxTokens: maxTokens,
            tokenCounts: messages.map(tokensOf)
        )
    }

    private static func evictOldest<Message>(
        from messages: [Message],
        maxTokens: Int,
        tokenCounts: [Int]
    ) -> [Message] {
        guard !messages.isEmpty else {
            return messages
        }

        var remaining = messages
        var counts = tokenCounts
        var total = counts.reduce(0, +)
        while total > maxTokens, remaining.count > 1 {
            remaining.removeFirst()
            total -= counts.removeFirst()
        }
        return remaining
    }

    private static func dropOldest(
        _ messages: [InferenceMessage],
        maxTokens: Int,
        protectLeadingSystem: Bool,
        countTokens: @Sendable (String) async -> Int
    ) async -> [InferenceMessage] {
        var remaining = messages
        let protectedCount = (protectLeadingSystem && remaining.first?.role == .system) ? 1 : 0
        let floorCount = max(protectedCount, 1)
        while remaining.count > floorCount,
            await tokenCount(of: remaining, countTokens: countTokens) > maxTokens
        {
            remaining.remove(at: protectedCount)
        }
        return remaining
    }

    private static func tokenCount(
        of messages: [InferenceMessage],
        countTokens: @Sendable (String) async -> Int
    ) async -> Int {
        await countTokens(InferenceMessage.flattenPrompt(messages))
    }

    /// Fits the system message and the current turn under `maxTokens`.
    private static func fitCurrentTurn(
        _ currentTurn: [InferenceMessage],
        system: [InferenceMessage],
        maxTokens: Int,
        countTokens: @Sendable (String) async -> Int
    ) async -> [InferenceMessage] {
        var turn = currentTurn
        while turn.contains(where: { $0.role == .tool }) {
            if let fitted = await clippingToolResults(
                in: turn,
                system: system,
                maxTokens: maxTokens,
                countTokens: countTokens
            ) {
                return system + fitted
            }
            guard let shorter = droppingOldestToolCalls(in: turn) else { break }
            turn = shorter
        }

        let first = turn[0]
        let rest = turn.dropFirst().map { message in
            message.role == .tool ? replacingContent(of: message, with: clippedToolResultNote) : message
        }
        let clippedFirst = await truncatedMessage(
            first,
            prefixedBy: system,
            followedBy: rest,
            maxTokens: maxTokens,
            keepNonEmpty: false,
            countTokens: countTokens
        )
        let withFullSystem = system + [clippedFirst] + rest
        guard let systemMessage = system.first,
              await tokenCount(of: withFullSystem, countTokens: countTokens) > maxTokens
        else {
            return withFullSystem
        }

        // System itself overflows even with an empty turn. Keep a non-empty
        // system head and the head of the turn, matching the flattened-prompt contract.
        let tailShare = max(16, maxTokens / 3)
        let headShare = max(16, maxTokens - tailShare)
        let clippedSystem = await truncatedMessage(
            systemMessage,
            prefixedBy: [],
            maxTokens: headShare,
            keepNonEmpty: true,
            countTokens: countTokens
        )
        let fittedFirst = await truncatedMessage(
            first,
            prefixedBy: [clippedSystem],
            followedBy: rest,
            maxTokens: maxTokens,
            keepNonEmpty: false,
            countTokens: countTokens
        )
        return [clippedSystem, fittedFirst] + rest
    }

    static let clippedToolResultNote = "[The rest of this tool result was cut to fit the context.]"

    /// Shortens the tool results of a turn to one common length that fits.
    ///
    /// Returns `nil` when the turn is too long even without any result text.
    private static func clippingToolResults(
        in turn: [InferenceMessage],
        system: [InferenceMessage],
        maxTokens: Int,
        countTokens: @Sendable (String) async -> Int
    ) async -> [InferenceMessage]? {
        func clipped(to length: Int) -> [InferenceMessage] {
            turn.map { message in
                guard message.role == .tool, message.content.count > length else { return message }
                return replacingContent(of: message, with: clippedToolResult(message.content, length: length))
            }
        }

        var lower = 0
        var upper = turn.filter { $0.role == .tool }.map(\.content.count).max() ?? 0
        var best: [InferenceMessage]?
        while lower <= upper {
            let length = (lower + upper) / 2
            let candidate = clipped(to: length)
            if await tokenCount(of: system + candidate, countTokens: countTokens) <= maxTokens {
                best = candidate
                lower = length + 1
            } else {
                upper = length - 1
            }
        }
        return best
    }

    /// The head of a tool result, followed by a note that it was cut.
    static func clippedToolResult(_ text: String, length: Int) -> String {
        guard length > 0 else { return clippedToolResultNote }
        return "\(text.prefix(length))\n\(clippedToolResultNote)"
    }

    /// Removes the first tool-calling message of a turn and its results.
    ///
    /// Returns `nil` when at most one is left.
    private static func droppingOldestToolCalls(in turn: [InferenceMessage]) -> [InferenceMessage]? {
        let calls = turn.indices.filter { !turn[$0].toolCalls.isEmpty }
        guard calls.count > 1 else { return nil }
        return Array(turn[..<calls[0]] + turn[calls[1]...])
    }

    private static func truncatedMessage(
        _ message: InferenceMessage,
        prefixedBy prefix: [InferenceMessage],
        followedBy suffix: [InferenceMessage] = [],
        maxTokens: Int,
        keepNonEmpty: Bool,
        countTokens: @Sendable (String) async -> Int
    ) async -> InferenceMessage {
        let minimum = keepNonEmpty && !message.content.isEmpty
            ? String(message.content.prefix(1))
            : ""
        let clipped = await longestPrefix(
            of: message.content,
            maxTokens: maxTokens,
            minimum: minimum,
            countTokens: { candidate in
                let next = prefix + [replacingContent(of: message, with: candidate)] + suffix
                return await countTokens(InferenceMessage.flattenPrompt(next))
            }
        )
        return replacingContent(of: message, with: clipped)
    }

    fileprivate static func replacingContent(of message: InferenceMessage, with content: String) -> InferenceMessage {
        switch message.body {
        case .system:
            InferenceMessage(body: .system(content), attachments: message.attachments)
        case .user:
            InferenceMessage(body: .user(content), attachments: message.attachments)
        case let .assistant(_, toolCalls):
            InferenceMessage(
                body: .assistant(content, toolCalls: toolCalls),
                attachments: message.attachments
            )
        case let .tool(name, _, toolCallID):
            InferenceMessage(
                body: .tool(name: name, content: content, toolCallID: toolCallID),
                attachments: message.attachments
            )
        }
    }
}

/// Enforces context-envelope limits for provider prompts.
enum PromptEnvelope {
    static let omittedToolResult = "Tool result omitted to fit context."

    /// Fits the conversation into the profile's input budget.
    ///
    /// Nothing changes while the conversation fits. Once it doesn't:
    ///
    /// 1. Each tool result is cut to ``ContextProfile/maxToolOutputTokens``.
    /// 2. All tool results but the last two are replaced by a short note.
    /// 3. ``ContextWindow`` drops whole older turns. The system message and the
    ///    current turn, from the latest user message on, always stay.
    static func enforce(messages: [InferenceMessage], profile: ContextProfile) async -> [InferenceMessage] {
        guard !messages.isEmpty else {
            return messages
        }

        let budget = profile.budget.maxInputTokens
        var working = messages
        if await tokenCount(of: working) > budget {
            working = await clippingToolResults(working, maxTokens: profile.maxToolOutputTokens)
        }
        if await tokenCount(of: working) > budget {
            working = stubOlderToolResults(working, keepLast: 2)
        }

        return await ContextWindow.fit(
            messages: working,
            policy: .fitting(profile),
            countTokens: { await PromptTokenBudgeting.countTokens(in: $0) }
        )
    }

    /// Keeps a leading system message and the current turn. Used after Apple
    /// rejects a prompt that still overflowed the estimated budget.
    static func compactForRetry(_ messages: [InferenceMessage]) -> [InferenceMessage] {
        let sections = ContextWindow.sections(of: messages)
        return sections.system + sections.currentTurn
    }

    private static func clippingToolResults(
        _ messages: [InferenceMessage],
        maxTokens: Int
    ) async -> [InferenceMessage] {
        var clipped = messages
        for index in messages.indices where messages[index].role == .tool {
            let content = messages[index].content
            // A token is at least one character, so short results need no count.
            guard content.count > maxTokens else { continue }
            let head = await ContextWindow.longestPrefix(
                of: content,
                maxTokens: maxTokens,
                countTokens: { await PromptTokenBudgeting.countTokens(in: $0) }
            )
            guard head.count < content.count else { continue }
            clipped[index] = ContextWindow.replacingContent(
                of: messages[index],
                with: ContextWindow.clippedToolResult(content, length: head.count)
            )
        }
        return clipped
    }

    private static func stubOlderToolResults(
        _ messages: [InferenceMessage],
        keepLast: Int
    ) -> [InferenceMessage] {
        let toolIndices = messages.indices.filter { messages[$0].role == .tool }
        guard toolIndices.count > keepLast else {
            return messages
        }
        let kept = Set(toolIndices.suffix(keepLast))
        return messages.enumerated().map { index, message in
            guard case let .tool(name, _, toolCallID) = message.body, kept.contains(index) == false else {
                return message
            }
            return InferenceMessage(
                body: .tool(name: name, content: omittedToolResult, toolCallID: toolCallID),
                attachments: message.attachments
            )
        }
    }

    private static func tokenCount(of messages: [InferenceMessage]) async -> Int {
        await PromptTokenBudgeting.countTokens(in: InferenceMessage.flattenPrompt(messages))
    }
}
