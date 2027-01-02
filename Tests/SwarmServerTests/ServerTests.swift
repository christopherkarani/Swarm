import Foundation
import Logging
import PostgresNIO
import Swarm
import SwarmServer
import SwarmTesting
import Testing

private let find = Tool<String, String>("find", "Finds a thing.", does: .reads, sends: .nowhere)
private let send = Tool<String, Nothing>("send", "Sends a thing.", does: .changes, sends: .nowhere)
private let errand = #Agent("errand") { (words: [String]) in
    for word in words {
        let found = try await find(word)
        try await send(found)
    }
    return words.count
}

/// Messages that arrive together become one.
private func wantsRefund(_ text: String) -> Bool { text.contains("refund") }

private func world(_ log: ToolLog, _ store: any RunStore) -> World {
    World("server", models: [:], store: store).faking(find, log) { "<\($0)>" }.faking(send, log)
}

private func eventually(_ seconds: Double = 10, _ test: () async throws -> Bool) async throws -> Bool {
    let end = Date(timeIntervalSinceNow: seconds)
    while Date() < end {
        if try await test() { return true }
        try await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Suite struct WorkerTests {
    @Test(.timeLimit(.minutes(1))) func finishesWhatPeopleAnswer() async throws {
        let log = ToolLog(), store = MemoryStore(), world = world(log, store)
        let workers = (0 ..< 2).map { _ in Worker(world, agents: [errand], checkingEvery: 0.02) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for worker in workers { group.addTask { try await worker.run(stoppingOn: []) } }
            for index in 0 ..< 20 { _ = try await world.create(errand, ["a", "b"], for: "ada", id: "run-\(index)") }
            await #expect(throws: StoreError.alreadyExists("run-3")) { try await world.create(errand, ["a"], for: "ada", id: "run-3") }
            #expect(try await eventually { try await world.questions(for: "ada").count == 20 })
            for question in try await world.questions(for: "ada") { #expect(try await world.answer(question.id, .yes, by: "ada") == .accepted) }
            #expect(try await eventually { try await world.load("run-19", of: errand)?.status == .done })
            #expect(try await eventually { await log.inputs(of: send).count == 40 })
            for worker in workers { worker.stop() }
            try await group.waitForAll()
        }
        #expect(await log.inputs(of: send).count == 40)
    }

    @Test(.timeLimit(.minutes(1))) func aStopSavesWhatIsUnderWay() async throws {
        let log = ToolLog(), store = MemoryStore()
        let slow = world(log, store).allowing(send).providing(send) { _ in try await Task.sleep(for: .milliseconds(100)); return Nothing() }
        let worker = Worker(slow, agents: [errand], checkingEvery: 0.02)
        let running = Task { try await worker.run(stoppingOn: []) }
        _ = try await slow.create(errand, ["a", "b", "c"], for: "ada", id: "one")
        #expect(try await eventually { try await store.load("one")?.events.contains { if case .began = $0.fact { true } else { false } } == true })
        worker.stop()
        try await running.value
        let run = try #require(try await slow.load("one", of: errand))
        #expect(run.status == .stopped)
        #expect(run.changes.count == 1)
        // The next server finishes it.
        #expect(try await world(log, store).allowing(send).resume(run).output == 3)
        #expect(await log.inputs(of: send) == ["<b>", "<c>"])
    }
}

/// Needs a database. Set SWARM_TEST_POSTGRES=1 with one on localhost:5432, user, password and database `swarm`.
@Generable struct Wish { var topic: String; var wish: String }
private let wishes = Memory<Wish>("wishes", "What this person likes.", oneFor: \.topic)

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SWARM_TEST_POSTGRES"] != nil)) struct PostgresTests {
    private func with(_ body: (PostgresStore) async throws -> Void) async throws {
        let client = PostgresClient(configuration: .init(host: ProcessInfo.processInfo.environment["POSTGRES_HOST"] ?? "127.0.0.1", port: 5432, username: "swarm", password: "swarm", database: "swarm", tls: .disable))
        let running = Task { await client.run() }
        defer { running.cancel() }
        let store = PostgresStore(client)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 4 { group.addTask { try await store.prepare() } }
            try await group.waitForAll()
        }
        try await body(store)
    }

    @Test(.timeLimit(.minutes(1))) func aRunIsFinishedByAnotherServer() async throws {
        try await with { store in
            let log = ToolLog(), first = world(log, store), second = world(log, store)
            let person = Person("ada-\(UUID().uuidString)")
            let run = try await first.start(errand, ["it's", "b\n\u{0}"], for: person)
            let question = try #require(try await second.questions(for: person).first)
            #expect(question == run.question)
            #expect(try await second.answer(question.id, .yes, by: person) == .accepted)
            #expect(try await first.answer(question.id, .yes, by: person) == .stale)
            #expect(try await second.resume(run).output == 2)
            #expect(try await second.questions(for: person).isEmpty)
            #expect(await log.inputs(of: send) == ["<it's>", "<b\n\u{0}>"])
            let open = try await first.start(errand, ["c"], for: person)
            try await first.clearRuns(endedBefore: Date(timeIntervalSinceNow: -60))
            #expect(try await store.load(run.id) != nil)
            try await first.clearRuns(endedBefore: Date(timeIntervalSinceNow: 60))
            #expect(try await store.load(run.id) == nil)
            #expect(try await store.load(open.id) != nil)
            try await store.remove(open.id)
            #expect(try await store.load(open.id) == nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func onlyTheNewestOwnerCanWrite() async throws {
        try await with { store in
            let world = world(ToolLog(), store)
            let id = try await world.create(errand, ["a"], for: "ada")
            await #expect(throws: StoreError.alreadyExists(id)) { try await world.create(errand, ["a"], for: "ada", id: id) }
            let claims = try await withThrowingTaskGroup(of: Lease?.self) { group in
                for _ in 0 ..< 10 { group.addTask { try await store.claim(id, for: 0.5) } }
                return try await group.reduce(into: [Lease]()) { all, lease in if let lease { all.append(lease) } }
            }
            #expect(claims.count == 1)
            let old = try #require(claims.first)
            try await store.renew(old, for: 0.2)
            try await Task.sleep(for: .milliseconds(300))
            let new = try #require(try await store.claim(id, for: 30))
            let run = try #require(try await store.load(id))
            await #expect(throws: StoreError.leaseLost(id)) { try await store.append([], to: run, holding: old) }
            await #expect(throws: StoreError.leaseLost(id)) { try await store.renew(old, for: 1) }
            try await store.release(old)
            #expect(try await store.claim(id, for: 1) == nil)
            try await store.release(new)
            #expect(try await store.ready(limit: 1000).contains(id))
            await #expect(throws: StoreError.notFound("nope")) { try await store.claim("nope", for: 1) }
            try await store.remove(id)
        }
    }

    @Test(.timeLimit(.minutes(1))) func workersAnswerChats() async throws {
        try await with { store in
            let model = Scripted { .answer("re: \($0.about?["text"]?.text ?? "")") }
            let log = ToolLog(), owner = Person("owner-\(UUID().uuidString)"), name = "chat-\(UUID().uuidString)"
            let helper = #Agent("helper") { (message: Message) in
                if wantsRefund(message.text) { try await send(message.text) }
                return try await reply("Help.", to: message)
            }
            let world = World("server", models: [.standard: model], store: store).faking(send, log).asking(send, of: owner).limiting(messagesPerDay: 100)
            let workers = (0 ..< 3).map { _ in Worker(world, agents: [helper], checkingEvery: 0.05) }
            let running = Task { try await withThrowingTaskGroup(of: Void.self) { group in
                for worker in workers { group.addTask { try await worker.run(stoppingOn: []) } }
                try await group.waitForAll()
            } }
            for chat in 0 ..< 10 {
                for text in ["one", "refund", "two", "two"] {
                    try await world.receive(Message(text), in: "\(name)-\(chat)", of: helper, from: Person("\(name)-\(chat)"), id: text)
                }
            }
            #expect(try await eventually(30) { try await world.questions(for: owner).count == 10 })
            for question in try await world.questions(for: owner) { #expect(try await world.answer(question.id, .yes, by: owner) == .accepted) }
            for chat in 0 ..< 10 {
                let id = "\(name)-\(chat)"
                #expect(try await eventually(30) {
                    guard let state = try await store.chat(id) else { return false }
                    return !state.isBusy && !state.hasUnanswered && state.lines > 5
                })
                let lines = try await store.lines(of: id, after: 0, limit: 100)
                #expect(lines.map(\.number) == Array(1 ... lines.count))
                #expect(lines.count { if case .person = $0.fact { true } else { false } } == 3)
                try await store.removeChat(id)
                for run in Set(lines.compactMap(\.run)) { try await store.remove(run) }
            }
            for worker in workers { worker.stop() }
            try await running.value
            #expect(try await store.count("total \(name)", adding: 1.5) == 1.5)
            #expect(try await store.count("total \(name)", adding: 1) == 2.5)
        }
    }

    @Test(.timeLimit(.minutes(1))) func remembersAndForgets() async throws {
        try await with { store in
            let helper = #Agent("remembering_helper") { (message: Message) in
                let known = try await recall(wishes, about: message)
                return try await reply("Help.", to: message, knowing: known)
            }
            let model = Scripted { request in
                if case .list = request.wants { return .value(request.about?.json.contains("vegetarian now") == true ? [["topic": "food", "wish": "vegetarian"]] : []) }
                return .value(.string(request.conversation?.knowing?.json ?? ""))
            }
            let world = World("server", models: [.standard: model], store: store).learning(wishes)
            let person = Person("ada-\(UUID().uuidString)"), talk = Talk(with: helper, in: world, for: person)
            try await talk.says("I'm vegetarian now")
            try await world.learn(talk.chat.id)
            #expect(try await world.remembered(wishes, about: person).map(\.wish) == ["vegetarian"])
            #expect(try await world.remembered(wishes, about: "somebody").isEmpty)
            #expect(try await talk.says("What do I eat?")?.contains("vegetarian") == true)
            try await world.recap(talk.chat.id)
            try await world.forget(wishes, Wish(topic: "food", wish: ""), about: person)
            #expect(try await world.remembered(wishes, about: person).isEmpty)
            // Something may still be reading the last message. A Worker looks again later.
            while try await !store.facts(of: person).isEmpty { try await Task.sleep(for: .milliseconds(20)); try await world.tidy(person) }
            let left = try await store.belongings(of: person)
            for run in left.runs { #expect(try await store.load(run).map { "\($0)".contains("vegetarian") } != true) }
            #expect(try await !"\(talk.chat.lines())".contains("vegetarian"))
            #expect(try await store.facts(of: person).isEmpty)
            try await world.forget(person)
            #expect(try await store.belongings(of: person).runs.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func workersShareADatabase() async throws {
        try await with { store in
            let log = ToolLog(), world = world(log, store).allowing(send)
            var ids: [String] = []
            for _ in 0 ..< 30 { try await ids.append(world.create(errand, ["a", "b"], for: "ada")) }
            let workers = (0 ..< 3).map { _ in Worker(world, agents: [errand], checkingEvery: 0.05) }
            let running = Task { try await withThrowingTaskGroup(of: Void.self) { group in
                for worker in workers { group.addTask { try await worker.run(stoppingOn: []) } }
                try await group.waitForAll()
            } }
            #expect(try await eventually(30) { await log.inputs(of: send).count >= 60 })
            #expect(try await eventually { try await store.load(ids[29])?.status == .done })
            for worker in workers { worker.stop() }
            try await running.value
            #expect(await log.inputs(of: send).count == 60)
            for id in ids { try await store.remove(id) }
        }
    }
}
