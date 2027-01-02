import Foundation

/// What ears hear of one utterance, in this order.
public enum Heard: Sendable, Hashable {
    /// Someone began to speak.
    case began
    /// The words so far. They may still change.
    case part(String)
    /// The person stopped speaking.
    case all(String)
}

/// Turns speech into words. `AppleEars` does it on an iPhone or a Mac.
public protocol Ears: Sendable {
    /// Listens until the reader stops.
    func listen() async throws -> AsyncThrowingStream<Heard, any Error>
}

/// Turns words into speech. `AppleMouth` does it on an iPhone or a Mac.
public protocol Mouth: Sendable {
    /// Says this, and returns what was said of it: less than all of it after ``stop()``.
    func say(_ text: String) async throws -> String
    /// Falls silent at once.
    func stop()
}

/// A chat that is spoken. It is the same chat as on the screen, with the same lines.
///
/// ```swift
/// let voice = VoiceChat(world.chat("kitchen", with: helper), ears: AppleEars(), mouth: AppleMouth(), yesBySpeech: [addToList])
/// for try await update in voice.start() { show(update) }
/// ```
///
/// Each sentence is spoken as soon as it is written. When the person talks, the agent stops, and only what they heard is
/// kept. It doesn't take its own voice for an answer.
public actor VoiceChat {
    public enum Update: Sendable, Hashable {
        case listening
        /// The person's words so far.
        case hearing(String)
        /// The person finished. An answer is being made.
        case thinking(String)
        /// Goes up with each sentence of one answer.
        case speaking(String)
        /// Needs a tap. Give the answer to ``answer(_:_:)``.
        case asking(Question)
        /// A problem that ended one answer. The conversation goes on.
        case problem(String)
        /// How long the person waited for the first sound of an answer.
        case waited(seconds: Double)
    }

    /// What it says and understands by itself. Change it for another language.
    public struct Words: Sendable {
        /// Said when an answer takes longer than `patience`.
        public var checking = "Let me check."
        public var shallI = "Shall I do this?"
        public var tap = "I need a tap on the screen for this."
        public var failed = "Sorry, that didn't work."
        public var later = "I'll come back to that later."
        /// Only exactly these count, without punctuation.
        public var yes: Set<String> = ["yes", "yes please", "yes do it", "yeah", "yep", "sure", "ok", "okay", "do it", "go ahead"]
        public var no: Set<String> = ["no", "no thanks", "no thank you", "nope", "don't", "don't do it", "stop", "cancel"]
        /// Said alone, these are always the person's, also when it is just saying the same word itself.
        public var commands: Set<String> = ["stop", "next", "back", "go back", "repeat", "again", "continue", "go on", "wait", "pause", "yes", "no", "okay", "ok"]
        public init() {}
    }

    private let chat: Chat
    private let ears: any Ears
    private let mouth: any Mouth
    private let safe: Set<String>
    private let words: Words
    private let patience: Double
    private let echo: Double

    private var send: AsyncThrowingStream<Update, any Error>.Continuation?
    private var turn: Task<Void, Never>?
    /// Goes up with every turn and every interruption, so late words of an old answer stay unsaid.
    private var number = 0
    private var question: Question?

    private var isSpeaking = false
    private var silentSince = Date.distantPast
    /// What was said out loud lately, to tell an echo from an answer.
    private var lately: [String] = []
    /// What the person heard of this answer.
    private var said = ""
    private var suspect = false

    /// - Parameters:
    ///   - yesBySpeech: Changes for which a spoken yes is enough. All others need a tap.
    ///   - patience: Seconds of silence before it says that it is checking something.
    ///   - echo: Seconds after its own voice in which what it hears may be that voice.
    public init(
        _ chat: Chat, ears: any Ears, mouth: any Mouth, yesBySpeech: [any AnyTool] = [], words: Words = Words(), patience: Double = 2, echo: Double = 0.8
    ) {
        self.chat = chat
        self.ears = ears
        self.mouth = mouth
        safe = Set(yesBySpeech.map(\.contract.name))
        self.words = words
        self.patience = patience
        self.echo = echo
    }

    /// Listens and answers until the reader stops, or ``stop()`` is called.
    public nonisolated func start() -> AsyncThrowingStream<Update, any Error> {
        let (stream, send) = AsyncThrowingStream.makeStream(of: Update.self)
        let task = Task {
            await begin(send)
            do {
                let hearing = try await ears.listen()
                send.yield(.listening)
                for try await heard in hearing { await take(heard) }
                send.finish()
            } catch is CancellationError {
                send.finish()
            } catch {
                send.finish(throwing: error)
            }
            await stop()
        }
        send.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Ends the conversation. An answer that isn't finished is kept as far as it was heard.
    public func stop() async {
        await interrupt()
        send?.finish()
        send = nil
    }

    /// Answers a question on the screen.
    public func answer(_ question: Question, _ answer: Answer) async {
        guard self.question?.id == question.id else { return }
        self.question = nil
        await interrupt()
        begin(nil) { $0.answer(question, answer) }
    }

    private func begin(_ send: AsyncThrowingStream<Update, any Error>.Continuation) { self.send = send }

    // MARK: Hearing

    private func take(_ heard: Heard) async {
        switch heard {
        case .began: suspect = mayBeEcho
        case .part(let text):
            if mayBeEcho { suspect = true }
            // One word could be a cough.
            guard !isEcho(text) else { return }
            if Self.list(text).count > 1, isSpeaking || turn != nil { await interrupt() }
            send?.yield(.hearing(text))
        case .all(let text):
            defer { suspect = false }
            if mayBeEcho { suspect = true }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !isEcho(text) else { return }
            await interrupt()
            let plain = Self.list(text).joined(separator: " ")
            if let question, question.changes.allSatisfy({ safe.contains($0.tool) }), words.yes.contains(plain) || words.no.contains(plain) {
                self.question = nil
                return begin(text) { [answer = words.yes.contains(plain) ? Answer.yes : .no] in $0.answer(question, answer) }
            }
            begin(text) { $0.send(text) }
        }
    }

    /// It speaks, or did a moment ago. The sentence that a command cut off may be heard only after the command.
    private var mayBeEcho: Bool { isSpeaking || Date().timeIntervalSince(silentSince) < echo }

    /// Whether this is its own voice. Only words that came while it spoke, or right after, can be.
    private func isEcho(_ text: String) -> Bool {
        guard suspect else { return false }
        let heard = Self.list(text), own = lately.flatMap(Self.list)
        // A microphone hears whole sentences of its own voice.
        if words.commands.contains(heard.joined(separator: " ")) { return false }
        guard heard.count > 1 else { return heard.first.map(own.contains) ?? false }
        // Words count when the one before or after them is the same too. People use the same words in another order.
        let pairs = Set(zip(own, own.dropFirst()).map { [$0, $1] })
        let same = heard.indices.count { index in
            index > 0 && pairs.contains([heard[index - 1], heard[index]]) || index + 1 < heard.count && pairs.contains([heard[index], heard[index + 1]])
        }
        return Double(same) >= 0.6 * Double(heard.count)
    }

    private static func list(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// Falls silent, and keeps of the answer only what was heard.
    private func interrupt() async {
        guard let running = turn else {
            // It was saying something by itself.
            if isSpeaking { mouth.stop() }
            while isSpeaking { try? await Task.sleep(for: .milliseconds(5)) }
            return
        }
        number += 1
        turn = nil
        mouth.stop()
        // The sentence that was cut comes back first, so `said` is right.
        while isSpeaking { await Task.yield(); try? await Task.sleep(for: .milliseconds(5)) }
        try? await chat.cut(heard: said)
        await running.value
    }

    /// Says something by itself as soon as nobody is talking, such as that a timer ended. It isn't a line of the chat.
    /// Returns what was said of it: less than all when the person talked over it.
    @discardableResult
    public func say(_ text: String) async throws -> String {
        // Someone who just spoke gets their answer first.
        while turn != nil || isSpeaking { try await Task.sleep(for: .milliseconds(20)) }
        defer { if turn == nil { send?.yield(.listening) } }
        return await say(text, counts: false)
    }

    /// Takes this as if the person had said it, such as from a button.
    public func hear(_ text: String) async { await take(.all(text)) }

    // MARK: Answering

    private func begin(_ text: String?, _ ask: @escaping @Sendable (Chat) -> AsyncThrowingStream<Chat.Update, any Error>) {
        number += 1
        said = ""
        if let text { send?.yield(.thinking(text)) }
        let mine = number, start = Date()
        turn = Task { await follow(mine, start, ask(chat)) }
    }

    private func follow(_ mine: Int, _ start: Date, _ updates: AsyncThrowingStream<Chat.Update, any Error>) async {
        let (sentences, queue) = AsyncStream.makeStream(of: (text: String, counts: Bool).self)
        let speaker = Task {
            var isFirst = true
            for await sentence in sentences {
                guard mine == number else { break }
                if isFirst { send?.yield(.waited(seconds: Date().timeIntervalSince(start))) }
                isFirst = false
                await say(sentence.text, counts: sentence.counts)
            }
        }
        let checking = Task {
            try await Task.sleep(for: .seconds(patience))
            queue.yield((words.checking, false))
        }
        var cutter = Sentences(), answer: String?
        do {
            for try await update in updates {
                switch update {
                case .text(let soFar):
                    for sentence in cutter.take(soFar) { checking.cancel(); queue.yield((sentence, true)) }
                case .done(let text):
                    checking.cancel()
                    answer = text
                    for sentence in cutter.take(text, isAll: true) { queue.yield((sentence, true)) }
                case .question(let question):
                    checking.cancel()
                    guard mine == number else { break }
                    self.question = question
                    let changes = question.changes.map(\.summary).joined(separator: ". ")
                    let isSafe = question.kind == .approve && question.changes.allSatisfy { safe.contains($0.tool) }
                    send?.yield(.asking(question))
                    queue.yield(("\(changes). \(isSafe ? words.shallI : words.tap)", false))
                case .paused:
                    checking.cancel()
                    queue.yield((words.later, false))
                }
            }
        } catch {
            checking.cancel()
            send?.yield(.problem((error as? Failure)?.problem ?? "\(error)"))
            if mine == number { queue.yield((words.failed, false)) }
        }
        checking.cancel()
        queue.finish()
        await speaker.value
        if mine == number {
            turn = nil
            send?.yield(.listening)
        } else if let answer, Self.list(answer).count > Self.list(said).count {
            // It was all written before the person spoke.
            try? await chat.note(heard: said)
        }
    }

    @discardableResult
    private func say(_ text: String, counts: Bool) async -> String {
        let plain = Sentences.spoken(text)
        guard !plain.isEmpty else { return "" }
        lately = lately.suffix(3) + [plain]
        isSpeaking = true
        send?.yield(.speaking(text))
        let heard = (try? await mouth.say(plain)) ?? ""
        isSpeaking = false
        silentSince = Date()
        if counts, !heard.isEmpty { said += (said.isEmpty ? "" : " ") + heard }
        return heard
    }
}

/// Cuts a text that grows into sentences that can be spoken.
struct Sentences {
    private var used = 0
    private var before = ""

    /// Returns the sentences that were finished since the last time.
    mutating func take(_ soFar: String, isAll: Bool = false) -> [String] {
        // It starts again, such as after a failed try. What was spoken stays spoken.
        if !soFar.hasPrefix(before) { used = min(used, soFar.commonPrefix(with: before).count) }
        before = soFar
        var found: [String] = [], now = ""
        let rest = Array(soFar.dropFirst(used))
        for (index, letter) in rest.enumerated() {
            now.append(letter)
            let isEnd = letter == "\n" || ".!?…。！？".contains(letter) && index + 1 < rest.count && (rest[index + 1].isWhitespace || "。！？".contains(letter))
            // "Dr. Kim" and "1. Milk" aren't sentences.
            guard isEnd, letter == "\n" || now.trimmingCharacters(in: .whitespaces).count > 4 else { continue }
            used += now.count
            if !now.allSatisfy(\.isWhitespace) { found.append(now.trimmingCharacters(in: .whitespacesAndNewlines)) }
            now = ""
        }
        if isAll, !now.allSatisfy(\.isWhitespace) {
            used += now.count
            found.append(now.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return found
    }

    /// Without the signs that only make sense on a screen.
    static func spoken(_ text: String) -> String {
        var text = text
        for (pattern, template) in [(#"\[([^\]]*)\]\([^)]*\)"#, "$1"), (#"https?://\S+"#, ""), (#"[*_`#>|]+"#, ""), (#"^\s*-\s+"#, "")] {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
