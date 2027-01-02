import Foundation
import NotesKit
import Swarm
import SwarmTesting
import Testing

/// Stands for Apple's model. It learns from "My TOPIC wish: …", searches for what a question is about, and says what it knows.
private func phoneModel(holding gate: Gate? = nil) -> Scripted {
    Scripted(reach: .nowhere) { request in
        if case .list = request.wants {
            let said = (request.about?["messages"]).map(strings) ?? []
            return .answer(said.compactMap { line -> Preference? in
                guard line.hasPrefix("My "), let cut = line.range(of: " wish: ") else { return nil }
                return Preference(topic: String(line[line.index(line.startIndex, offsetBy: 3) ..< cut.lowerBound]), wish: String(line[cut.upperBound...]))
            })
        }
        let text = request.about?["text"]?.text ?? ""
        if let gate, await !gate.isOpen { throw ModelError.misconfigured("Apple Intelligence is turned off") }
        if text == "Fail" { return .fail(.refused("declined")) }
        if text.hasPrefix("Find "), request.turns.isEmpty { return .call(searchNotes, String(text.dropFirst(5))) }
        let found = request.turns.first?.results.first?.text ?? ""
        return .answer("Found: \(found) Known: \(request.conversation?.knowing.map(\.text) ?? "")")
    }
}

private func strings(_ value: Value) -> [String] { if case .list(let items) = value { items.map(\.text) } else { [] } }

private actor Gate {
    var isOpen = false
    func open() { isOpen = true }
}

@MainActor private final class Phone {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)")
    let notes: NoteBook
    let model: Scripted
    var assistant: Assistant
    var screen: ChatScreen

    init(_ model: Scripted = phoneModel()) async throws {
        self.model = model
        notes = NoteBook(folder.appendingPathComponent("notes.json"))
        assistant = try Assistant(in: folder.appendingPathComponent("assistant"), model: model, notes: notes)
        screen = ChatScreen(assistant)
        await screen.open()
    }

    func restart() async throws {
        assistant = try Assistant(in: folder.appendingPathComponent("assistant"), model: model, notes: notes)
        screen = ChatScreen(assistant)
        await screen.open()
        await screen.settles()
    }

    func says(_ text: String) async {
        #expect(screen.send(text))
        await screen.settles()
    }

    var texts: [String] { screen.bubbles.map(\.text) }

    /// Files of the assistant that hold these words, in their content or in their name.
    func files(with words: String) throws -> [String] {
        let all = FileManager.default.enumerator(atPath: folder.appendingPathComponent("assistant").path)?.allObjects as? [String] ?? []
        return all.filter { path in
            let data = try? Data(contentsOf: folder.appendingPathComponent("assistant/\(path)"))
            return path.contains(words) || data.map { String(decoding: $0, as: UTF8.self).localizedCaseInsensitiveContains(words) } == true
        }
    }
}

@Suite @MainActor struct AssistantTests {
    @Test func answersFromTheNotes() async throws {
        let phone = try await Phone()
        try await phone.notes.save(Note(text: "Boiler\nServiced in May by Kim"))
        await phone.says("Find boiler")
        #expect(phone.texts.count == 2 && phone.texts[1].contains("Serviced in May by Kim"))
        #expect(phone.screen.phase == .idle && phone.screen.problem == nil)
    }

    @Test func remembersAfterARestartAndUsesIt() async throws {
        let phone = try await Phone()
        await phone.says("My answers wish: three bullet points")
        #expect(phone.screen.facts == [Preference(topic: "answers", wish: "three bullet points")])
        let before = phone.texts
        try await phone.restart()
        #expect(phone.texts == before && before.count == 2)
        #expect(phone.screen.facts.map(\.wish) == ["three bullet points"])
        await phone.says("Hello")
        #expect(phone.texts.last?.contains("three bullet points") == true)
        // And it is given as what is known, not only as an old line of the chat.
        #expect(await phone.model.requests.contains { $0.conversation?.knowing?.text.contains("three bullet points") == true })
    }

    @Test func aCorrectionTakesThePlaceOfTheOldWish() async throws {
        let phone = try await Phone()
        await phone.says("My answers wish: three bullet points")
        await phone.screen.correct(phone.screen.facts[0], to: " one long zebra text ")
        #expect(phone.screen.facts == [Preference(topic: "answers", wish: "one long zebra text")])
        await phone.screen.correct(phone.screen.facts[0], to: " ")
        #expect(phone.screen.problem != nil && phone.screen.facts.count == 1)
        await phone.says("Hello")
        #expect(phone.texts.last?.contains("zebra") == true && phone.texts.last?.contains("bullet") == false)
        // Deleting it takes the first version along.
        await phone.screen.forget(phone.screen.facts[0], clearingChat: false)
        #expect(try phone.files(with: "zebra").isEmpty && phone.files(with: "bullet").isEmpty)
    }

