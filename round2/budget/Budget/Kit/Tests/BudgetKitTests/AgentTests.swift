@testable import BudgetKit
import Foundation
import Swarm
import SwarmTesting
import Testing

private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("budget-\(UUID().uuidString)") }

/// A real book in a file, and no model unless a test gives one.
private func setUp(today: String = "2027-01-20", _ replies: [Scripted.Reply] = []) async throws -> (World, Keeper, Scripted) {
    let keeper = Keeper(folder().appendingPathComponent("book.json"), currency: "USD") { today }
    let model = Scripted(replies, reach: .nowhere)
    return (World("test", models: [.small: model, .standard: model]).keeping(keeper), keeper, model)
}

private func one(_ what: String, _ amount: Int, _ category: String? = nil, day: String = "2027-01-10") -> Spending {
    Spending(id: "", day: day, what: what, category: category, amount: amount)
}

@Test func changesNothingBeforeAYes() async throws {
    let (world, keeper, model) = try await setUp()
    let run = try await world.start(changeBudget, [Wish(category: "groceries", amount: 350), Wish(category: "Fun", amount: 80.5)])
    #expect(run.question?.changes.map(\.summary) == [
        "Sets a monthly budget: category Groceries, from no budget, to $350.00",
        "Sets a monthly budget: category Fun, from no budget, to $80.50",
    ])
    #expect(try await keeper.book().budgets.isEmpty)
    #expect(try await world.approve(run).output == "Groceries is now $350.00 a month. Fun is now $80.50 a month.")
    #expect(try await keeper.book().budgets.map(\.amount) == [35000, 8050])
    #expect(await model.requests.isEmpty)
}

@Test func aNoLeavesTheBudget() async throws {
    let (world, keeper, _) = try await setUp()
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Fun", amount: 80)])
    let run = try await world.startAnswering(.no, changeBudget, [Wish(category: "fun", amount: 500)])
    #expect(run.failure.map { plain($0.problem) } == "Nothing was changed.")
    #expect(try await keeper.book().budgets.map(\.amount) == [8000])
}

@Test func aYesIsOnlyForTheBudgetThatWasShown() async throws {
    let (world, keeper, _) = try await setUp()
    let old = try await world.start(changeBudget, [Wish(category: "Fun", amount: 80)])
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Fun", amount: 50)])
    let late = try await world.approve(old)
    #expect(late.failure.map { plain($0.problem) } == "The budget for Fun has changed since you were asked. Nothing was changed")
    #expect(try await keeper.book().budgets.map(\.amount) == [5000])
}

@Test func refusesBudgetsThatMakeNoSense() async throws {
    let (world, _, _) = try await setUp()
    for (wishes, why) in [
        ([Wish(category: "Fun", amount: -5)], "That isn't an amount a budget can have"),
        ([Wish(category: " ", amount: 5)], "Say which category to change"),
        ([], "Say which category to change"),
        ([Wish(category: "Fun", amount: 5), Wish(category: "fun", amount: 6)], "Fun is there twice"),
    ] {
        #expect(try await world.start(changeBudget, wishes).failure.map { plain($0.problem) } == why)
    }
}

@Test func zeroTakesABudgetAway() async throws {
    let (world, keeper, _) = try await setUp()
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Fun", amount: 80)])
    #expect(try await world.startAnswering(.yes, changeBudget, [Wish(category: "Fun", amount: 0)]).output == "Fun has no budget any more.")
    #expect(try await keeper.book().budgets.isEmpty)
    #expect(try await world.start(changeBudget, [Wish(category: "Fun", amount: 0)]).output == "Your budget is already like that.")
}

@Test func reviewsWithoutAModelOrAQuestion() async throws {
    let (world, keeper, model) = try await setUp()
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Food", amount: 100), Wish(category: "Fun", amount: 200)])
    try await keeper.add([one("Market", 13000, "Food"), one("Cinema", 2000, "Fun"), one("Kiosk", 5)].enumerated().map { Spending(id: "\($0.offset)", day: $0.element.day, what: $0.element.what, category: $0.element.category, amount: $0.element.amount) })
    let run = try await world.start(budgetReview)
    #expect(run.output?.spoken == "In January you have spent $150.05 of your $300.00 budget. $149.95 is left, with 11 days to go. "
        + "Over budget: Food by $30.00. Most went to Food, $130.00 and Fun, $20.00. $0.05 isn't sorted into a category yet. Fun has enough left to cover Food.")
    #expect(await model.requests.isEmpty)

    // The idea goes the same way as every other change.
    let book = try await keeper.book(), idea = try #require(run.output?.idea)
    let change = try await world.start(changeBudget, wishes(idea, book))
    #expect(change.question?.changes.count == 2)
    _ = try await world.approve(change)
    #expect(try await keeper.book().budgets.map(\.amount) == [13000, 17000])
}

