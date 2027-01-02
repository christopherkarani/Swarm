import Foundation

/// Finds notes by words, in any case, with or without accents, and in near forms such as "boiler" and "boilers".
public enum NoteSearch {
    /// The best first. Notes with more of the words come before those with fewer, rare words count for more, and so do
    /// titles. Without any words, the notes stay in the order given.
    public static func best(_ notes: [Note], for text: String) -> [Note] {
        let wanted = terms(text)
        guard !wanted.isEmpty else { return words(text).isEmpty ? notes : [] }
        let read = notes.map { (note: $0, words: Set(words($0.text)), title: Set(words($0.title))) }
        var scores = [Double](repeating: 0, count: read.count)
        for term in wanted {
            let hits = read.indices.filter { read[$0].words.contains { fits($0, term) } }
            let weight = log(1 + Double(read.count) / Double(max(1, hits.count)))
            for index in hits { scores[index] += weight * (read[index].title.contains { fits($0, term) } ? 1.5 : 1) }
        }
        return read.indices.filter { scores[$0] > 0 }.sorted { (-scores[$0], $0) < (-scores[$1], $1) }.map { read[$0].note }
    }

    /// The part of a text with the most different words of the search.
    static func excerpt(_ text: String, for query: String, letters: Int = 300) -> String {
        guard text.count > letters else { return text }
        let wanted = terms(query), characters = Array(text)
        var places: [(start: Int, term: Int)] = []
        var start = 0
        while start < characters.count {
            guard isWordy(characters[start]) else { start += 1; continue }
            var end = start
            while end < characters.count, isWordy(characters[end]) { end += 1 }
            let word = plain(String(characters[start ..< end]))
            places += wanted.indices.filter { fits(word, wanted[$0]) }.map { (start, $0) }
            start = end
        }
        var from = 0, most = 0
        for (index, place) in places.enumerated() {
            let near = Set(places[index...].prefix { $0.start < place.start + letters * 3 / 4 }.map(\.term)).count
            if near > most { (from, most) = (place.start, near) }
        }
        // A little of what comes before it, from the start of a word.
        from = min(max(0, from - letters / 5), characters.count - letters)
        while from > 0, isWordy(characters[from - 1]) { from -= 1 }
        let end = min(from + letters, characters.count)
        return (from > 0 ? "…" : "") + String(characters[from ..< end]) + (end < characters.count ? "…" : "")
    }

    /// Cuts a text into pages that a small model can take, at line ends or spaces where there are any.
    static func pages(_ text: String, letters: Int = 3000) -> [String] {
        var pages: [String] = [], rest = text[...]
        while rest.count > letters {
            let page = rest.prefix(letters), late = page.suffix(letters / 3)
            let end = (late.lastIndex(where: \.isNewline) ?? late.lastIndex(of: " ")).map(rest.index(after:)) ?? page.endIndex
            pages.append(String(rest[..<end]))
            rest = rest[end...]
        }
        return pages + [String(rest)]
    }

    // MARK: Words

    private static func isWordy(_ character: Character) -> Bool { character.isLetter || character.isNumber }
    private static func plain(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    private static func words(_ text: String) -> [String] { plain(text).split { !isWordy($0) }.map(String.init) }

    /// Words that say nothing about a note. They only count when a search has nothing else.
    private static let small: Set<String> = [
        "a", "about", "am", "an", "and", "any", "are", "as", "at", "be", "by", "did", "do", "does", "for", "from", "had", "has", "have", "how", "i", "in",
        "is", "it", "me", "my", "note", "notes", "of", "on", "or", "our", "s", "so", "t", "that", "the", "their", "this", "to", "was", "we", "were", "what",
        "when", "where", "which", "who", "with", "you", "your",
    ]

    private static func terms(_ text: String) -> [String] {
        let all = words(text), telling = all.filter { !small.contains($0) }
        var seen: Set<String> = []
        return (telling.isEmpty ? all : telling).filter { seen.insert($0).inserted }
    }

    /// Whether two words are the same, or one begins with the other and is only a little longer.
    private static func fits(_ word: String, _ term: String) -> Bool {
        if word == term { return true }
        let (short, long) = word.count < term.count ? (word, term) : (term, word)
        // Numbers are exact: 11 isn't 1182.
        return short.count >= 3 && long.count - short.count <= 3 && long.hasPrefix(short) && !short.allSatisfy(\.isNumber)
    }
}
