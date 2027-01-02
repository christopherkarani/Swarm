import Foundation

/// What an agent may remember about a person, as a list of facts of one type.
///
/// ```swift
/// @Generable public struct Preference { public var topic: String; public var wish: String }
///
/// public let preferences = Memory<Preference>("preferences", "How this person likes things.", oneFor: \.topic)
/// ```
///
/// Facts belong to the person a run is for, and no other person's run can read them. They are kept in the `World`'s
/// store, also after a restart.
public struct Memory<Fact: Generable>: Sendable {
    let definition: MemoryDefinition

    /// - Parameters:
    ///   - name: Lowercase words joined by `_`.
    ///   - about: What belongs in it. The model that looks for facts sees this.
    public init(_ name: String, _ about: String) { definition = MemoryDefinition(name: name, about: about, key: nil, fact: Fact.shape) }

    /// Keeps one fact for each value of a field, so that a new one replaces the old one.
    public init<Key: Generable>(_ name: String, _ about: String, oneFor key: KeyPath<Fact, Key>) {
        guard case .record(_, _, let fields) = Fact.shape, let plain = Fact.shape.sample(0), let base = try? plain.decoded(as: Fact.self) else {
            fatalError("Memory \(name) needs a @Generable struct for `oneFor:`")
        }
        // A key path doesn't know its field's name. It is the one that makes a difference when it changes.
        let field = fields.first { field in
            guard case .record(var values) = plain, let other = field.shape.sample(1) else { return false }
            values[field.name] = other
            return (try? Value.record(values).decoded(as: Fact.self)).map { $0[keyPath: key] != base[keyPath: key] } ?? false
        }
        guard let field else { fatalError("Memory \(name): `oneFor:` has to be a field of the fact, such as \\.topic") }
        definition = MemoryDefinition(name: name, about: about, key: field.name, fact: Fact.shape)
    }
}

/// A memory, whatever its facts look like.
public protocol AnyMemory: Sendable {
    var __definition: MemoryDefinition { get }
}

extension Memory: AnyMemory {
    public var __definition: MemoryDefinition { definition }
}

/// A memory as data.
public struct MemoryDefinition: Codable, Sendable, Hashable {
    public let name: String
    public let about: String
    /// The field that a new fact shares with the one it replaces.
    public let key: String?
    public let fact: Shape

    func contract(_ kind: MemoryUse.Kind, most: Int? = nil, by: Role? = nil) -> Contract {
        let (about, does, takes, gives): (String, Effect, Shape, Shape) = switch kind {
        case .recall: ("Looks up what is remembered: \(about)", .reads, .text, .list(fact))
        case .remember: ("Remembers this about the person", .changes, fact, .nothing)
        case .forget: ("Forgets this, and everything that holds it", .changes, .text, .nothing)
        }
        return Contract(
            name: "\(kind.rawValue)_\(name)", about: about, does: does, sends: .nowhere, resultMayReach: nil,
            afterCrash: does == .changes ? .sendAgain : nil, takes: takes, gives: gives,
            memory: MemoryUse(kind: kind, memory: name, key: key, most: most, by: by))
    }
}

/// How a step uses a memory. Swarm does this itself, with the store.
public struct MemoryUse: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case recall, remember, forget }
    public let kind: Kind
    public let memory: String
    public let key: String?
    public let most: Int?
    /// The model that will see what is recalled.
    public let by: Role?
}

/// One fact about one person, as it is saved.
public struct SavedFact: Codable, Sendable, Hashable {
    public let person: Person
    public let memory: String
    /// What a newer fact has to share to replace this one.
    public let key: String
    public let value: Value
    /// Where it may go: no further than what it was made from.
    public let limit: Reach
    public let at: Date
    /// The chat and the lines it was learned from.
    public let chat: String?
    public let lines: [Int]
    /// The facts that this one took the place of, so that they are forgotten with it.
    public internal(set) var earlier: [Earlier]?
    public struct Earlier: Codable, Sendable, Hashable {
        let chat: String?
        let lines: [Int]
        let texts: [String]
    }

    /// When it was forgotten. It is no longer recalled, and goes away once everything that holds it is gone too.
    public internal(set) var forgottenAt: Date?

    static func key(_ value: Value, _ field: String?) -> String {
        guard let field, let part = value[field] else { return Fingerprint(of: value).description }
        return key(part.text)
    }

    static func key(_ text: String) -> String { text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension Shape {
    /// Two different values that fit.
    func sample(_ which: Int) -> Value? {
        switch self {
        case .text: .string("\(which)")
        case .integer: .int(which)
        case .number: .number(Double(which))
        case .bool: .bool(which == 1)
        case .date: try? Value(encoding: Date(timeIntervalSince1970: Double(which)))
        case .link: .string("https://example.com/\(which)")
        case .optional(let inner): which == 0 ? .null : inner.sample(1)
        case .list(let inner): which == 0 ? .list([]) : inner.sample(0).map { .list([$0]) }
        case .choice(_, let values): values.indices.contains(which) ? .string(values[which]) : nil
        case .record(_, _, let fields):
            .record(Dictionary(fields.compactMap { field in (field.shape.sample(which) ?? field.shape.sample(0)).map { (field.name, $0) } }) { first, _ in first })
        case .image: try? Value(encoding: Image(Data([UInt8(which)])))
        case .nothing: .null
        }
    }
}

// MARK: Words

/// Looks up what is remembered about the person this run is for, with what fits `about` best first.
///
/// - Parameters:
///   - about: Such as the message to answer. Facts that share words with it come first, then the newest.
///   - atMost: How many facts to return.
///   - role: The model that will see them. Facts that may not go where it is are left out.
@discardableResult
public func recall<Fact: Generable>(_ memory: Memory<Fact>, about: (some Generable)? = Nothing?.none, atMost: Int = 30, by role: Role = .standard) async throws -> [Fact] { throw OnlyInAgent("recall") }

/// Remembers a fact about the person this run is for. It replaces an older one with the same key.
///
/// It needs no yes, unless the fact was made from something outside, such as an email or a web page.
public func remember<Fact: Generable>(_ memory: Memory<Fact>, _ fact: Fact) async throws { throw OnlyInAgent("remember") }

/// Forgets the fact with this key, and the saved chats and runs that hold it. Asks the person first.
public func forget<Fact: Generable>(_ memory: Memory<Fact>, _ key: String) async throws { throw OnlyInAgent("forget") }

public func __recall(_ memory: some AnyMemory, _ most: Int, _ role: Role) -> Callee { .tool(memory.__definition.contract(.recall, most: most, by: role)) }
public func __remember(_ memory: some AnyMemory) -> Callee { .tool(memory.__definition.contract(.remember)) }
public func __forget(_ memory: some AnyMemory) -> Callee { .tool(memory.__definition.contract(.forget)) }
