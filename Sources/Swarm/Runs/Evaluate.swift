import Foundation

/// A value, what it was made from and where it may go. The value is nil while it isn't known yet.
struct Tracked {
    var value: Value?
    var from: Set<Int> = []
    var limit: Reach = .anywhere
    /// Whether others had a say in it.
    var outside = false

    static let unknown = Tracked(value: nil)

    func with(_ value: Value?) -> Tracked { Tracked(value: value, from: from, limit: limit, outside: outside) }
    mutating func absorb(_ other: Tracked) {
        from.formUnion(other.from)
        limit.formIntersection(other.limit)
        outside = outside || other.outside
    }
}

extension Expr {
    /// Works the value out. Throws a `Failure` for what would trap in Swift, such as an index past the end.
    func evaluate(_ locals: [String: Tracked]) throws -> Tracked {
        var result = Tracked(value: .null)
        /// Reads one part, and remembers where it came from.
        func read(_ part: Expr) throws -> Value? {
            let tracked = try part.evaluate(locals)
            result.absorb(tracked)
            return tracked.value
        }
        func all(_ parts: [Expr]) throws -> [Value]? {
            let values = try parts.map(read)
            return values.contains { $0 == nil } ? nil : values.compactMap(\.self)
        }

        switch self {
        case .literal(let value): return Tracked(value: value)
        case .local(let name): return locals[name] ?? .unknown
        case .field(let base, let name): result.value = try read(base).map { Expr.field(name, of: $0) }
        case .item(let base, let index):
            let list = try read(base), at = try read(index)
            guard let list, let at else { return result.with(nil) }
            guard case .list(let items) = list, case .int(let position) = at, items.indices.contains(position) else {
                throw Failure(problem: "There is no item \(at.text) in this list", fix: "Use `.first`, or check `.count` first")
            }
            result.value = items[position]
        case .list(let parts): result.value = try all(parts).map(Value.list)
        case .range(let low, let high, let closed):
            guard case .int(let from)? = try read(low), case .int(let to)? = try read(high) else { return result.with(nil) }
            let end = closed ? to : to - 1
            result.value = .list(from <= end ? (from ... end).map(Value.int) : [])
        case .new(_, let fields):
            result.value = try all(fields.map(\.value)).map { .record(Dictionary(zip(fields.map(\.name), $0)) { $1 }) }
        case .join(let parts): result.value = try all(parts).map { .string($0.map(\.text).joined()) }
        case .not(let part): result.value = try read(part).map { .bool($0 != true) }
        case .both(let left, let right):
            guard let first = try read(left) else { return result.with(nil) }
            result.value = first == true ? try read(right) : false
        case .equal(let left, let right):
            let a = try read(left), b = try read(right)
            result.value = if let a, let b { .bool(a == b) } else { nil }
        case .less(let left, let right):
            let a = try read(left), b = try read(right)
            guard let a, let b else { return result.with(nil) }
            switch (a, b) {
            case (.int(let x), .int(let y)): result.value = .bool(x < y)
            case (.string(let x), .string(let y)): result.value = .bool(x < y)
            default: result.value = .bool((a.double ?? 0) < (b.double ?? 0))
            }
        case .either(let left, let right):
            guard let first = try read(left) else { return result.with(nil) }
            result.value = first == .null ? try read(right) : first
        case .pick(let test, let yes, let no):
            guard let first = try read(test) else { return result.with(nil) }
            result.value = try read(first == true ? yes : no)
        case .math(let op, let left, let right):
            let a = try read(left), b = try read(right)
            guard let a, let b else { return result.with(nil) }
            result.value = try Expr.calculate(op, a, b)
        }
        return result
    }

    private static func field(_ name: String, of value: Value) -> Value {
        switch (value, name) {
        case (.record(let fields), _): fields[name] ?? .null
        case (.list(let items), "count"): .int(items.count)
        case (.list(let items), "isEmpty"): .bool(items.isEmpty)
        case (.list(let items), "first"): items.first ?? .null
        case (.list(let items), "last"): items.last ?? .null
        case (.string(let text), "count"): .int(text.count)
        case (.string(let text), "isEmpty"): .bool(text.isEmpty)
        default: .null
        }
    }

    private static func calculate(_ op: Operator, _ a: Value, _ b: Value) throws -> Value {
        switch (op, a, b) {
        case (.plus, .string(let x), .string(let y)): return .string(x + y)
        case (.plus, .list(let x), .list(let y)): return .list(x + y)
        case (_, .int(let x), .int(let y)):
            let (result, overflow) = switch op {
            case .plus: x.addingReportingOverflow(y)
            case .minus: x.subtractingReportingOverflow(y)
            case .times: x.multipliedReportingOverflow(by: y)
            }
            if overflow { throw Failure(problem: "\(x) and \(y) give a number too large to hold") }
            return .int(result)
        default:
            guard let x = a.double, let y = b.double else { throw Failure(problem: "Can't calculate with \(a.json) and \(b.json)") }
            return .number(op == .plus ? x + y : op == .minus ? x - y : x * y)
        }
    }
}

extension Value {
    var double: Double? {
        switch self {
        case .int(let value): Double(value)
        case .number(let value): value
        default: nil
        }
    }
}
