// AgentEnvironmentValue.swift
// Swarm Framework
//
// Property wrapper that reads a value of the current AgentEnvironment.

import Foundation

/// Reads a value from the `AgentEnvironment` of the running agent.
///
/// Use it in a tool or an observer that needs what the agent was given with
/// `.environment(_:_:)`, such as its memory:
///
/// ```swift
/// struct RecallTool: AnyJSONTool {
///     @AgentEnvironmentValue(\.memory) private var memory
///     // …
/// }
/// ```
///
/// It works like SwiftUI's `@Environment`. The names differ, so a file can import
/// both `Swarm` and `SwiftUI`.
@propertyWrapper
public struct AgentEnvironmentValue<Value: Sendable>: Sendable {
    private let keyPath: SendableKeyPath<AgentEnvironment, Value>

    public init(_ keyPath: KeyPath<AgentEnvironment, Value>) {
        self.keyPath = SendableKeyPath(keyPath)
    }

    public var wrappedValue: Value {
        AgentEnvironmentValues.current[keyPath: keyPath.keyPath]
    }
}

private struct SendableKeyPath<Root, Value>: @unchecked Sendable {
    let keyPath: KeyPath<Root, Value>

    init(_ keyPath: KeyPath<Root, Value>) {
        self.keyPath = keyPath
    }
}
