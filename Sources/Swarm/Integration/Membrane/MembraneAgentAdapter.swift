import Foundation
#if SWARM_INTEGRATIONS && canImport(Membrane)
import Membrane
#endif

/// Configuration for Membrane JIT tool loading and pointerization.
///
/// This is the canonical public type. When Integrations is enabled, adapters
/// map these fields onto Membrane's internal session configuration at the
/// boundary. Defaults match the live `DefaultMembraneAgentAdapter` path:
/// pointerize tool results at 400 bytes (strict4k overrides to 100).
public struct MembraneFeatureConfiguration: Sendable, Equatable {
    public static let `default` = MembraneFeatureConfiguration()

    public var jitMinToolCount: Int
    public var defaultJITLoadCount: Int
    /// Byte threshold at which tool results become pointers. Default is 400 —
    /// the value the shipped adapter path uses. Membrane's internal session
    /// type uses the same default so both sides agree.
    public var pointerThresholdBytes: Int
    public var pointerSummaryMaxChars: Int
    /// Optional provider-runtime feature policy flags keyed by namespaced identifier.
    ///
    /// Example keys:
    /// - `conduit.runtime.kv_quantization`
    /// - `conduit.runtime.attention_sinks`
    public var runtimeFeatureFlags: [String: Bool]
    /// Optional provider model allowlist used by runtime feature policy.
    public var runtimeModelAllowlist: [String]

    public init(
        jitMinToolCount: Int = 12,
        defaultJITLoadCount: Int = 6,
        pointerThresholdBytes: Int = 400,
        pointerSummaryMaxChars: Int = 240,
        runtimeFeatureFlags: [String: Bool] = [:],
        runtimeModelAllowlist: [String] = []
    ) {
        self.jitMinToolCount = max(1, jitMinToolCount)
        self.defaultJITLoadCount = max(1, defaultJITLoadCount)
        self.pointerThresholdBytes = max(1, pointerThresholdBytes)
        self.pointerSummaryMaxChars = max(0, pointerSummaryMaxChars)
        self.runtimeFeatureFlags = runtimeFeatureFlags
        self.runtimeModelAllowlist = runtimeModelAllowlist.sorted()
    }
}

public struct MembraneEnvironment: Sendable {
    public var isEnabled: Bool
    public var configuration: MembraneFeatureConfiguration
    public var adapter: (any MembraneAgentAdapter)?

    public init(
        isEnabled: Bool = true,
        configuration: MembraneFeatureConfiguration = .default,
        adapter: (any MembraneAgentAdapter)? = nil
    ) {
        self.isEnabled = isEnabled
        self.configuration = configuration
        self.adapter = adapter
    }

    public static let disabled = MembraneEnvironment(isEnabled: false)
    public static let enabled = MembraneEnvironment(isEnabled: true)
}

public struct MembranePlannedBoundary: Sendable {
    public let prompt: String
    public let toolSchemas: [ToolSchema]
    public let mode: String

    public init(prompt: String, toolSchemas: [ToolSchema], mode: String) {
        self.prompt = prompt
        self.toolSchemas = toolSchemas
        self.mode = mode
    }
}

public struct MembraneToolResultBoundary: Sendable {
    public let textForConversation: String
    public let pointerID: String?

    public init(textForConversation: String, pointerID: String? = nil) {
        self.textForConversation = textForConversation
        self.pointerID = pointerID
    }
}

public enum MembraneAgentAdapterError: Error, Sendable, Equatable {
    case unsupportedInternalTool(name: String)
    case invalidInternalToolArguments(name: String, reason: String)
}

public protocol MembraneAgentAdapter: Sendable {
    func plan(
        prompt: String,
        toolSchemas: [ToolSchema],
        profile: ContextProfile
    ) async throws -> MembranePlannedBoundary

    func transformToolResult(
        toolName: String,
        output: String,
        profile: ContextProfile
    ) async throws -> MembraneToolResultBoundary

    func handleInternalToolCall(
        name: String,
        arguments: [String: SendableValue]
    ) async throws -> String?

