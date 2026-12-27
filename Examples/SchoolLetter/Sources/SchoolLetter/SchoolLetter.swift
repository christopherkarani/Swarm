import Swarm

@Generable public struct Letter {
    /// Every date the letter mentions.
    public var dates: [SchoolDate]
    public var summary: String
}

@Generable public struct SchoolDate {
    public var title: String
    /// Such as 2027-01-31.
    public var day: String
}

public let findClash = Tool<String, String?>("find_clash", "What is already on one day.", does: .reads, sends: .nowhere)
public let addEvent = Tool<SchoolDate, Nothing>("add_event", "Adds one calendar event.", does: .changes, sends: .nowhere)
public let textSam = Tool<String, Nothing>("text_sam", "Texts Sam.", does: .changes, sends: .internet)

/// The same agent runs on a phone and on a server. Only the `World` differs.
public let schoolLetter = #Agent("school_letter", "Puts a letter's dates on the calendar.") { (text: String) in
    let letter = try await ask("Read this school letter.", about: text, as: Letter.self)
    for date in letter.dates {
        if let clash = try await findClash(date.day) {
            try await textSam("\(date.title) is on the same day as \(clash)")
        }
        try await addEvent(date)
    }
    return letter.dates.count
}
