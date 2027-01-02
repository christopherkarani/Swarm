import Foundation
import Observation

public struct Note: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public var text: String
    public var changed: Date

    public init(id: String = UUID().uuidString, text: String, changed: Date = Date()) {
        self.id = id
        self.text = text
        self.changed = changed
    }

    public var isEmpty: Bool { text.allSatisfy(\.isWhitespace) }
    /// The first line with words in it.
    public var title: String {
        let line = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        return line.map { String($0.trimmingCharacters(in: .whitespaces).prefix(80)) } ?? "New note"
    }
}

/// The person's notes, in one file on this device.
@Observable @MainActor public final class Notebook {
    /// The one that was changed last comes first.
    public private(set) var notes: [Note]
    private let file: URL

    /// Throws if the file is there and can't be read, so that it is never written over.
    public init(_ file: URL) throws {
        self.file = file
        notes = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode([Note].self, from: Data(contentsOf: file)) : []
    }

    /// Saves a note, new or changed. One without words is taken out.
    public func save(_ note: Note) throws {
        if let old = notes.first(where: { $0.id == note.id }), old.text == note.text { return }
        var new = notes.filter { $0.id != note.id }
        if !note.isEmpty { new.insert(note, at: 0) }
        try write(new)
    }

    public func delete(_ id: String) throws { try write(notes.filter { $0.id != id }) }

    private func write(_ new: [Note]) throws {
        guard new != notes else { return }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(new).write(to: file, options: .atomic)
        notes = new
    }

    // MARK: For the assistant

    /// Notes with the most of these words first, then the newest. Each comes with the part around the first word found.
    public func search(_ text: String, limit: Int = 5, letters: Int = 400) -> [FoundNote] {
        let wanted = Words.of(text)
        if wanted.isEmpty { return notes.prefix(limit).map { found($0, part: String($0.text.prefix(letters))) } }
        let hits = notes.enumerated().compactMap { index, note -> (score: Int, index: Int, note: Note)? in
            let score = Words.shared(wanted, Words.of(note.text)) * 2 + Words.shared(wanted, Words.of(note.title))
            return score > 0 ? (score, index, note) : nil
        }
        return hits.sorted { ($1.score, $0.index) < ($0.score, $1.index) }.prefix(limit).map { found($0.note, part: Self.part($0.note.text, wanted, letters)) }
    }

    /// The beginning of one note, as much as a small model can take.
    public func read(_ id: String, letters: Int = 3000) -> FoundNote? {
        notes.first { $0.id == id }.map { found($0, part: $0.text.count > letters ? "\($0.text.prefix(letters))… (the note goes on)" : $0.text) }
    }

    private func found(_ note: Note, part: String) -> FoundNote {
        FoundNote(id: note.id, title: note.title, changed: note.changed.formatted(.iso8601.year().month().day()), text: part)
    }

    private static func part(_ text: String, _ wanted: Set<String>, _ letters: Int) -> String {
        guard text.count > letters else { return text }
        let first = text.split { !$0.isLetter && !$0.isNumber }.first { Words.shared(Words.of(String($0)), wanted) > 0 }
        let start = first.flatMap { text.index($0.startIndex, offsetBy: -letters / 4, limitedBy: text.startIndex) } ?? text.startIndex
        return (start > text.startIndex ? "…" : "") + text[start...].prefix(letters) + "…"
    }
}

/// Compares texts by their words.
enum Words {
    private static let common: Set<String> = [
        "the", "and", "for", "not", "with", "that", "this", "like", "want", "prefer", "they", "person", "alway", "never", "them", "their",
        "has", "are", "you", "your", "have", "when", "from", "was", "what", "which", "about", "but", "all", "any", "can", "note", "please",
    ]

    static func of(_ text: String) -> Set<String> {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map { $0.count > 3 && $0.hasSuffix("s") ? $0.dropLast() : $0 }
        // Short words say little in Latin letters, and a lot in Chinese, Japanese or Korean. Numbers always count.
        return Set(words.filter { $0.count > 2 || $0.contains { !$0.isASCII || $0.isNumber } }.map(String.init)).subtracting(common)
    }

    /// How many of these words the others have, also in a longer or shorter form, such as "meat" in "meatless".
    static func shared(_ some: Set<String>, _ others: Set<String>) -> Int {
        some.count { word in
            others.contains(word) || others.contains { min($0.count, word.count) > 3 && ($0.hasPrefix(word) || word.hasPrefix($0)) }
        }
    }
}
