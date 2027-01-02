import Foundation
import Logging
import Swarm
import SwarmServer

/// Answers people on messaging services with a chat agent, on a server.
///
/// ```swift
/// let telegram = Telegram(token: environment["TELEGRAM_TOKEN"]!)
/// try await Bots(world, on: [telegram], agent: shopHelper, owner: "telegram:1001").run()
/// ```
///
/// Every message gets one answer, also when the process is stopped at any moment and started again. The owner decides
/// about changes with buttons in their own chat, and can answer a customer in the agent's place.
public struct Bots: Sendable {
    /// What the bot says by itself. Change it for another language or tone.
    public struct Words: Sendable {
        public var hello = "Hello! How can I help?"
        public var asked = "I've asked about that. I'll write as soon as there's an answer."
        public var failed = "Sorry, something went wrong with that. Please try again, or ask in another way."
        public var noVoice = "I can't listen to voice notes yet. Please write it."
        public var tooManyToday = "That's as many messages as I take in a day. Please write again tomorrow."
        public var overBudget = "I can't answer any more this month."
        public var tooLong = "Something is missing in that message. Please send it again."
        public var yes = "Yes", no = "No"
        public var didHappen = "It did", didNot = "It didn't"
        public var wants = "wants this. OK?"
        public var mayHaveHappened = "This was cut off. Did it happen?"
        public var didNotWork = "That didn't work"
        public var settled = "Already settled"
        public var takeOver = "Answer myself"
        public var taken = "You're now writing to"
        public var giveBack = "Everything you write here goes to them. /done gives the chat back to me."
        public var givenBack = "I'm answering again."
        public var noChats = "Nobody has written yet."
        public var chats = "Who do you want to answer yourself?"
        /// Saying exactly this does the same as `/delete`.
        public var deletePhrase = "Delete my data"
        public var deleteQuestion = "This deletes our whole chat and everything I remember about you, for good."
        public var deleteYes = "Delete it", deleteNo = "Keep it"
        public var deleted = "Everything is deleted.", kept = "Nothing was deleted."
        public init() {}
    }

    private let world: World
    private let messengers: [String: any Messenger]
    private let agent: Agent<Message, String>
    private let owner: Person?
    private let words: Words
    private let listening: Listening?
    private let worker: Worker
    private let logger: Logger
    private let leaseSeconds: Double
    private let phone: Phone?
    private let port: Int
    private let listeningOn: @Sendable (Int) -> Void

    /// - Parameters:
    ///   - messengers: One of each service.
    ///   - agent: Answers everyone.
    ///   - others: More agents whose runs this process carries on.
    ///   - owner: Such as `telegram:1001`. Is asked about every change, unless `World.asking` names someone for it.
    ///     Use `.asking(tool, of: .whoeverAsks)` for changes that customers decide themselves. Without an owner, each person
    ///     decides about their own.
    ///   - phone: Also answers calls.
    ///   - listening: Writes down voice notes.
    ///   - port: Where calls from ``WhatsApp`` and for ``Phone`` arrive, as plain HTTP. Put something in front of it that
    ///     speaks HTTPS. `/health` there says that the bot runs.
    ///
    /// Without `World.limiting`, a person may send 50 messages a day, and all answers may cost 20 dollars a month
    /// if the models have a price.
    public init(
        _ world: World, on messengers: [any Messenger], agent: Agent<Message, String>, others: [any AnyAgent] = [], owner: Person? = nil,
        phone: Phone? = nil, words: Words = Words(), listening: Listening? = nil, port: Int = 8080, logger: Logger = Logger(label: "swarm.bots")
    ) {
        self.init(world, on: messengers, agent: agent, others: others, owner: owner, phone: phone, words: words, listening: listening, port: port, logger: logger, leaseSeconds: 12, checkingEvery: 0.5)
    }

