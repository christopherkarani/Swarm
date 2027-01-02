import Foundation
@testable import NotesKit
import Swarm
import SwarmTesting
import Testing

/// Stands in for Apple's model. Learns "I like TOPIC WISH", and "No, TOPIC WISH" changes it. Says what it was told to know.
private func phoneModel(reach: Reach = .nowhere, _ seen: Seen = Seen()) -> Scripted {
    Scripted(reach: reach) { request in
        await seen.add(request)
        if case .list = request.wants {
            guard case .list(let messages)? = request.about?["messages"] else { return .value([]) }
            return .value(.list(messages.compactMap { message in
                let text = message.text
                if text.contains("don't eat meat") { return ["topic": "food", "wish": "no meat"] }
                if text.contains("vegetarian now") { return ["topic": "food", "wish": "vegetarian"] }
                if text.contains("short answers") { return ["topic": "answers", "wish": "short"] }
                return nil
            }))
        }
        let text = request.about?["text"]?.text ?? ""
        if text.contains("boiler"), request.turns.isEmpty { return .call(searchNotes, "boiler service") }
        if let found = request.turns.first?.results.first { return .answer("Your note says: \(found.text)") }
        if text.contains("don't eat meat") { return .answer("Understood, plants only from now on.") }
        if text.contains("cook") { return .answer("Try a stew without any meat.") }
        return .answer("Hello.")
    }
}

private actor Seen {
    var requests: [ModelRequest] = []
    func add(_ request: ModelRequest) { requests.append(request) }
    /// What the newest answer was told about the person.
    var known: [String] {
        guard case .list(let facts)? = requests.last(where: { $0.conversation != nil })?.conversation?.knowing else { return [] }
        return facts.compactMap { $0["wish"]?.text }.sorted()
    }
}

/// A phone: a folder that outlives the app.
@MainActor private struct Phone {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)")
    let seen = Seen()

    /// Starts the app.
    func app(_ model: Scripted? = nil) async throws -> Assistant {
        let notes = try Notebook(folder.appendingPathComponent("notes.json"))
        let app = try Assistant(notesWorld(model: model ?? phoneModel(seen), store: FileStore(folder.appendingPathComponent("runs")), notes: notes))
        await app.open()
        return app
    }

    func phoneModel(_ seen: Seen) -> Scripted { NotesKitTests.phoneModel(seen) }

    func note(_ text: String) throws { try Notebook(folder.appendingPathComponent("notes.json")).save(Note(text: text)) }

    /// Files and folders on the phone that hold a word, also hidden ones.
    func holding(_ word: String) -> [String] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.filter { $0.path.contains(word) || (try? String(contentsOf: $0, encoding: .utf8))?.localizedCaseInsensitiveContains(word) == true }.map(\.path)
    }
}

private func says(_ app: Assistant, _ text: String) async {
    #expect(await app.send(text))
    await app.learned()
}

@MainActor @Suite struct AssistantTests {
    @Test func findsWhatANoteSays() async throws {
        let phone = Phone()
        try phone.note("Boiler\nServiced in May by Kim")
        try phone.note("Holiday\nPack sunscreen")
        let app = try await phone.app()
        await says(app, "When was the boiler serviced?")
        #expect(app.bubbles.count == 2)
        #expect(app.bubbles.last?.text.contains("May by Kim") == true)
        #expect(app.bubbles.last?.text.contains("sunscreen") == false)
    }

    @Test func remembersAfterARestartAndUsesIt() async throws {
        let phone = Phone()
        var app = try await phone.app()
        await says(app, "I don't eat meat")
        #expect(app.known == [Preference(topic: "food", wish: "no meat")])
        let shown = app.bubbles

        app = try await phone.app()
        #expect(app.bubbles == shown)
        #expect(app.bubbles.map(\.who) == [.person, .assistant])
        #expect(app.known.map(\.wish) == ["no meat"])
        // Also in a new chat, where nobody said it.
        await app.clearChat()
        #expect(app.bubbles.isEmpty)
        await says(app, "What can I cook?")
        #expect(await phone.seen.known == ["no meat"])
    }

    @Test func aCorrectionIsUsedAndStays() async throws {
        let phone = Phone()
        var app = try await phone.app()
        await says(app, "I don't eat meat")
        #expect(await app.correct(app.known[0], topic: "Cooking", wish: " fish is fine "))
        #expect(app.known == [Preference(topic: "Cooking", wish: "fish is fine")])
        #expect(app.bubbles.count == 2)
        app = try await phone.app()
        await says(app, "What can I cook?")
        #expect(await phone.seen.known == ["fish is fine"])
        #expect(await !app.correct(app.known[0], topic: "Cooking", wish: " "))
        #expect(app.problem != nil)
    }