@Test func writesDownAPurchase() async throws {
    let (world, keeper, _) = try await setUp()
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Food", amount: 20)])
    #expect(try await world.start(logSpending, Purchase(amount: 4.1, what: "Coffee")).output == "Added $4.10 for Coffee. It isn't sorted into a category yet.")
    try await keeper.sort(keeper.spendings()[0].id, into: "food")
    #expect(try await world.start(logSpending, Purchase(amount: 4.1, what: "coffee ")).output == "Added $4.10 for coffee to Food. $11.80 is left there this month.")
    #expect(try await world.start(logSpending, Purchase(amount: 12, what: "Coffee")).output == "Added $12.00 for Coffee to Food. That is $0.20 over its budget.")
    #expect(try await world.start(logSpending, Purchase(amount: 0, what: "Coffee")).failure != nil)
    #expect(try await world.start(logSpending, Purchase(amount: 1.005, what: "Coffee")).failure != nil)
    #expect(try await keeper.spendings().count == 3)
}

@Test func theModelSortsOnlyIntoWhatExists() async throws {
    let (world, keeper, model) = try await setUp([.answer([
        Filing(category: "food", purchase: "pret"), Filing(category: "Crypto", purchase: "Shell"), Filing(category: "Food", purchase: "Invented"),
    ])])
    _ = try await world.startAnswering(.yes, changeBudget, [Wish(category: "Food", amount: 20)])
    for what in ["Pret", "Shell", "PRET"] { try await keeper.add(one(what, 777)) }
    let run = try await world.start(sortSpending)
    #expect(run.question?.changes.map(\.summary) == ["Puts purchases in a category: category Food, purchase Pret"])
    #expect(try await keeper.spendings().allSatisfy { $0.category == nil })
    #expect(try await world.approve(run).output == "1 name is sorted.")
    #expect(try await keeper.spendings().filter { $0.category == "Food" }.count == 2)
    // It never sees what anything cost.
    let request = try #require(await model.requests.first)
    #expect(!"\(request)".contains("777"))
}

@Test func nothingCanReachTheInternet() async throws {
    let (world, keeper, _) = try await setUp()
    for facts in [world.facts(budgetReview), world.facts(logSpending), world.facts(changeBudget), world.facts(sortSpending)] { #expect(facts.leaves.isEmpty) }
    #expect(world.facts(budgetReview).changes.isEmpty)
    #expect(world.facts(budgetReview).fewestReplies == 0)
    let cloud = World("cloud", models: [.small: Scripted([])]).keeping(keeper)
    #expect(!cloud.check(sortSpending).isEmpty)
}

@Test func aCrashNeverMakesAChangeTwice() async throws {
    let (_, keeper, _) = try await setUp()
    let coffee = one("Coffee", 410)
    _ = try await keeper.add(coffee, id: "key")
    _ = try await keeper.add(coffee, id: "key")
    #expect(try await keeper.spendings().count == 1)
    let change = NewBudget(category: "Fun", from: "no budget", to: "$5.00")
    try await keeper.set(change, key: "a")
    try await keeper.set(change, key: "a")
    #expect(try await keeper.made("a"))
    #expect(try await keeper.book().budgets.count == 1)
}

@Test func oldRunsAreRemoved() async throws {
    let place = folder(), (_, keeper, _) = try await setUp()
    let world = try World("test", models: [:], store: FileStore(place)).keeping(keeper)
    let done = try await world.start(budgetReview), asking = try await world.start(changeBudget, [Wish(category: "Fun", amount: 5)])
    await world.tidy(place)
    #expect(try await world.store.load(done.id) != nil)
    await world.tidy(place, now: Date(timeIntervalSinceNow: 200_000))
    #expect(try await world.store.load(done.id) == nil)
    #expect(try await world.store.load(asking.id) != nil)
}

@Test func deletingLeavesNoCopy() async throws {
    let place = folder(), (_, keeper, _) = try await setUp()
    let world = try World("test", models: [:], store: FileStore(place)).keeping(keeper)
    _ = try await world.start(logSpending, Purchase(amount: 4, what: "Zebra"))
    _ = try await world.start(changeBudget, [Wish(category: "Zebra", amount: 5)])
    try await world.forget(.owner)
    try await keeper.deleteEverything()
    for case let file as URL in FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)! {
        #expect((try? String(contentsOf: file, encoding: .utf8))?.contains("Zebra") != true)
    }
    #expect(try await world.questions().isEmpty)
    #expect(try await keeper.spendings().isEmpty)
}
