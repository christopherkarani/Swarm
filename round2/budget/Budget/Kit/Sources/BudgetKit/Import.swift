import Foundation

/// What was found in a bank's CSV file. Nothing is added before the person has seen it.
public struct Import: Sendable, Equatable {
    public var spendings: [Spending] = []
    /// Lines that weren't taken, with the reason.
    public var leftOut: [String] = []
    /// What is wrong with the whole file.
    public var problem: String?
    /// Whether amounts with a minus were taken as spending.
    public var minusIsSpending = false

    public var total: Int { spendings.reduce(0) { $0 + $1.amount } }
}

extension Import {
    /// - Parameters:
    ///   - known: What is already written down. A file can be imported twice without counting anything twice.
    ///   - monthFirst: How to read 03/04/2027 when no other line in the file settles it.
    ///   - minusIsSpending: Nil takes the sign that most lines have as spending. Banks use minus, card statements often plus.
    public init(csv text: String, currency: String, known: [Spending] = [], monthFirst: Bool, minusIsSpending: Bool? = nil) {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\u{FEFF}", with: "")
        // Banks write their own name and the account above the table.
        var found: (rows: [[String]], day: Int, what: Int, amount: Int, category: Int?)?
        search: for mark in [",", ";", "\t"] as [Character] {
            let rows = Self.rows(text, mark)
            for (index, row) in rows.prefix(30).enumerated() {
                let names = row.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
                func column(_ words: [String]) -> Int? {
                    for word in words { if let at = names.firstIndex(where: { $0 == word }) ?? names.firstIndex(where: { $0.hasPrefix(word) }) { return at } }
                    return nil
                }
                if let day = column(["date", "transaction date", "booking date", "posting date", "posted date", "started date", "datum", "buchungstag"]),
                   let amount = column(["amount", "debit", "paid out", "money out", "withdrawal", "betrag", "value"]),
                   let what = column(["description", "merchant", "payee", "name", "details", "narrative", "memo", "what", "empfänger", "verwendungszweck"]) {
                    found = (Array(rows.dropFirst(index + 1)), day, what, amount, column(["category"]))
                    break search
                }
            }
        }
        guard let found else {
            problem = "The first line has to name the columns, with a date, a description and an amount"
            return
        }

        let firstIsDay = found.rows.contains { $0.indices.contains(found.day) && (Self.parts($0[found.day])?.first ?? 0) > 12 }
        let secondIsDay = found.rows.contains { $0.indices.contains(found.day) && (Self.parts($0[found.day])?[1] ?? 0) > 12 }
        if firstIsDay, secondIsDay { problem = "Some dates start with the day and others with the month"; return }

        var read: [(line: String, day: String, what: String, amount: Int, category: String?)] = []
        for row in found.rows where !row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let line = row.joined(separator: " ")
            guard row.indices.contains(max(found.day, found.what, found.amount)) else { leftOut.append("Too short: \(line)"); continue }
            guard let day = Self.day(row[found.day], monthFirst: firstIsDay ? false : secondIsDay ? true : monthFirst) else { leftOut.append("No date: \(line)"); continue }
            guard let amount = typed(row[found.amount], currency), amount != 0 else { leftOut.append("No amount: \(line)"); continue }
            let what = row[found.what].split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let category = found.category.flatMap { row.indices.contains($0) ? row[$0].trimmingCharacters(in: .whitespaces) : nil }
            read.append((line, day, what.isEmpty ? "Unnamed" : what, amount, category))
        }

        let minuses = read.count { $0.amount < 0 }
        self.minusIsSpending = minusIsSpending ?? (minuses * 2 >= read.count && minuses > 0)
        let names = Set(known.compactMap { $0.category?.lowercased() }), there = Set(known.map(\.id))
        var byHand = known.filter { !$0.id.hasPrefix("csv|") }, copies: [String: Int] = [:]
        for one in read {
            let amount = self.minusIsSpending ? -one.amount : one.amount
            guard amount > 0 else { leftOut.append("Money coming in: \(one.line)"); continue }
            // Two equal coffees on one day are two purchases, and the same file again adds neither.
            let mark = "csv|\(one.day)|\(one.what.lowercased())|\(amount)", number = copies[mark, default: 0]
            copies[mark] = number + 1
            if there.contains("\(mark)|\(number)") { leftOut.append("Already there: \(one.line)"); continue }
            if let same = byHand.firstIndex(where: { $0.day == one.day && $0.amount == amount }) {
                byHand.remove(at: same)
                leftOut.append("You added one like it: \(one.line)")
                continue
            }
            spendings.append(Spending(id: "\(mark)|\(number)", day: one.day, what: one.what, category: one.category.flatMap { names.contains($0.lowercased()) ? $0 : nil }, amount: amount))
        }
        if spendings.isEmpty, leftOut.isEmpty { problem = "There are no purchases in it" }
    }

    /// Cells can be in quotes, and hold the mark, a quote or a new line then.
    private static func rows(_ text: String, _ mark: Character) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", isQuoted = false
        var index = text.startIndex
        while index < text.endIndex {
            let letter = text[index], next = text.index(after: index)
            if isQuoted {
                if letter != "\"" { cell.append(letter) }
                else if next < text.endIndex, text[next] == "\"" { cell.append("\""); index = next }
                else { isQuoted = false }
            } else if letter == "\"", cell.isEmpty { isQuoted = true }
            else if letter == mark { row.append(cell); cell = "" }
            else if letter == "\n" { rows.append(row + [cell]); row = []; cell = "" }
            else { cell.append(letter) }
            index = text.index(after: index)
        }
        if !cell.isEmpty || !row.isEmpty { rows.append(row + [cell]) }
        return rows
    }

    /// The three numbers of a date that starts with its day or month.
    private static func parts(_ text: String) -> [Int]? {
        let date = text.trimmingCharacters(in: .whitespaces).prefix { $0 != " " && $0 != "T" }
        let parts = date.split(whereSeparator: { "./-".contains($0) }).map(String.init)
        guard parts.count == 3, parts[0].count <= 2, parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.compactMap { Int($0) }
    }

    private static func day(_ text: String, monthFirst: Bool) -> String? {
        var year: Int, month: Int, day: Int
        if let parts = parts(text) {
            (year, month, day) = (parts[2] < 100 ? 2000 + parts[2] : parts[2], parts[monthFirst ? 0 : 1], parts[monthFirst ? 1 : 0])
        } else {
            let parts = text.trimmingCharacters(in: .whitespaces).prefix(10).split(whereSeparator: { "./-".contains($0) }).compactMap { Int($0) }
            guard parts.count == 3, parts[0] >= 1900 else { return nil }
            (year, month, day) = (parts[0], parts[1], parts[2])
        }
        guard (1900 ... 2200).contains(year), (1 ... 12).contains(month), day >= 1, day <= length(year: year, month: month) else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