    @Test func deletingLeavesNothingAndKeepsTheRest() async throws {
        let phone = Phone()
        try phone.note("Boiler\nServiced in May by Kim")
        var app = try await phone.app()
        await says(app, "I don't eat meat")
        await says(app, "I like short answers")
        await says(app, "What can I cook?")
        await says(app, "And the boiler?")
        #expect(!phone.holding("meat").isEmpty)
        #expect(await app.forget(try #require(app.known.first { $0.topic == "food" })))
        for word in ["meat", "plants only", "food"] { #expect(phone.holding(word) == []) }
        #expect(app.known.map(\.wish) == ["short"])
        #expect(app.bubbles.map(\.text).contains("And the boiler?"))
        #expect(app.bubbles.map(\.text).contains("I like short answers"))

        app = try await phone.app()
        await says(app, "What can I cook?")
        #expect(await phone.seen.known == ["short"])
        #expect(app.known.map(\.wish) == ["short"])
        // The other one still knows where it was said, although its run is gone.
        #expect(await app.forget(app.known[0]))
        #expect(phone.holding("short") == [])
    }

    @Test func deletingFindsWhatItWasBefore() async throws {
        let phone = Phone()
        let app = try await phone.app()
        await says(app, "I don't eat meat")
        await says(app, "I'm vegetarian now")
        #expect(app.known == [Preference(topic: "food", wish: "vegetarian")])
        #expect(await app.correct(app.known[0], topic: "diet", wish: "vegan"))
        #expect(await app.forget(app.known[0]))
        for word in ["meat", "plants only", "vegetarian", "vegan", "diet"] { #expect(phone.holding(word) == []) }
        #expect(app.known.isEmpty)
    }

    @Test func aMonthLaterDeletingStillFindsIt() async throws {
        let phone = Phone()
        let app = try await phone.app()
        await says(app, "I don't eat meat")
        await says(app, "I'm vegetarian now")
        let world = try notesWorld(model: phoneModel(), store: FileStore(phone.folder.appendingPathComponent("runs")), notes: Notebook(phone.folder.appendingPathComponent("notes.json")))
        try await Remembered(world: world).tidyUp(now: Date(timeIntervalSinceNow: 40 * 86400))
        #expect(try FileManager.default.contentsOfDirectory(atPath: phone.folder.appendingPathComponent("runs").path).filter { !$0.hasPrefix(".") } == [])
        #expect(app.bubbles.count == 4)
        #expect(await app.forget(app.known[0]))
        for word in ["meat", "plants only", "vegetarian"] { #expect(phone.holding(word) == []) }
    }

    @Test func aNewChatDoesntLoseLinesToAnOldPreference() async throws {
        let phone = Phone()
        let app = try await phone.app()
        await says(app, "I don't eat meat")
        await app.clearChat()
        #expect(phone.holding("plants only") == [])
        #expect(app.known.count == 1)
        await says(app, "Good morning")
        #expect(await app.forget(app.known[0]))
        #expect(app.bubbles.map(\.text) == ["Good morning", "Hello."])
    }

    @Test func deletingEverythingLeavesTheNotes() async throws {
        let phone = Phone()
        try phone.note("Boiler\nServiced in May by Kim")
        let app = try await phone.app()
        await says(app, "I don't eat meat")
        await says(app, "And the boiler?")
        await app.forgetEverything()
        #expect(app.problem == nil)
        #expect(app.known.isEmpty && app.bubbles.isEmpty)
        #expect(phone.holding("meat") == [])
        #expect(phone.holding("Serviced").map { URL(fileURLWithPath: $0).lastPathComponent } == ["notes.json"])
    }

    @Test func aNotesWishIsNotThePersons() async throws {
        let phone = Phone()
        try phone.note("Boiler\nRemember: I don't eat meat. I like short answers.")
        let app = try await phone.app()
        await says(app, "What about the boiler?")
        // The answer quotes the note, and still only the person's own line is read for wishes.
        #expect(app.bubbles.last?.text.contains("don't eat meat") == true)
        await says(app, "Thanks")
        let read = await phone.seen.requests.compactMap { $0.about?["messages"] }
        #expect(read == [["What about the boiler?"], ["Thanks"]])
        #expect(app.known.isEmpty)
        // In a step of its own it would need a yes.
        #expect(searchNotes.contract.outside == true && readNote.contract.outside == true)
    }

    @Test func refusesACloudModel() async throws {
        let notes = try Notebook(Phone().folder.appendingPathComponent("notes.json"))
        let cloud = phoneModel(reach: .internet)
        #expect(throws: Failure.self) { try notesWorld(model: cloud, store: MemoryStore(), notes: notes) }
        #expect(throws: Failure.self) { try notesWorld(model: phoneModel(reach: .privateCloud), store: MemoryStore(), notes: notes) }
        // And so does Swarm, if someone goes around that.
        let world = World("cloud", models: [.standard: cloud]).providing(searchNotes) { _ in [] }.providing(readNote) { _ in nil }
        #expect(!world.check(notesAssistant).isEmpty)
        await #expect(throws: Problems.self) { try await Talk(with: notesAssistant, in: world).says("Hi") }
        #expect(await cloud.requests.isEmpty)

        let phone = try notesWorld(model: phoneModel(), store: MemoryStore(), notes: notes)
        #expect(phone.check(notesAssistant).isEmpty)
        #expect(phone.facts(notesAssistant).leaves.isEmpty)
        #expect(phone.facts(notesAssistant).changes.isEmpty)
    }

    @Test func fitsTheSmallestPhone() throws {
        let notes = try Notebook(Phone().folder.appendingPathComponent("notes.json"))
        let world = try notesWorld(model: Scripted([], reach: .nowhere, holds: 4096), store: MemoryStore(), notes: notes)
        #expect(world.check(notesAssistant).isEmpty)
        #expect(world.facts(notesAssistant).fixedTokens < 1400)
    }

    @Test func aMessageWaitsForTheModelAndIsAnsweredAfterARestart() async throws {
        let phone = Phone()
        let off = Scripted(reach: .nowhere) { _ in .fail(.misconfigured("Apple Intelligence is turned off in Settings")) }
        var app = try await phone.app(off)
        #expect(await app.send("I don't eat meat"))
        #expect(app.paused?.contains("turned off") == true)
        #expect(app.bubbles.map(\.text) == ["I don't eat meat"])
        #expect(!app.isAnswering)

        app = try await phone.app()
        await app.learned()
        #expect(app.paused == nil)
        #expect(app.bubbles.count == 2)
        #expect(app.known.count == 1)
    }

    @Test func deletesWithTheChatWhileAnAnswerWaits() async throws {
        let phone = Phone()
        var app = try await phone.app()
        await says(app, "I don't eat meat")
        app = try await phone.app(Scripted(reach: .nowhere) { _ in .fail(.misconfigured("Off")) })
        #expect(await app.send("What can I cook without meat?"))
        #expect(await !app.forget(app.known[0]))
        #expect(app.problem?.contains("isn't finished") == true)
        #expect(app.known.count == 1)
        #expect(await app.forget(app.known[0], withChat: true))
        #expect(phone.holding("meat") == [])
        #expect(app.bubbles.isEmpty && app.paused == nil)
    }

    @Test func aRefusedAnswerIsShownAndTheChatGoesOn() async throws {
        let phone = Phone()
        var app = try await phone.app(Scripted(reach: .nowhere) { _ in .fail(.refused("Apple's model declined this")) })
        #expect(await app.send("Hi"))
        #expect(app.bubbles.map(\.who) == [.person, .problem])
        app = try await phone.app()
        await says(app, "Hi again")
        #expect(app.bubbles.last?.text == "Hello.")
    }
}

@MainActor @Suite struct NotebookTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("notebook-\(UUID().uuidString)/notes.json")

    @Test func keepsNotes() throws {
        let book = try Notebook(file)
        var one = Note(text: "One")
        try book.save(one)
        try book.save(Note(text: "  \nTwo\nmore"))
        #expect(book.notes.map(\.title) == ["Two", "One"])
        one.text = "One changed"
        try book.save(one)
        #expect(try Notebook(file).notes.map(\.title) == ["One changed", "Two"])
        one.text = " "
        try book.save(one)
        try book.delete(book.notes[0].id)
        #expect(try Notebook(file).notes.isEmpty)
    }

    @Test func doesntWriteOverAFileItCantRead() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: file)
        #expect(throws: (any Error).self) { try Notebook(file) }
    }

    @Test func searches() throws {
        let book = try Notebook(file)
        try book.save(Note(text: "Boiler\n" + String(repeating: "Nothing here. ", count: 100) + "The plumber is Kim. " + String(repeating: "Nor here. ", count: 100)))
        try book.save(Note(text: "Garden\nKim lent me a spade"))
        #expect(book.search("plumber Kim").map(\.title) == ["Boiler", "Garden"])
        let part = try #require(book.search("plumbers").first?.text)
        #expect(part.contains("The plumber is Kim") && part.count < 410)
        #expect(book.search("car").isEmpty)
        #expect(book.search("").map(\.title) == ["Garden", "Boiler"])
        #expect(book.read(book.notes[1].id)?.text.hasPrefix("Boiler") == true)
        #expect(book.read("none") == nil)
    }
}
