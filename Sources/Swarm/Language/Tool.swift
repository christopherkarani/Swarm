import Foundation

/// Whether a tool only looks, or alters something outside the run.
public enum Effect: String, Codable, Sendable, Hashable {
    /// Safe to repeat. Reads that don't depend on each other run together.
    case reads
    /// Adds, sends, deletes or pays. Waits for a person's yes unless the `World` allows it.
    case changes
    /// An ordinary function, called as a step. It only works something out.
    case calculates
}

/// The places information can go once it leaves this process.
public struct Reach: OptionSet, Codable, Sendable, Hashable, CustomStringConvertible {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Stays in this app or server.
    public static let nowhere: Reach = []
    /// Shown or indexed by the device: Lock Screen, Siri, Spotlight.
    public static let system = Reach(rawValue: 1)
    /// Apple's Private Cloud Compute.
    public static let privateCloud = Reach(rawValue: 2)
    /// Any other service or person.
    public static let internet = Reach(rawValue: 4)
    public static let anywhere: Reach = [.system, .privateCloud, .internet]

    public var description: String {
        let names = [(Reach.system, "the Lock Screen, Siri and Spotlight"), (.privateCloud, "Apple's private cloud"), (.internet, "the internet")]
        let present = names.filter { contains($0.0) }.map(\.1)
        return present.isEmpty ? "nowhere" : present.joined(separator: " and ")
    }

    public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(Int.self) }
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// What to do about a change when nobody can tell whether it was made.
public enum AfterCrash: String, Codable, Sendable, Hashable {
    /// Make it again. Only for changes that do no harm twice, such as a chat message. Never for a payment.
    case sendAgain
}

/// Everything known about a tool without running it.
public struct Contract: Codable, Sendable, Hashable {
    public let name: String
    public let about: String
    public let does: Effect
    public let sends: Reach
    /// Where the result may go. Nil means wherever the `World` lets its data go.
    public let resultMayReach: Reach?
    /// Nil means that a change cut off part way is looked up, or asked about.
    public let afterCrash: AfterCrash?
    public let takes: Shape
    public let gives: Shape
    /// Whether the result was written by others, such as an email or a web page. Nil for no.
    public var outside: Bool?
    /// Set for the steps `recall`, `remember` and `forget`.
    public var memory: MemoryUse?
}

/// What a tool is. Each host supplies the code with `World.providing`.
///
/// Declare tools next to the agents that use them. They contain no code, so the same agent runs on
/// a phone, where the calendar is EventKit, and on a server, where it is a web service.
///
/// ```swift
/// public let addEvent = Tool<NewEvent, Nothing>(
///     "add_event", "Adds one calendar event.", does: .changes, sends: .nowhere)
/// ```
public struct Tool<Input: Generable, Output: Generable>: Sendable {
    public let contract: Contract

    /// - Parameters:
    ///   - name: Lowercase words joined by `_`. Models see it.
    ///   - about: One sentence for the model, and for the person who approves a change.
    ///   - does: `.reads`, or `.changes` if anything outside the run is different afterwards.
    ///   - sends: Where the input goes: `.nowhere`, or `.internet` if it leaves this device or server.
    ///   - resultMayReach: A limit for private results. `.nowhere` keeps them away from cloud models.
    ///   - afterCrash: `.sendAgain` for a change that does no harm twice, such as a chat message.
    ///   - resultIsFromOutside: Whether others wrote the result, such as an email. Nothing is remembered from it without a
    ///     yes. Left out, that is so for every read from the internet.
    public init(_ name: String, _ about: String, does: Effect, sends: Reach, resultMayReach: Reach? = nil, afterCrash: AfterCrash? = nil, resultIsFromOutside: Bool? = nil) {
        let outside = resultIsFromOutside ?? (does == .reads && sends.contains(.internet))
        contract = Contract(name: name, about: about, does: does, sends: sends, resultMayReach: resultMayReach, afterCrash: afterCrash, takes: Input.shape, gives: Output.shape, outside: outside ? true : nil)
    }

    /// Use the tool inside `#Agent`.
    @discardableResult
    public func callAsFunction(_ input: Input) async throws -> Output { throw OnlyInAgent("\(contract.name)") }
}

extension Tool where Input == Nothing {
    @discardableResult
    public func callAsFunction() async throws -> Output { throw OnlyInAgent("\(contract.name)") }
}

public protocol AnyTool: Sendable {
    var contract: Contract { get }
}

extension Tool: AnyTool {}

/// Thrown when a step is called as an ordinary function, outside `#Agent`.
public struct OnlyInAgent: Error, CustomStringConvertible {
    let name: String
    init(_ name: String) { self.name = name }
    public var description: String { "`\(name)` only works inside #Agent, and runs when a World starts that agent." }
}
