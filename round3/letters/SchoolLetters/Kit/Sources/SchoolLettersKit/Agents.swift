import Swarm

/// A letter as text, as a photo, or both.
@Generable public struct Letter {
    /// The words of the letter.
    public var text: String?
    /// A photo of the letter, when its words aren't there.
    public var photo: Image?
}

/// What a model finds. It only copies the date: which day that is gets worked out in Swift.
@Generable public struct LetterDate {
    /// A short name for the calendar that says what happens and for whom, such as Year 4 museum trip.
    public var title: String
    /// The date, copied exactly as the letter writes it, such as Friday 12 March.
    public var date: String
    /// The time, copied exactly as the letter writes it, such as 9.30am to 3pm. Empty if the letter gives none.
    public var time: String?
}

/// What is asked about, and then added. People read every field, so each is written for them.
@Generable public struct SchoolEvent {
    public var title: String
    /// Such as Friday 12 March 2027.
    public var day: String
    /// The last day, if it is another one.
    public var until: String?
    /// Such as 09:00, or 09:00 to 15:30.
    public var time: String?
    /// What to look at twice.
    public var check: String?
    /// The words of the letter.
    public var letter: String
}

/// What this phone says about today.
@Generable public struct Phone {
    public var year: Int
    public var month: Int
    public var day: Int
    /// Whether 3/12 is March 12 here.
    public var monthFirst: Bool
}

/// A letter's dates, sorted.
@Generable public struct Reading {
    public var events: [SchoolEvent]
    /// What to tell about the other dates.
    public var notes: [String]
}

public let lookAtPhone = Tool<Nothing, Phone>("look_at_phone", "Today's date, and how dates are written here.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let readPhoto = Tool<Image, String>("read_photo", "Reads the words in a photo.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let isOnCalendar = Tool<SchoolEvent, Bool>("is_on_calendar", "Looks on the calendar.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let addEvent = Tool<SchoolEvent, Nothing>("add_event", "Adds to your calendar.", does: .changes, sends: .nowhere)

let nothingToRead = "I couldn't read any words in this letter, so nothing was added. Try a sharper photo, or paste the text."

/// Puts a school letter's dates on the calendar.
public let schoolLetter = #Agent("school_letter", "Puts a school letter's dates on the calendar.") { (letter: Letter) in
    let pages = try await collect(photosOfLetter(letter)) { photo in return try await readPhoto(photo) }
    let words = wordsOfLetter(letter, pages)
    if words.isEmpty { return nothingToRead }
    let phone = try await lookAtPhone()
    // A letter without a date never reaches the model, which could make one up.
    if !hasDates(words, phone) { return noDatesReport(words, phone) }
    let found = try await ask("List every event, deadline and day off in this school letter that has a date. Copy each date and time exactly as the letter writes them. Leave out the day the letter itself was written. If there are none, give an empty list.", about: words, as: [LetterDate].self, long: .inPieces)
    let reading = sortDates(words, phone, found)
    let new = try await collect(reading.events, as: SchoolEvent.self) { event in
        let isThere = try await isOnCalendar(event)
        return isThere ? nil : event
    }
    for event in new { try await addEvent(event) }
    return letterReport(reading, new)
}
