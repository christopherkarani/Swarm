import Foundation

// The ordinary functions that the agent calls. A small model is bad at calendars and repeats itself, so this is code.

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

private let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

/// A real day written as 2027-01-31, or nil.
private func date(_ day: String) -> Date? {
    let parts = day.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
    guard day.count == 10, parts.count == 3, let year = parts[0], let month = parts[1], let number = parts[2] else { return nil }
    guard let date = calendar.date(from: DateComponents(year: year, month: month, day: number)), written(date) == day else { return nil }
    return date
}

private func written(_ date: Date) -> String {
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    func two(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }
    return "\(parts.year!)-\(two(parts.month!))-\(two(parts.day!))"
}

private func weekday(_ date: Date) -> String { weekdays[calendar.component(.weekday, from: date) - 1] }
private func adding(_ days: Int, to date: Date) -> Date { calendar.date(byAdding: .day, value: days, to: date)! }

/// Two weeks of days with their names, for the model to look up what "on Friday" means.
func nextDays(_ day: String) -> String {
    guard let first = date(day) else { return day }
    return (0 ..< 14).map { number in
        let date = adding(number, to: first)
        return "\(weekday(date).capitalized) \(written(date))"
    }.joined(separator: "\n")
}

/// One sentence on each line. A memo that is too long for the model is cut at line ends, and so never inside a sentence.
func sentences(_ words: String) -> String {
    var lines = [""]
    var isEnd = false
    for character in words {
        if character.isWhitespace {
            if isEnd || character.isNewline { lines.append("") } else if lines.last?.isEmpty == false { lines[lines.count - 1].append(" ") }
            isEnd = false
        } else {
            lines[lines.count - 1].append(character)
            isEnd = ".!?…。!?".contains(character)
            if "。!?".contains(character) { lines.append(""); isEnd = false }
        }
    }
    let spoken = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    return spoken.joined(separator: "\n")
}

/// Drops empty and repeated tasks, and days and times that can't be right.
func tidy(_ heard: [SpokenTask], _ recorded: String) -> [NewTask] {
    var tasks: [NewTask] = []
    var places: [String: Int] = [:]
    for task in heard {
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let name = plain(title)
        guard !name.isEmpty else { continue }

        let when = task.when?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let time = clock(task.time)
        // Without words about when, a day is made up.
        var day = when.isEmpty ? nil : dueDay(when, task.day, recorded)
        // "Call Kim at three" is about today.
        if day == nil, time != nil, when.isEmpty || plain(when).split(separator: " ").first == "at" { day = date(recorded) == nil ? nil : recorded }
        let new = NewTask(title: title, day: day, time: day == nil ? nil : time, note: day == nil && !when.isEmpty ? when : nil)

        // Said again, or heard in two parts of a long memo. The later one may know more.
        if let place = places[name] {
            if new.day != nil { tasks[place] = new } else if tasks[place].day == nil, new.note != nil { tasks[place] = new }
        } else {
            places[name] = tasks.count
            tasks.append(new)
        }
    }
    return tasks
}

/// Lowercase words only, to compare two texts.
func plain(_ text: String) -> String {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
}

/// The day a task is due. The model's answer, unless the words say plainly that it is another.
private func dueDay(_ when: String, _ guess: String?, _ recorded: String) -> String? {
    guard let today = date(recorded) else { return nil }
    let filler: Set<Substring> = ["by", "in", "on", "this", "at", "the", "morning", "afternoon", "evening", "night", "before", "until"]
    let words = plain(when).split(separator: " ").filter { !filler.contains($0) && !$0.contains(where: \.isNumber) && $0 != "am" && $0 != "pm" }
    let guessed = guess.flatMap(date).flatMap { $0 >= today && $0 <= adding(800, to: today) ? $0 : nil }
    // "This evening" names no other day.
    if words.isEmpty, !when.contains(where: \.isNumber) { return guessed.map(written) ?? recorded }
    if words == ["today"] || words == ["tonight"] { return recorded }
    if words == ["tomorrow"] { return written(adding(1, to: today)) }
    if words.count == 1 || words.count == 2 && words[0] == "next", let name = words.last, let number = weekdays.firstIndex(of: String(name)) {
        if let guessed, weekday(guessed) == weekdays[number] { return written(guessed) }
        let ahead = (number - calendar.component(.weekday, from: today) + 1 + 7) % 7
        return written(adding(ahead == 0 ? 7 : ahead, to: today))
    }
    return guessed.map(written)
}

/// A real time as 15:30, or nil.
private func clock(_ time: String?) -> String? {
    guard let parts = time?.split(separator: ":"), parts.count >= 2, let hour = Int(parts[0]), let minute = Int(parts[1].prefix(2)),
          (0 ..< 24).contains(hour), (0 ..< 60).contains(minute) else { return nil }
    return "\(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
}
