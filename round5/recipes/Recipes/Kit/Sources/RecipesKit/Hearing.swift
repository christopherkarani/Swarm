import Foundation
import Swarm
import Synchronization

/// A model that never keeps the cook waiting: it gives up after a few seconds, or as soon as a command is heard.
/// The agent then goes on without it.
public final class QuickModel: Model {
    private struct State {
        var waiting: [UUID: @Sendable () -> Void] = [:]
        var refusesUntil = Date.distantPast
    }

    private let base: any Model
    private let seconds: Double
    private let state = Mutex(State())

    public init(_ base: any Model, seconds: Double = 6) {
        self.base = base
        self.seconds = seconds
    }

    public var reach: Reach { base.reach }
    public var price: Price? { base.price }
    public var holds: Int? { base.holds }
    public func tokens(in request: ModelRequest) async throws -> Int { try await base.tokens(in: request) }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        let (replies, send) = AsyncThrowingStream.makeStream(of: ModelReply.self)
        let id = UUID(), late = ModelError.refused("There was no time for this")
        let isRefused = state.withLock { state in
            if state.refusesUntil > Date() { return true }
            state.waiting[id] = { send.finish(throwing: late) }
            return false
        }
        if isRefused { throw late }
        let asking = Task { [base] in
            // Any failure is final: Swarm would try a busy model again, and that takes longer than someone who cooks can wait.
            do { send.yield(try await base.reply(to: request)) } catch { send.finish(throwing: ModelError.refused("\(error)")) }
        }
        let clock = Task { [seconds] in
            try await Task.sleep(for: .seconds(seconds))
            send.finish(throwing: late)
        }
        defer {
            asking.cancel()
            clock.cancel()
            state.withLock { $0.waiting[id] = nil }
        }
        for try await reply in replies { return reply }
        throw CancellationError()
    }

    /// Ends what is being asked. For a moment nothing new begins either: the question before a command may just be on its way.
    public func giveUp() {
        let waiting = state.withLock { state in
            state.refusesUntil = Date(timeIntervalSinceNow: 1)
            return Array(state.waiting.values)
        }
        for end in waiting { end() }
    }

    public func allow() { state.withLock { $0.refusesUntil = .distantPast } }
}

/// Ears and a mouth for cooking. They read the current step when the conversation begins, and turn every way to say a
/// command into plain words that `VoiceChat` always takes for the person's, also while it speaks.
public final class CookVoice: Ears, Mouth {
    private struct State {
        var isSpeaking = false
        var silentSince = Date.distantPast
        /// What was said out loud lately.
        var lately: [String] = []
    }

    private let ears: any Ears
    private let mouth: any Mouth
    private let model: QuickModel
    private let state = Mutex(State())

    public init(ears: any Ears, mouth: any Mouth, model: QuickModel) {
        self.ears = ears
        self.mouth = mouth
        self.model = model
    }

    public func listen() async throws -> AsyncThrowingStream<Heard, any Error> {
        let heard = try await ears.listen()
        let (stream, send) = AsyncThrowingStream.makeStream(of: Heard.self)
        send.yield(.all("repeat"))
        let passing = Task { [self] in
            do {
                for try await one in heard {
                    switch one {
                    case .began: send.yield(one)
                    case .part(let text): if !isOwn(text) { send.yield(one) }
                    case .all(let text):
                        if let command = plainCommand(text) {
                            model.giveUp()
                            send.yield(.all(command))
                        } else if !isOwn(text) {
                            model.allow()
                            send.yield(one)
                        }
                    }
                }
                send.finish()
            } catch { send.finish(throwing: error) }
        }
        send.onTermination = { _ in passing.cancel() }
        return stream
    }

    /// The end of a sentence that a command cut off can still be on its way through the microphone. `VoiceChat` takes
    /// that for the person, because the command just before it was.
    private func isOwn(_ text: String) -> Bool {
        let (isNear, said) = state.withLock { ($0.isSpeaking || Date().timeIntervalSince($0.silentSince) < 2, $0.lately) }
        guard isNear else { return false }
        return " \(said.flatMap(Words.list).joined(separator: " ")) ".contains(" \(Words.list(text).joined(separator: " ")) ")
    }

    public func say(_ text: String) async throws -> String {
        state.withLock { $0.isSpeaking = true; $0.lately = $0.lately.suffix(3) + [text] }
        defer { state.withLock { $0.isSpeaking = false; $0.silentSince = Date() } }
        return try await mouth.say(text)
    }

    public func stop() { mouth.stop() }
}

/// What the voice says by itself.
public let cookWords: VoiceChat.Words = {
    var words = VoiceChat.Words()
    words.commands = alwaysHeard
    words.checking = "Let me look."
    words.failed = "Sorry, that didn't work. Please say it again."
    return words
}()
