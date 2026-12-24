// FoundationModelsToolBridge.swift
// Swarm Framework
//
// Bridges Swarm tool schemas to Apple FoundationModels.Tool for native tool calling.
//
// Apple's FoundationModels framework defines its own `Tool` protocol. Swarm also
// exposes a public `Tool` protocol for agent tools. These types intentionally share
// a short name but live in different modules. This bridge always refers to
// `FoundationModels.Tool` explicitly to avoid the compile-time clash engineers hit
// when importing both Swarm and FoundationModels in the same file.

import Foundation

#if canImport(FoundationModels)
import FoundationModels

/// Per-turn store of tool calls captured from Foundation Models.
///
/// When a tool throws, Apple reverts the transcript of the turn. The store
/// therefore reads the model's whole `Transcript.ToolCalls` group while a tool
/// is still running, so no parallel call is lost.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
actor FoundationModelsToolCaptureStore {
    private var calls: [InferenceResponse.ParsedToolCall] = []
    private weak var session: LanguageModelSession?
    private var startCount = 0

    /// Calls and accompanying text of the group being captured, once Apple's
    /// transcript showed it.
    private(set) var wave: FoundationModelsToolBridge.FirstWave?

    /// Call before the turn starts: later transcript entries belong to it.
    func attach(_ session: LanguageModelSession) {
        self.session = session
        startCount = session.transcript.count
    }

    /// Records one call.
    ///
    /// - Returns: False when the transcript does not show the whole group yet.
    @discardableResult
    func record(_ call: InferenceResponse.ParsedToolCall) -> Bool {
        calls.append(call)
        if let session,
           let current = FoundationModelsToolBridge.firstWave(
               from: Array(session.transcript.dropFirst(startCount))
           ),
           !current.calls.isEmpty
        {
            wave = current
        }
        return wave != nil
    }

    func snapshot() -> [InferenceResponse.ParsedToolCall] {
        calls
    }
}

/// Thrown from a capture tool to end Apple's turn, so Swarm can run the tools.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
struct FoundationModelsToolCaptureError: Error, Sendable {
    let toolCall: InferenceResponse.ParsedToolCall
}

/// A dynamic FoundationModels tool backed by a Swarm `ToolSchema`.
///
/// Uses guided generation (`GenerationSchema`) for argument typing instead of
/// prompt-injected JSON envelopes. Arguments are always `GeneratedContent` so
/// any Swarm schema can be represented without per-tool `@Generable` types.
///
/// `call(arguments:)` records the call and always throws. Returning a
/// placeholder instead would make the model answer it or call more tools, and
/// with a required tool call the turn would never end.
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
struct FoundationModelsCaptureTool: FoundationModels.Tool {
    typealias Arguments = GeneratedContent
    typealias Output = String

    /// Time for sibling calls to be recorded when the transcript does not show
    /// their group.
    private static let siblingGracePeriod = Duration.milliseconds(50)

    let name: String
    let description: String
    let parameters: GenerationSchema
    let store: FoundationModelsToolCaptureStore
    var includesSchemaInInstructions: Bool { true }

    func call(arguments: GeneratedContent) async throws -> String {
        let parsed = InferenceResponse.ParsedToolCall(
            id: UUID().uuidString,
            name: name,
            arguments: FoundationModelsSchemaConversion.argumentDictionary(from: arguments)
        )
        if await !store.record(parsed) {
            try await Task.sleep(for: Self.siblingGracePeriod)
        }
        throw FoundationModelsToolCaptureError(toolCall: parsed)
    }
}

@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
enum FoundationModelsToolBridge {
    /// Builds native Foundation Models tools from Swarm schemas.
    ///
    /// - Parameters:
    ///   - tools: Swarm provider-facing tool schemas.
    ///   - store: Per-turn capture store shared by every returned tool.
    /// - Returns: Type-erased FoundationModels tools ready for `LanguageModelSession`.
    static func makeCaptureTools(
        from tools: [ToolSchema],
        store: FoundationModelsToolCaptureStore
    ) throws -> [any FoundationModels.Tool] {
        try tools.map { schema in
            let parameters = try FoundationModelsSchemaConversion.argumentSchema(for: schema)
            return FoundationModelsCaptureTool(
                name: schema.name,
                description: schema.description,
                parameters: parameters,
                store: store
            )
        }
    }

