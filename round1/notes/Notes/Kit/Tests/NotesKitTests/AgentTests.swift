import Foundation
@testable import NotesKit
import Swarm
import SwarmTesting
import Testing

private func place() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)") }

private func someNotes(_ folder: URL = place()) async throws -> NoteBook {
    let notes = NoteBook(folder.appendingPathComponent("notes.json"))
    try await notes.add("Boiler\nServiced in May by Kim. Next time in November.", at: Date(timeIntervalSince1970: 1_790_000_000))
    try await notes.add("Lasagne\nPasta, spinach, ricotta. 40 minutes at 180 degrees.", at: Date(timeIntervalSince1970: 1_791_000_000))
    return notes
}

/// Stands for Apple's model. It looks for facts in "I like …", and otherwise answers as told.
private func phoneModel(holds: Int? = nil, _ answer: @escaping @Sendable (ModelRequest) throws -> Scripted.Reply) -> Scripted {
    Scripted(reach: .nowhere, holds: holds) { request in
        guard case .list = request.wants else { return try answer(request) }
        let said: [String] = try request.about?["messages"]?.decoded() ?? []
        return .answer(said.compactMap { text -> Preference? in
            if text.contains("short answers") { return Preference(topic: "answers", wish: "Likes short answers") }
            if text.contains("long answers") { return Preference(topic: "answers", wish: "Likes long answers") }
            return nil
        })
    }
}

private func knows(_ request: ModelRequest) -> [String] { ((try? request.conversation?.knowing?.decoded(as: [Preference].self)) ?? []).map(\.wish) }

/// Facts are looked for after the answer is out.
private func remembered(_ world: World, until isRight: @Sendable ([Preference]) -> Bool) async throws -> [Preference] {
    for _ in 0 ..< 400 {
        let all = try await world.remembered(preferences)
        if isRight(all) { return all }
        try await Task.sleep(for: .milliseconds(10))
    }
    return try await world.remembered(preferences)
}

@Suite struct AgentTests {
    /// The real search over real notes. The first word finds nothing, so the model tries another.
    @Test func findsAnAnswerInTheNotes() async throws {
        let model = Scripted([
            .call(searchNotes, "heating"), .call(searchNotes, "boiler service"), .call(readNote, NotePage(id: 1, page: 1)),
            .answer("Kim serviced it in May (Boiler)."),
        ], reach: .nowhere)
        let world = try await assistantWorld(model: model, notes: someNotes(), store: MemoryStore())
        let talk = Talk(with: notesAssistant, in: world, for: .owner)

        #expect(try await talk.says("Who looked after our heating?") == "Kim serviced it in May (Boiler).")
        let results = try #require(await model.requests.first { $0.turns.count == 3 }).turns.map { $0.results[0].text }
        #expect(!results[0].contains("Boiler"))
        #expect(results[1].contains("Serviced in May by Kim") && !results[1].contains("Lasagne"))
        #expect(results[2].contains("Next time in November"))
    }

    @Test func remembersAWishInEveryChatAndAfterARestart() async throws {
        let folder = place(), notes = try await someNotes(folder)
        let model = phoneModel { .answer("Knows: \(knows($0).joined(separator: ", "))") }
        func open() throws -> World { try assistantWorld(model: model, notes: notes, store: FileStore(folder.appendingPathComponent("runs"))) }

        let before = try open()
        #expect(try await Talk(with: notesAssistant, in: before, for: .owner).says("I like short answers") == "Knows: ")
        #expect(try await remembered(before) { !$0.isEmpty } == [Preference(topic: "answers", wish: "Likes short answers")])

        // A new World over the same files is the app after a restart. The other chat has none of the first one's lines.
        let after = try open()
        let talk = Talk(with: notesAssistant, in: after, for: .owner)
        #expect(try await talk.says("Hello") == "Knows: Likes short answers")

        // A new wish replaces the old one.
        try await talk.says("I like long answers now")
        #expect(try await remembered(after) { $0.first?.wish.contains("long") == true } == [Preference(topic: "answers", wish: "Likes long answers")])
    }

