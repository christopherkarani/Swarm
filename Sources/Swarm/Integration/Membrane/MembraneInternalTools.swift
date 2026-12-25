import Foundation

enum MembraneInternalToolName {
    static let loadToolSchema = "membrane_load_tool_schema"
    static let resolvePointer = "resolve_pointer"
    static let addTools = "Add_Tools"
    static let removeTools = "Remove_Tools"

    static let all: [String] = [
        addTools,
        loadToolSchema,
        removeTools,
        resolvePointer,
    ]
}

enum MembraneInternalTools {
    static func isInternalTool(_ name: String) -> Bool {
        MembraneInternalToolName.all.contains(name)
    }

    static let resolvePointerSchema = ToolSchema(
        name: MembraneInternalToolName.resolvePointer,
        description: "Resolve a Membrane pointer ID to the original payload.",
        parameters: [
            ToolParameter(
                name: "pointer_id",
                description: "Pointer identifier returned by the membrane pointer summary.",
                type: .string
            ),
        ]
    )

    /// The tools offered while some of the agent's tools are hidden.
    ///
    /// The hidden ones are listed in a parameter description, because some
    /// endpoints reject tool descriptions over 1024 characters.
    static func schemaSet(hiddenTools: [ToolSchema], profile: ContextProfile) -> [ToolSchema] {
        var toolNameDescription = "Exact tool name to activate."
        if !hiddenTools.isEmpty {
            toolNameDescription += " Tools you can load:\n" + catalog(of: hiddenTools, profile: profile)
        }
        return sortedSchemas([
            ToolSchema(
                name: MembraneInternalToolName.loadToolSchema,
                description: "Load a tool that is not in your tool list yet, by name. The tool_name parameter lists the tools you can load.",
                parameters: [
                    ToolParameter(
                        name: "tool_name",
                        description: toolNameDescription,
                        type: .string
                    ),
                ]
            ),
            resolvePointerSchema,
            ToolSchema(
                name: MembraneInternalToolName.addTools,
                description: "Load several tools at once. \(MembraneInternalToolName.loadToolSchema) lists the tools you can load.",
                parameters: [
                    ToolParameter(
                        name: "tool_names",
                        description: "List of tool names to activate.",
                        type: .array(elementType: .string)
                    ),
                ]
            ),
            ToolSchema(
                name: MembraneInternalToolName.removeTools,
                description: "Remove multiple tool names from the current JIT active set.",
                parameters: [
                    ToolParameter(
                        name: "tool_names",
                        description: "List of tool names to deactivate.",
                        type: .array(elementType: .string)
                    ),
                ]
            ),
        ])
    }

    // MARK: - Hidden tools

    /// Lists `tools` with their purposes, within a size that fits the profile.
    ///
    /// Purposes are cut short before any name is left out. Tools that still
    /// don't fit can be found with ``unknownToolReply(for:in:profile:)``.
    static func catalog(of tools: [ToolSchema], profile: ContextProfile) -> String {
        let maxCharacters = profile.preset == .strict4k ? 1200 : 4000
        let nameCharacters = tools.reduce(0) { $0 + $1.name.count + 5 }
        let purposeLength = min(80, (maxCharacters - nameCharacters) / max(1, tools.count))

        var lines: [String] = []
        var remaining = maxCharacters
        for tool in tools {
            var line = "- \(tool.name)"
            let purpose = tool.description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if purposeLength >= 10, !purpose.isEmpty {
                line += ": " + (purpose.count > purposeLength ? String(purpose.prefix(purposeLength - 1)) + "…" : purpose)
            }
            guard line.count < remaining else { break }
            remaining -= line.count + 1
            lines.append(line)
        }
        if lines.count < tools.count {
            lines.append(
                "\(tools.count - lines.count) more tools are not listed. To find them, call "
                    + "\(MembraneInternalToolName.loadToolSchema) with words that describe what you need."
            )
        }
        return lines.joined(separator: "\n")
    }

    /// Splits `names` into those that `tools` has and the rest.
    ///
    /// Without any tools (nothing was planned yet), every name counts as known.
    static func partition(
        _ names: [String],
        in tools: [ToolSchema]
    ) -> (known: [String], unknown: [String]) {
        guard !tools.isEmpty else { return (names, []) }
        let available = Set(tools.map(\.name))
        return (names.filter(available.contains), names.filter { !available.contains($0) })
    }

    /// Answers a request for tools that don't exist with the ones that come closest.
    static func unknownToolReply(
        for names: [String],
        in tools: [ToolSchema],
        profile: ContextProfile
    ) -> String {
        let query = names.joined(separator: ", ")
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }
        let matches = tools.filter { tool in
            let text = "\(tool.name) \(tool.description)".lowercased()
            return words.contains { text.contains($0) }
        }
        return """
        No tool is named: \(query.prefix(200))
        \(matches.isEmpty ? "Available tools" : "Matching tools"):
        \(catalog(of: matches.isEmpty ? tools : matches, profile: profile))
        """
    }

    static func parseToolNames(_ value: SendableValue?) -> [String] {
        guard let value else { return [] }
        switch value {
        case let .array(elements):
            return elements.compactMap(\.stringValue).filter { !$0.isEmpty }
        case let .string(raw):
            return raw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        default:
            return []
        }
    }

    static func sortedSchemas(_ schemas: [ToolSchema]) -> [ToolSchema] {
        schemas.sorted { lhs, rhs in
            if lhs.name == rhs.name {
                return lhs.description.utf8.lexicographicallyPrecedes(rhs.description.utf8)
            }
            return lhs.name.utf8.lexicographicallyPrecedes(rhs.name.utf8)
        }
    }
}
