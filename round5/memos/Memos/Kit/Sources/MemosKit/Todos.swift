import Foundation

func hasNoWords(_ text: String) -> Bool { !text.contains { $0.isLetter || $0.isNumber } }

func recordedText(_ memo: Memo) -> String { Due(memo.recordedAt, in: zone(memo)).text }

private func zone(_ memo: Memo) -> TimeZone { TimeZone(identifier: memo.timeZone) ?? .gmt }

/// Turns what the model found into tasks for the person: leaves out what nobody said and what was said twice, and works
/// out days and times from when the memo was recorded.
func todos(_ spoken: [SpokenTask], _ words: String, _ memo: Memo) -> [Todo] {
    let all = plainWords(words), known = Set(When.tokens(words))
    var found: [Todo] = []
    for one in spoken {
        var title = one.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hasNoWords(title), wasSaid(plainWords(one.said), in: all) else { continue }
        var due: Due?
        // A time that isn't in the memo was made up.
        if let when = one.when, !hasNoWords(when), When.tokens(when).allSatisfy({ known.contains($0) || When.fillers.contains($0) }) {
            let read = When.read(when, from: memo.recordedAt, in: zone(memo))
            due = read.due
            // What can't be put in a date, such as "every" or "after Easter", stays readable.
            if !read.isWhole, !title.localizedCaseInsensitiveContains(when) { title += " (\(when.trimmingCharacters(in: .whitespacesAndNewlines)))" }
        }
        let new = Todo(task: title, when: due?.text), name = plainWords(title)
        if let same = found.firstIndex(where: { plainWords($0.task) == name && ($0.when == new.when || $0.when == nil || new.when == nil) }) {
            if found[same].when == nil { found[same] = new }
        } else {
            found.append(new)
        }
    }
    return found
}

private func plainWords(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
}

/// Whether the memo has these words, in one place. Small models change a word now and then, so half of them is enough.
private func wasSaid(_ said: [String], in all: [String]) -> Bool {
    guard !said.isEmpty else { return false }
    let wanted = Set(said), size = said.count + 4
    var counts: [String: Int] = [:]
    for (index, word) in all.enumerated() {
        if wanted.contains(word) { counts[word, default: 0] += 1 }
        if index >= size, let count = counts[all[index - size]] { counts[all[index - size]] = count == 1 ? nil : count - 1 }
        if counts.count * 2 >= wanted.count { return true }
    }
    return false
}
