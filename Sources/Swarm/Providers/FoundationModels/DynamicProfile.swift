// DynamicProfile.swift
// Swarm Framework
//
// Swarm agent profiles — capture-path agent configuration.
//
// This file defines Swarm's `DynamicAgentProfile` / `AgentProfile` /
// `AgentInstructions`. Before 0.7 they were named `DynamicProfile` /
// `Profile` / `DynamicInstructions`, which collide with Apple's OS 27
// FoundationModels names. The old names remain as deprecated typealiases
// at the bottom of this file.
//
// Capture mode still resolves the Swarm profile every turn:
//
// 1. Re-resolves instructions, tools, options, and history policy.
// 2. Supports baton-pass mode switching via ``ProfileMode``.
// 3. Composes reusable instruction + tool bundles via ``AgentInstructions``.
// 4. Plugs into ``FoundationModelsInferenceProvider``.
//
// Apple's native `LanguageModelSession(profile:)` is the owned-loop bridge
// for these types (see `FoundationModelsNativeDynamicProfile`), not a rename
// of them.

import Foundation

// MARK: - AgentProfile

/// A single agent configuration phase, modeled on Apple's `Profile`.
///
/// Profiles group instructions, tool visibility, generation overrides, and
/// transcript history policy. A ``DynamicAgentProfile`` resolves one of these on
/// every generation turn.
public struct AgentProfile: Sendable, Equatable {
    /// Stable identifier for logging and handoff tools (e.g. `"brainstorm"`, `"review"`).
    public var id: String

    /// System-level instructions for this phase.
    public var instructions: String

    /// Which tools from the request schema list are visible to the model.
    public var toolFilter: ProfileToolFilter

    /// Optional generation overrides applied on top of the request's `InferenceOptions`.
    public var generation: ProfileGenerationOverrides

    /// How conversation history is transformed before prompting.
    public var history: ProfileHistoryPolicy

    /// Creates a profile.
    public init(
        id: String,
        instructions: String,
        toolFilter: ProfileToolFilter = .all,
        generation: ProfileGenerationOverrides = .init(),
        history: ProfileHistoryPolicy = .keepAll
    ) {
        self.id = id
        self.instructions = instructions
        self.toolFilter = toolFilter
        self.generation = generation
        self.history = history
    }

    /// Creates a profile from composable ``AgentInstructions``.
    public init(
        id: String,
        dynamicInstructions: AgentInstructions,
        toolFilter: ProfileToolFilter? = nil,
        generation: ProfileGenerationOverrides = .init(),
        history: ProfileHistoryPolicy = .keepAll
    ) {
        self.id = id
        self.instructions = dynamicInstructions.text
        if let toolFilter {
            self.toolFilter = toolFilter
        } else if dynamicInstructions.toolNames.isEmpty {
            self.toolFilter = .all
        } else {
            self.toolFilter = .only(Set(dynamicInstructions.toolNames))
        }
        self.generation = generation
        self.history = history
    }
}

/// Controls which request tools the model may see for a profile.
public enum ProfileToolFilter: Sendable, Equatable {
    /// Expose every tool supplied on the request.
    case all
    /// Expose only these tool names (intersection with the request).
    case only(Set<String>)
    /// Expose all request tools except these names.
    case excluding(Set<String>)

    /// Filters a request tool list.
    public func apply(to tools: [ToolSchema]) -> [ToolSchema] {
        switch self {
        case .all:
            return tools
        case let .only(names):
            return tools.filter { names.contains($0.name) }
        case let .excluding(names):
            return tools.filter { !names.contains($0.name) }
        }
    }
}

/// Optional generation knobs for a profile phase.
public struct ProfileGenerationOverrides: Sendable, Equatable {
    public var temperature: Double?
    public var maxTokens: Int?
    public var topP: Double?
    public var toolChoice: ToolChoice?

    public init(
        temperature: Double? = nil,
        maxTokens: Int? = nil,
        topP: Double? = nil,
        toolChoice: ToolChoice? = nil
    ) {
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.topP = topP
        self.toolChoice = toolChoice
    }

    /// Merges profile overrides into request options.
    ///
    /// AgentProfile values fill in when present; request `structuredOutput`,
    /// `stopSequences`, and continuation fields are always preserved from the request.
    public func merging(into request: InferenceOptions) -> InferenceOptions {
        var merged = request
        if let temperature {
            merged.temperature = temperature
        }
        if let maxTokens {
            merged.maxTokens = maxTokens
        }
        if let topP {
            merged.topP = topP
        }
        if let toolChoice {
            merged.toolChoice = toolChoice
        }
        return merged
    }
}

