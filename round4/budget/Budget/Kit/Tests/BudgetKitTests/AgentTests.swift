@testable import BudgetKit
import Foundation
import Swarm
import SwarmTesting
import Testing

private let january = "2027-01"

private func newFile() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("budget-\(UUID().uuidString)/book.json") }

private func store(_ file: URL = newFile(), _ fill: @Sendable (inout Book) throws -> Void = { _ in }) async throws -> BookStore {
    let books = BookStore(file, newCurrency: "EUR")
    try await books.change(fill)
    return books
}

/// A model that must not be asked has no replies.
private func world(_ books: BookStore, _ model: Scripted = Scripted([], reach: .nowhere), runs: any RunStore = MemoryStore()) -> World {
    World("test", models: [.small: model, .standard: model], store: runs).providing(books)
}

private func bought(_ what: String, _ amount: String, _ category: String? = nil, day: String = "2027-01-10", refund: Bool = false, id: String? = nil) throws -> Purchase {
    let cents = try Money.cents(amount)
    return Purchase(id: id ?? what, day: day, what: what, cents: refund ? -cents : cents, category: category)
}

private func review(_ books: BookStore, _ month: String = january) async throws -> Review {
    let run = try await world(books).start(budgetReview, ReviewRequest(month: month, revision: try await books.read().revision))
    return try #require(run.output)
}

// Money and days

@Test(arguments: [("12", 1200), ("12.5", 1250), ("12,50", 1250), ("0.07", 7), (",50", 50), ("1,234.50", 123_450), ("1.234,50", 123_450), ("1'234.50", 123_450),
                  ("1,234,567", 123_456_700), ("1 234,5", 123_450), ("١٢٫٥٠", 1250), ("999999999.99", 99_999_999_999)])
func readsAmounts(_ text: String, _ cents: Int) throws { #expect(try Money.cents(text) == cents) }

@Test(arguments: ["", " ", ".", "12.", "-5", "abc", "1e3", "12.345", "1,234", "1.2.3", "1,23.50", "1234,567.50", "½", "百", "1000000000", "5 EUR"])
func refusesWhatIsNoAmount(_ text: String) { #expect(throws: Failure.self) { try Money.cents(text) } }

@Test func writesAmounts() throws {
    #expect(Money.text(123_456_789, "EUR") == "1,234,567.89 EUR")
    #expect(Money.text(-5, "EUR") == "-0.05 EUR")
    #expect(Money.text(100_000, "EUR") == "1,000.00 EUR")
    for cents in [0, 1, 99, 100, 99_999, 100_000, 12_345_678, Money.most] {
        #expect(try Money.cents(Money.plain(cents)) == cents)
        #expect(try Money.cents(String(Money.text(cents, "EUR").dropLast(4))) == cents)
    }
}

@Test func knowsDaysAndMonths() throws {
    let lastMoment = Date(timeIntervalSince1970: 1_801_439_999)   // 2027-01-31 23:59:59 in Greenwich.
    #expect(Day.text(lastMoment, in: try #require(TimeZone(identifier: "GMT"))) == "2027-01-31")
    #expect(Day.month(lastMoment, in: try #require(TimeZone(identifier: "Asia/Tokyo"))) == "2027-02")
    #expect(Day.date("2027-02-29") == nil)
    #expect(Day.date("2028-02-29").map { Day.text($0) } == "2028-02-29")
    #expect(Day.month("2027-01", plus: -1) == "2026-12")
    #expect(Day.month("2026-12", plus: 1) == "2027-01")
    #expect(Day.name(ofMonth: "2026-12") == "December 2026")
}

// The review

@Test func saysWhatIsSpentLeftAndOver() async throws {
    let books = try await store { book in
        for name in ["Groceries", "Fun", "Pets", "Travel"] { try book.addCategory(name) }
        book.setBudget(january, "Groceries", 10_000)
        book.setBudget(january, "Fun", 5_000)
        book.setBudget("2026-12", "Travel", 9_000)
        try book.save(bought("Market", "110.10", "Groceries"))
        try book.save(bought("Bottles", "5.05", "Groceries", refund: true))
        try book.save(bought("Cinema", "20.20", "fun"))
        try book.save(bought("Vet", "0.10", "Pets"))
        try book.save(bought("Kiosk", "0.20"))
        try book.save(bought("Train", "40", "Travel", day: "2026-12-31"))
        try book.save(bought("Hotel", "70", "Travel", day: "2027-02-01"))
    }
    let review = try await review(books)
    #expect(review.spent == 12_555)
    #expect(review.lines.map(\.category) == ["Groceries", "Fun", "Pets"])
    #expect(review.lines.map(\.left) == [-505, 2980, nil])
    #expect(review.spoken == "In January 2027 you spent 125.55 EUR. Groceries: 5.05 EUR over. Fun: 29.80 EUR left. "
        + "Pets: 0.10 EUR spent, with no budget. 1 purchase has no category: 0.20 EUR.")
}

@Test func sumsStayExact() async throws {
    let books = try await store { book in
        try book.addCategory("Coffee")
        book.setBudget(january, "Coffee", 10_000)
        for index in 0 ..< 1000 { try book.save(bought("Cup", "0.10", "Coffee", id: "\(index)")) }
    }
    #expect(try await review(books).spoken == "In January 2027 you spent 100.00 EUR. Coffee: 0.00 EUR left.")
}

@Test func anEmptyBookIsNoError() async throws {
    let books = BookStore(newFile(), newCurrency: "EUR")
    #expect(try await review(books).spoken == "No purchases are written down for January 2027 yet.")
}

@Test func budgetsWithoutPurchasesAreAllLeft() async throws {
    let books = try await store { try $0.addCategory("Fun"); $0.setBudget(january, "Fun", 5_000) }
    #expect(try await review(books).spoken == "No purchases are written down for January 2027 yet. Fun: 50.00 EUR left.")
}

@Test func moreRefundsThanPurchases() async throws {
    let books = try await store { book in
        try book.addCategory("Clothes")
        book.setBudget(january, "Clothes", 5_000)
        try book.save(bought("Coat", "80", "Clothes", refund: true))
        try book.save(bought("Deposit", "1", refund: true))
    }
    #expect(try await review(books).spoken
        == "In January 2027 you got back 81.00 EUR more than you spent. Clothes: 130.00 EUR left. 1 purchase has no category: 1.00 EUR back.")
}