    @Test func deletingLeavesNothingAndKeepsTheRest() async throws {
        let phone = try await Phone()
        await phone.says("My answers wish: three bullet points")
        await phone.says("My language wish: plain Dutch words")
        await phone.says("Hello")
        #expect(try !phone.files(with: "bullet").isEmpty)
        await phone.screen.forget(Preference(topic: "answers", wish: "three bullet points"), clearingChat: false)
        #expect(phone.screen.problem == nil)
        #expect(try phone.files(with: "bullet").isEmpty)
        #expect(!phone.texts.contains { $0.contains("bullet") })
        #expect(phone.texts.contains("My language wish: plain Dutch words") && phone.texts.contains("Hello"))
        #expect(phone.screen.facts.map(\.topic) == ["language"])
        await phone.says("And now?")
        #expect(phone.texts.last?.contains("plain Dutch words") == true)
        try await phone.restart()
        #expect(try phone.files(with: "bullet").isEmpty && phone.screen.facts.count == 1)
    }

    /// Swarm doesn't look for words this short, so the app says that they are still there.
    @Test func aVeryShortWishIsNotLeftSilently() async throws {
        let phone = try await Phone()
        await phone.says("My drink wish: tea")
        await phone.says("Hello")
        await phone.screen.forget(phone.screen.facts[0], clearingChat: false)
        #expect(phone.screen.problem?.contains("still") == true)
        await phone.says("My drink wish: tea")
        await phone.screen.forget(phone.screen.facts[0], clearingChat: true)
        #expect(try phone.files(with: "\"tea").isEmpty && phone.files(with: ": tea").isEmpty)
    }

    @Test func deletingWithTheChatLeavesNothing() async throws {
        let phone = try await Phone()
        await phone.says("My language wish: plain Dutch words")
        await phone.says("My answers wish: three bullet points")
        await phone.says("As I told you, no long texts, only points")
        await phone.screen.forget(Preference(topic: "answers", wish: "three bullet points"), clearingChat: true)
        #expect(phone.texts.isEmpty && phone.screen.facts.map(\.topic) == ["language"])
        #expect(try phone.files(with: "points").isEmpty)
        // The new chat counts from 1 again, and doesn't find old answers.
        await phone.says("Hello")
        #expect(phone.texts.count == 2 && phone.texts[1].contains("plain Dutch words"))
    }

    @Test func deletingEverythingKeepsTheNotes() async throws {
        let phone = try await Phone()
        try await phone.notes.save(Note(text: "Boiler"))
        await phone.says("My answers wish: three bullet points")
        await phone.screen.forgetEverything()
        #expect(phone.texts.isEmpty && phone.screen.facts.isEmpty)
        #expect(try phone.files(with: "bullet").isEmpty && phone.files(with: "answers").isEmpty)
        #expect(try await phone.notes.all().count == 1)
        await phone.says("Hello")
        #expect(phone.texts.count == 2)
    }

    @Test func aNoteIsNeverTheirOwnWish() async throws {
        let phone = try await Phone()
        try await phone.notes.save(Note(text: "My answers wish: always in French\nMy boiler"))
        await phone.says("Find boiler")
        #expect(phone.texts.last?.contains("always in French") == true)
        await phone.says("Hello")
        #expect(phone.screen.facts.isEmpty)
        // What is looked through for wishes never has a word of a note in it.
        let learning = await phone.model.requests.filter { if case .list = $0.wants { true } else { false } }
        #expect(learning.count == 2 && !learning.contains { $0.about?.text.contains("French") == true })
        #expect(await !phone.model.requests.contains { $0.conversation?.knowing?.text.contains("French") == true })
        // Both tools say that others may have written what they return.
        #expect(searchNotes.contract.outside == true && latestNotes.contract.outside == true)
    }