    package init(
        _ world: World, on messengers: [any Messenger], agent: Agent<Message, String>, others: [any AnyAgent] = [], owner: Person? = nil,
        phone: Phone? = nil, words: Words = Words(), listening: Listening? = nil, port: Int = 8080, logger: Logger = Logger(label: "swarm.bots"), leaseSeconds: Double,
        checkingEvery: Double, listeningOn: @escaping @Sendable (Int) -> Void = { _ in }
    ) {
        self.phone = phone
        self.port = port
        self.listeningOn = listeningOn
        let messengers = messengers + (phone == nil ? [] : [PhoneChats()])
        var world = world
        if let owner { world = world.askingUnlessSaid(owner) }
        world.limits.messagesPerDay = world.limits.messagesPerDay ?? 50
        // A model of your own has no price, and costs nothing for each answer.
        if world.knowsPrices { world.limits.dollarsPerMonth = world.limits.dollarsPerMonth ?? 20 }
        let all = Dictionary(messengers.map { ($0.name, $0) }) { first, _ in first }
        world = world.previewing { run, text in
            guard let turn = run.chat, turn.number > 0, let (service, chat) = Self.split(turn.chat), let messenger = all[service] else { return }
            Task { await messenger.preview(text, in: chat, turn: turn.number) }
        }
        self.world = world
        self.messengers = all
        self.agent = agent
        self.owner = owner
        self.words = words
        self.listening = listening
        self.logger = logger
        self.leaseSeconds = leaseSeconds
        worker = Worker(world, agents: [agent] + others, checkingEvery: checkingEvery, logger: logger)
    }

    /// Receives, answers and delivers until SIGTERM, SIGINT or until the task is cancelled.
    public func run() async throws {
        let problems = world.check(agent)
        if !problems.isEmpty {
            // Also in the log: a test that runs the bot in a task of its own would never see the error.
            logger.error("The bot can't start: \(Problems(problems))")
            throw Problems(problems)
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for messenger in messengers.values { group.addTask { try await connect(messenger) } }
            if phone != nil || messengers.values.contains(where: { $0 is any WebMessenger }) { group.addTask { try await serve() } }
            group.addTask { try await worker.run(); throw CancellationError() }
            do { try await group.next() } catch {
                worker.stop()
                group.cancelAll()
                while let _ = await group.nextResult() {}
                if !(error is CancellationError) { throw error }
            }
        }
    }

    private static func split(_ chat: String) -> (String, String)? {
        guard let colon = chat.firstIndex(of: ":") else { return nil }
        return (String(chat[..<colon]), String(chat[chat.index(after: colon)...]))
    }

