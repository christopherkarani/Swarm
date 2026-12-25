import Foundation
@testable import Swarm
import Testing

#if canImport(FoundationModels)
import FoundationModels
#endif

@Suite("Foundation Models native tool schema")
struct FoundationModelsNativeToolSchemaTests {
    @Test("Reads types, order, required fields, enums and nested types from Apple's schema JSON")
    func readsSchema() throws {
        let json = """
        {
          "type": "object",
          "x-order": ["query", "limit", "unit", "place"],
          "required": ["query", "place"],
          "properties": {
            "limit": { "type": "integer", "description": "How many" },
            "place": { "$ref": "#/$defs/Place" },
            "query": { "type": "string", "description": "What to find" },
            "unit": { "enum": ["c", "f"], "type": "string" }
          },
          "$defs": {
            "Place": {
              "type": "object",
              "required": ["city"],
              "x-order": ["city"],
              "properties": { "city": { "type": "string" } }
            }
          }
        }
        """
        let parameters = try FoundationModelsNativeToolSchema.parameters(fromSchemaJSON: Data(json.utf8))
        #expect(parameters.map(\.name) == ["query", "limit", "unit", "place"])
        #expect(parameters.map(\.isRequired) == [true, false, false, true])
        #expect(parameters[0].description == "What to find")
        #expect(parameters[0].type == .string)
        #expect(parameters[1].type == .int)
        #expect(parameters[2].type == .oneOf(["c", "f"]))
        guard case let .object(properties) = parameters[3].type else {
            Issue.record("expected an object, got \(parameters[3].type)")
            return
        }
        #expect(properties.map(\.name) == ["city"])
    }

    @Test("A type that contains itself ends instead of recursing forever")
    func recursiveSchema() throws {
        let json = """
        {
          "type": "object",
          "properties": { "node": { "$ref": "#/$defs/Node" } },
          "$defs": {
            "Node": { "type": "object", "properties": { "next": { "$ref": "#/$defs/Node" } } }
          }
        }
        """
        let parameters = try FoundationModelsNativeToolSchema.parameters(fromSchemaJSON: Data(json.utf8))
        #expect(parameters.map(\.name) == ["node"])
    }

    #if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)
    @Test("An Apple tool with a required and an optional argument runs in an Agent", arguments: [3, nil])
    @available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
    func appleToolRunsInAgent(limit: Int?) async throws {
        let wrapped = FoundationModelsNativeTool(AppleSearchTool())
        #expect(wrapped.parameters.map(\.name) == ["query", "limit"])
        #expect(wrapped.parameters.map(\.type) == [.string, .int])
        #expect(wrapped.parameters.map(\.isRequired) == [true, false])

        var arguments: [String: SendableValue] = ["query": .string("swift")]
        arguments["limit"] = limit.map(SendableValue.int)
        let provider = MockInferenceProvider()
        await provider.setToolCallResponses([
            InferenceResponse(
                content: nil,
                toolCalls: [.init(id: "1", name: "search", arguments: arguments)],
                finishReason: .toolCall
            ),
            InferenceResponse(content: "Done", toolCalls: [], finishReason: .completed),
        ])
        let agent = try Agent(tools: [wrapped], instructions: "Search.", inferenceProvider: provider)
        let result = try await agent.run("Find swift")
        #expect(result.output == "Done")
        #expect(result.toolResults.map(\.output.stringValue) == ["swift:\(limit.map(String.init) ?? "none")"])
    }
    #endif
}

#if canImport(FoundationModels) && !os(tvOS) && !os(watchOS)
@available(macOS 26.0, iOS 26.0, visionOS 26.0, *)
private struct AppleSearchTool: FoundationModels.Tool {
    @Generable
    struct Arguments {
        @Guide(description: "What to find")
        var query: String
        @Guide(description: "How many")
        var limit: Int?
    }

    let name = "search"
    let description = "Searches"

    func call(arguments: Arguments) async throws -> String {
        "\(arguments.query):\(arguments.limit.map(String.init) ?? "none")"
    }
}
#endif
