#if canImport(FoundationModels)
import Foundation
import FoundationModels
import Synchronization

/// An Apple `LanguageModel` that gives scripted replies, so tests can run the
/// real `LanguageModelSession` on a machine without the on-device model.
@available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
struct ScriptedAppleModel: LanguageModel {
    enum Reply: Sendable {
        case text(String)
        /// One group of parallel tool calls, with arguments as JSON.
        case toolCalls([(name: String, json: String)])
        /// Text the session already received before the request fails.
        case failure(any Error, after: String = "")
    }

    /// Requests received so far and the replies left to give.
    final class Script: Sendable {
        private let state: Mutex<(replies: [Reply], requests: [LanguageModelExecutorGenerationRequest])>

        init(_ replies: [Reply]) {
            state = Mutex((replies, []))
        }

        var requests: [LanguageModelExecutorGenerationRequest] {
            state.withLock { $0.requests }
        }

        fileprivate func next(for request: LanguageModelExecutorGenerationRequest) throws -> Reply {
            try state.withLock { state in
                state.requests.append(request)
                guard !state.replies.isEmpty else { throw ScriptEnded() }
                return state.replies.removeFirst()
            }
        }
    }

    struct ScriptEnded: Error {}

    struct Executor: LanguageModelExecutor {
        typealias Model = ScriptedAppleModel

        init(configuration _: Int) {}

        func prewarm(model _: ScriptedAppleModel, transcript _: Transcript) {}

        nonisolated(nonsending) func respond(
            to request: LanguageModelExecutorGenerationRequest,
            model: ScriptedAppleModel,
            streamingInto channel: LanguageModelExecutorGenerationChannel
        ) async throws {
            switch try model.script.next(for: request) {
            case let .text(text):
                await channel.send(.response(action: .appendText(text, tokenCount: 1)))
                await channel.send(.response(action: .updateUsage(
                    input: .init(totalTokenCount: 10, cachedTokenCount: 0),
                    output: .init(totalTokenCount: 2, reasoningTokenCount: 0)
                )))
            case let .toolCalls(calls):
                let entryID = UUID().uuidString
                for (index, call) in calls.enumerated() {
                    await channel.send(.toolCalls(entryID: entryID, action: .toolCall(
                        id: "call-\(index + 1)",
                        name: call.name,
                        action: .appendArguments(call.json, tokenCount: 1)
                    )))
                }
                await channel.send(.toolCalls(entryID: entryID, action: .updateUsage(
                    input: .init(totalTokenCount: 10, cachedTokenCount: 0),
                    output: .init(totalTokenCount: 2, reasoningTokenCount: 0)
                )))
            case let .failure(error, text):
                if !text.isEmpty {
                    // With a single piece, the session reports only the error.
                    for piece in [text, " "] {
                        await channel.send(.response(action: .appendText(piece, tokenCount: 1)))
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
                throw error
            }
        }
    }

    let script: Script

    init(_ replies: Reply...) {
        script = Script(replies)
    }

    var capabilities: LanguageModelCapabilities { .init([.toolCalling, .guidedGeneration]) }
    var executorConfiguration: Int { 0 }
}

@available(macOS 27.0, iOS 27.0, visionOS 27.0, *)
@available(tvOS, unavailable)
@available(watchOS, unavailable)
extension LanguageModelExecutorGenerationRequest {
    /// Text of every `Instructions` entry the model got.
    var instructionTexts: [String] {
        transcript.compactMap { entry in
            guard case let .instructions(instructions) = entry else { return nil }
            return Self.text(of: instructions.segments)
        }
    }

    /// Text of every prompt the model got, oldest first.
    var promptTexts: [String] {
        transcript.compactMap { entry in
            guard case let .prompt(prompt) = entry else { return nil }
            return Self.text(of: prompt.segments)
        }
    }

    private static func text(of segments: [Transcript.Segment]) -> String {
        segments.compactMap { segment in
            guard case let .text(text) = segment else { return nil }
            return text.content
        }.joined()
    }
}
#endif
