import Swarm

/// What day it is on this phone.
public let lookAtClock = Tool<Nothing, Today>("look_at_clock", "What day it is.", does: .reads, sends: .nowhere)
/// The events on these days, such as "Friday 5 February 2027".
public let whatsOn = Tool<[String], [SavedEvent]>("whats_on", "What the calendar has on these days.", does: .reads, sends: .nowhere, resultMayReach: .nowhere)
public let addEvent = Tool<SchoolEvent, Nothing>("add_event", "Adds a calendar event.", does: .changes, sends: .nowhere)

/// Reads the words of a letter and puts its dates on the calendar, after a yes. Returns what to tell the person.
///
/// Code finds the days and times. The model only says what happens on each, and sees a few sentences at a time.
public let schoolLetter = #Agent("school_letter", "Puts a school letter's dates on the calendar.") { (letter: String) in
    if isUnreadable(letter) { return "I couldn't read this letter. Nothing was added." }
    let today = try await lookAtClock()
    let found = findDates(letter, today)
    if found.days.isEmpty { return sayResult(found, [], [], []) }
    let named = try await collect(found.days) { day in
        let happenings = try await attempt {
            return try await ask(
                "This is part of a school letter. Say what happens on `day`, as a parent would write it on a calendar: usually one thing. A last day to pay or to give something back counts too. Leave out what happens on other days. Give an empty list only if `day` is just mentioned and nothing happens.",
                about: whatToName(day), as: [Happening].self)
        } otherwise: {
            return ownWords(day)
        }
        return NamedDay(day: day, happenings: happenings)
    }
    let planned = planEvents(named)
    if planned.isEmpty { return sayResult(found, named, planned, []) }
    let saved = try await whatsOn(daysOf(planned))
    let missing = stillMissing(planned, saved)
    for event in missing {
        try await addEvent(event)
    }
    return sayResult(found, named, planned, missing)
}
