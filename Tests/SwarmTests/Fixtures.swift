import Foundation
import Swarm
import SwarmTesting

@Generable public struct Photo { public var text: String }
/// One date from a letter.
@Generable public struct SchoolDate { public var title: String; public var day: String }
@Generable public struct Letter {
    /// Every date the letter mentions.
    public var dates: [SchoolDate]
    public var summary: String
}

@Generable public struct NewEvent { public var title: String; public var day: String; public var note: String? }

let findClash = Tool<String, String?>("find_clash", "What is already on one day.", does: .reads, sends: .nowhere)
let addEvent = Tool<NewEvent, Nothing>("add_event", "Adds one calendar event.", does: .changes, sends: .nowhere)
let textSam = Tool<String, Nothing>("text_sam", "Texts Sam.", does: .changes, sends: .internet)

let schoolLetter = #Agent("school_letter", "Puts a school letter on the calendar.") { (photo: Photo) in
    let letter = try await ask("Read this school letter.", about: photo, as: Letter.self)
    for date in letter.dates {
        if let clash = try await findClash(date.day) {
            try await addEvent(NewEvent(title: date.title, day: date.day, note: "Same day: \(clash)"))
        } else {
            try await addEvent(NewEvent(title: date.title, day: date.day, note: nil))
        }
    }
    if !letter.dates.isEmpty {
        try await textSam(letter.summary)
    }
    return letter.dates.count
}

let twoDates = Letter(dates: [SchoolDate(title: "Trip", day: "Tue"), SchoolDate(title: "Play", day: "Fri")], summary: "Two dates")

/// A world whose tools only write down what they are given.
func fakeWorld(_ log: ToolLog, _ model: Scripted = Scripted { _ in .answer(twoDates) }, mayReach: Reach = .internet, store: any RunStore = MemoryStore()) -> World {
    World("test", models: [.small: model, .standard: model, .careful: model], mayReach: mayReach, store: store)
        .faking(findClash, log) { $0 == "Tue" ? "dentist" : nil }
        .faking(addEvent, log)
        .faking(textSam, log)
}
