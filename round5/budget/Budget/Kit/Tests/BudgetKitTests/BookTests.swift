@testable import BudgetKit
import Foundation
import Swarm
import Testing

private let euro = Currency("EUR")

@Test func readsAmountsAsPeopleTypeThem() {
    let right = ["12.50": 1250, "12,50": 1250, "12.5": 1250, "12": 1200, "€1,234.50": 123_450, "1.234,50": 123_450, "1 234,50 €": 123_450,
                 "1,234": 123_400, "1,234,567.89": 123_456_789, "0.01": 1, "0": 0, "19.99 EUR": 1999, "1'200": 120_000, "١٢٫٥٠": 1250]
    for (typed, cents) in right { #expect(euro.amount(in: typed) == cents, "\(typed)") }
    for typed in ["", "€", "-5", "12.345", "1,2,3", "1.2.3", "12,", ".50", "abc", "1e5", "1,23,456.00", "12.34.56", "½", "Ⅳ", "99999999999999999999"] {
        #expect(euro.amount(in: typed) == nil, "\(typed)")
    }
    // A German's 1.234 is a thousand, and 1,234 is unclear.
    #expect(euro.amount(in: "1.234", decimal: ",") == 123_400)
    #expect(euro.amount(in: "1,234", decimal: ",") == nil)
}

@Test func writesAmountsThatCanBeReadBack() {
    #expect(euro.text(123_450) == "€1,234.50")
    #expect(euro.text(5) == "€0.05")
    #expect(euro.text(-100) == "-€1.00")
    #expect(Currency("JPY").text(1200) == "¥1,200")
    #expect(Currency("KWD").text(1234) == "KWD 1.234")
    #expect(euro.plain(123_450, decimal: ",") == "1234,50")
    for code in ["EUR", "USD", "CHF", "JPY", "KWD"] {
        let currency = Currency(code)
        for coins in [0, 1, 99, 100, 999, 1000, 1234, 123_456, 100_000_000, Currency.most] {
            #expect(currency.amount(in: currency.text(coins)) == coins, "\(code) \(coins)")
            #expect(currency.amount(in: currency.plain(coins, decimal: ","), decimal: ",") == coins, "\(code) \(coins)")
        }
    }
}

@Test func knowsMonthsAndDays() throws {
    #expect(Month("2027-01")?.moved(by: -1).id == "2026-12")
    #expect(Month("2026-12")?.moved(by: 1).name == "January 2027")
    #expect(Month(name: "January 2027")?.id == "2027-01")
    #expect(Month("2027-13") == nil && Month("2027-1") == nil && Month("27-01") == nil)
    #expect(Day.date("2027-02-29") == nil && Day.date("2028-02-29") != nil)
    // The same moment is in two months, depending on where the person is.
    let moment = Date(timeIntervalSince1970: 1_798_761_600) // 2027-01-01 00:00 UTC
    #expect(Month(of: moment, in: try #require(TimeZone(identifier: "UTC"))).id == "2027-01")
    #expect(Month(of: moment, in: try #require(TimeZone(identifier: "America/New_York"))).id == "2026-12")
}

@Test func refusesWhatCantBeRight() throws {
    var book = Book(currency: euro)
    try book.addCategory("  Eating   out ")
    #expect(book.categories == ["Eating out"])
    #expect(throws: Failure.self) { try book.addCategory("eating OUT") }
    #expect(throws: Failure.self) { try book.addCategory("no category") }
    #expect(throws: Failure.self) { try book.addCategory(" ") }
    #expect(throws: Failure.self) { try book.save(Purchase(what: "Tea", day: "2027-01-02", coins: 300, category: "Drinks")) }
    #expect(throws: Failure.self) { try book.save(Purchase(what: "Tea", day: "2027-02-30", coins: 300, category: nil)) }
    #expect(throws: Failure.self) { try book.save(Purchase(what: "Tea", day: "2027-01-02", coins: 0, category: nil)) }
    #expect(throws: Failure.self) { try book.save(Purchase(what: "  ", day: "2027-01-02", coins: 1, category: nil)) }
    #expect(book.purchases.isEmpty)

    let tea = Purchase(what: "Tea", day: "2027-01-02", coins: 300, category: "Eating out")
    try book.save(tea)
    var dearer = tea
    dearer.coins = 350
    try book.save(dearer)
    #expect(book.purchases == [dearer])
    #expect(throws: Failure.self) { try book.removeCategory("Eating out") }
    book.removePurchase(tea.id)
    try book.removeCategory("Eating out")
    #expect(book.categories.isEmpty)
}

@Test func addsUpToTheCentAlsoWithRefunds() throws {
    var book = Book(currency: euro)
    for name in ["Food", "Rent", "Fun", "Gifts", "Unused"] { try book.addCategory(name) }
    let january = try #require(Month("2027-01"))
    // Ten times 0.10 and 0.20 isn't exact with Double.
    for _ in 1 ... 10 {
        try book.save(Purchase(what: "Roll", day: "2027-01-31", coins: 10, category: "Food"))
        try book.save(Purchase(what: "Apple", day: "2027-01-01", coins: 20, category: "Food"))
    }
    try book.save(Purchase(what: "Rent", day: "2027-01-01", coins: 80000, category: "Rent"))
    try book.save(Purchase(what: "Game", day: "2027-01-05", coins: 5999, category: "Fun"))
    try book.save(Purchase(what: "Game, back", day: "2027-01-09", coins: -999, category: "Fun"))
    try book.save(Purchase(what: "Scarf, back", day: "2027-01-09", coins: -1500, category: "Gifts"))
    try book.save(Purchase(what: "Stamp", day: "2027-01-09", coins: 85, category: nil))
    try book.save(Purchase(what: "Other months", day: "2026-12-31", coins: 99999, category: "Food"))
    try book.save(Purchase(what: "Other months", day: "2027-02-01", coins: 99999, category: "Food"))
    func set(_ category: String, _ amount: String) throws {
        try book.make(BudgetChange(category: category, month: "January 2027", was: "no budget", new: amount), key: category)
    }
    try set("Food", "€2.99")
    try set("Rent", "€800.00")
    try set("Fun", "€60.00")

    let review = book.review(of: january)
    #expect(review.spent == 300 + 80000 + 5000 - 1500 + 85)
    #expect(review.budget == 299 + 80000 + 6000)
    #expect(review.left == 999)
    #expect(review.lines.map(\.category) == ["Food", "Rent", "Fun", "Gifts", "No category"])
    #expect(review.lines.map(review.state) == ["€0.01 over", "Used up", "€10.00 left", "€15.00 back, no budget", "€0.85 spent, no budget"])
    #expect(review.lines.prefix(3).map(\.left) == [-1, 0, 1000])
    #expect(review.lines.first { $0.category == "Gifts" }?.spent == -1500)
    #expect(review.spoken == """
    In January 2027 you spent €838.85. €9.99 is left of €862.99 in budgets. Over budget: Food by €0.01. Used up exactly: Rent. \
    Left: Fun €10.00. Without a budget: Gifts €15.00 back and No category €0.85.
    """)
    #expect(review.short == "In January 2027 you spent €838.85. €9.99 is left of €862.99 in budgets.")
}

@Test func saysItPlainlyWithoutPurchasesOrBudgets() throws {
    var book = Book(currency: euro)
    let january = try #require(Month("2027-01"))
    #expect(book.review(of: january).spoken == "There is nothing for January 2027 yet. You can add purchases and budgets in the app.")
    try book.save(Purchase(what: "Back", day: "2027-01-02", coins: -500, category: nil))
    #expect(book.review(of: january).spoken == "In January 2027 you got back €5.00 more than you spent. There are no budgets for this month. Without a budget: No category €5.00 back.")
}

@Test func keepsTheBookInAFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = BookFile(folder.appendingPathComponent("book.json"), currency: euro)
    #expect(try await file.read() == Book(currency: euro))
    let book = try await file.change { try $0.save(Purchase(what: "Tea", day: "2027-01-02", coins: 300, category: nil)) }
    // The book keeps its currency, also when the phone's changes.
    #expect(try await BookFile(file.file, currency: Currency("USD")).read() == book)
    // Nothing is saved when a change isn't right.
    await #expect(throws: Failure.self) {
        try await file.change { book in
            try book.addCategory("Food")
            try book.addCategory("Food")
        }
    }
    #expect(try await file.read() == book)
    // A damaged file is neither an empty book nor written over.
    try Data("{".utf8).write(to: file.file)
    await #expect(throws: Failure.self) { try await file.change { try $0.addCategory("Food") } }
    #expect(try Data(contentsOf: file.file) == Data("{".utf8))
}
