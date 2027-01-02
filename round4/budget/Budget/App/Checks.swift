import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and a book that isn't the person's.
let checks: [DeviceCheck] = everywhere + onlyOnAPhone

private let everywhere = [
    DeviceCheck("asks before it changes a budget, and then reviews to the cent") {
        let (world, books, _) = try await trial()
        let run = try await world.start(setBudgets, BudgetPlan(month: "2027-01", budgets: [BudgetWish(category: "Groceries", amount: "100")]))
        guard run.question?.changes.count == 1, try await books.read().budgets.isEmpty else { return false }
        try await world.approve(run)
        let review = try await world.start(budgetReview, ReviewRequest(month: "2027-01", revision: 0)).output
        return review?.spoken == "In January 2027 you spent 105.05 EUR. Groceries: 5.05 EUR over."
    },
    DeviceCheck("suggests a category that is in the book") {
        let (world, books, _) = try await trial()
        try await books.change { book in
            try book.addCategory("Travel")
            try book.save(Purchase(id: "train", day: "2027-01-11", what: "Train ticket to Berlin", cents: 4000, category: nil))
        }
        return try await world.start(suggestCategories, "2027-01").output == [Suggestion(purchase: "train", category: "Travel")]
    },
]

#if os(iOS) && !targetEnvironment(simulator)
private let onlyOnAPhone = [
    DeviceCheck("the book's file is closed while the phone is locked") {
        let (_, _, file) = try await trial()
        return try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey] as? FileProtectionType == .complete
    },
]
#else
/// Only a phone locks its files, so a pass here would prove nothing.
private let onlyOnAPhone: [DeviceCheck] = []
#endif

private func trial() async throws -> (World, BookStore, URL) {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString)/book.json")
    let books = BookStore(file, newCurrency: "EUR")
    try await books.change { book in
        try book.addCategory("Groceries")
        try book.save(Purchase(id: "market", day: "2027-01-10", what: "Market", cents: 11_010, category: "Groceries"))
        try book.save(Purchase(id: "bottles", day: "2027-01-10", what: "Bottles", cents: -505, category: "Groceries"))
    }
    return (World("check", models: [.small: OnDevice(), .standard: OnDevice()], store: MemoryStore()).providing(books), books, file)
}
