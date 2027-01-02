import Foundation
import Swarm

// The steps of the agent that need no model: the same letter on the same day always gives the same answer.

func photosOfLetter(_ letter: Letter) -> [Image] { letter.photo.map { [$0] } ?? [] }

/// Empty when there is nothing to read: a photo of a cat can give a stray sign or two.
func wordsOfLetter(_ letter: Letter, _ pages: [String]) -> String {
    let all = ([letter.text ?? ""] + pages).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    return all.filter { $0.isLetter || $0.isNumber }.count < 3 ? "" : all
}

func hasDates(_ words: String, _ phone: Phone) -> Bool { !LetterText(words, phone).mentions.isEmpty }

func noDatesReport(_ words: String, _ phone: Phone) -> String {
    (["I found no date with a day and a month in this letter, so nothing was added."] + vagueNotes(LetterText(words, phone))).joined(separator: " ")
}

private func vagueNotes(_ letter: LetterText) -> [String] {
    let vague = letter.vague.prefix(4).map { "“\($0)”" }
    return vague.isEmpty ? [] : ["Look up yourself which day this is: \(vague.joined(separator: ", "))."]
}

/// Keeps what is really in the letter, with the right day and time, and says what happened to the other dates.
func sortDates(_ words: String, _ phone: Phone, _ found: [LetterDate]) -> Reading {
    let letter = LetterText(words, phone), today = Day(phone.year, phone.month, phone.day)!
    var entries: [(entry: Entry, check: String?)] = [], past: [(day: Day, title: String)] = [], used: Set<Day> = []
    for one in found {
        let mentions = letter.mentions(like: one.date)
        for day in Set(mentions.map(\.day)).sorted() {
            // A letter can name a day more than once. The best place is the one that is about this event.
            let title = one.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            func fits(_ mention: Mention) -> Int { Likeness.shared(title, letter.words(about: mention)) * 2 + (letter.clock(for: mention, said: one.time) == nil ? 0 : 1) }
            let same = mentions.filter { $0.day == day }
            let mention = same.dropFirst().reduce(same[0]) { fits($1) > fits($0) ? $1 : $0 }
            used.insert(day)
            let quote = letter.words(about: mention)
            let name = title.isEmpty ? String(quote.prefix(80)) : String(title.prefix(80))
            guard (mention.until ?? day) >= today else {
                if !past.contains(where: { $0.day == day }) { past.append((day, name)) }
                continue
            }
            let new = Entry(title: name, day: day, until: mention.until, clock: letter.clock(for: mention, said: one.time), words: quote)
            let check = mention.wrongWeekday.map { "The letter says \($0), but this day is a \(Day.weekdays[day.weekday])" }
            if let index = entries.firstIndex(where: { $0.entry.isSame(as: new) }) {
                // One line of the letter with two events at the same time is one entry with both names.
                if !Likeness.isClose(entries[index].entry.title, name) { entries[index].entry.title += " / \(name)" }
                if entries[index].entry.clock == nil { entries[index].entry.clock = new.clock }
            } else {
                entries.append((new, check))
            }
        }
    }
    entries.sort { ($0.entry.day.number, $0.entry.clock?.start ?? -1) < ($1.entry.day.number, $1.entry.clock?.start ?? -1) }

    var notes: [String] = []
    if !past.isEmpty { notes.append("Already past, so not added: \(past.map { "\($0.title), \($0.day.written)" }.joined(separator: "; ")).") }
    let left = Set(letter.mentions.map(\.day)).subtracting(used).filter { $0 > today }.sorted()
    if !left.isEmpty { notes.append("Also in the letter, and not added: \(left.map(\.written).joined(separator: ", ")).") }
    return Reading(events: entries.map { SchoolEvent($0.entry, check: $0.check) }, notes: notes + vagueNotes(letter))
}

func letterReport(_ reading: Reading, _ new: [SchoolEvent]) -> String {
    let there = reading.events.count - new.count
    var lines: [String] = []
    if !new.isEmpty {
        lines.append("Added \(new.count == 1 ? "1 date" : "\(new.count) dates") to your calendar.")
        if there > 0 { lines.append("\(there) \(there == 1 ? "was" : "were") already there.") }
    } else if there > 0 {
        lines.append(there == 1 ? "This date is already on your calendar, so nothing was added." : "All \(there) dates are already on your calendar, so nothing was added.")
    } else {
        lines.append("I found no event to add in this letter, so nothing was added.")
    }
    return (lines + reading.notes).joined(separator: " ")
}
