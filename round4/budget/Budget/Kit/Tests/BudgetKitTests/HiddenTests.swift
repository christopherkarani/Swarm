@testable import BudgetKit
import Foundation
import Swarm
import SwarmTesting
import Testing

@Suite struct HiddenTests {
    private let month = "2027-03"
    private func open(_ model: Scripted = Scripted([], reach: .nowhere)) async throws -> (World, BookStore) {
        let books = BookStore(FileManager.default.temporaryDirectory.appendingPathComponent("h\(UUID().uuidString)/b.json"), newCurrency: "EUR")
        return (World("h", models: [.small: model, .standard: model]).providing(books), books)
    }
    private func one(_ what: String, _ cents: Int, _ category: String?, _ day: String) -> Purchase { Purchase(id: UUID().uuidString, day: day, what: what, cents: cents, category: category) }
    private func review(_ world: World, _ books: BookStore) async throws -> Run<Review> { try await world.start(budgetReview, ReviewRequest(month: month, revision: books.read().revision)) }

    @Test func sumsAreExactAndNoModelIsAsked() async throws {
        let model = Scripted([], reach: .nowhere), (world, books) = try await open(model)
        try await books.change { try $0.addCategory("Food"); try $0.addCategory("Fun") }
        _ = try await world.startAnswering(.yes, setBudgets, BudgetPlan(month: month, budgets: [BudgetWish(category: "Food", amount: "100"), BudgetWish(category: "Fun", amount: "10")]))
        let all = (0 ..< 30).map { _ in one("x", 10, "Food", "2027-03-02") } + [one("gig", 1999, "Fun", "2027-03-03"), one("old", 5000, "Food", "2027-02-28"), one("back", -500, "Fun", "2027-03-31")]
        try await books.change { book in for purchase in all { try book.save(purchase) } }
        let review = try #require(try await review(world, books).output)
        #expect(review.spent == 300 + 1999 - 500)
        #expect(review.lines.first { $0.category == "Food" }?.left == 9700)
        #expect(review.lines.first { $0.category == "Fun" }?.left == 1000 - 1499)
        #expect(review.spoken.contains("17.99") && review.spoken.contains("4.99"))
        #expect(await model.requests.isEmpty)
    }
    @Test func theBudgetWaitsForAYes() async throws {
        let (world, books) = try await open(), plan = BudgetPlan(month: month, budgets: [BudgetWish(category: "Food", amount: "100")])
        try await books.change { try $0.addCategory("Food") }
        let run = try await world.start(setBudgets, plan)
        #expect(run.question != nil)
        #expect(try await books.read().budget(month, "Food") == nil)
        try await world.decline(run)
        #expect(try await books.read().budget(month, "Food") == nil)
        try await world.approve(world.start(setBudgets, plan))
        #expect(try await books.read().budget(month, "Food") == 10000)
    }
    @Test func anEmptyBookIsNoError() async throws {
        let (world, books) = try await open()
        #expect(try await review(world, books).status == .done)
    }
    @Test func nothingLeavesThePhone() async throws {
        let (world, books) = try await open()
        for facts in [world.facts(budgetReview), world.facts(setBudgets), world.facts(suggestCategories)] { #expect(facts.leaves.isEmpty) }
        #expect(!World("c", models: [.small: Scripted([]), .standard: Scripted([])]).providing(books).check(suggestCategories).isEmpty)
    }
    @Test func aModelCannotInventCategories() async throws {
        let (world, books) = try await open(Scripted([.answer(Guess(category: "Yachts"))], reach: .nowhere)), gig = one("gig", 1999, nil, "2027-03-03")
        try await books.change { try $0.addCategory("Fun"); try $0.save(gig) }
        #expect(try await world.start(suggestCategories, month).output?.isEmpty == true)
        #expect(try await books.read().purchases(in: month).map(\.category) == [nil])
    }
}
