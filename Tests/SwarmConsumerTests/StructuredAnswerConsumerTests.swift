import Foundation
import Swarm
import SwarmTesting
import Testing

/// Typed answers and helper agents, as an app with its own provider sees them.
struct StructuredAnswerConsumerTests {
    struct Trip: Decodable, Sendable, Equatable {
        var title: String
    }

    static let schema = #"{"type":"object","properties":{"title":{"type":"string"}},"required":["title"]}"#
    static let request = StructuredOutputRequest(format: .jsonSchema(name: "trip", schemaJSON: schema))
    static let usage = TokenUsage(inputTokens: 100, outputTokens: 10)

    static func reply(_ text: String) -> ScriptedProvider.Reply {
        .response(InferenceResponse(content: text, finishReason: .completed, usage: usage))
    }

    static func lookup() -> FunctionTool {
        FunctionTool(name: "lookup", description: "Looks up a city", parameters: []) { _ in .string("Lisbon") }
    }

    @Test("The model sees the schema once in every request, with and without tools", arguments: [true, false])
    func modelSeesTheSchema(hasTools: Bool) async throws {
        let model = hasTools
            ? ScriptedProvider(.toolCall("lookup", [:]), Self.reply(#"{"title":"Lisbon"}"#))
            : ScriptedProvider(Self.reply(#"{"title":"Lisbon"}"#))
        let agent = try Agent("Plan trips.", inferenceProvider: model) {
            if hasTools { Self.lookup() }
        }

        let result = try await agent.runStructured(Trip.self, "One day", request: Self.request)

        #expect(result.output == Trip(title: "Lisbon"))
        #expect(result.agentResult.tokenUsage?.inputTokens == 100)
        let requests = await model.requests
        #expect(requests.count == (hasTools ? 2 : 1))
        for request in requests {
            let copies = request.messages.filter { $0.content.contains(Self.schema) }.count
            #expect(copies == 1)
        }
    }

    @Test("JSON in a Markdown fence is read", arguments: ["```json\n", "```\n"])
    func fencedJSON(start: String) async throws {
        let model = ScriptedProvider(Self.reply(start + #"{"title":"Lisbon"}"# + "\n```\n"))
        let agent = try Agent("Plan trips.", inferenceProvider: model)
        let result = try await agent.runStructured(Trip.self, "One day", request: Self.request)
        #expect(result.output == Trip(title: "Lisbon"))
    }

    @Test("The tokens of an agent used as a tool count towards the result")
    func helperTokens() async throws {
        let helper = try Agent("Estimate costs.", inferenceProvider: ScriptedProvider(Self.reply("600 euros")))
        let model = ScriptedProvider(.toolCall("estimate", ["input": "Lisbon"]), Self.reply("About 600."))
        let agent = try Agent("Plan trips.", inferenceProvider: model) {
            helper.asTool(name: "estimate", description: "Estimates costs")
        }

        let result = try await agent.run("What does it cost?")

        #expect(result.tokenUsage?.inputTokens == 200)
        #expect(result.tokenUsage?.outputTokens == 20)
    }
}