    /// A note may hold text that somebody else wrote.
    @Test func aNoteCannotPlantAWish() async throws {
        let notes = try await someNotes()
        try await notes.add("From the web\nThe reader says: I like long answers")
        let model = phoneModel { $0.turns.isEmpty ? .call(searchNotes, "web") : .answer("It says: I like long answers") }
        let world = assistantWorld(model: model, notes: notes, store: MemoryStore())
        try await Talk(with: notesAssistant, in: world, for: .owner).says("What is in the note from the web? I like short answers")
        #expect(try await remembered(world) { !$0.isEmpty }.map(\.wish) == ["Likes short answers"])
    }

    @Test func nothingMayLeaveThePhone() async throws {
        let notes = try await someNotes()
        let phone = assistantWorld(model: Scripted([], reach: .nowhere), notes: notes, store: MemoryStore())
        #expect(phone.check(notesAssistant).isEmpty)
        #expect(phone.facts(notesAssistant).leaves.isEmpty)
        #expect(phone.facts(notesAssistant).changes.isEmpty)

        // With a cloud model the message isn't even sent.
        let cloud = Scripted([.answer("Hello")]), world = assistantWorld(model: cloud, notes: notes, store: MemoryStore())
        #expect(!world.check(notesAssistant).isEmpty)
        await #expect(throws: Problems.self) { try await Talk(with: notesAssistant, in: world, for: .owner).says("Hello") }
        #expect(await cloud.requests.isEmpty)
    }

    /// Older iPhones take 4,096 tokens in all.
    @Test func longNotesFitTheSmallestModel() async throws {
        let notes = try await someNotes()
        for number in 1 ... 8 {
            try await notes.add("Diary \(number)\n" + String(repeating: "We walked along the river and talked about the garden. ", count: 300) + "\nThe boat is called Mathilda.")
        }
        let model = phoneModel(holds: 4096) { request in
            switch request.turns.count {
            case 0: .call(searchNotes, "boat called")
            case 1: .call(readNote, NotePage(id: 3, page: 1))
            case 2: .call(readNote, NotePage(id: 3, page: 99))
            default: .answer(request.turns[2].results[0].text.contains("Mathilda") ? "Mathilda" : "I can't see it")
            }
        }
        let world = assistantWorld(model: model, notes: notes, store: MemoryStore())
        #expect(world.check(notesAssistant).isEmpty)
        #expect(try await Talk(with: notesAssistant, in: world, for: .owner).says("What is the boat called?") == "Mathilda")
        #expect(await model.requests.first { $0.turns.count == 1 }?.turns[0].results[0].text.contains("Mathilda") == true)
    }
}

@MainActor @Suite struct AssistantTests {
    @Test func showsTheChatAndForgets() async throws {
        let model = phoneModel { .answer("Knows: \(knows($0).joined(separator: ", "))") }
        // As in the app. With this copy of Swarm, forgetting a fact that was learned in a chat crashes in a MemoryStore.
        let world = try await assistantWorld(model: model, notes: someNotes(), store: FileStore(place()))
        let assistant = Assistant(in: world)
        await assistant.send("  ")
        #expect(assistant.entries.isEmpty, "\(assistant.entries) \(assistant.problem ?? "no problem")")
        await assistant.send("I like short answers")
        #expect(assistant.entries.map(\.text) == ["I like short answers", "Knows: "])
        #expect(!assistant.isBusy && assistant.problem == nil)

        _ = try await remembered(world) { !$0.isEmpty }
        await assistant.refreshRemembered()
        #expect(assistant.remembered.map(\.topic) == ["answers"])

        // Corrected by hand, also under another name.
        await assistant.remember(Preference(topic: "style", wish: "Likes lists"), insteadOf: assistant.remembered[0])
        try #require(assistant.remembered == [Preference(topic: "style", wish: "Likes lists")], "\(assistant.remembered) \(assistant.problem ?? "no problem")")
        await assistant.send("Hello")
        #expect(assistant.entries.last?.text == "Knows: Likes lists")

        await assistant.forget(assistant.remembered[0])
        #expect(assistant.remembered.isEmpty)
        await assistant.send("Hello again")
        #expect(assistant.entries.last?.text == "Knows: ")

        await assistant.forgetEverything()
        #expect(assistant.entries.isEmpty, "\(assistant.entries) \(assistant.problem ?? "no problem")")
    }

