@testable import BudgetKit
import Foundation
import Testing

private func one(_ what: String, _ amount: Int, _ category: String?, _ day: String) -> Spending {
    Spending(id: UUID().uuidString, day: day, what: what, category: category, amount: amount)
}

@Test func writesMoney() {
    #expect(money(123_456_789, "USD") == "$1,234,567.89")
    #expect(money(-5, "EUR") == "-€0.05")
    #expect(money(100_000, "KES") == "KES 1,000.00")
    #expect(money(1000, "JPY") == "¥1,000")
    #expect(money(1005, "KWD") == "KWD 1.005")
    for currency in ["USD", "JPY", "KWD"] { for amount in [0, 7, 99, 100, 123_456] { #expect(BudgetKit.amount(written: money(amount, currency)) == amount) } }
}

@Test(arguments: [
    ("12.50", 1250), ("12,5", 1250), ("1,250", 125_000), ("1.250", 125_000), ("1,234.56", 123_456), ("1.234,56 €", 123_456), ("-$4", -400), ("$-4.00", -400),
    ("(12.50)", -1250), ("12.50-", -1250), ("1 234,50", 123_450), ("1'000.00", 100_000), ("1,234,567.89", 123_456_789), (".50", 50), ("0", 0),
])
func readsMoney(_ text: String, _ cents: Int) { #expect(typed(text, "USD") == cents) }

@Test(arguments: ["", "abc", "1.2.3", "1,23,456", "12.5050", "1,2,3.50", "--4", "4 apples", "99999999999999999999", "1.234.56", "-"])
func doesNotGuessMoney(_ text: String) { #expect(typed(text, "USD") == nil) }

@Test func spokenNumbersAreExact() {
    for cents in stride(from: 1, to: 2_000_000, by: 37) { #expect(exact(number(cents, "USD"), "USD") == cents) }
    #expect(exact(0.1 + 0.2, "USD") == 30)
    #expect(exact(1.005, "USD") == nil)
    #expect(exact(2.5, "JPY") == nil)
    #expect(exact(.infinity, "USD") == nil)
    #expect(exact(1e18, "USD") == nil)
}

@Test func theReviewAddsUp() {
    let book = Book(today: "2027-01-02", currency: "USD", budgets: [Budget(category: "Food", amount: 10000), Budget(category: "Rent", amount: 90000)], spendings: [
        one("Flat", 90000, "Rent", "2027-01-01"), one("Shop", 12050, "Food", "2027-01-02"), one("Refund", -1000, "Food", "2027-01-02"),
        one("Gift", 2500, "Presents", "2027-01-02"), one("Kiosk", 199, nil, "2027-01-01"), one("Old", 5000, "Food", "2026-12-31"),
    ])
    let result = review(book)
    #expect(result.spent == 103_749)
    #expect(result.budget == 100_000)
    #expect(result.spent == result.lines.reduce(0) { $0 + $1.spent } + result.unsorted)
    #expect(result.lines.map(\.category) == ["Food", "Rent", "Presents"])
    #expect(result.lines.map(\.left) == [-1050, 0, nil])
    #expect(result.idea == nil)
    #expect(result.spoken == "In January you have spent $1,037.49 of your $1,000.00 budget. That is $37.49 too much, with 29 days to go. Over budget: Food by $10.50. "
        + "Most went to Rent, $900.00, Food, $110.50 and Presents, $25.00. $25.00 went to categories without a budget. $1.99 isn't sorted into a category yet. December ended at $50.00.")
}

@Test func theReviewOfNothing() {
    #expect(review(Book(today: "2027-02-28", currency: "USD", budgets: [], spendings: [])).spoken == "Nothing is written down for February yet. You haven't set a budget yet.")
    #expect(review(Book(today: "2027-02-28", currency: "USD", budgets: [Budget(category: "A", amount: 100)], spendings: [one("x", 50, "A", "2027-02-28")])).spoken.contains("on the last day of the month"))
}

// MARK: The bank's file

@Test func readsABanksFile() {
    let csv = "Account;123\r\nDatum;Empfänger;Betrag\r\n31.01.2027;\"Markt; \"\"Nord\"\"\";-12,50\r\n01.02.2027;Gehalt;2.000,00\r\n02.02.2027;Kaffee;-3,00\r\n02.02.2027;Kaffee;-3,00\r\nkaputt;x;-1,00\r\n"
    let found = Import(csv: csv, currency: "EUR", monthFirst: true)
    #expect(found.spendings.map(\.day) == ["2027-01-31", "2027-02-02", "2027-02-02"])
    #expect(found.spendings.map(\.what) == ["Markt; \"Nord\"", "Kaffee", "Kaffee"])
    #expect(found.total == 1850)
    #expect(found.leftOut.map { $0.prefix { $0 != ":" } } == ["No date", "Money coming in"])
    let again = Import(csv: csv, currency: "EUR", known: found.spendings, monthFirst: true)
    #expect(again.spendings.isEmpty)
    #expect(again.leftOut.filter { $0.hasPrefix("Already there") }.count == 3)
}

@Test func aCardStatementHasItTheOtherWayRound() {
    let csv = "Date,Description,Amount\n01/03/2027,Shoes,80.00\n01/04/2027,Shirt,20.00\n01/05/2027,Payment,-500.00"
    let found = Import(csv: csv, currency: "USD", monthFirst: true)
    #expect(found.total == 10000)
    #expect(!found.minusIsSpending)
    #expect(found.spendings[0].day == "2027-01-03")
    #expect(Import(csv: csv, currency: "USD", monthFirst: false).spendings[0].day == "2027-03-01")
    #expect(Import(csv: csv, currency: "USD", monthFirst: true, minusIsSpending: true).total == 50000)
}

@Test func doesNotCountWhatWasTypedAlready() {
    let mine = Spending(id: "mine", day: "2027-01-03", what: "New shoes", category: "Clothes", amount: 8000)
    let found = Import(csv: "Date,Name,Amount\n2027-01-03,SHOE SHOP 12,80.00\n2027-01-03,Other,80.00\n2027-02-30,Never,1.00", currency: "USD", known: [mine], monthFirst: true)
    #expect(found.spendings.map(\.what) == ["Other"])
    #expect(found.leftOut.count == 2)
}

@Test func saysWhenItCannotReadAFile() {
    #expect(Import(csv: "hello", currency: "USD", monthFirst: true).problem != nil)
    #expect(Import(csv: "Date,Name,Amount\n", currency: "USD", monthFirst: true).problem != nil)
    #expect(Import(csv: "Date,Name,Amount\n13/01/2027,a,1\n01/13/2027,b,1", currency: "USD", monthFirst: true).problem != nil)
}

// MARK: The file on the phone

@Test func keepsTheBook() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("book.json")
    let keeper = Keeper(file, currency: "USD") { "2027-01-02" }
    try await keeper.use("EUR")
    try await keeper.add([one("Pret", 300, "Food", "2026-12-30"), one("Older", 1, "Food", "2026-11-30")])
    try await keeper.add(one("PRET", 200, nil, "2027-01-01"))
    let book = try await Keeper(file, currency: "USD") { "2027-01-02" }.book()
    #expect(book.currency == "EUR")
    #expect(book.spendings.map(\.category) == ["Food", "Food"])
    await #expect(throws: Keeper.Problem.self) { try await keeper.use("USD") }
    try await keeper.deleteEverything()
    #expect(try await keeper.spendings().isEmpty)
}

@Test func neverWritesOverADamagedFile() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    try Data("{".utf8).write(to: file)
    let keeper = Keeper(file, currency: "USD")
    await #expect(throws: Keeper.Problem.self) { try await keeper.add(one("a", 1, nil, "2027-01-01")) }
    #expect(try String(contentsOf: file, encoding: .utf8) == "{")
}