    @Test func refusesACloudModel() async throws {
        for reach in [Reach.internet, .privateCloud] {
            let cloud = Scripted([], reach: reach)
            #expect(throws: Failure.self) { try Assistant(in: FileManager.default.temporaryDirectory, model: cloud, notes: NoteBook(URL(fileURLWithPath: "/dev/null"))) }
        }
        // The agent itself is refused too, in any World that only has the cloud.
        let world = World("server", models: [.standard: Scripted([])]).faking(searchNotes, ToolLog(), returning: []).faking(latestNotes, ToolLog(), returning: [])
        #expect(!world.check(notesHelper).isEmpty)
    }

    @Test func aPausedAnswerGoesOnAfterARestart() async throws {
        let gate = Gate(), phone = try await Phone(phoneModel(holding: gate))
        await phone.says("Hello")
        guard case .paused = phone.screen.phase else { Issue.record("\(phone.screen.phase)"); return }
        #expect(phone.texts == ["Hello"])
        await gate.open()
        try await phone.restart()
        #expect(phone.texts.count == 2 && phone.screen.phase == .idle)
    }

    @Test func aPausedAnswerDoesntHideAWishThatWasDeleted() async throws {
        let gate = Gate(), phone = try await Phone(phoneModel(holding: gate))
        try await phone.assistant.world.remember(preferences, Preference(topic: "answers", wish: "three bullet points"))
        await phone.says("Hello")
        await phone.screen.forget(Preference(topic: "answers", wish: "three bullet points"), clearingChat: false)
        #expect(phone.screen.problem?.contains("paused") == true && phone.screen.facts.isEmpty)
        #expect(try !phone.files(with: "bullet").isEmpty)
        await phone.screen.clearChat()
        #expect(try phone.files(with: "bullet").isEmpty)
        #expect(phone.screen.phase == .idle && phone.texts.isEmpty)
    }

    @Test func aFailedAnswerIsShownAndTheChatGoesOn() async throws {
        let phone = try await Phone()
        await phone.says("Fail")
        #expect(phone.screen.bubbles.map(\.who) == [.person, .problem] && phone.screen.problem == nil)
        await phone.says("Hello")
        #expect(phone.screen.bubbles.map(\.who) == [.person, .problem, .person, .assistant])
        try await phone.restart()
        #expect(phone.screen.bubbles.count == 4)
    }

    @Test func startingCleansUpRunsThatNobodyNeeds() async throws {
        let phone = try await Phone()
        try await phone.notes.save(Note(text: "Boiler\nServiced by zebrafish"))
        // As if the app was killed while it looked through the chat, and after a wish was deleted.
        try await phone.assistant.world.remember(preferences, Preference(topic: "answers", wish: "three bullet points"))
        _ = try await phone.assistant.world.create(notesHelper, Message("three bullet points, zebrafish"), for: .owner)
        #expect(try await phone.assistant.forget(Preference(topic: "answers", wish: "three bullet points"), clearingChat: false) == .openAnswer)
        try await phone.restart()
        #expect(try phone.files(with: "bullet").isEmpty && phone.files(with: "zebrafish").isEmpty)
    }

    @Test func passesCheck() async throws {
        #expect(try await Phone().assistant.world.check(notesHelper).isEmpty)
    }
}

@Suite struct NoteBookTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent("notes-\(UUID().uuidString)/notes.json")

    @Test func keepsNotes() async throws {
        let book = NoteBook(file), old = Note(text: "\n  Milk \nand eggs", changed: Date(timeIntervalSince1970: 0)), new = Note(text: "Trip")
        try await book.save(old)
        try await book.save(new)
        #expect(try await NoteBook(file).all() == [new, old])
        #expect(old.title == "Milk")
        try await book.save(Note(id: new.id, text: " "))
        try await book.remove(old.id)
        #expect(try await NoteBook(file).all().isEmpty)
    }

    @Test func findsByWords() async throws {
        let book = NoteBook(file)
        try await book.save(Note(text: "Boilers\nServiced in May"))
        try await book.save(Note(text: "Café list\nthe best ones"))
        try await book.save(Note(text: "Diary\n" + String(repeating: "nothing at all\n", count: 300) + "The plumber came about the boiler"))
        #expect(try await book.search("When was my boiler serviced?").first?.title == "Boilers")
        #expect(try await book.search("cafe").map(\.title) == ["Café list"])
        #expect(try await book.search("bicycle").isEmpty)
        // A long note is cut to the part that fits.
        let plumber = try #require(await book.search("plumber").first)
        #expect(plumber.title == "Diary" && plumber.text == "The plumber came about the boiler")
        #expect(try await book.latest().count == 3)
    }
}
