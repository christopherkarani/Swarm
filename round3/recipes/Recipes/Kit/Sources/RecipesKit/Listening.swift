import Foundation
import Swarm
import Synchronization

/// Ears and a mouth that let every command through, also while the phone speaks.
///
/// `VoiceChat` ignores what sounds like its own voice. When a step says "simmer for 7 minutes", that would also swallow the
/// person's "set a timer for 7 minutes". Commands are told apart here, before that happens. What the phone says by itself is
/// never a whole command, see `withoutCommands`. Only a sentence that was cut off can look like one, and that is noticed here.
public final class Headset: Ears, Mouth {
    private struct State {
        var send: AsyncThrowingStream<Heard, any Error>.Continuation?
        var pressed: [String] = []
        /// A command ended what was being heard, so what comes next has to begin again.
        var wasEnded = false
        var isStopping = false
        /// What was said last, as far as it came, and when it ended.
        var said: (words: [String], at: Date)?
    }

    private let ears: any Ears
    private let mouth: any Mouth
    private let model: HurriedModel?
    private let state = Mutex(State())

    /// - Parameter model: Gives up its answer when a command comes, so that nobody waits for it.
    public init(ears: any Ears, mouth: any Mouth, hurrying model: HurriedModel? = nil) {
        self.ears = ears
        self.mouth = mouth
        self.model = model
    }

    // MARK: Mouth

    public func say(_ text: String) async throws -> String {
        defer { state.withLock { $0.isStopping = false } }
        let said = try await mouth.say(text)
        state.withLock { $0.said = (words(said), Date()) }
        return said
    }

    public func stop() {
        state.withLock { $0.isStopping = true }
        mouth.stop()
    }

    // MARK: Ears

    public func listen() async throws -> AsyncThrowingStream<Heard, any Error> {
        let heard = try await ears.listen()
        let (stream, send) = AsyncThrowingStream.makeStream(of: Heard.self)
        let pressed = state.withLock { state in
            defer { state.pressed = [] }
            state.send = send
            return state.pressed
        }
        for text in pressed { command(text, send) }
        let task = Task {
            do {
                for try await one in heard { await pass(one, send) }
                send.finish()
            } catch { send.finish(throwing: error) }
        }
        send.onTermination = { _ in task.cancel() }
        return stream
    }

    private func pass(_ heard: Heard, _ send: AsyncThrowingStream<Heard, any Error>.Continuation) async {
        if case .all(let text) = heard, understand(text).kind != .question {
            if await !isOwnVoice(text) { command(text, send) }
            return
        }
        let wasEnded = state.withLock { state in
            defer { state.wasEnded = false }
            return state.wasEnded
        }
        if wasEnded, heard != .began { send.yield(.began) }
        send.yield(heard)
    }

    /// Whether this is what was just said, often the beginning of a sentence that was cut off, such as "Go back" of "Go back to the pan".
    private func isOwnVoice(_ text: String) async -> Bool {
        let heard = words(text)
        // A single word is always the person's.
        guard heard.count > 1 else { return false }
        for _ in 0 ..< 100 where state.withLock({ $0.isStopping }) { try? await Task.sleep(for: .milliseconds(2)) }
        return state.withLock { state in
            guard let said = state.said, said.words == heard, Date().timeIntervalSince(said.at) < 2 else { return false }
            // Once. The same words after that are the person's.
            state.said = nil
            return true
        }
    }

    /// A tap on a button, as if it had been said. Before the microphone is ready, it waits.
    public func press(_ text: String) {
        let send = state.withLock { state in
            if state.send == nil { state.pressed.append(text) }
            return state.send
        }
        if let send { command(text, send) }
    }

    /// Call it before a conversation starts, so that presses wait for the new one.
    public func reset() { state.withLock { $0 = State() } }

    private func command(_ text: String, _ send: AsyncThrowingStream<Heard, any Error>.Continuation) {
        model?.giveUp()
        state.withLock { $0.wasEnded = true }
        // The empty one ends what was heard so far, and with it the suspicion that this is an echo.
        send.yield(.all(""))
        send.yield(.all(text))
    }
}

/// A model that stops at once when the person wants something else.
public final class HurriedModel: Model {
    private let model: any Model
    private let running = Mutex<[UUID: @Sendable () -> Void]>([:])

    public init(_ model: any Model) { self.model = model }

    public var reach: Reach { model.reach }
    public var price: Price? { model.price }
    public var holds: Int? { model.holds }
    public func tokens(in request: ModelRequest) async throws -> Int { try await model.tokens(in: request) }

    public func reply(to request: ModelRequest) async throws -> ModelReply {
        let (replies, send) = AsyncThrowingStream.makeStream(of: ModelReply.self), id = UUID()
        running.withLock { $0[id] = { send.finish(throwing: ModelError.refused("The person went on")) } }
        let asking = Task { [model] in
            do { send.yield(try await model.reply(to: request)); send.finish() } catch { send.finish(throwing: error) }
        }
        defer {
            asking.cancel()
            running.withLock { $0[id] = nil }
        }
        for try await reply in replies { return reply }
        throw CancellationError()
    }

    public func giveUp() { for end in running.withLock({ Array($0.values) }) { end() } }
}
