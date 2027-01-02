import Foundation

public struct Note: Codable, Sendable, Hashable, Identifiable {
    public let id: Int
    public var text: String
    public var changed: Date

    public init(id: Int, text: String, changed: Date) {
        self.id = id
        self.text = text
        self.changed = changed
    }

    /// The first line with something on it.
    public var title: String {
        text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "New note"
    }
}

/// The person's notes, in one file.
public actor NoteBook {
    private struct Saved: Codable {
        /// Never used again, also after its note was deleted.
        var lastID = 0
        var notes: [Note] = []
    }

    private let file: URL
    private var loaded: Saved?

    public init(_ file: URL) { self.file = file }

    /// The newest first.
    public func all() throws -> [Note] { try load().notes.sorted { ($0.changed, $0.id) > ($1.changed, $1.id) } }

    public func note(_ id: Int) throws -> Note? { try load().notes.first { $0.id == id } }

    @discardableResult
    public func add(_ text: String, at now: Date = Date()) throws -> Note {
        var saved = try load()
        saved.lastID += 1
        let note = Note(id: saved.lastID, text: text, changed: now)
        saved.notes.append(note)
        try save(saved)
        return note
    }

    /// Does nothing if the note is gone or says this already.
    public func change(_ id: Int, to text: String, at now: Date = Date()) throws {
        var saved = try load()
        guard let index = saved.notes.firstIndex(where: { $0.id == id }), saved.notes[index].text != text else { return }
        saved.notes[index].text = text
        saved.notes[index].changed = now
        try save(saved)
    }

    public func delete(_ ids: Set<Int>) throws {
        var saved = try load()
        saved.notes.removeAll { ids.contains($0.id) }
        try save(saved)
    }

    /// Throws when the file is there and can't be read, so that it is never written over.
    private func load() throws -> Saved {
        if let loaded { return loaded }
        let saved = FileManager.default.fileExists(atPath: file.path) ? try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file)) : Saved()
        loaded = saved
        return saved
    }

    private func save(_ saved: Saved) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        loaded = saved
    }
}

// MARK: For the assistant

extension NoteBook {
    /// What `search_notes` gives: few and short enough for a small model.
    func found(_ text: String) throws -> [FoundNote] {
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        return try NoteSearch.best(all(), for: text).prefix(5).map { note in
            FoundNote(id: note.id, title: String(note.title.prefix(80)), text: NoteSearch.excerpt(note.text, for: text), changed: note.changed.formatted(day))
        }
    }

    /// What `read_note` gives.
    func read(_ wanted: NotePage) throws -> NoteText? {
        guard let note = try note(wanted.id) else { return nil }
        let pages = NoteSearch.pages(note.text), index = min(max(wanted.page, 1), pages.count) - 1
        return NoteText(title: String(note.title.prefix(80)), text: pages[index], pages: pages.count)
    }
}