/// Transcript / message history policy applied before each prompt
/// (Apple-style `historyTransform`).
///
/// During an agent run the policy covers the conversation up to the current user
/// message. The tool calls and results that follow it belong to the turn that is
/// still running, so the model always sees them, and they don't count towards a
/// `keepLast` limit.
public enum ProfileHistoryPolicy: Sendable, Equatable {
    /// Leave the message list unchanged.
    case keepAll
    /// Drop tool-result messages and strip assistant tool-call metadata.
    /// Useful when switching to a smaller on-device context window.
    case dropToolTranscript
    /// Keep only the last `count` messages after other transforms.
    case keepLast(count: Int)
    /// Drop tool transcript, then keep the last `count` messages.
    case dropToolTranscriptAndKeepLast(count: Int)

    /// Applies this policy to conversation messages.
    public func apply(to messages: [InferenceMessage]) -> [InferenceMessage] {
        switch self {
        case .keepAll:
            return messages
        case .dropToolTranscript:
            return Self.droppingToolTranscript(messages)
        case let .keepLast(count):
            guard count >= 0 else { return [] }
            return Array(messages.suffix(count))
        case let .dropToolTranscriptAndKeepLast(count):
            let trimmed = Self.droppingToolTranscript(messages)
            guard count >= 0 else { return [] }
            return Array(trimmed.suffix(count))
        }
    }

    private static func droppingToolTranscript(_ messages: [InferenceMessage]) -> [InferenceMessage] {
        messages.compactMap { message in
            switch message.role {
            case .tool:
                return nil
            case .assistant where !message.toolCalls.isEmpty:
                // Keep textual content only — tool args can dominate on-device context.
                guard !message.content.isEmpty else { return nil }
                return .assistant(message.content, toolCalls: [])
            default:
                return message
            }
        }
    }
}

// MARK: - AgentInstructions

/// Composable instructions + preferred tool names, modeled on Apple's `DynamicInstructions`.
///
/// Nesting / merging concatenates instruction text and unions tool preferences,
/// matching the WWDC 2026 composition model.
public struct AgentInstructions: Sendable, Equatable {
    /// Ordered instruction paragraphs.
    public var segments: [String]

    /// Tool names that should be preferred / enabled with these instructions.
    public var toolNames: [String]

    /// Joined instruction text.
    public var text: String {
        segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    public init(segments: [String] = [], toolNames: [String] = []) {
        self.segments = segments
        self.toolNames = toolNames
    }

    public init(_ text: String, tools toolNames: [String] = []) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.segments = trimmed.isEmpty ? [] : [trimmed]
        self.toolNames = toolNames
    }

    /// Merges another instructions bundle (append text, append unique tool names).
    public func merging(_ other: AgentInstructions) -> AgentInstructions {
        var names = toolNames
        for name in other.toolNames where !names.contains(name) {
            names.append(name)
        }
        return AgentInstructions(
            segments: segments + other.segments,
            toolNames: names
        )
    }

    public static func + (lhs: AgentInstructions, rhs: AgentInstructions) -> AgentInstructions {
        lhs.merging(rhs)
    }
}

// MARK: - DynamicAgentProfile protocol

/// Resolves the active ``AgentProfile`` for the next generation turn.
///
/// Swarm calls ``resolve()`` at the start of each capture `generate` /
/// `generateWithToolCalls`. This protocol is not Apple's
/// `LanguageModelSession.DynamicProfile`.
public protocol DynamicAgentProfile: Sendable {
    /// Returns the profile that should drive the next model turn.
    func resolve() -> AgentProfile
}

/// A profile that never changes.
public struct StaticDynamicProfile: DynamicAgentProfile {
    private let profile: AgentProfile

    public init(_ profile: AgentProfile) {
        self.profile = profile
    }

    public func resolve() -> AgentProfile { profile }
}

/// A profile resolved by a closure (re-evaluated every turn).
public struct ClosureDynamicProfile: DynamicAgentProfile {
    private let body: @Sendable () -> AgentProfile

    public init(_ body: @escaping @Sendable () -> AgentProfile) {
        self.body = body
    }

    public func resolve() -> AgentProfile { body() }
}