    /// Every process takes calls. Saving the same message twice is harmless.
    private func serve() async throws {
        let (calls, begin) = AsyncStream.makeStream(of: (@Sendable () async -> Void).self)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await withDiscardingTaskGroup { group in for await call in calls { group.addTask { await call() } } } }
            group.addTask {
                try await WebServer(port: port, logger: logger) { request in await answer(request) { begin.yield($0) } }.run(ready: listeningOn)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func answer(_ request: WebRequest, _ background: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void) async -> WebReply {
        if request.path == "/health" { return WebReply(200, "ok") }
        if request.path == "/phone", let phone { return await phone.answer(request, world, agent, logger, background) }
        guard let messenger = messengers.values.lazy.compactMap({ $0 as? any WebMessenger }).first(where: { $0.path == request.path }) else { return WebReply(404) }
        return await messenger.answer(request) { arrival in
            // The service waits only some seconds, and sends it again.
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await take(arrival, from: messenger) }
                group.addTask { try await Task.sleep(for: .seconds(20)); throw NotDelivered.later(1, "too slow") }
                defer { group.cancelAll() }
                try await group.next()
            }
        }
    }

    // MARK: Who can be written to

    /// Which two hours, counted from 1970. Totals can be added to by several processes at once, and a time couldn't.
    private func wroteKey(_ messenger: any Messenger, _ chat: String, _ ago: Int) -> String {
        "wrote \(Self.mark("\(messenger.name):\(chat)")) \(Int(world.now().timeIntervalSince1970 / 7200) - ago)"
    }

    private func unasked(_ messenger: any Messenger, _ chat: String, adding: Double = 0) async throws -> Double {
        try await world.chats.count("unasked \(Self.mark("\(messenger.name):\(chat)"))", adding: adding)
    }

    /// Up to two hours too careful, as the message still has to get there.
    private func canWrite(_ messenger: any Messenger, _ chat: String) async throws -> Bool {
        guard let hours = (messenger as? any WebMessenger)?.hours else { return true }
        for ago in 0 ..< max(Int(hours / 2), 1) where try await world.chats.count(wroteKey(messenger, chat, ago), adding: 0) > 0 { return true }
        return false
    }

    /// Notes that someone wrote. Questions that came while they couldn't be written to are asked now.
    private func wrote(_ messenger: any Messenger, _ chat: String, _ person: Person) async throws {
        guard messenger is any WebMessenger else { return }
        _ = try await world.chats.count(wroteKey(messenger, chat, 0), adding: 1)
        let waiting = try await unasked(messenger, chat)
        guard waiting > 0 else { return }
        try await askAgain(messenger, chat, person)
        _ = try await unasked(messenger, chat, adding: -waiting)
    }

    /// Asks someone to write first.
    private func knock(_ messenger: any Messenger, _ chat: String) async throws {
        if try await (messenger as? any WebMessenger)?.knock(chat) != true {
            logger.warning("Someone didn't write for a day, so \(messenger.name) takes no message for them until they do. Set a template")
        }
    }

    private func askAgain(_ messenger: any Messenger, _ chat: String, _ person: Person) async throws {
        for question in try await world.questions(for: person, limit: 10) {
            let from = try await world.store.load(question.run)?.chat?.chat, state = if let from { try await world.chats.chat(from) } else { ChatState?.none }
            try await messenger.send(text(question, state.flatMap { $0.person == person ? nil : $0.name ?? $0.person.id }), to: chat, buttons: buttons(question, state))
        }
    }

    /// Only one process talks to a service at a time. The others take over when it is gone.
    private func connect(_ messenger: any Messenger) async throws {
        let name = "bot_\(messenger.name)_\(FileStore.safe(messenger.account))"
        while true {
            try Task.checkCancellation()
            let did: Void? = try await world.alone(name, for: leaseSeconds) {
                logger.info("Connected to \(messenger.name)")
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask { try await messenger.receive { try await take($0, from: messenger) } }
                    group.addTask { try await deliver(on: messenger) }
                    defer { group.cancelAll() }
                    try await group.next()
                }
            }
            if did == nil { try await Task.sleep(for: .seconds(leaseSeconds / 4)) }
        }
    }

    // MARK: Arriving

    private func take(_ arrival: Arrival, from messenger: any Messenger) async throws {
        var wait = 0.5
        while true {
            do {
                switch arrival {
                case .message(let message): return try await take(message, from: messenger)
                case .press(let press): return try await take(press, from: messenger)
                case .stop(let chat, let turn):
                    if let state = try await world.chats.chat("\(messenger.name):\(chat)"), state.turn == turn { world.cut(World.run(state.id, turn)) }
                    return
                }
            } catch NotDelivered.never(let why) {
                return logger.info("Can't write to someone on \(messenger.name): \(why)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The store is away, most likely. The service keeps the rest meanwhile.
                logger.error("Can't take a message from \(messenger.name) yet: \(error)")
                try await Task.sleep(for: .seconds(wait))
                wait = min(wait * 2, 30)
            }
        }
    }

    private func take(_ message: Received, from messenger: any Messenger) async throws {
        let person = Person("\(messenger.name):\(message.person)"), chat = "\(messenger.name):\(message.chat)"
        func say(_ text: String, _ buttons: [[Button]] = []) async throws { try await messenger.send(text, to: message.chat, buttons: buttons) }

        try await wrote(messenger, message.chat, person)
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch text.lowercased() {
        case "/questions": return try await askAgain(messenger, message.chat, person)
        case "/start": return try await say(words.hello)
        // What to write as `owner:`.
        case "/id": return try await say("\(person)")
        case "/delete", words.deletePhrase.lowercased(): return try await say(words.deleteQuestion, [[Button(label: words.deleteYes, data: "delete"), Button(label: words.deleteNo, data: "keep")]])
        case "/chats" where person == owner:
            let chats = try await world.chats.chats(on: messenger.name, undelivered: false, limit: 20).filter { $0.person != owner }
            if chats.isEmpty { return try await say(words.noChats) }
            return try await say(words.chats, chats.prefix(10).map { [Button(label: $0.name ?? $0.person.id, data: "take \(Self.mark($0.id))")] })
        case "/done" where person == owner:
            try await giveBack(chat)
            return try await say(words.givenBack)
        default: break
        }

        var words: String = message.text, images: [Image] = []
        do {
            let (pictures, voice) = try await loading(message)
            images = pictures
            if let voice {
                guard let listening else { return try await say(self.words.noVoice) }
                let heard = try await listening.words(voice)
                words = [words, heard].filter { !$0.isEmpty }.joined(separator: "\n")
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            logger.error("A message from \(messenger.name) can't be read: \(error)")
            return try await say(self.words.tooLong)
        }

        // The owner writes to a customer.
        if person == owner, let held = try await world.chats.chat(chat)?.holding {
            _ = try await world.chats.add(ChatLine(id: "staff \(message.id)", at: world.now(), limit: world.rules.mayReach, .staff(words)), to: held)
            return
        }
        do {
            _ = try await world.receive(Message(words, images: images), in: chat, of: agent, from: person, id: message.id, on: messenger.name, called: message.name)
        } catch let limit as ChatLimit {
            switch limit {
            case .messagesToday: try await say(self.words.tooManyToday)
            case .budgetThisMonth: try await say(self.words.overBudget)
            }
        }
    }

    /// Pictures and voice come from the service, which can be away for a moment.
    private func loading(_ message: Received) async throws -> (images: [Image], voice: Voice?) {
        for wait in [0.5, 2, 5] {
            do { return try await message.load() } catch is CancellationError { throw CancellationError() } catch { try await Task.sleep(for: .seconds(wait)) }
        }
        return try await message.load()
    }

    private func take(_ press: Press, from messenger: any Messenger) async throws {
        let person = Person("\(messenger.name):\(press.person)"), chat = "\(messenger.name):\(press.chat)"
        let parts = press.data.split(separator: " ").map(String.init)
        try await wrote(messenger, press.chat, person)
        func settle(_ text: String) async { await messenger.settle(press, showing: text) }
        switch parts.first {
        case "delete":
            try await giveBack(chat)
            try await world.forget(person)
            await settle(words.deleted)
        case "keep": await settle(words.kept)
        case "yes", "no":
            let question = try await world.questions(for: person, limit: 1000).first { Self.mark($0.id) == parts.last }
            guard let question else { return await settle("\(press.text)\n\n\(words.settled)") }
            let happened = question.kind == .didItHappen
            let result = try await world.answer(question.id, parts[0] == "yes" ? .yes : .no, by: person)
            let label = parts[0] == "yes" ? (happened ? words.didHappen : "✔ \(words.yes)") : (happened ? words.didNot : "✘ \(words.no)")
            await settle("\(press.text)\n\n\(result == .accepted ? label : words.settled)")
        case "take":
            guard person == owner else { return }
            let found = try await world.chats.chats(on: messenger.name, undelivered: false, limit: 1000).first { Self.mark($0.id) == parts.last }
            guard let found else { return await settle(words.noChats) }
            try await giveBack(chat)
            let now = world.now()
            // The owner may never have written here before.
            _ = try await world.chats.open(ChatState(id: chat, person: person, agent: agent.name, service: messenger.name))
            _ = try await world.chats.add(ChatLine(id: "holding \(press.id)", at: now, limit: .anywhere, .holding(chat: found.id)), to: chat)
            _ = try await world.chats.add(ChatLine(id: "taken \(press.id)", at: now, limit: .anywhere, .taken(by: person)), to: found.id)
            await settle("\(words.taken) \(found.name ?? found.person.id). \(words.giveBack)")
            // What was said last, so the owner knows what this is about.
            let lines = try await world.chats.lines(of: found.id, after: max(0, found.lines - 20), limit: 20).compactMap { Self.spoken($0) }
            if !lines.isEmpty { try await messenger.send(lines.suffix(6).joined(separator: "\n\n"), to: press.chat, buttons: []) }
        default: await settle(press.text)
        }
    }

    private func giveBack(_ chat: String) async throws {
        guard let held = try await world.chats.chat(chat)?.holding else { return }
        let id = UUID().uuidString, now = world.now()
        if try await world.chats.chat(held) != nil { _ = try await world.chats.add(ChatLine(id: "given \(id)", at: now, limit: .anywhere, .givenBack), to: held) }
        _ = try await world.chats.add(ChatLine(id: "holding \(id)", at: now, limit: .anywhere, .holding(chat: nil)), to: chat)
    }

    /// Short enough for a button, and the same each time.
    private static func mark(_ id: String) -> String { Fingerprint(of: id).description }

    private static func spoken(_ line: ChatLine) -> String? {
        switch line.fact {
        case .person(let message): "👤 \(message.text)"
        case .agent(let text, _): "🤖 \(text.prefix(300))"
        case .staff(let text): "💬 \(text)"
        default: nil
        }
    }

    // MARK: Leaving

    /// Delivers what the chats have to say, in order, each chat on its own.
    private func deliver(on messenger: any Messenger) async throws {
        let waiting = Waiting()
        try await withThrowingTaskGroup(of: Void.self) { group in
            while true {
                try Task.checkCancellation()
                do {
                    for chat in try await world.chats.chats(on: messenger.name, undelivered: true, limit: 200) where await waiting.begin(chat.id) {
                        group.addTask {
                            let pause = await deliver(chat, on: messenger)
                            await waiting.end(chat.id, pause)
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    logger.error("Can't look for answers to deliver: \(error)")
                }
                try await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Which chats are being delivered to, and which have to wait.
    private actor Waiting {
        private var until: [String: Date] = [:]
        func begin(_ chat: String) -> Bool {
            guard (until[chat] ?? .distantPast) <= Date() else { return false }
            until[chat] = .distantFuture
            return true
        }

        func end(_ chat: String, _ pause: Double) { until[chat] = pause > 0 ? Date(timeIntervalSinceNow: pause) : nil }
    }

    /// Returns how many seconds to leave this chat alone.
    private func deliver(_ chat: ChatState, on messenger: any Messenger) async -> Double {
        guard let (_, place) = Self.split(chat.id) else { return 3600 }
        do {
            for line in try await world.chats.lines(of: chat.id, after: chat.delivered ?? 0, limit: 200) {
                do {
                    try await deliver(line, of: chat, to: place, on: messenger)
                } catch NotDelivered.never(let why) {
                    logger.info("A line can't be delivered on \(messenger.name): \(why)")
                }
                // Saved after each one. A process that dies right here sends this one line again.
                if line.canBeDelivered { try await world.chats.delivered(line.number, in: chat.id) }
            }
            return 0
        } catch NotDelivered.later(let seconds, let why) {
            logger.info("\(messenger.name) takes nothing for \(seconds) s: \(why)")
            return seconds
        } catch {
            return 2
        }
    }

    private func deliver(_ line: ChatLine, of chat: ChatState, to place: String, on messenger: any Messenger) async throws {
        switch line.fact {
        case .agent, .failed, .staff:
            guard try await !canWrite(messenger, place) else { break }
            // It waits until they write.
            if try await world.chats.count("knocked \(Self.mark(chat.id)) \(line.number)", adding: 1) == 1 { try await knock(messenger, place) }
            throw NotDelivered.later(5, "the person has to write first")
        default: break
        }
        switch line.fact {
        case .agent(let text, let run):
            await messenger.preview(nil, in: place, turn: 0)
            try await tellWhoDecided(run, chat)
            try await messenger.send(text, to: place, buttons: [])
        case .failed(_, let run):
            await messenger.preview(nil, in: place, turn: 0)
            try await tellWhoDecided(run, chat)
            try await messenger.send(words.failed, to: place, buttons: [])
        case .staff(let text): try await messenger.send(text, to: place, buttons: [])
        case .person(let message):
            guard let holder = chat.holder, let (service, theirs) = Self.split(holder.id), service == messenger.name else { return }
            try await messenger.send("👤 \(chat.name ?? ""): \(message.text)", to: theirs, buttons: [])
        case .asked(let question):
            await messenger.preview(nil, in: place, turn: 0)
            let isOwn = question.person == chat.person
            if !isOwn { try await messenger.send(words.asked, to: place, buttons: []) }
            guard let (service, theirs) = Self.split(question.person.id), let messenger = messengers[service] else {
                return logger.warning("Nobody can be asked: \(question.person) isn't on a service this bot has")
            }
            // Noted before looking, so that it isn't missed if they write at this very moment.
            let isWeb = messenger is any WebMessenger
            if isWeb { _ = try await unasked(messenger, theirs, adding: 1) }
            guard try await canWrite(messenger, theirs) else { return try await knock(messenger, theirs) }
            if isWeb { _ = try await unasked(messenger, theirs, adding: -1) }
            try await messenger.send(text(question, isOwn ? nil : chat.name ?? chat.person.id), to: theirs, buttons: buttons(question, chat))
        default: break
        }
    }

    /// Whoever said yes to a change hears when it failed after all. The customer hears it from the agent.
    private func tellWhoDecided(_ run: String, _ chat: ChatState) async throws {
        guard let run = try await world.store.load(run) else { return }
        var begun: [Fingerprint: Call] = [:], asked: [Fingerprint: Person] = [:]
        for event in run.events {
            switch event.fact {
            case .waiting(let question) where question.person != chat.person: for change in question.changes { asked[change.fingerprint] = question.person }
            case .began(let call): begun[call.fingerprint] = call
            case .failed(let why, let mark):
                guard let call = begun[mark], let person = asked[mark], let (service, place) = Self.split(person.id), let messenger = messengers[service], try await canWrite(messenger, place) else { continue }
                try await messenger.send("✘ \(words.didNotWork): \(why)\n\n\(call.summary)", to: place, buttons: [])
            default: break
            }
        }
    }

    private func buttons(_ question: Question, _ chat: ChatState?) -> [[Button]] {
        let isLost = question.kind == .didItHappen, mark = Self.mark(question.id)
        var buttons = [[Button(label: isLost ? words.didHappen : words.yes, data: "yes \(mark)"), Button(label: isLost ? words.didNot : words.no, data: "no \(mark)")]]
        if let chat, question.person != chat.person, question.person == owner, Self.split(question.person.id)?.0 == chat.service {
            buttons.append([Button(label: words.takeOver, data: "take \(Self.mark(chat.id))")])
        }
        return buttons
    }

    private func text(_ question: Question, _ name: String?) -> String {
        let changes = question.changes.map { change in
            ([change.about] + change.fields.map { $0.name.isEmpty ? $0.text : "\($0.name): \($0.text)" }).joined(separator: "\n")
        }
        let head = question.kind == .didItHappen ? words.mayHaveHappened : name.map { "\($0) \(words.wants)" } ?? "OK?"
        return ([head] + changes).joined(separator: "\n\n")
    }
}

extension ChatLine {
    fileprivate var canBeDelivered: Bool {
        switch fact {
        case .agent, .failed, .staff, .asked, .person: true
        default: false
        }
    }
}
