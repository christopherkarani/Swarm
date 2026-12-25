// ToolBridgeHelper.swift
// Swarm Framework
//
// Existential opening helper for bridging Tool → AnyJSONTool.

import Foundation

// MARK: - Bridge Helper

/// Bridges a `Tool` to `AnyJSONTool`. Passing an `any Tool` opens the existential.
internal func bridgeToolToAnyJSON<T: Tool>(_ tool: T) -> any AnyJSONTool {
    AnyJSONToolAdapter(tool)
}
