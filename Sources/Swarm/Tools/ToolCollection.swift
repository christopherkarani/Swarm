// ToolCollection.swift
// Swarm Framework
//
// Opaque tool collection produced by @ToolBuilder.

import Foundation

// MARK: - ToolCollection

/// An opaque collection of tools built by `@ToolBuilder`.
///
/// `@ToolBuilder` creates it from the closure you pass to an `Agent` initializer
/// or modifier.
///
/// ```swift
/// let tools = ToolCollection.empty          // zero tools
/// let agent = Agent("Be helpful.") {
///     WeatherTool()
///     SearchTool()
/// }
/// // The trailing closure produces a ToolCollection automatically.
/// ```
public struct ToolCollection: Sendable {
    internal let storage: [any AnyJSONTool]

    /// An empty tool collection with no registered tools.
    public static let empty = ToolCollection(storage: [])

    internal init(storage: [any AnyJSONTool]) {
        self.storage = storage
    }
}
