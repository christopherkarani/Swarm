import Foundation
import Swarm

/// Ears and a mouth for tests, without sound. The mouth needs time for every word, so a person can talk over it.
///
/// ```swift
/// let person = VoiceStandIn()
/// let voice = VoiceChat(chat, ears: person, mouth: person)
/// let running = Task { for try await _ in voice.start() {} }
/// person.says("What is on today?")
/// try await person.waits(for: "Museum")
/// ```
public final class VoiceStandIn: Ears, Mouth, Sendable {
    private struct State {
        var send: AsyncThrowingStream<Heard, any Error>.Continuation?
        var waiting: [Heard] = []
        var spoken: [String] = []
        var isStopped = false
        var echoes = false
    }

    private let state = Locked(State())
    private let wordSeconds: Double

    /// - Parameter wordSeconds: How long one word takes.
    public init(wordSeconds: Double = 0.01) { self.wordSeconds = wordSeconds }

    /// Everything the agent said out loud, as far as it came.
    public var spoken: [String] { state.with { $0.spoken } }

    /// The person says this, word by word.
    public func says(_ text: String) {
        hear(.began)
        let words = text.split(separator: " ")
        for count in 1 ..< max(words.count, 1) { hear(.part(words.prefix(count).joined(separator: " "))) }
        hear(.all(text))
    }

    /// From now on the microphone also hears the agent's own voice.
    public func hearsItself() { state.with { $0.echoes = true } }

    private func hear(_ heard: Heard) {
        state.with { state in
            if let send = state.send { send.yield(heard) } else { state.waiting.append(heard) }
        }
    }

    public func listen() -> AsyncThrowingStream<Heard, any Error> {
        let (stream, send) = AsyncThrowingStream.makeStream(of: Heard.self)
        state.with { state in
            state.send = send
            for heard in state.waiting { send.yield(heard) }
            state.waiting = []
        }
        return stream
    }

    public func say(_ text: String) async -> String {
        state.with { $0.isStopped = false; $0.spoken.append("") }
        let echoes = state.with { $0.echoes }
        if echoes { hear(.began) }
        var said: [Substring] = []
        for word in text.split(separator: " ") {
            try? await Task.sleep(for: .seconds(wordSeconds))
            if state.with({ $0.isStopped }) { break }
            said.append(word)
            let soFar = said.joined(separator: " ")
            state.with { $0.spoken[$0.spoken.count - 1] = soFar }
            if echoes { hear(.part(soFar)) }
        }
        if echoes { hear(.all(said.joined(separator: " "))) }
        return said.joined(separator: " ")
    }

    public func stop() { state.with { $0.isStopped = true } }

    /// Waits until the agent has said this.
    public func waits(for text: String, seconds: Double = 10) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !spoken.joined(separator: " ").contains(text) {
            guard Date() < end else { throw Failure(problem: "“\(text)” was never said. It said: \(spoken)") }
            try await Task.sleep(for: .milliseconds(3))
        }
    }
}