    /// Restores adapter-local JIT, allow-list, pointer, and usage state.
    ///
    /// Passing `nil` clears state. This does not restore Hive graph
    /// checkpoints. There is no `MembraneHive` module; Hive durable runs that
    /// need membrane state pass their own adapter on `RuntimeContext`.
    func restore(checkpointData: Data?) async throws

    /// Snapshots adapter-local JIT, allow-list, pointer, and usage state.
    ///
    /// The payload is JSON understood by ``restore(checkpointData:)``. It is
    /// not automatically written into Hive ChatGraph.
    func snapshotCheckpointData() async throws -> Data?
}

#if SWARM_INTEGRATIONS && canImport(Membrane)
/// Default Membrane adapter: JIT tool loading and pointerization.
///
/// ``restore(checkpointData:)`` and ``snapshotCheckpointData()`` persist only
/// this adapter's tool, pointer, and usage state. They are not wired into
/// Hive ChatGraph. `MembraneHive` never shipped; do not wait for it.
public actor DefaultMembraneAgentAdapter: MembraneAgentAdapter {
    public init(configuration: MembraneFeatureConfiguration = .default) {
        self.configuration = configuration

        let store = InMemoryPointerStore()
        pointerStore = store
        pointerResolver = PointerResolver(
            store: store,
            config: PointerResolverConfig(
                pointerThresholdBytes: configuration.pointerThresholdBytes,
                summaryMaxChars: configuration.pointerSummaryMaxChars
            )
        )
        toolPlan = .allowAll
    }

    public func plan(
        prompt: String,
        toolSchemas: [ToolSchema],
        profile: ContextProfile
    ) async throws -> MembranePlannedBoundary {
        let sortedSchemas = MembraneInternalTools.sortedSchemas(toolSchemas)
        availableTools = sortedSchemas
        self.profile = profile
        var selectedSchemas = sortedSchemas
        var mode = "allowAll"

        let manifests = sortedSchemas.map { ToolManifest(name: $0.name, description: $0.description) }

        // For small-context providers (strict4k), enter JIT with fewer tools to save prompt tokens.
        let effectiveMinTools = profile.preset == .strict4k ? min(4, configuration.jitMinToolCount) : configuration.jitMinToolCount
        let jitLoader = JITToolLoader(jitMinToolCount: effectiveMinTools)
        var nextPlan: ToolPlan
        nextPlan = jitLoader.plan(tools: manifests, existingPlan: toolPlan)

        switch nextPlan {
        case .allowAll:
            mode = "allowAll"
            allowListToolNames = []

        case let .allowList(toolNames):
            mode = "allowList"
            let allowSet = Set(toolNames)
            allowListToolNames = Array(allowSet).sorted()
            selectedSchemas = sortedSchemas.filter { (schema: ToolSchema) in allowSet.contains(schema.name) }

        case let .jit(index, _):
            mode = "jit"

            var loadedSet = Set(loadedToolNames)
            if loadedSet.isEmpty {
                let loadCount = profile.preset == .strict4k ? min(2, configuration.defaultJITLoadCount) : configuration.defaultJITLoadCount
                let defaults = index.map(\.name).sorted().prefix(loadCount)
                loadedSet.formUnion(defaults)
            }
            loadedToolNames = Array(loadedSet).sorted()

            nextPlan = ToolPlan.jit(normalized: index, loaded: loadedToolNames)
            let loadedNames = Set(loadedToolNames)
            selectedSchemas = sortedSchemas.filter { loadedNames.contains($0.name) }
            selectedSchemas.append(contentsOf: MembraneInternalTools.schemaSet(
                hiddenTools: sortedSchemas.filter { !loadedNames.contains($0.name) },
                profile: profile
            ))
        }

        // Pointers are created in every mode, so the model needs the tool that opens them.
        if mode != "jit", !pointerIDs.isEmpty {
            selectedSchemas.append(MembraneInternalTools.resolvePointerSchema)
        }

        toolPlan = nextPlan

        let distilledPrompt = await distillPromptIfNeeded(
            prompt: prompt,
            profile: profile,
            toolCount: toolSchemas.count
        )

        return MembranePlannedBoundary(
            prompt: distilledPrompt,
            toolSchemas: MembraneInternalTools.sortedSchemas(selectedSchemas),
            mode: mode
        )
    }

    public func transformToolResult(
        toolName: String,
        output: String,
        profile: ContextProfile = .balanced
    ) async throws -> MembraneToolResultBoundary {
        usageCounts[toolName, default: 0] += 1

        // For strict4k, force pointerization at 100 bytes instead of the default threshold.
        let effectiveThreshold = profile.preset == .strict4k ? 100 : configuration.pointerThresholdBytes
        let effectiveConfig = PointerResolverConfig(
            pointerThresholdBytes: effectiveThreshold,
            summaryMaxChars: profile.preset == .strict4k ? 120 : configuration.pointerSummaryMaxChars
        )
        let resolver = PointerResolver(store: pointerStore, config: effectiveConfig)
        let decision = try await resolver.pointerizeIfNeeded(toolName: toolName, output: output)
        switch decision {
        case let .inline(text):
            return MembraneToolResultBoundary(textForConversation: text)

        case let .pointer(pointer, replacementText):
            pointerIDs.append(pointer.id)
            pointerIDs = Array(Set(pointerIDs)).sorted()
            return MembraneToolResultBoundary(
                textForConversation: replacementText,
                pointerID: pointer.id
            )
        }
    }

    public func handleInternalToolCall(
        name: String,
        arguments: [String: SendableValue]
    ) async throws -> String? {
        guard MembraneInternalTools.isInternalTool(name) else {
            return nil
        }

        switch name {
        case MembraneInternalToolName.loadToolSchema:
            guard let toolName = arguments["tool_name"]?.stringValue, !toolName.isEmpty else {
                throw MembraneAgentAdapterError.invalidInternalToolArguments(
                    name: name,
                    reason: "Missing required string argument: tool_name"
                )
            }

            guard MembraneInternalTools.partition([toolName], in: availableTools).unknown.isEmpty else {
                return MembraneInternalTools.unknownToolReply(for: [toolName], in: availableTools, profile: profile)
            }
            loadedToolNames.append(toolName)
            loadedToolNames = Array(Set(loadedToolNames)).sorted()
            return "Loaded tool schema: \(toolName)"

        case MembraneInternalToolName.addTools:
            let names = MembraneInternalTools.parseToolNames(arguments["tool_names"])
            guard !names.isEmpty else {
                throw MembraneAgentAdapterError.invalidInternalToolArguments(
                    name: name,
                    reason: "Missing required array argument: tool_names"
                )
            }
            let (known, unknown) = MembraneInternalTools.partition(names, in: availableTools)
            loadedToolNames = Array(Set(loadedToolNames + known)).sorted()
            var replies: [String] = []
            if !known.isEmpty {
                replies.append("Added tools: \(known.sorted().joined(separator: ", "))")
            }
            if !unknown.isEmpty {
                replies.append(
                    MembraneInternalTools.unknownToolReply(for: unknown, in: availableTools, profile: profile)
                )
            }
            return replies.joined(separator: "\n")

        case MembraneInternalToolName.removeTools:
            let names = MembraneInternalTools.parseToolNames(arguments["tool_names"])
            guard !names.isEmpty else {
                throw MembraneAgentAdapterError.invalidInternalToolArguments(
                    name: name,
                    reason: "Missing required array argument: tool_names"
                )
            }
            let removals = Set(names)
            loadedToolNames.removeAll { removals.contains($0) }
            loadedToolNames.sort()
            return "Removed tools: \(names.sorted().joined(separator: ", "))"

        case MembraneInternalToolName.resolvePointer:
            guard let pointerID = arguments["pointer_id"]?.stringValue, !pointerID.isEmpty else {
                throw MembraneAgentAdapterError.invalidInternalToolArguments(
                    name: name,
                    reason: "Missing required string argument: pointer_id"
                )
            }

            let payload = try await pointerStore.resolve(pointerID: pointerID)
            if let text = String(data: payload, encoding: .utf8) {
                return text
            }
            return payload.base64EncodedString()

        default:
            throw MembraneAgentAdapterError.unsupportedInternalTool(name: name)
        }
    }

    public func restore(checkpointData: Data?) async throws {
        guard let checkpointData else {
            loadedToolNames = []
            allowListToolNames = []
            pointerIDs = []
            usageCounts = [:]
            return
        }

        let state = try JSONDecoder().decode(CheckpointState.self, from: checkpointData)
        loadedToolNames = state.loadedToolNames
        allowListToolNames = state.allowListToolNames
        pointerIDs = state.pointerIDs
        usageCounts = state.usageCounts
    }

    public func snapshotCheckpointData() async throws -> Data? {
        let state = CheckpointState(
            loadedToolNames: loadedToolNames,
            allowListToolNames: allowListToolNames,
            pointerIDs: pointerIDs,
            usageCounts: usageCounts
        )
        return try JSONEncoder().encode(state)
    }

    private let configuration: MembraneFeatureConfiguration
    /// Tools and profile of the latest plan.
    private var availableTools: [ToolSchema] = []
    private var profile: ContextProfile = .balanced
    private var loadedToolNames: [String] = []
    private var allowListToolNames: [String] = []
    private var pointerIDs: [String] = []
    private var usageCounts: [String: Int] = [:]

    private let pointerStore: InMemoryPointerStore
    private let pointerResolver: PointerResolver
    private var toolPlan: ToolPlan

    private func distillPromptIfNeeded(
        prompt: String,
        profile: ContextProfile,
        toolCount: Int
    ) async -> String {
        guard profile.preset == .strict4k, toolCount >= configuration.jitMinToolCount else {
            return prompt
        }

        let counter = PromptTokenBudgeting.counter()
        let maxTokens = profile.budget.maxInputTokens
        guard await PromptTokenBudgeting.countTokens(in: prompt, using: counter) > maxTokens else {
            return prompt
        }

        let marker = "\n\n[Membrane distilled context]\n\n"
        let markerTokens = await PromptTokenBudgeting.countTokens(in: marker, using: counter)
        if maxTokens <= markerTokens + 16 {
            return await PromptTokenBudgeting.prefix(prompt, maxTokens: maxTokens, using: counter)
        }

        let tailTokens = max(16, maxTokens / 3)
        let headTokens = max(16, maxTokens - markerTokens - tailTokens)
        let head = await PromptTokenBudgeting.prefix(prompt, maxTokens: headTokens, using: counter)
        let tail = await PromptTokenBudgeting.suffix(prompt, maxTokens: tailTokens, using: counter)

        var compacted = head + marker + tail
        if await PromptTokenBudgeting.countTokens(in: compacted, using: counter) > maxTokens {
            let overflow = await PromptTokenBudgeting.countTokens(in: compacted, using: counter) - maxTokens
            let adjustedTail = max(0, tailTokens - overflow)
            let adjustedSuffix = await PromptTokenBudgeting.suffix(
                prompt,
                maxTokens: adjustedTail,
                using: counter
            )
            compacted = head + marker + adjustedSuffix
        }

        if await PromptTokenBudgeting.countTokens(in: compacted, using: counter) <= maxTokens {
            return compacted
        }

        let adjustedHead = max(0, maxTokens - markerTokens)
        return await PromptTokenBudgeting.prefix(prompt, maxTokens: adjustedHead, using: counter) + marker
    }

    private struct CheckpointState: Codable, Sendable {
        let loadedToolNames: [String]
        let allowListToolNames: [String]
        let pointerIDs: [String]
        let usageCounts: [String: Int]
    }
}
#else
public actor DefaultMembraneAgentAdapter: MembraneAgentAdapter {
    public init(configuration _: MembraneFeatureConfiguration = .default) {}

    public func plan(
        prompt: String,
        toolSchemas: [ToolSchema],
        profile _: ContextProfile
    ) async throws -> MembranePlannedBoundary {
        MembranePlannedBoundary(prompt: prompt, toolSchemas: toolSchemas, mode: "disabled")
    }

    public func transformToolResult(
        toolName _: String,
        output: String,
        profile _: ContextProfile = .balanced
    ) async throws -> MembraneToolResultBoundary {
        MembraneToolResultBoundary(textForConversation: output)
    }

    public func handleInternalToolCall(
        name _: String,
        arguments _: [String: SendableValue]
    ) async throws -> String? {
        nil
    }

    public func restore(checkpointData _: Data?) async throws {}

    public func snapshotCheckpointData() async throws -> Data? {
        nil
    }
}
#endif
