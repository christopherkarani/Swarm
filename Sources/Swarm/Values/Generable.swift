import Foundation

/// A type a model can produce, a tool can take, and a run can save.
///
/// Put `@Generable` on a struct, or on a `String` enum of plain cases. The `///` comments on the
/// type and its fields become the descriptions a model sees.
///
/// ```swift
/// @Generable public struct Letter {
///     /// Every date the letter mentions.
///     public var dates: [SchoolDate]
///     public var summary: String
/// }
/// ```
public protocol Generable: Codable, Hashable, Sendable {
    static var shape: Shape { get }
}

@attached(extension, conformances: Generable, names: named(shape))
@attached(member, names: named(init))
public macro Generable() = #externalMacro(module: "SwarmMacros", type: "GenerableMacro")

/// For a tool that returns no value, or an agent that takes none.
public struct Nothing: Generable, Hashable {
    public init() {}
    public static var shape: Shape { .nothing }
}

/// A picture for a model to look at.
public struct Image: Generable, Hashable {
    /// Such as `image/jpeg`.
    public let imageType: String
    public let base64: String
    public init(_ data: Data, type: String = "image/jpeg") {
        imageType = type
        base64 = data.base64EncodedString()
    }

    public static var shape: Shape { .image }
}

extension String: Generable { public static var shape: Shape { .text } }
extension Int: Generable { public static var shape: Shape { .integer } }
extension Double: Generable { public static var shape: Shape { .number } }
extension Bool: Generable { public static var shape: Shape { .bool } }
extension Date: Generable { public static var shape: Shape { .date } }
extension URL: Generable { public static var shape: Shape { .link } }
extension Array: Generable where Element: Generable { public static var shape: Shape { .list(Element.shape) } }
extension Optional: Generable where Wrapped: Generable { public static var shape: Shape { .optional(Wrapped.shape) } }
