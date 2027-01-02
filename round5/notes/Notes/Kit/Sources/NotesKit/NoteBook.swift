import Foundation

public struct Note: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public var text: String
    public var changed: Date

    public init(id: UUID = UUID(), text: String = "", changed: Date = Date()) {
        self.id = id
        self.text = text
        self.changed = changed
    }

    /// The first line with words in it.
    public var title: String {
        let line = text.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }
        return line.map { String($0.trimmingCharacters(in: .whitespaces).prefix(80)) } ?? "New note"
    }
}

/// The person's notes, in one file on the phone.
public actor NoteBook {
    private let file: URL
    private var known: [Note]?

    public init(_ file: URL) { self.file = file }

    /// The newest first.
    public func all() throws -> [Note] {
        if let known { return known }
        let notes = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode([Note].self, from: Data(contentsOf: file)) : []
        known = notes.sorted { $0.changed > $1.changed }
        return known!
    }

    /// Saves a note, in place of the one with the same id. An empty one goes away.
    public func save(_ note: Note) throws {
        try write(all().filter { $0.id != note.id } + (note.text.allSatisfy(\.isWhitespace) ? [] : [note]))
    }

    public func remove(_ id: Note.ID) throws { try write(all().filter { $0.id != id }) }

    private func write(_ notes: [Note]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(notes).write(to: file, options: .atomic)
        known = notes.sorted { $0.changed > $1.changed }
    }

    // MARK: For the assistant

    /// Notes with the most of these words first, short enough for a small model.
    public func search(_ text: String) throws -> [FoundNote] {
        var wanted = Set(Self.words(text))
        let plain = wanted.subtracting(Self.empty)
        if !plain.isEmpty { wanted = plain }
        let hits = try all().compactMap { note -> (note: Note, score: Int)? in
            let words = Set(Self.words(note.text)), title = Set(Self.words(note.title))
            let score = wanted.reduce(0) { sum, word in
                sum + (words.contains { Self.fits($0, word) } ? 2 : 0) + (title.contains { Self.fits($0, word) } ? 1 : 0)
            }
            return score > 0 ? (note, score) : nil
        }
        // `all` is sorted by date. That order stays for the same score.
        let best = hits.enumerated().sorted { ($1.element.score, $0.offset) < ($0.element.score, $1.offset) }.prefix(5).map(\.element.note)
        return best.map { Self.found($0, letters: best.count == 1 ? 2000 : 500, around: wanted) }
    }

    public func latest() throws -> [FoundNote] { try all().prefix(5).map { Self.found($0, letters: 300, around: []) } }

    /// Words that say nothing about which note is meant.
    private static let empty: Set<String> = [
        "a", "an", "and", "any", "are", "about", "did", "do", "does", "for", "have", "how", "i", "in", "is", "it", "me", "my", "note", "notes",
        "of", "on", "or", "say", "the", "to", "was", "what", "when", "where", "which", "who", "with",
    ]

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "boiler" also finds "boilers".
    private static func fits(_ one: String, _ other: String) -> Bool {
        one == other || min(one.count, other.count) >= 4 && (one.hasPrefix(other) || other.hasPrefix(one))
    }

    private static func found(_ note: Note, letters: Int, around wanted: Set<String>) -> FoundNote {
        var text = note.text[...]
        if text.count > letters {
            // Starts at the first line that has one of the words.
            var start = text.startIndex
            for line in text.split(whereSeparator: \.isNewline) where words(String(line)).contains(where: { word in wanted.contains { fits(word, $0) } }) {
                start = line.startIndex
                if line.count > letters, let hit = wanted.compactMap({ line.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive])?.lowerBound }).min() {
                    start = line.index(hit, offsetBy: -letters / 4, limitedBy: line.startIndex) ?? line.startIndex
                }
                break
            }
            text = text[start...].prefix(letters)
        }
        return FoundNote(title: note.title, text: String(text), changed: note.changed.formatted(.iso8601.year().month().day()))
    }
}