// MARK: - Mode switching (baton-pass)

/// Thread-safe mode cell for baton-pass style profile switching.
///
/// ```swift
/// enum Phase { case brainstorm, plan, review }
/// let mode = ProfileMode(Phase.brainstorm)
/// let profile = ModeSwitchingDynamicProfile(mode: mode) { phase in
///     switch phase {
///     case .brainstorm: AgentProfile(id: "brainstorm", instructions: "…")
///     case .plan: AgentProfile(id: "plan", instructions: "…")
///     case .review: AgentProfile(id: "review", instructions: "…")
///     }
/// }
/// // Later, from a handoff tool:
/// mode.current = .plan
/// ```
public final class ProfileMode<Mode: Hashable & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Mode

    public init(_ initial: Mode) {
        self.value = initial
    }

    public var current: Mode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            value = newValue
        }
    }
}

/// Dynamic profile that switches definition based on a shared ``ProfileMode``.
public struct ModeSwitchingDynamicProfile<Mode: Hashable & Sendable>: DynamicAgentProfile {
    private let mode: ProfileMode<Mode>
    private let makeProfile: @Sendable (Mode) -> AgentProfile

    public init(
        mode: ProfileMode<Mode>,
        profile makeProfile: @escaping @Sendable (Mode) -> AgentProfile
    ) {
        self.mode = mode
        self.makeProfile = makeProfile
    }

    public func resolve() -> AgentProfile {
        makeProfile(mode.current)
    }
}

// MARK: - Resolution helpers

enum DynamicProfileResolution {
    /// Applies a resolved profile to messages, tools, and options.
    ///
    /// The returned instructions join, in this order, the provider's own
    /// instructions, the agent's leading system message, and the profile text.
    /// Nothing replaces the agent's rules. When there are any instructions, the
    /// returned messages start with them as one system message, so they count
    /// towards the prompt budget. The history policy never sees that message, nor
    /// the tool calls and results of the current turn.
    static func apply(
        _ profile: AgentProfile?,
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        baseInstructions: String?
    ) -> (
        messages: [InferenceMessage],
        tools: [ToolSchema],
        options: InferenceOptions,
        instructions: String?
    ) {
        let (agentInstructions, conversation) = splitInstructions(from: messages)
        let instructions = joined([baseInstructions, agentInstructions, profile?.instructions])
        let system = instructions.map { [InferenceMessage.system($0)] } ?? []

        guard let profile else {
            return (system + conversation, tools, options, instructions)
        }
        return (
            system + applyHistory(profile.history, to: conversation),
            profile.toolFilter.apply(to: tools),
            profile.generation.merging(into: options),
            instructions
        )
    }

    /// Applies the policy up to the current user message and keeps the turn
    /// that this message started whole.
    private static func applyHistory(
        _ policy: ProfileHistoryPolicy,
        to conversation: [InferenceMessage]
    ) -> [InferenceMessage] {
        guard let current = conversation.lastIndex(where: { $0.role == .user }) else {
            return policy.apply(to: conversation)
        }
        let history = policy.apply(to: Array(conversation[...current]))
        // Only a limit of zero can drop the current user message.
        return (history.isEmpty ? [conversation[current]] : history) + conversation[(current + 1)...]
    }

    /// Separates a leading system message from the conversation after it.
    static func splitInstructions(
        from messages: [InferenceMessage]
    ) -> (instructions: String?, conversation: [InferenceMessage]) {
        guard let first = messages.first, first.role == .system else {
            return (nil, messages)
        }
        return (joined([first.content]), Array(messages.dropFirst()))
    }

    private static func joined(_ parts: [String?]) -> String? {
        let texts = parts
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return texts.isEmpty ? nil : texts.joined(separator: "\n\n")
    }
}

// MARK: - Names before 0.7

// `unavailable`, not `deprecated`: a deprecated alias would still make Apple's
// type of the same name ambiguous in files that import both modules.
//
// `Profile` and `DynamicProfile` have no alias at all. Apple's are members of
// `LanguageModelSession.DynamicProfile`, and even an unavailable alias here
// hides them in the declarations of types that conform to it, such as
// `var body: some DynamicProfile`.

/// Renamed to ``AgentInstructions``. FoundationModels has its own
/// `DynamicInstructions`.
@available(*, unavailable, renamed: "AgentInstructions")
public typealias DynamicInstructions = AgentInstructions
