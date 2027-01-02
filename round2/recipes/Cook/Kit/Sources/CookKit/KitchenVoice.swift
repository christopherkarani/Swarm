import Foundation
import Swarm
import Synchronization

/// Ears and a mouth for a kitchen, around the real ones. Give it to a `VoiceChat` as both.
///
/// - It can call out something by itself, such as that a timer ended, without talking over an answer.
/// - It falls silent at the first "stop" or "next", and also when it was just reading that very word aloud.
/// - It doesn't take its own voice for the person.
public final class KitchenVoice: Ears, Mouth, Sendable {
    private struct State {
        var speaking = false
        var silentSince = Date.distantPast
        /// What was said lately, to know its own voice by.
        var lately: [[String]] = []
        /// Until then the person has the word.
        var floor = Date.distantPast
        /// Whether what is heard now may be its own voice.
        var suspect = false
        /// Goes up when the chat wants silence, so a sentence that still waits is dropped.
        var stops = 0
    }

    private let state = Mutex(State())
    private let ears: any Ears
    private let mouth: any Mouth
    private let opening: @Sendable () async -> String?
    private let hearing: @Sendable (String) -> Void

    /// - Parameters:
    ///   - opening: What to say once it listens.
    ///   - hearing: The person's words so far, for the screen.
    public init(ears: any Ears, mouth: any Mouth, opening: @escaping @Sendable () async -> String? = { nil }, hearing: @escaping @Sendable (String) -> Void = { _ in }) {
        self.ears = ears
        self.mouth = mouth
        self.opening = opening
        self.hearing = hearing
    }

    // MARK: Mouth

    public func say(_ text: String) async throws -> String {
        let stops = state.withLock { $0.stops }
        return try await speak(text) { $0.stops != stops }
    }

    public func stop() {
        state.withLock { $0.stops += 1 }
        mouth.stop()
    }

    /// Says this as soon as nobody is talking. Returns what was said of it.
    @discardableResult
    public func callOut(_ text: String) async throws -> String { try await speak(text) { _ in false } }

    private func speak(_ text: String, unless isOver: (State) -> Bool) async throws -> String {
        while true {
            let mayBegin: Bool? = state.withLock { state in
                if isOver(state) { return nil }
                guard !state.speaking, state.floor <= Date() else { return false }
                state.speaking = true
                state.lately = state.lately.suffix(3) + [words(text)]
                return true
            }
            guard let mayBegin else { return "" }
            if mayBegin { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        defer { state.withLock { $0.speaking = false; $0.silentSince = Date() } }
        return try await mouth.say(text)
    }

    // MARK: Ears

    public func listen() async throws -> AsyncThrowingStream<Heard, any Error> {
        let heard = try await ears.listen()
        let (stream, send) = AsyncThrowingStream.makeStream(of: Heard.self)
        let greeting = Task { if let text = await opening() { try await callOut(text) } }
        let reading = Task {
            do {
                // Only whole sentences go on. The chat would otherwise judge the pieces a second time, and takes "next" for its
                // own voice when the step it reads has that word.
                for try await one in heard { if let text = take(one) { send.yield(.all(text)) } }
                send.finish()
            } catch { send.finish(throwing: error) }
        }
        send.onTermination = { _ in greeting.cancel(); reading.cancel() }
        return stream
    }

    /// Returns what the person said, once it is all said.
    private func take(_ heard: Heard) -> String? {
        switch heard {
        case .began:
            state.withLock { $0.suspect = $0.speaking || Date().timeIntervalSince($0.silentSince) < 0.8 }
            return nil
        case .part(let text):
            let interrupts = state.withLock { state -> Bool? in
                if state.speaking { state.suspect = true }
                let all = words(text)
                // One unknown word could be a cough, or the beginning of its own sentence.
                guard !isOwn(all, state), all.count > 1 || command(text) != nil && !(state.suspect && state.lately.joined().contains(all.first ?? "")) else { return nil }
                // The end may never come, such as when the words turn out to be nothing.
                state.floor = Date(timeIntervalSinceNow: 3)
                return state.speaking
            }
            guard let interrupts else { return nil }
            if interrupts { mouth.stop() }
            hearing(text)
            return nil
        case .all(let text):
            return state.withLock { state in
                defer { state.suspect = false }
                let all = words(text)
                guard !all.isEmpty, !isOwn(all, state), !(state.speaking && all.count == 1 && command(text) == nil) else {
                    state.floor = .distantPast
                    return nil
                }
                // Long enough for the chat to drop the rest of the old answer.
                state.floor = Date(timeIntervalSinceNow: 0.1)
                return text
            }
        }
    }

    /// Whether these words are its own: most of them, in the same order, were just said. A single command is the person's: the
    /// microphone hears whole sentences of a voice.
    private func isOwn(_ heard: [String], _ state: State) -> Bool {
        guard state.suspect, !heard.isEmpty else { return false }
        if heard.count == 1 { return command(heard[0]) == nil && state.lately.joined().contains(heard[0]) }
        let most = state.lately.map { Self.common(heard, $0) }.max() ?? 0
        return Double(most) >= 0.75 * Double(heard.count)
    }

    /// How many words two sentences share in the same order.
    private static func common(_ one: [String], _ other: [String]) -> Int {
        var row = Array(repeating: 0, count: other.count + 1)
        for word in one {
            var corner = 0
            for index in other.indices {
                let above = row[index + 1]
                row[index + 1] = word == other[index] ? corner + 1 : max(above, row[index])
                corner = above
            }
        }
        return row[other.count]
    }
}

/// Calls out each timer that ends, until its reader is cancelled. Repeats it until the person says something.
public func ringing(_ kitchen: KitchenStore, _ voice: KitchenVoice, every seconds: Double = 20) async throws {
    while true {
        for timer in await kitchen.due(every: seconds) {
            // One that wasn't heard at all is called out again at once.
            if try await !voice.callOut(timesUp(timer)).isEmpty { try await kitchen.rang(timer.id) }
        }
        try await Task.sleep(for: .milliseconds(200))
    }
}