@Test func aBookThatCannotBeReadIsNotAnEmptyOne() async throws {
    // A folder in its place can't be read either, like a file on a locked phone.
    let file = newFile()
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    let books = BookStore(file, newCurrency: "EUR")
    let run = try await world(books).start(budgetReview, ReviewRequest(month: january, revision: 0))
    #expect(run.output == nil)
    #expect(run.failure?.problem.contains("Unlock the phone") == true)
    await #expect(throws: Failure.self) { try await books.change { try $0.addCategory("Fun") } }
}

@Test func aDamagedBookIsLeftAlone() async throws {
    let file = newFile()
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{".utf8).write(to: file)
    await #expect(throws: Failure.self) { try await BookStore(file, newCurrency: "EUR").change { try $0.addCategory("Fun") } }
    #expect(try Data(contentsOf: file) == Data("{".utf8))
}

// Budgets

@Test func budgetsChangeOnlyAfterAYes() async throws {
    let books = try await store { book in
        for name in ["Groceries", "Fun", "Pets"] { try book.addCategory(name) }
        book.setBudget(january, "Fun", 5_000)
        book.setBudget(january, "Pets", 1_000)
    }
    let world = world(books), before = try await books.read()
    let plan = BudgetPlan(month: january, budgets: [
        BudgetWish(category: "groceries", amount: "1234,5"), BudgetWish(category: "Fun", amount: "50"), BudgetWish(category: "Pets", amount: ""),
    ])
    var run = try await world.start(setBudgets, plan)
    #expect(run.question?.changes.map(\.summary) == [
        "Changes a budget: category Groceries, month 2027-01, from no budget, to 1,234.50 EUR",
        "Changes a budget: category Pets, month 2027-01, from 10.00 EUR, to no budget",
    ])
    #expect(try await books.read() == before)

    run = try await world.approve(run)
    #expect(run.output == 2)
    let book = try await books.read()
    #expect(book.budget(january, "Groceries") == 123_450)
    #expect(book.budget(january, "Fun") == 5_000)
    #expect(book.budget(january, "Pets") == nil)
}

@Test func aNoChangesNothing() async throws {
    let books = try await store { try $0.addCategory("Fun") }
    let run = try await world(books).startAnswering(.no, setBudgets, BudgetPlan(month: january, budgets: [BudgetWish(category: "Fun", amount: "50")]))
    #expect(run.failure?.saidNo == true)
    #expect(try await books.read().budgets.isEmpty)
}

@Test func anOldYesDoesNotReplaceANewerBudget() async throws {
    let books = try await store { try $0.addCategory("Fun") }
    let world = world(books)
    let run = try await world.start(setBudgets, BudgetPlan(month: january, budgets: [BudgetWish(category: "Fun", amount: "50")]))
    try await books.change { $0.setBudget(january, "Fun", 7_000) }
    #expect(try await world.approve(run).failure?.problem.contains("changed meanwhile") == true)
    #expect(try await books.read().budget(january, "Fun") == 7_000)
}

