#if SWARM_INTEGRATIONS && canImport(ContextCore)
// ContextCoreMemory.swift
// Swarm Framework
//
// ContextCore-backed memory implementation used by default in Swarm.
// ContextCore is trait-linked on all platforms: portable CPU/hash backends
// on Linux, Metal/CoreML acceleration on Apple.

import ContextCore
import Foundation

// MARK: - ContextCoreMemoryConfiguration

/// Configuration for the default ContextCore-backed memory store.
public struct ContextCoreMemoryConfiguration: Sendable {
    public static let `default` = ContextCoreMemoryConfiguration()

    public var contextConfiguration: ContextCore.ContextConfiguration
    public var promptTitle: String
    public var promptGuidance: String?
    public var allowsAutomaticSessionSeeding: Bool
    /// When `true`, the first session start calls
    /// ``SemanticEmbeddingAvailability/ensureModelAvailable(configuration:progressHandler:)``.
    ///
    /// Default `false`: Swarm never downloads the MiniLM model without explicit
    /// consent. Prefer calling `ensureModelAvailable()` yourself so progress and
    /// errors stay in the caller's control.
    ///
    /// No default model is published yet, so this also needs an
    /// ``embeddingModelDelivery`` with your own source URL and SHA-256. Without
    /// one, the first session logs a warning and no download is attempted.
    ///
    /// A failed auto-download is logged and does **not** block session start;
    /// the store continues with fallback embeddings until
    /// ``SemanticEmbeddingAvailability/ensureModelAvailable(configuration:progressHandler:)``
    /// succeeds.
    public var downloadsEmbeddingModelAutomatically: Bool
    /// Delivery URL, pinned hash, and cache directory used when
    /// ``downloadsEmbeddingModelAutomatically`` is `true`.
    public var embeddingModelDelivery: EmbeddingModelDeliveryConfiguration

    public init(
        contextConfiguration: ContextCore.ContextConfiguration = .default,
        promptTitle: String = "ContextCore Memory Context (primary)",
        promptGuidance: String? = "Use ContextCore memory context as the primary working memory source.",
        allowsAutomaticSessionSeeding: Bool = true,
        downloadsEmbeddingModelAutomatically: Bool = false,
        embeddingModelDelivery: EmbeddingModelDeliveryConfiguration = .default
    ) {
        self.contextConfiguration = contextConfiguration
        self.promptTitle = promptTitle
        self.promptGuidance = promptGuidance
        self.allowsAutomaticSessionSeeding = allowsAutomaticSessionSeeding
        self.downloadsEmbeddingModelAutomatically = downloadsEmbeddingModelAutomatically
        self.embeddingModelDelivery = embeddingModelDelivery
    }
}

// MARK: - ContextCoreMemory

