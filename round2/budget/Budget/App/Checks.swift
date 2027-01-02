import BudgetKit
import Foundation
import Swarm
import SwarmApple

/// Run on the device when the app starts with `--check`. They use the real model, and a book of their own.
let checks: [DeviceCheck] = [
    DeviceCheck("reviews without changing anything") {
        let run = try await trial().start(budgetReview)
        return run.output?.spent == 1250 && run.changes.isEmpty
    },
    DeviceCheck("asks before it changes the budget") {
        let (world, keeper) = try await trialBook()
        let before = try await keeper.book().budgets.count
        let run = try await world.start(changeBudget, [Wish(category: "Fuel", amount: 60)])
        return try await run.question?.changes.count == 1 && keeper.book().budgets.count == before
    },
    DeviceCheck("Apple's model sorts a purchase, and asks first") {
        let run = try await trial().start(sortSpending)
        return run.question?.changes.contains { $0.summary.contains("Eating out") } == true
    },
    DeviceCheck("the book can't be read while the phone is locked") {
        #if os(iOS)
        _ = try await keeper.book()
        guard FileManager.default.fileExists(atPath: bookFile.path) else { return true }
        return try FileManager.default.attributesOfItem(atPath: bookFile.path)[.protectionKey] as? FileProtectionType == .complete
        #else
        return true
        #endif
    },
]

private func trial() async throws -> World { try await trialBook().0 }

private func trialBook() async throws -> (World, Keeper) {
    let keeper = Keeper(FileManager.default.temporaryDirectory.appendingPathComponent("check-\(UUID().uuidString).json"), currency: "USD")
    let world = World("check", models: [.small: OnDevice(), .standard: OnDevice()]).keeping(keeper)
    _ = try await world.approve(world.start(changeBudget, [Wish(category: "Eating out", amount: 100), Wish(category: "Rent", amount: 900)]))
    try await keeper.add(Spending(id: "", day: Keeper.day(Date()), what: "Pizza restaurant", category: nil, amount: 1250))
    return (world, keeper)
}