@Test(arguments: [("Fun", "1,234"), ("Fun", "-5"), ("Yachts", "5")])
func aWrongBudgetIsNotEvenAsked(_ category: String, _ amount: String) async throws {
    let books = try await store { try $0.addCategory("Fun") }
    let run = try await world(books).start(setBudgets, BudgetPlan(month: january, budgets: [BudgetWish(category: category, amount: amount)]))
    #expect(run.status == .failed)
    #expect(run.question == nil)
}

// Suggestions

@Test func suggestsOnlyWhatIsInTheBook() async throws {
    let books = try await store { book in
        for name in ["Groceries", "Fun"] { try book.addCategory(name) }
        for what in ["Bakery", "Cinema", "Yacht", "Odd", "Broken"] { try book.save(bought(what, "10")) }
        try book.save(bought("Market", "10", "Groceries"))
    }
    let before = try await books.read()
    let model = Scripted(reach: .nowhere) { request in
        let about = request.about?.text ?? "", json = request.about?.json ?? ""
        #expect(!(about + json).contains("Market"))
        if json.contains("Bakery") { return .answer(Guess(category: " groceries")) }
        if json.contains("Cinema") { return .answer(Guess(category: "Fun")) }
        if json.contains("Yacht") { return .answer(Guess(category: "Yachts")) }
        if json.contains("Broken") { return .fail(.refused("no")) }
        return .answer(Guess(category: nil))
    }
    let run = try await world(books, model).start(suggestCategories, january)
    #expect(Set(run.output ?? []) == [Suggestion(purchase: "Bakery", category: "Groceries"), Suggestion(purchase: "Cinema", category: "Fun")])
    // It only suggests.
    #expect(try await books.read() == before)
}

@Test func nothingToSuggestAsksNoModel() async throws {
    let books = try await store { try $0.save(bought("Bakery", "10")) }
    #expect(try await world(books).start(suggestCategories, january).output == [])
}

@Test func aSuggestionNeverReplacesAChoice() async throws {
    var book = Book(currency: "EUR")
    try book.addCategory("Fun")
    try book.addCategory("Groceries")
    try book.save(bought("Bakery", "10", "Groceries"))
    #expect(throws: Failure.self) { try book.sort("Bakery", into: "Fun") }
    #expect(throws: Failure.self) { try book.sort("Gone", into: "Fun") }
    try book.save(bought("Cinema", "10"))
    #expect(throws: Failure.self) { try book.sort("Cinema", into: "Yachts") }
    try book.sort("Cinema", into: "Fun")
    #expect(book.purchases.last?.category == "Fun")
}

// The book

@Test func theBookIsStillThereAfterARestart() async throws {
    let file = newFile()
    _ = try await store(file) { try $0.addCategory("Fun"); try $0.save(bought("Cinema", "10", "Fun")) }
    let book = try await BookStore(file, newCurrency: "USD").read()
    #expect(book.currency == "EUR")
    #expect(book.purchases.map(\.cents) == [1000])
}

@Test func aPurchaseCanBeCorrectedAndDeleted() throws {
    var book = Book(currency: "EUR")
    try book.save(bought("Cinema", "10"))
    try book.save(bought("Cinema", "12"))
    #expect(book.purchases.map(\.cents) == [1200])
    #expect(throws: Failure.self) { try book.save(bought(" ", "12")) }
    #expect(throws: Failure.self) { try book.save(bought("Free", "0")) }
    #expect(throws: Failure.self) { try book.save(bought("Late", "1", day: "2027-02-30")) }
    #expect(throws: Failure.self) { try book.save(bought("Boat", "1", "Yachts")) }
    #expect(throws: Failure.self) { try book.setCurrency("USD") }
    book.deletePurchase("Cinema")
    #expect(book.purchases.isEmpty)
}

@Test func aCategoryInUseStays() throws {
    var book = Book(currency: "EUR")
    try book.addCategory("Fun")
    #expect(throws: Failure.self) { try book.addCategory(" fun ") }
    try book.save(bought("Cinema", "10", "Fun"))
    #expect(throws: Failure.self) { try book.deleteCategory("Fun") }
    book.deletePurchase("Cinema")
    try book.deleteCategory("Fun")
    #expect(book.categories.isEmpty)
}

@Test func everythingStaysOnThePhone() async throws {
    let books = try await store()
    for problems in [world(books).check(budgetReview), world(books).check(setBudgets), world(books).check(suggestCategories)] { #expect(problems.isEmpty) }
    // With a model in the cloud, the agent that asks one doesn't start at all.
    #expect(!world(books, Scripted([])).check(suggestCategories).isEmpty)
}
