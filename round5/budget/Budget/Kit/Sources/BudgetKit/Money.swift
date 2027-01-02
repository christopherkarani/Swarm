import Foundation

/// Amounts are whole numbers of the smallest coin, such as cents, so that sums are exact. Nothing here uses `Double`.
public struct Currency: Codable, Sendable, Hashable {
    /// Such as EUR.
    public let code: String
    /// How many digits come after the point: 2 for euros, 0 for yen.
    public let digits: Int

    private static let without: Set<String> = ["BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "VND", "VUV", "XAF", "XOF", "XPF"]
    private static let three: Set<String> = ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]
    /// More than anyone budgets, and small enough that no sum runs over.
    public static let most = 100_000_000_000

    public init(_ code: String) {
        self.code = code.uppercased()
        digits = Self.without.contains(self.code) ? 0 : Self.three.contains(self.code) ? 3 : 2
    }

    private var sign: String { ["EUR": "€", "USD": "$", "GBP": "£", "JPY": "¥"][code] ?? code + " " }

    /// Such as €1,234.50. `amount(in:)` reads it back exactly.
    public func text(_ coins: Int) -> String {
        var whole = String(coins.magnitude), part = ""
        if digits > 0 {
            whole = String(repeating: "0", count: max(0, digits + 1 - whole.count)) + whole
            part = "." + whole.suffix(digits)
            whole = String(whole.dropLast(digits))
        }
        var grouped = ""
        for (index, digit) in whole.enumerated() {
            if index > 0, (whole.count - index) % 3 == 0 { grouped += "," }
            grouped.append(digit)
        }
        return (coins < 0 ? "-" : "") + sign + grouped + part
    }

    /// What goes into a text field: no sign and no thousands.
    public func plain(_ coins: Int, decimal: Character = ".") -> String {
        String(text(coins).filter { $0.isASCII && $0.isNumber || $0 == "." || $0 == "-" }.map { $0 == "." ? decimal : $0 })
    }

    /// Reads what a person typed, or nil if it isn't clearly an amount of zero or more.
    ///
    /// 12.50 and 12,50 mean the same everywhere. In 1.234 and 1,234 the mark is the decimal one only if it is that person's.
    public func amount(in typed: String, decimal: Character = ".") -> Int? {
        let decimal = Self.latin(decimal)
        var text = String(typed.filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }.map(Self.latin))
        let prefix = sign.trimmingCharacters(in: .whitespaces)
        for mark in [prefix, code] where !mark.isEmpty {
            if text.hasPrefix(mark) { text.removeFirst(mark.count) } else if text.hasSuffix(mark) { text.removeLast(mark.count) }
        }
        guard !text.isEmpty, text.count <= 20, text.allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." || $0 == "," }) else { return nil }

        var whole = text, part = ""
        if let last = text.lastIndex(where: { $0 == "." || $0 == "," }) {
            let mark = text[last], after = String(text[text.index(after: last)...]), before = String(text[..<last])
            let isOnlyOne = !before.contains(mark)
            if isOnlyOne, mark == decimal || after.count != 3 {
                guard (1 ... max(digits, 1)).contains(after.count), digits > 0, !before.isEmpty else { return nil }
                (whole, part) = (before, after)
                guard !before.contains(where: { $0 == "." || $0 == "," }) || Self.isGrouped(before) else { return nil }
            } else {
                guard Self.isGrouped(text) else { return nil }
            }
        }
        let all = whole.filter(\.isNumber) + part + String(repeating: "0", count: digits - part.count)
        guard let coins = Int(all), coins <= Self.most else { return nil }
        return coins
    }

    /// Keyboards in some languages have other digits and marks.
    private static func latin(_ character: Character) -> Character {
        if character == "٫" { return "." }
        if character == "٬" { return "," }
        guard character.unicodeScalars.count == 1, character.unicodeScalars.first!.properties.generalCategory == .decimalNumber,
              let digit = character.wholeNumberValue else { return character }
        return Character(String(digit))
    }

    /// 1,234,567 or 1.234.567, with one kind of mark.
    private static func isGrouped(_ text: String) -> Bool {
        guard Set(text.filter { !$0.isNumber }).count == 1 else { return false }
        let groups = text.split(whereSeparator: { !$0.isNumber }).map(\.count)
        return groups.count == text.count(where: { !$0.isNumber }) + 1 && (1 ... 3).contains(groups[0]) && groups.dropFirst().allSatisfy { $0 == 3 }
    }
}
