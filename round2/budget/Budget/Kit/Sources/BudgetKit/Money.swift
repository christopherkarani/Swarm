import Foundation

// Money is always a whole number of the currency's smallest unit, such as cents. Nothing here looks at the phone's
// settings, so the same book always gives the same words.

private let symbols = ["USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "INR": "₹"]
private let withoutCents: Set<String> = ["JPY", "KRW", "VND", "CLP", "ISK", "UGX", "RWF", "XAF", "XOF", "XPF", "PYG", "KMF", "DJF", "GNF", "BIF", "VUV"]
private let withThousandths: Set<String> = ["BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND"]
/// More than this is a slip of the finger. It also keeps every sum far from the largest whole number.
private let most = 1_000_000_000_000

public func decimals(_ currency: String) -> Int { withoutCents.contains(currency) ? 0 : withThousandths.contains(currency) ? 3 : 2 }

private func unit(_ currency: String) -> Int { [1, 10, 100, 1000][decimals(currency)] }

/// Such as "$1,234.50" or "KES 1,234.50".
public func money(_ amount: Int, _ currency: String) -> String {
    let unit = unit(currency), digits = decimals(currency)
    var whole = "", rest = String(amount.magnitude / UInt(unit))
    while rest.count > 3 {
        whole = "," + rest.suffix(3) + whole
        rest.removeLast(3)
    }
    whole = rest + whole
    if digits > 0 {
        let part = String(amount.magnitude % UInt(unit))
        whole += "." + String(repeating: "0", count: digits - part.count) + part
    }
    return (amount < 0 ? "-" : "") + (symbols[currency] ?? currency + " ") + whole
}

/// Reads what ``money(_:_:)`` wrote.
func amount(written text: String) -> Int? { Int(text.filter { $0.isASCII && $0.isNumber }) }

/// A number that was spoken or came from a Shortcut, in the smallest unit. Nil when it isn't an exact amount, as in 1.005 dollars.
public func exact(_ number: Double, _ currency: String) -> Int? {
    let scaled = number * Double(unit(currency)), whole = scaled.rounded()
    guard scaled.isFinite, whole.magnitude <= Double(most), (scaled - whole).magnitude < 0.0001 else { return nil }
    return Int(whole)
}

/// The same the other way round. ``exact(_:_:)`` gives back precisely this amount.
public func number(_ amount: Int, _ currency: String) -> Double { Double(amount) / Double(unit(currency)) }

/// Reads an amount as people and banks write it: "12.50", "1.234,56 €", "-$4", "(12.50)". Nil when it is anything else.
public func typed(_ text: String, _ currency: String) -> Int? {
    var text = text.trimmingCharacters(in: .whitespaces)
    var isNegative = false
    if text.hasPrefix("("), text.hasSuffix(")") { isNegative = true; text = String(text.dropFirst().dropLast()) }
    for sign in [symbols[currency], currency, "$", "€", "£", "+"].compactMap({ $0 }) { text = text.replacingOccurrences(of: sign, with: "") }
    text = text.filter { !$0.isWhitespace && $0 != "'" && $0 != "’" }.replacingOccurrences(of: "−", with: "-")
    if text.hasPrefix("-") { isNegative.toggle(); text.removeFirst() } else if text.hasSuffix("-") { isNegative.toggle(); text.removeLast() }
    guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber || $0 == "." || $0 == "," }) else { return nil }

    let digits = decimals(currency)
    var whole = text, part = ""
    if let point = text.lastIndex(where: { $0 == "." || $0 == "," }) {
        let mark = text[point], tail = text[text.index(after: point)...], other: Character = mark == "." ? "," : "."
        let isOnly = text.filter { $0 == mark }.count == 1
        // "1,250" is a thousand, unless this currency has three decimals. "1,250.00" and "12.5" have decimals.
        if isOnly, tail.count <= digits, !tail.isEmpty, digits < 3 || tail.count < 3 || text.contains(other) || mark == "." {
            whole = String(text[..<point])
            part = String(tail)
            guard !whole.contains(mark) else { return nil }
        }
    }
    let groups = whole.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "," }
    guard groups.count == 1 || groups.dropFirst().allSatisfy({ $0.count == 3 }) && (1 ... 3).contains(groups[0].count),
          Set(whole.filter { $0 == "." || $0 == "," }).count <= 1 else { return nil }
    let all = groups.joined() + part + String(repeating: "0", count: digits - part.count)
    guard let amount = Int(all), amount <= most else { return nil }
    return isNegative ? -amount : amount
}
