import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and a book of their own.
let checks: [DeviceCheck] = [
    DeviceCheck("reviews a month to the cent") {
        try await withTrial { world, book in
            let run = try await world.start(budgetReview, ReviewRequest(month: "2027-01", revision: book.read().revision))
            return run.output?.spent == 1005 && run.output?.spoken.contains("€10.05") == true
        }
    },
    DeviceCheck("changes a budget only after a yes") {
        try await withTrial { world, book in
            let january = Month("2027-01")!
            let run = try await world.start(changeBudgets, BudgetWish(month: january.id, revision: 0, items: [WishItem(category: "Groceries", coins: 40000)]))
            guard run.question != nil, try await book.read().budget(for: "Groceries", in: january) == nil else { return false }
            _ = try await world.approve(run)
            return try await book.read().budget(for: "Groceries", in: january) == 40000
        }
    },
    DeviceCheck("suggests a category that fits") {
        try await withTrial { world, _ in try await world.start(suggestCategory, "Bread and milk").output?.category == "Groceries" }
    },
]

private func withTrial(_ body: @Sendable (World, BookFile) async throws -> Bool) async throws -> Bool {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let book = BookFile(file, currency: Currency("EUR"))
    try await book.change { book in
        for name in ["Groceries", "Transport", "Clothes"] { try book.addCategory(name) }
        try book.save(Purchase(what: "Bread", day: "2027-01-02", coins: 1205, category: "Groceries"))
        try book.save(Purchase(what: "Bottles, back", day: "2027-01-03", coins: -200, category: "Groceries"))
    }
    return try await body(budgetWorld("check", model: OnDevice(), store: MemoryStore(), book: book), book)
}