    /// Builds an inference response from captured calls and this turn's transcript.
    ///
    /// Policy:
    /// - Prefer the first non-empty `Transcript.toolCalls` group of the turn
    ///   (Apple's request order). Empty groups before it are skipped.
    /// - Then the group the store saw while a tool ran. Apple drops the group
    ///   from the transcript when the tool throws.
    /// - Then the single calls in the store, unless the transcript has a
    ///   `toolCalls` marker.
    /// - Then the call carried by `error`.
    /// - Carry assistant text that appeared **before** the first tool-call
    ///   marker. Discard later `response` text.
    static func inferenceResponse(
        store: FoundationModelsToolCaptureStore,
        turnEntries: [Transcript.Entry],
        error: Error? = nil
    ) async -> InferenceResponse? {
        let stored = await store.snapshot()
        let wave = await store.wave
        let fromTranscript = firstWave(from: turnEntries)
        let calls: [InferenceResponse.ParsedToolCall]
        let accompanying: String?

        if let fromTranscript, !fromTranscript.calls.isEmpty {
            calls = fromTranscript.calls
            accompanying = fromTranscript.accompanyingContent
        } else if let wave {
            calls = wave.calls
            accompanying = wave.accompanyingContent
        } else if fromTranscript == nil, !stored.isEmpty {
            calls = stored
            accompanying = nil
        } else if let error, let thrown = inferenceResponse(from: error) {
            return thrown
        } else {
            return nil
        }

        let trimmed = accompanying?.trimmingCharacters(in: .whitespacesAndNewlines)
        return InferenceResponse(
            content: (trimmed?.isEmpty == false) ? trimmed : nil,
            toolCalls: calls,
            finishReason: .toolCall
        )
    }

    /// Extracts a Swarm tool-call response from a Foundation Models error, if present.
    static func inferenceResponse(from error: Error) -> InferenceResponse? {
        if let capture = error as? FoundationModelsToolCaptureError {
            return InferenceResponse(
                content: nil,
                toolCalls: [capture.toolCall],
                finishReason: .toolCall
            )
        }

        if let toolCallError = error as? LanguageModelSession.ToolCallError,
           let capture = toolCallError.underlyingError as? FoundationModelsToolCaptureError
        {
            return InferenceResponse(
                content: nil,
                toolCalls: [capture.toolCall],
                finishReason: .toolCall
            )
        }

        // Walk a single level of wrapping for resilience across SDK revisions.
        let nsError = error as NSError
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return inferenceResponse(from: underlying)
        }

        return nil
    }

    // MARK: - Transcript first wave

    struct FirstWave: Sendable {
        var accompanyingContent: String?
        var calls: [InferenceResponse.ParsedToolCall]
    }

    static func firstWave(from entries: [Transcript.Entry]) -> FirstWave? {
        var accompanying: [String] = []
        var sawToolCalls = false
        entryLoop: for entry in entries {
            switch entry {
            case let .response(response):
                if sawToolCalls {
                    // The model went on after the calls. Do not treat later
                    // tool groups as the first wave.
                    break entryLoop
                }
                let text = FoundationModelsNativeTranscriptMapper.concatenatedText(response.segments)
                if !text.isEmpty {
                    accompanying.append(text)
                }
            case let .toolCalls(calls):
                sawToolCalls = true
                let parsed = calls.map { call in
                    InferenceResponse.ParsedToolCall(
                        id: call.id,
                        name: call.toolName,
                        arguments: FoundationModelsSchemaConversion.argumentDictionary(from: call.arguments)
                    )
                }
                if !parsed.isEmpty {
                    let joined = accompanying.joined(separator: "\n")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return FirstWave(
                        accompanyingContent: joined.isEmpty ? nil : joined,
                        calls: parsed
                    )
                }
            default:
                continue
            }
        }
        guard sawToolCalls else {
            return nil
        }
        let joined = accompanying.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return FirstWave(
            accompanyingContent: joined.isEmpty ? nil : joined,
            calls: []
        )
    }
}
#endif