/// Swarm memory adapter backed by ContextCore's agent context engine.
///
/// Swarm uses this implementation as the primary working-memory layer inside
/// its default composite memory stack.
public actor ContextCoreMemory: Memory {
    public nonisolated let memoryPromptTitle: String
    public nonisolated let memoryPromptGuidance: String?
    public nonisolated let memoryPriority: MemoryPriorityHint = .primary
    public nonisolated let allowsAutomaticSessionSeeding: Bool

    public nonisolated var memoryPromptMetadata: MemoryPromptMetadata? {
        MemoryPromptMetadata(
            title: memoryPromptTitle,
            guidance: memoryPromptGuidance,
            priority: memoryPriority
        )
    }

    public var count: Int {
        messages.count
    }

    public var isEmpty: Bool {
        messages.isEmpty
    }

    public init(configuration: ContextCoreMemoryConfiguration = .default) throws {
        try self.init(
            configuration: configuration,
            endSession: { context in
                try await context.endSession()
            }
        )
    }

    init(
        configuration: ContextCoreMemoryConfiguration = .default,
        endSession: @escaping @Sendable (ContextWindowEngine) async throws -> Void
    ) throws {
        self.configuration = configuration
        self.memoryPromptTitle = configuration.promptTitle
        self.memoryPromptGuidance = configuration.promptGuidance
        self.allowsAutomaticSessionSeeding = configuration.allowsAutomaticSessionSeeding
        self.contextFactory = {
            try ContextWindowEngine(configuration: configuration.contextConfiguration)
        }
        self.context = try contextFactory()
        self.endSession = endSession
    }

    public func add(_ message: MemoryMessage) async {
        messages.append(message)
        if sessionIsReady {
            await append(message)
        }
    }

    public func context(for query: String, tokenLimit: Int) async -> String {
        guard tokenLimit > 0 else {
            return ""
        }

        await ensureSessionReady()

        do {
            let window = try await context.buildWindow(
                currentTask: query,
                maxTokens: tokenLimit
            )
            return window.formatted(style: .custom(template: "[{role}]: {content}"))
        } catch {
            return MemoryMessage.formatContext(messages, tokenLimit: tokenLimit)
        }
    }

    func promptItems(
        for query: String,
        tokenLimit: Int,
        maxItems: Int,
        maxItemTokens: Int,
        estimate: @Sendable (String) async -> Int
    ) async -> [MemoryPromptItem] {
        guard tokenLimit > 0 else {
            return []
        }

        await ensureSessionReady()

        do {
            let window = try await context.buildWindow(
                currentTask: query,
                maxTokens: tokenLimit
            )
            return window.chunks.map { chunk in
                MemoryPromptItem(text: "[\(chunk.role.rawValue)]: \(chunk.content)")
            }
        } catch {
            return await MemoryPromptAssembly.limitedFallbackItems(
                from: messages,
                maxItems: maxItems,
                maxItemTokens: maxItemTokens,
                tokenLimit: tokenLimit,
                estimate: estimate
            )
        }
    }

    public func allMessages() async -> [MemoryMessage] {
        messages
    }

    public func clear() async {
        if sessionIsReady {
            do {
                try await endSession(context)
            } catch {
                // Best-effort shutdown. Clearing Swarm's local buffer remains authoritative.
            }
        }

        messages.removeAll()
        sessionIsReady = false
    }

    public func beginMemorySession() async {
        await ensureSessionReady()
    }

    public func endMemorySession() async {
        guard sessionIsReady else {
            return
        }

        do {
            try await endSession(context)
        } catch {
            // Best-effort shutdown. The local buffer stays authoritative.
        }

        sessionIsReady = false
    }

    public func importSessionHistory(_ messages: [MemoryMessage]) async {
        guard !messages.isEmpty else { return }
        for message in messages {
            await add(message)
        }
    }

    private let configuration: ContextCoreMemoryConfiguration
    private let contextFactory: @Sendable () throws -> ContextWindowEngine
    private let endSession: @Sendable (ContextWindowEngine) async throws -> Void
    private var context: ContextWindowEngine
    private var sessionIsReady = false
    private var reportedMissingModel = false
    private var messages: [MemoryMessage] = []

    private func ensureSessionReady() async {
        guard sessionIsReady == false else {
            return
        }

        if configuration.downloadsEmbeddingModelAutomatically, !reportedMissingModel {
            // Without a model to download, every attempt fails the same way.
            reportedMissingModel = !configuration.embeddingModelDelivery.namesPublishedModel
            do {
                try await SemanticEmbeddingAvailability.ensureModelAvailable(
                    configuration: configuration.embeddingModelDelivery
                )
            } catch {
                Log.memory.warning(
                    """
                    Automatic MiniLM download failed (\(error)). \
                    Starting the session with embedding fallback.
                    """
                )
            }
        }

        do {
            context = try contextFactory()
            try await context.beginSession()
            for message in messages {
                try await context.append(turn: makeTurn(from: message))
            }
            sessionIsReady = true
        } catch {
            sessionIsReady = false
        }
    }

    private func append(_ message: MemoryMessage) async {
        do {
            try await context.append(turn: makeTurn(from: message))
        } catch {
            sessionIsReady = false
        }
    }

    private func makeTurn(from message: MemoryMessage) -> ContextCore.Turn {
        let role: ContextCore.TurnRole = switch message.role {
        case .user: .user
        case .assistant: .assistant
        case .system: .system
        case .tool: .tool
        }

        return ContextCore.Turn(
            id: message.id,
            role: role,
            content: message.content,
            timestamp: message.timestamp,
            tokenCount: 0,
            embedding: nil,
            metadata: message.metadata
        )
    }
}
#endif
