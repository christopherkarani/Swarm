import Foundation
@testable import Swarm
import SwarmTesting
import Testing

@Suite struct StoreTests {
    private func folder() throws -> FileStore {
        try FileStore(FileManager.default.temporaryDirectory.appendingPathComponent("swarm-\(UUID().uuidString)"))
    }

    private func run(_ id: String = "one") -> SavedRun {
        SavedRun(id: id, person: "ada", agent: schoolLetter.blueprint, input: ["text": "…"], startedAt: Date(timeIntervalSince1970: 1000))
    }

    @Test(arguments: [true, false]) func oneOwnerAtATime(onDisk: Bool) async throws {
        let store: any RunStore = onDisk ? try folder() : MemoryStore()
        try await store.create(run())
        await #expect(throws: StoreError.alreadyExists("one")) { try await store.create(run()) }
        #expect(try await store.ready(limit: 5) == ["one"])

        let question = Question(id: "one.q", kind: .approve, person: "ada", agent: "school_letter", changes: [], isComplete: true)
        let waiting = Event(run(), .waiting(question))
        let first = try #require(try await store.claim("one", for: 0.2))
        #expect(try await store.claim("one", for: 60) == nil)
        #expect(try await store.ready(limit: 5) == [])
        try await store.append([waiting], to: SavedRun(run(), adding: [waiting]), holding: first)
        try await Task.sleep(for: .milliseconds(250))

        // The first owner went quiet for too long. The second one takes over, and the first can't write.
        let second = try #require(try await store.claim("one", for: 60))
        await #expect(throws: StoreError.leaseLost("one")) { try await store.append([waiting], to: SavedRun(run(), adding: [waiting]), holding: first) }
        await #expect(throws: StoreError.leaseLost("one")) { try await store.renew(first, for: 60) }
        try await store.release(first)
        #expect(try await store.claim("one", for: 60) == nil)
        try await store.release(second)
        #expect(try await store.load("one")?.events.count == 2)
        #expect(try await store.ready(limit: 5) == [])
        #expect(try await store.questions(for: "ada", limit: 5) == [question])
        #expect(try await store.questions(for: "bob", limit: 5) == [])
        try await store.remove("one")
        #expect(try await store.load("one") == nil)
    }

    @Test(arguments: [false, true]) func oldRunsCanBeCleared(onDisk: Bool) async throws {
        let store: any RunStore = onDisk ? try folder() : MemoryStore()
        let world = World("phone", models: [.standard: Scripted { _ in .answer("Hello") }], store: store)
        let plain = #Agent("plain") { (text: String) in try await ask("Answer.", about: text) }
        let asks = #Agent("asks") { (text: String) in try await textSam(text) }
        let ended = try await world.start(plain, "one"), open = try await world.faking(textSam, ToolLog()).start(asks, "two")
        let helper = #Agent("helper") { (message: Message) in try await reply("Help.", to: message) }
        let chat = world.chat("c", with: helper)
        for try await _ in chat.send("Hi") {}
        try await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -60))
        #expect(try await store.load(ended.id) != nil)
        try await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: 60))
        #expect(try await store.load(ended.id) == nil)
        #expect(try await store.load(open.id) != nil)
        // The chat goes on without the runs behind it.
        for try await _ in chat.send("Hi again") {}
        #expect(try await chat.lines().last?.fact == .agent("Hello", run: "chat_c_2"))
    }

    @Test(arguments: [false, true]) func aSleepingPhoneKeepsItsRun(onDisk: Bool) async throws {
        let store: any RunStore = onDisk ? try FileStore(FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) : MemoryStore()
        try await store.create(run())
        let lease = try #require(try await store.claim("one", for: 0.05))
        try await Task.sleep(for: .milliseconds(100))
        // Its time ran out, and nobody else took the run.
        try await store.append([Event(run(), .retried)], to: SavedRun(run(), adding: [Event(run(), .retried)]), holding: lease)
        try await store.renew(lease, for: 60)
        #expect(try await store.claim("one", for: 60) == nil)
    }

    @Test func aLineCutShortByACrashIsDropped() async throws {
        let store = try folder(), run = run()
        try await store.create(run)
        let file = store.folder.appendingPathComponent("one/events.jsonl")
        var lease = try #require(try await store.claim("one", for: 60))
        try await store.append([Event(run, .retried)], to: run, holding: lease)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("[{\"id\":2,\"st".utf8))
        try handle.close()
        #expect(try await store.load("one")?.events.count == 2)
        try await store.release(lease)
        lease = try #require(try await store.claim("one", for: 60))
        try await store.append([Event(run, .retried, offset: 1)], to: run, holding: lease)
        #expect(try await store.load("one")?.events.map(\.id) == [0, 1, 2])
    }

    @Test func anIdCannotLeaveTheFolder() async throws {
        let store = try folder()
        await #expect(throws: StoreError.notFound("../x")) { try await store.load("../x") }
    }

    @Test func anotherProcessFinishesTheRun() async throws {
        let store = try folder(), log = ToolLog()
        let first = try await fakeWorld(log, store: store).start(schoolLetter, Photo(text: "…"))
        // A new store on the same folder stands in for a new process.
        let world = fakeWorld(log, store: try FileStore(store.folder))
        let loaded = try #require(try await world.load(first.id, of: schoolLetter))
        #expect(loaded.question == first.question)
        #expect(try await world.approve(loaded).output == 2)
    }
}
