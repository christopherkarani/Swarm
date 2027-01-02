#if canImport(CoreSpotlight)
import CoreSpotlight
import Foundation
import Swarm

/// Search over an app's own content, with Spotlight on the device.
///
/// ```swift
/// public let searchNotes = Tool<String, [Found]>("search_notes", "Searches the person's notes by words. Try another word if nothing is found.", does: .reads, sends: .nowhere)
///
/// let notes = Spotlight("notes")
/// try await notes.add(Found(id: "42", title: "Boiler", text: "Serviced in May by Kim"))
/// let world = World(…).providing(searchNotes) { try await notes.search($0) }
/// ```
///
/// Swarm searches by itself and hands the model a short list, so it fits Apple's smallest model. What you add also shows
/// in the phone's own search.
public struct Spotlight: Sendable {
    private let name: String
    private let limit: Int
    private let letters: Int

    /// - Parameters:
    ///   - name: Keeps this content apart from the app's other content.
    ///   - limit: The most results for one search.
    ///   - letters: The most text of each result.
    public init(_ name: String, limit: Int = 8, letters: Int = 400) {
        self.name = name
        self.limit = limit
        self.letters = letters
    }

    /// Adds items, or replaces those with the same id.
    public func add(_ items: Found...) async throws { try await add(items) }

    /// Adds items, or replaces those with the same id.
    public func add(_ items: [Found]) async throws {
        try await CSSearchableIndex(name: name, protectionClass: .completeUntilFirstUserAuthentication).indexSearchableItems(items.map { item in
            let about = CSSearchableItemAttributeSet(contentType: .text)
            about.title = item.title
            about.contentDescription = item.text
            about.textContent = item.text
            return CSSearchableItem(uniqueIdentifier: item.id, domainIdentifier: name, attributeSet: about)
        })
    }

    /// Takes items out, for example when the person deletes them in the app.
    public func remove(_ ids: [String]) async throws {
        try await CSSearchableIndex(name: name, protectionClass: .completeUntilFirstUserAuthentication).deleteSearchableItems(withIdentifiers: ids)
    }

    /// Takes everything out.
    public func removeAll() async throws {
        try await CSSearchableIndex(name: name, protectionClass: .completeUntilFirstUserAuthentication).deleteSearchableItems(withDomainIdentifiers: [name])
    }

    /// The best matches first. Finds words in any form that Spotlight knows, and not yet by meaning: on macOS 27.0 a search for
    /// "heating" doesn't find "boiler". If nothing has all the words, those with the most of them come first.
    public func search(_ text: String) async throws -> [Found] {
        let found = try await matches(text), words = Set(text.split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }.map(String.init))
        guard found.isEmpty, words.count > 1 else { return found }
        var hits: [String: (Found, Int)] = [:]
        for word in words.sorted().prefix(6) {
            for one in try await matches(word) { hits[one.id] = (one, (hits[one.id]?.1 ?? 0) + 1) }
        }
        return hits.values.sorted { ($1.1, $0.0.id) < ($0.1, $1.0.id) }.prefix(limit).map(\.0)
    }

    private func matches(_ text: String) async throws -> [Found] {
        let context = CSUserQueryContext()
        context.fetchAttributes = ["title", "contentDescription", "domainIdentifier"]
        context.maxResultCount = limit * 3
        context.enableRankedResults = true
        var found: [Found] = []
        for try await response in CSUserQuery(userQueryString: text, userQueryContext: context).responses {
            guard case .item(let result) = response, result.item.domainIdentifier == name else { continue }
            let about = result.item.attributeSet
            found.append(Found(id: result.item.uniqueIdentifier, title: about.title ?? "", text: String((about.contentDescription ?? "").prefix(letters))))
            if found.count == limit { break }
        }
        return found
    }
}
#endif
