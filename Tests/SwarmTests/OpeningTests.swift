import Foundation
@testable import Swarm
@testable import SwarmCommands
import SwarmTesting
import Testing

@Generable private struct Trip { var title: String; var day: String }
@Generable enum Mood: String { case good, notSoGood }
@Generable struct Note {
    /// What it says.
    var text: String
    var mood: Mood
    var photo: Image?
    var due: Date?
}

private let addTrip = Tool<Trip, Nothing>("add_trip", "Adds one trip.", does: .changes, sends: .nowhere)
private let trips = #Agent("add_trips", "Adds trips.") { (text: String) in
    let trip = try await ask("Read it.", about: text, as: Trip.self)
    try await addTrip(trip)
    return 1
}

private let keepNote = #Agent("keep_note") { (note: Note) in return note.text }
private let chatter = #Agent("chatter") { (message: Message) in return try await reply("Talk.", to: message) }

@Suite struct OpeningTests {
    @Test func theSameStartCarriesOn() async throws {
        let log = ToolLog()
        let world = World("phone", models: [.standard: Scripted { _ in .answer(Trip(title: "Museum", day: "2027-01-31")) }]).faking(addTrip, log)
        let first = try await world.startOnce(trips, "Museum on 31 January")
        // The app was closed while it asked.
        let again = try await world.startOnce(trips, "Museum on 31 January")
        #expect(first.id == again.id && again.status == .waiting)
        #expect(try await world.startOnce(trips, "Something else").id != first.id)
        #expect(again.question?.changes.first?.summary == "Adds one trip: title Museum, day 2027-01-31")
        #expect(try await world.open(of: "add_trips", for: .owner) != nil)
        let done = try await world.approve(again)
        #expect(done.output == 1 && RunProgress(done.saved).done == 2)
        // It has ended, so this is a new one.
        #expect(try await world.startOnce(trips, "Museum on 31 January").id != first.id)
        #expect(await log.uses.count == 1)
    }

    @Test func writesIntents() throws {
        let text = try Intents.write([trips.blueprint, keepNote.blueprint, chatter.blueprint], world: "world")
        for part in [
            "import SwarmTests", "struct AddTripsIntent: LongRunningIntent, CancellableIntent {", #"static let title: LocalizedStringResource = "Add trips""#,
            #"@Parameter(title: "Text", description: "What it works on") var text: String"#, "= .requiresAuthentication", "try await runAgent(addTrips, text, in: world)", "ReturnsValue<Int> & ProvidesDialog",
            #"@Parameter(title: "Text", description: "What it says.") var text: String"#, "enum KeepNoteMood: String, AppEnum {", #".notSoGood: "Not so good","#,
            "supportedContentTypes: [.image]) var photo: IntentFile?",
            "Note(text: text, mood: Mood(rawValue: mood.rawValue)!, photo: photo.map { Image($0) }, due: due)", "runAgent(chatter, Message(text), in: world)",
        ] { #expect(text.contains(part), "\(part) is missing in:\n\(text)") }
    }

    @Test func leavesOutWhatAShortcutCannotStart() throws {
        let many = #Agent("many_notes") { (notes: [Note]) in return notes.count }
        let text = try Intents.write([trips.blueprint, many.blueprint], world: "world")
        #expect(text.contains("// Left out: many_notes takes") && text.contains("struct AddTripsIntent") && !text.contains("ManyNotesIntent"))
        #expect(throws: Failure.self) { try Intents.write([many.blueprint], world: "world") }
    }

    @Test func aNoIsNotAMistake() async throws {
        let world = World("phone", models: [.standard: Scripted { _ in .answer(Trip(title: "Museum", day: "2027-01-31")) }]).faking(addTrip, ToolLog())
        let run = try await world.start(trips, "Museum")
        let question = try #require(run.question)
        #expect(question.changes[0].fields.map(\.name) == ["title", "day"])
        #expect(try await world.answer(question.id, .no, by: .owner) == .accepted)
        let ended = try await world.resume(run)
        #expect(ended.failure?.saidNo == true)
        // Saved before this was known.
        #expect(try JSONDecoder().decode(Failure.self, from: Data(#"{"line": 1, "problem": "p", "fix": ""}"#.utf8)).saidNo == false)
    }

    @Test func noticesAnIntentThatNoLongerFits() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("AgentIntents.swift")
        let world = World("t", models: [.standard: Scripted([])]).faking(addTrip, ToolLog())
        let commands = Commands(world, agents: [trips], sources: folder)
        #expect(await commands.perform(["intents", file.path]).1)
        #expect(await commands.perform(["check"]).1)
        // It isn't written over.
        #expect(await !commands.perform(["intents", file.path]).1)
        try String(contentsOf: file, encoding: .utf8).replacingOccurrences(of: "// agent: add_trips ", with: "// agent: add_trips 0").write(to: file, atomically: true, encoding: .utf8)
        let (report, worked) = await commands.perform(["check"])
        #expect(!worked && report.json.contains("another version of it"))
    }

    @Test func noticesWhatKeepsSiriFromChoosingWell() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("SiriTools.swift")
        let world = World("t", models: [.standard: Scripted([])]).faking(addTrip, ToolLog())
        let one = Commands(world, agents: [trips], sources: folder), both = Commands(world, agents: [trips, keepNote], sources: folder)
        func problems(_ commands: Commands) async -> String { await commands.perform(["check"]).0.json }
        #expect(await !problems(both).contains("Siri"))
        #expect(await one.perform(["siri", file.path]).1)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("extension AddTripsIntent: ToolIntent {}"))
        #expect(await !problems(one).contains("hides all App Shortcuts"))
        let found = await problems(both)
        #expect(found.contains("Siri can't start keep_note any more") && found.contains("fills in `photo`"))
        #expect(await !one.perform(["siri", "--requests"]).1)
        let (test, _) = await one.perform(["siri", "--requests", "--app", "Trips", "--bundle", "com.example.trips"])
        #expect(test.text.contains(#"("In Trips, add trips", "AddTripsIntent"),"#))
    }

    @Test func pretendsWithAnyShape() throws {
        #expect(Note.shape.mismatch(Note.shape.blank) == nil)
        #expect(try Note.shape.blank.decoded(as: Note.self).photo == nil)
        #expect(try Int.shape.blank.decoded(as: Int.self) == 0)
        #expect(try [Trip].shape.blank.decoded(as: [Trip].self).isEmpty)
        #expect(try Trip.shape.blank.decoded(as: Trip.self).title == "Test")
    }
}
