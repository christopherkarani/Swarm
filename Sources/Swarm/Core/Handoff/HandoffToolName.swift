// HandoffToolName.swift
// Swarm Framework
//
// Single derivation site for LLM-facing handoff tool names.

import Foundation

// MARK: - HandoffToolName

/// The effective tool name used to advertise and dispatch a handoff.
///
/// Derived once from `toolNameOverride`, or from `"handoff_to_"` plus the
/// target's configured name. A target without a name uses the snake_case of
/// `String(describing: type(of: target))`.
/// ``HandoffConfiguration/effectiveToolName`` and
/// ``AnyHandoffConfiguration/effectiveToolName`` project this value.
package struct HandoffToolName: Hashable, Sendable {
    /// The LLM-facing tool name.
    package let rawValue: String

    /// Derives the effective handoff tool name for `target`.
    ///
    /// - Parameters:
    ///   - target: The handoff destination runtime.
    ///   - override: A custom tool name. When non-`nil`, it is used as-is.
    package init(derivedFrom target: any AgentRuntime, override: String?) {
        if let override {
            rawValue = override
            return
        }
        if let name = Self.configuredName(of: target), let identifier = name.toolNameIdentifier(maxLength: 53) {
            rawValue = "handoff_to_\(identifier)"
            return
        }
        let typeName = String(describing: type(of: target))
        rawValue = "handoff_to_\(typeName.camelCaseToSnakeCase())"
    }

    /// The tool description for a handoff without one of its own.
    package static func defaultDescription(for target: any AgentRuntime) -> String {
        let name = configuredName(of: target) ?? String(describing: type(of: target))
        return "Hand off execution to \(name)"
    }

    /// The name set in the target's configuration, or `nil` for the default one.
    private static func configuredName(of target: any AgentRuntime) -> String? {
        let name = target.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == AgentConfiguration.default.name ? nil : name
    }
}

extension String {
    /// This text as a lowercase tool name that every provider accepts, such as
    /// `billing_support` for "Billing Support".
    ///
    /// - Returns: `nil` when no ASCII letter or digit is left.
    func toolNameIdentifier(maxLength: Int = 64) -> String? {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for character in self {
            guard character.isASCII, character.isLetter || character.isNumber else {
                if !current.isEmpty { words.append(current) }
                current = ""
                previous = nil
                continue
            }
            if character.isUppercase, let previous, !previous.isUppercase, !current.isEmpty {
                words.append(current)
                current = ""
            }
            current += character.lowercased()
            previous = character
        }
        if !current.isEmpty { words.append(current) }
        guard !words.isEmpty else { return nil }
        return String(words.joined(separator: "_").prefix(maxLength))
    }
}

// MARK: - HandoffIdentity

/// Init-time uniqueness checks for handoff tool names.
package enum HandoffIdentity {
    /// Validates that handoff tool names are unique and do not collide with tools.
    ///
    /// - Parameters:
    ///   - handoffs: Configured handoffs whose effective names are checked.
    ///   - toolNames: Registered tool names, including disabled tools.
    /// - Throws: ``AgentError/duplicateHandoffToolName(name:)`` when two handoffs
    ///   share an effective name, or ``AgentError/handoffToolNameCollidesWithTool(name:)``
    ///   when an effective name equals a registered tool name.
    package static func validate(
        handoffs: [AnyHandoffConfiguration],
        toolNames: Set<String>
    ) throws {
        var seen: Set<String> = []
        for handoff in handoffs {
            let name = HandoffToolName(
                derivedFrom: handoff.targetAgent,
                override: handoff.toolNameOverride
            ).rawValue
            if !seen.insert(name).inserted {
                throw AgentError.duplicateHandoffToolName(name: name)
            }
            if toolNames.contains(name) {
                throw AgentError.handoffToolNameCollidesWithTool(name: name)
            }
        }
    }
}