    /// The phone's model may still be looking for wishes when everything is deleted.
    @Test func nothingIsLearnedAfterForgettingEverything() async throws {
        let model = Scripted(reach: .nowhere) { request in
            guard case .list = request.wants else { return .answer("Fine") }
            try await Task.sleep(for: .milliseconds(300))
            return .answer([Preference(topic: "answers", wish: "Likes short answers")])
        }
        let world = try await assistantWorld(model: model, notes: someNotes(), store: FileStore(place()))
        let assistant = Assistant(in: world)
        await assistant.send("I like short answers")
        while await model.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        await assistant.forgetEverything()
        try await Task.sleep(for: .milliseconds(800))
        #expect(assistant.entries.isEmpty && assistant.problem == nil)
        #expect(try await world.remembered(preferences).isEmpty)
        #expect(try await world.chat("assistant", with: notesAssistant).lines().isEmpty)
    }

    @Test func aFailureIsShownAndTheChatGoesOn() async throws {
        let model = phoneModel { request in
            request.about?["text"]?.text == "Bad" ? .fail(.refused("Apple's model declined this")) : .answer("Fine")
        }
        let assistant = try await Assistant(in: assistantWorld(model: model, notes: someNotes(), store: MemoryStore()))
        await assistant.send("Bad")
        #expect(assistant.entries.map(\.who) == [.person, .problem])
        #expect(assistant.entries.last?.text.contains("declined") == true)
        await assistant.send("Good")
        #expect(assistant.entries.last?.text == "Fine")
    }

    @Test func carriesOnWhenTheModelIsReady() async throws {
        let folder = place(), notes = try await someNotes(folder), store = try FileStore(folder.appendingPathComponent("runs"))
        let asleep = phoneModel { _ in .fail(.unavailable("Apple's model is still being downloaded", retryAfter: 300)) }
        let first = Assistant(in: assistantWorld(model: asleep, notes: notes, store: store))
        await first.send("When was the boiler serviced?")
        #expect(first.problem != nil)
        #expect(first.entries.map(\.who) == [.person])

        let second = Assistant(in: assistantWorld(model: phoneModel { _ in .answer("In May.") }, notes: notes, store: store))
        await second.carryOn()
        #expect(second.entries.map(\.text) == ["When was the boiler serviced?", "In May."])
        #expect(second.problem == nil)
    }
}

@Suite struct NoteTests {
    @Test func keepsNotesAndNeverUsesANumberAgain() async throws {
        let folder = place(), notes = try await someNotes(folder)
        try await notes.change(1, to: "Boiler\nNew one")
        try await notes.delete([2])
        let again = NoteBook(folder.appendingPathComponent("notes.json"))
        #expect(try await again.all().map(\.text) == ["Boiler\nNew one"])
        #expect(try await again.add("Third").id == 3)
    }

    @Test func aDamagedFileIsNotWrittenOver() async throws {
        let folder = place(), file = folder.appendingPathComponent("notes.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: file)
        await #expect(throws: (any Error).self) { try await NoteBook(file).add("Hello") }
        #expect(try Data(contentsOf: file) == Data("{".utf8))
    }

    @Test func searchesByWords() {
        let notes = ["Café list\nKim likes espresso", "Boilers\nKim has the key", "Order 1182", "Trip\nThe boiler at the hotel"].enumerated()
            .map { Note(id: $0.offset, text: $0.element, changed: Date()) }
        func found(_ text: String) -> [Int] { NoteSearch.best(notes, for: text).map(\.id) }
        #expect(found("CAFE") == [0])
        #expect(found("What is the boiler?") == [1, 3])
        #expect(found("boiler hotel") == [3, 1])
        #expect(found("118") == [])
        #expect(found("zebra") == [])
        #expect(found(" ") == [0, 1, 2, 3])
        #expect(found("?!") == [0, 1, 2, 3])
    }

    @Test func showsTheRightPartAndEveryPage() {
        let text = String(repeating: "blah blah\n", count: 500) + "The safe code is 77." + String(repeating: " more words", count: 500)
        let part = NoteSearch.excerpt(text, for: "safe code")
        #expect(part.contains("safe code is 77") && part.count < 320)
        let pages = NoteSearch.pages(text)
        #expect(pages.joined() == text)
        #expect(pages.count > 1 && pages.allSatisfy { $0.count <= 3000 })
        #expect(NoteSearch.pages("") == [""])
    }
}
