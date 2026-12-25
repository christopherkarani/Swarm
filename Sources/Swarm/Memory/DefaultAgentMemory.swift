#if SWARM_INTEGRATIONS && canImport(ContextCore)
// DefaultAgentMemory.swift
// Swarm Framework
//
// Default agent memory stack combining ContextCore working context with
// Wax durable recall. ContextCore links on all platforms with Integrations:
// portable CPU/hash backends on Linux, Metal/CoreML acceleration on Apple.

import ContextCore
import Foundation

/// Memory that recalls past conversations, also after the app restarts.
///
/// ContextCore keeps the working context and Wax stores every turn on disk.
/// Agents don't use this unless you ask for it:
///
/// ```swift
/// let memory = try DefaultAgentMemory(configuration: .init(waxStoreURL: storeURL))
/// let agent = try Agent("You are a health coach.", memory: memory)
/// ```
///
/// What one run stores can appear in the prompt of any later run that uses the
/// same store, whichever session or agent it belongs to. Give each person, and
/// each agent that shouldn't share, its own store URL.
public actor DefaultAgentMemory: Memory {
    public struct Configuration: Sendable {
        public static var `default`: Self {
            Configuration()
        }

        public var contextCoreConfiguration: ContextCoreMemoryConfiguration
        public var waxStoreURL: URL
        public var waxConfiguration: WaxMemory.Configuration
        /// Forwards ``ContextCoreMemoryConfiguration/downloadsEmbeddingModelAutomatically``.
        ///
        /// Default `false`. When `true`, the first ContextCore session start
        /// downloads the MiniLM model via
        /// ``SemanticEmbeddingAvailability/ensureModelAvailable(configuration:progressHandler:)``.
        /// No default model is published yet, so also set
        /// ``ContextCoreMemoryConfiguration/embeddingModelDelivery``.
        public var downloadsEmbeddingModelAutomatically: Bool {
            get { contextCoreConfiguration.downloadsEmbeddingModelAutomatically }
            set { contextCoreConfiguration.downloadsEmbeddingModelAutomatically = newValue }
        }

        public init(
            contextCoreConfiguration: ContextCoreMemoryConfiguration = .default,
            waxStoreURL: URL = WaxMemory.defaultStoreURL,
            waxConfiguration: WaxMemory.Configuration = WaxMemory.Configuration(
                promptTitle: "Wax Memory Context (secondary)",
                promptGuidance: "Use Wax memory as durable long-term context. Prefer current-session context first."
            ),
            downloadsEmbeddingModelAutomatically: Bool? = nil
        ) {
            var contextCoreConfiguration = contextCoreConfiguration
            if let downloadsEmbeddingModelAutomatically {
                contextCoreConfiguration.downloadsEmbeddingModelAutomatically = downloadsEmbeddingModelAutomatically
            }
            self.contextCoreConfiguration = contextCoreConfiguration
            self.waxStoreURL = waxStoreURL
            self.waxConfiguration = waxConfiguration
        }
    }

    public nonisolated let memoryPromptTitle: String
    public nonisolated let memoryPromptGuidance: String?
    public nonisolated let memoryPriority: MemoryPriorityHint = .primary
    public nonisolated let allowsAutomaticSessionSeeding = true

    /// `true`: this stack exists to recall earlier conversations.
    public nonisolated let recordsConversationTurns = true

    public nonisolated var memoryPromptMetadata: MemoryPromptMetadata? {
        MemoryPromptMetadata(
            title: memoryPromptTitle,
            guidance: memoryPromptGuidance,
            priority: memoryPriority
        )
    }

    /// Whether this memory stack can produce real semantic embeddings.
    ///
    /// Returns `false` when ContextCore's default CoreML MiniLM model is missing
    /// or failed to load, or when the default is a hash pseudo-vector provider
    /// (platforms without CoreML). Rankings then use hash-seeded pseudo-vectors
    /// and semantic recall quality is degraded. Call
    /// ``SemanticEmbeddingAvailability/ensureModelAvailable(configuration:progressHandler:)``
    /// with your own source URL and SHA-256 to download a model; this property flips in-process after a successful
    /// delivery. Custom embedding providers injected through
    /// ``ContextCoreMemoryConfiguration`` are treated as available.
    public nonisolated var isSemanticMemoryAvailable: Bool {
        if usesDegradedHashEmbedder {
            return false
        }
        if tracksDefaultCoreMLEmbedder {
            return SemanticEmbeddingAvailability.isAvailable
        }
        return true
    }

    /// Composite count across the deduplicated working and durable layers.
    public var count: Int {
        get async { await compositeMessages().count }
    }

    /// Whether the deduplicated composite memory is empty.
    public var isEmpty: Bool {
        get async { await compositeMessages().isEmpty }
    }

    public init(configuration: Configuration = .default) throws {
        self.configuration = configuration
        self.contextMemory = try ContextCoreMemory(configuration: configuration.contextCoreConfiguration)
        self.memoryPromptTitle = "ContextCore + Wax Memory Context"
        self.memoryPromptGuidance = "Use the ContextCore section first for current-session context. Use the Wax section only for durable recall that does not conflict."
        let embedder = configuration.contextCoreConfiguration.contextConfiguration.embeddingProvider
        self.tracksDefaultCoreMLEmbedder = SemanticEmbeddingAvailability.tracksDefaultCoreML(for: embedder)
        self.usesDegradedHashEmbedder = SemanticEmbeddingAvailability.isKnownDegradedDefault(for: embedder)
    }

    public func add(_ message: MemoryMessage) async {
        guard await containsMessage(id: message.id) == false else {
            return
        }

        await persist(message)
    }

    public func context(for query: String, tokenLimit: Int) async -> String {
        guard tokenLimit > 0 else {
            return ""
        }

        async let primaryContextTask = contextMemory.context(
            for: query,
            tokenLimit: max(1, Int(Double(tokenLimit) * 0.7))
        )
        let secondaryContextStr = await waxContext(for: query, tokenLimit: max(1, tokenLimit / 3))
        let primaryContextStr = await primaryContextTask

        let primary = primaryContextStr.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondary = secondaryContextStr.trimmingCharacters(in: .whitespacesAndNewlines)
        return await formatContext(primary: primary, secondary: secondary, tokenLimit: tokenLimit)
    }

    public func context(for query: MemoryQuery) async -> String {
        guard query.tokenLimit > 0 else {
            return ""
        }

        let primaryBudget = max(1, Int(Double(query.tokenLimit) * 0.7))
        let secondaryBudget = query.tokenLimit

        let primaryAllowance = query.maxItems == 1 ? 1 : max(1, query.maxItems - 1)
        async let primaryItemsTask = contextMemory.promptItems(
            for: query.text,
            tokenLimit: primaryBudget,
            maxItems: primaryAllowance,
            maxItemTokens: query.maxItemTokens,
            estimate: Self.estimatePromptTokens
        )
        let secondaryItems = await waxPromptItems(
            for: MemoryQuery(
                text: query.text,
                tokenLimit: secondaryBudget,
                maxItems: query.maxItems,
                maxItemTokens: query.maxItemTokens
            )
        )
        let primaryItems = await primaryItemsTask

        let primary = await MemoryPromptAssembly.limit(
            primaryItems,
            maxItems: primaryAllowance,
            maxItemTokens: query.maxItemTokens,
            tokenLimit: primaryBudget,
            estimate: Self.estimatePromptTokens
        )

        let secondaryAllowance = max(0, query.maxItems - primary.count)
        let secondary = await MemoryPromptAssembly.limit(
            secondaryItems,
            maxItems: secondaryAllowance,
            maxItemTokens: query.maxItemTokens,
            tokenLimit: secondaryBudget,
            estimate: Self.estimatePromptTokens
        )

        return await formatContext(
            primary: primary.map(\.text).joined(separator: "\n\n")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            secondary: secondary.map(\.text).joined(separator: "\n\n")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            tokenLimit: query.tokenLimit
        )
    }

    public func allMessages() async -> [MemoryMessage] {
        await compositeMessages()
    }

    /// Returns the primary working-set messages from ContextCore.
    public func workingMessages() async -> [MemoryMessage] {
        await contextMemory.allMessages()
    }

    /// Returns the durable Wax-backed messages, if the persistent store exists.
    public func durableMessages() async -> [MemoryMessage] {
        if let waxMemory {
            return await waxMemory.allMessages()
        }

        guard FileManager.default.fileExists(atPath: configuration.waxStoreURL.path) else {
            return []
        }

        do {
            let wax = try await ensureWaxMemory()
            return await wax.allMessages()
        } catch {
            Log.memory.warning("DefaultAgentMemory: Failed to inspect Wax messages: \(error.localizedDescription)")
            return []
        }
    }

    public func clear() async {
        await contextMemory.clear()

        if let task = waxMemoryTask {
            // Join in-flight construction instead of cancelling it: cancel is
            // cooperative and the detached open ignores it, so a cancelled
            // task would still complete and reinstall its store over this
            // reset. The slot stays set while joining so late callers join
            // the same open instead of starting a second one.
            if let memory = try? await task.value {
                await memory.clear()
                waxMemory = memory
                waxMemoryTask = nil
                return
            }
            // Construction failed; its owner settles the slot. Fall through
            // to clear whatever state exists now.
        }
        if let waxMemory {
            await waxMemory.clear()
        } else if let openMemory = await OpenWaxStores.shared.openMemory(at: configuration.waxStoreURL) {
            await openMemory.clear()
        } else {
            try? FileManager.default.removeItem(at: configuration.waxStoreURL)
        }
    }

    public func beginMemorySession() async {
        await contextMemory.beginMemorySession()
        if let waxMemory {
            await waxMemory.beginMemorySession()
        }
    }

    public func endMemorySession() async {
        await contextMemory.endMemorySession()
        if let waxMemory {
            await waxMemory.endMemorySession()
        }
    }

    public func importSessionHistory(_ messages: [MemoryMessage]) async {
        guard !messages.isEmpty else { return }
        var seenIDs = await compositeMessageIDs()
        for message in messages where seenIDs.insert(message.id).inserted {
            await persist(message)
        }
    }

    private let configuration: Configuration
    private let contextMemory: ContextCoreMemory
    private nonisolated let tracksDefaultCoreMLEmbedder: Bool
    private nonisolated let usesDegradedHashEmbedder: Bool
    private var waxMemory: WaxMemory?
    private var waxMemoryTask: Task<WaxMemory, Error>?

    private func ensureWaxMemory() async throws -> WaxMemory {
        if let waxMemory {
            return waxMemory
        }
        if let waxMemoryTask {
            return try await waxMemoryTask.value
        }

        // Memoize the in-flight construction so concurrent callers join it.
        // `OpenWaxStores` does the same across instances that use one store.
        // Detached (with captured values) so awaiting it never re-enters
        // this actor.
        let url = configuration.waxStoreURL
        let waxConfiguration = configuration.waxConfiguration
        let task = Task.detached {
            try await OpenWaxStores.shared.memory(at: url, configuration: waxConfiguration)
        }
        waxMemoryTask = task
        do {
            let memory = try await task.value
            waxMemory = memory
            waxMemoryTask = nil
            return memory
        } catch {
            waxMemoryTask = nil
            throw error
        }
    }

    private func waxContext(for query: String, tokenLimit: Int) async -> String {
        guard tokenLimit > 0 else {
            return ""
        }

        do {
            let wax = try await ensureWaxMemory()
            return await wax.context(for: query, tokenLimit: tokenLimit)
        } catch {
            Log.memory.warning("DefaultAgentMemory: Failed to retrieve Wax context: \(error.localizedDescription)")
            return ""
        }
    }

    private func waxPromptItems(for query: MemoryQuery) async -> [MemoryPromptItem] {
        guard query.tokenLimit > 0 else {
            return []
        }

        do {
            let wax = try await ensureWaxMemory()
            return await wax.promptItems(for: query.text)
        } catch {
            Log.memory.warning("DefaultAgentMemory: Failed to retrieve Wax context: \(error.localizedDescription)")
            return []
        }
    }

    private static func estimatePromptTokens(_ text: String) async -> Int {
        await PromptTokenBudgeting.countTokens(in: text)
    }

    private func formatContext(primary: String, secondary: String, tokenLimit: Int) async -> String {
        let primarySection = makeSection(
            title: contextMemory.memoryPromptTitle,
            body: primary
        )
        let trimmedPrimary = await trimSection(primarySection, tokenLimit: tokenLimit)
        let primaryTokens = await tokenCount(for: trimmedPrimary)
        let separator = "\n\n"
        let separatorTokens = await tokenCount(for: separator)

        guard !secondary.isEmpty else {
            return trimmedPrimary
        }

        let remainingForSecondary = tokenLimit - primaryTokens - separatorTokens
        guard remainingForSecondary > 0 else {
            return trimmedPrimary
        }

        let secondarySection = makeSection(
            title: configuration.waxConfiguration.promptTitle,
            body: secondary
        )
        let trimmedSecondary = await trimSection(secondarySection, tokenLimit: remainingForSecondary)
        guard !trimmedSecondary.isEmpty else {
            return trimmedPrimary
        }

        let combined = [trimmedPrimary, trimmedSecondary].joined(separator: separator)
        if await tokenCount(for: combined) <= tokenLimit {
            return combined
        }

        return await trimToTokenLimit(combined, tokenLimit: tokenLimit)
    }

    private func makeSection(title: String, body: String) -> String {
        guard !body.isEmpty else { return "" }
        return """
        [\(title)]
        \(body)
        """
    }

    private func trimSection(_ text: String, tokenLimit: Int) async -> String {
        guard tokenLimit > 0 else {
            return ""
        }

        if await tokenCount(for: text) <= tokenLimit {
            return text
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard !lines.isEmpty else {
            return await trimToTokenLimit(text, tokenLimit: tokenLimit)
        }

        var rendered: [String] = []
        var current = ""

        for line in lines {
            let candidate = current.isEmpty ? String(line) : "\(current)\n\(line)"
            if await tokenCount(for: candidate) > tokenLimit {
                break
            }
            rendered.append(String(line))
            current = candidate
        }

        if rendered.isEmpty {
            return await trimToTokenLimit(text, tokenLimit: tokenLimit)
        }

        return rendered.joined(separator: "\n")
    }

    private func trimToTokenLimit(_ text: String, tokenLimit: Int) async -> String {
        guard tokenLimit > 0 else {
            return ""
        }

        if await tokenCount(for: text) <= tokenLimit {
            return text
        }

        var lower = 0
        var upper = text.count
        var best = ""

        while lower <= upper {
            let mid = (lower + upper) / 2
            let candidate = prefix(text, maxCharacters: mid)
            if await tokenCount(for: candidate) <= tokenLimit {
                best = candidate
                lower = mid + 1
            } else {
                upper = mid - 1
            }
        }

        if !best.isEmpty {
            return best
        }

        return prefix(text, maxCharacters: max(1, min(text.count, tokenLimit)))
    }

    private func tokenCount(for text: String) async -> Int {
        let counter = AgentEnvironmentValues.current.promptTokenCounter
        return await PromptTokenBudgeting.countTokens(in: text, using: counter)
    }

    private func containsMessage(id: UUID) async -> Bool {
        await compositeMessageIDs().contains(id)
    }

    private func compositeMessages() async -> [MemoryMessage] {
        let working = await workingMessages()
        let durable = await durableMessages()
        return Self.uniqueMessages(working + durable)
    }

    private func compositeMessageIDs() async -> Set<UUID> {
        Set(await compositeMessages().map(\.id))
    }

    private func persist(_ message: MemoryMessage) async {
        await contextMemory.add(message)

        do {
            let wax = try await ensureWaxMemory()
            await wax.add(message)
        } catch {
            Log.memory.warning("DefaultAgentMemory: Failed to persist message to Wax: \(error.localizedDescription)")
        }
    }

    private static func uniqueMessages(_ messages: [MemoryMessage]) -> [MemoryMessage] {
        var unique: [UUID: (message: MemoryMessage, firstIndex: Int)] = [:]
        unique.reserveCapacity(messages.count)

        for (index, message) in messages.enumerated() {
            if unique[message.id] == nil {
                unique[message.id] = (message, index)
            }
        }

        return unique.values.sorted {
            if $0.message.timestamp != $1.message.timestamp {
                return $0.message.timestamp < $1.message.timestamp
            }

            return $0.firstIndex < $1.firstIndex
        }.map(\.message)
    }

    private func prefix(_ text: String, maxCharacters: Int) -> String {
        guard maxCharacters > 0 else { return "" }
        guard text.count > maxCharacters else { return text }
        let end = text.index(text.startIndex, offsetBy: maxCharacters)
        return String(text[..<end])
    }
}

enum SemanticMemoryDiagnostics {
    static var lastWarning: String? {
        SemanticEmbeddingAvailability.lastWarningMessage
    }

    static func reset() {
        SemanticEmbeddingAvailability.resetForTesting()
    }
}
#endif
