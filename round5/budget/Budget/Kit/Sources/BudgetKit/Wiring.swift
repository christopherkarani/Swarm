import Foundation
import Swarm

/// The one World of the app, without its model and its place for runs: tests use the same code as the phone.
public func budgetWorld(_ name: String, model: any Model, store: any RunStore, book: BookFile) -> World {
    World(name, models: [.small: model], mayReach: .nowhere, store: store)
        .providing(readMonth) { id in
            guard let month = Month(id) else { throw Failure(problem: "There is no month \(id)") }
            return try await book.read().page(month)
        }
        .providing(readCategories) { try await book.read().categories }
        // Before the question, and again right before the change.
        .requiring(setBudget) { change, _ in try await book.read().check(change) }
        .providing(setBudget, happened: { _, context in
            // After a crash Swarm looks here first, and doesn't change it twice.
            try await book.read().wasMade(key: context.key) ? Nothing() : nil
        }) { change, context in
            try await book.change { try $0.make(change, key: context.key) }
            return Nothing()
        }
}

/// What the review starts with, from Siri, the Action button and the screen.
public func reviewRequest(monthsAgo: Int = 0, from book: BookFile, at now: Date = Date(), in zone: TimeZone = .current) async throws -> ReviewRequest {
    try await ReviewRequest(month: Month(of: now, in: zone).moved(by: -monthsAgo).id, revision: book.read().revision)
}
