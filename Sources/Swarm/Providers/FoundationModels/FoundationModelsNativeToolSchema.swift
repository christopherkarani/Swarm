import Foundation

/// Reads the JSON form of an Apple `GenerationSchema` as Swarm tool parameters.
///
/// Pure value code without a `FoundationModels` import, so it is unit testable
/// on every platform. Unions (`anyOf`) have no Swarm counterpart and become
/// ``ToolParameter/ParameterType/any``.
enum FoundationModelsNativeToolSchema: Sendable {
    static func parameters(fromSchemaJSON data: Data) throws -> [ToolParameter] {
        let schema = try JSONDecoder().decode(SendableValue.self, from: data)
        let definitions = schema.dictionaryValue?["$defs"]?.dictionaryValue ?? [:]
        return MCPWireCodec.parseParameters(from: inlined(schema, definitions: definitions, open: []))
    }

    /// Replaces each `$ref` with its definition. A type that contains itself
    /// stops at the inner reference, which then accepts any value.
    private static func inlined(
        _ value: SendableValue,
        definitions: [String: SendableValue],
        open: Set<String>
    ) -> SendableValue {
        switch value {
        case let .array(values):
            return .array(values.map { inlined($0, definitions: definitions, open: open) })
        case var .dictionary(node):
            var open = open
            node["$defs"] = nil
            if let name = node.removeValue(forKey: "$ref")?.stringValue?.split(separator: "/").last.map(String.init),
               open.insert(name).inserted,
               let definition = definitions[name]?.dictionaryValue
            {
                node.merge(definition) { local, _ in local }
            }
            return .dictionary(node.mapValues { inlined($0, definitions: definitions, open: open) })
        default:
            return value
        }
    }
}
