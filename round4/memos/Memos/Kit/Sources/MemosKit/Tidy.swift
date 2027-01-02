import Foundation

// Ordinary functions that the agent calls as steps. They touch nothing outside, so the same memo gives the same list.

func hasWords(_ text: String) -> Bool { text.contains { $0.isLetter || $0.isNumber } }

func addedText(_ count: Int) -> String { count == 1 ? "Added 1 task to Reminders." : "Added \(count) tasks to Reminders." }

/// Drops what isn't a task or was never said, works out each day, and gives every task its mark.
func tidyTasks(_ said: [SaidTask], _ words: String, _ memo: Memo) -> [NewTask] {
    let all = Spoken.tokens(words), stems = Set(Spoken.telling(all).map(stem))
    var found: [(title: String, due: String?, said: String?)] = []
    for one in said where one.kind == .toDo {
        let title = cleanTitle(one.title)
        let about = Spoken.telling(Spoken.tokens(title)).map(stem)
        guard !title.isEmpty else { continue }
        let sentence = Spoken.occurs(one.sentence, in: all, share: 0.8) ? one.sentence : nil
        // Small models sometimes make up a task. One without any trace in the memo isn't shown.
        guard sentence != nil || !about.isEmpty && about.count(where: stems.contains) * 2 >= about.count else { continue }
        let when = one.when.flatMap { Spoken.occurs($0, in: all, share: 1) ? $0 : nil }
        let (due, heard) = Due.find(when: when, sentence: sentence, memo: memo)
        let name = Spoken.tokens(title)
        if let same = found.firstIndex(where: { Spoken.tokens($0.title) == name && ($0.due == due || $0.due == nil || due == nil) }) {
            if found[same].due == nil, due != nil { found[same] = (title, due, heard) }
            continue
        }
        found.append((title, due, heard))
    }
    let day = Due.words(for: memo.recordedAt, zone: memo.zone)
    return found.enumerated().map { index, one in
        NewTask(title: one.title, due: one.due, said: one.said, from: "Voice memo of \(day), \(memo.id)-\(index + 1)")
    }
}

/// Words differ at their end: "called" and "calling".
private func stem(_ word: String) -> String { String(word.prefix(4)) }

private func cleanTitle(_ text: String) -> String {
    let ends = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:-•*"))
    let title = text.trimmingCharacters(in: ends).split(whereSeparator: \.isNewline).joined(separator: " ")
    return title.prefix(1).uppercased() + title.dropFirst()
}

extension NewTask {
    /// The same for this task of this memo each time, and different for any other.
    public var mark: String { from.split(separator: " ").last.map(String.init) ?? from }
    /// The memo it is from.
    public var memoID: String { mark.split(separator: "-").first.map(String.init) ?? mark }
}
