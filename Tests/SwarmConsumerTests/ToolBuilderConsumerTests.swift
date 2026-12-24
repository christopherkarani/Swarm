import Swarm
import Testing

private struct RawTool: AnyJSONTool {
    let name = "raw"
    let description = "A tool with a runtime schema"
    let parameters: [ToolParameter] = []

    func execute(arguments _: [String: SendableValue]) async throws -> SendableValue {
        .string("ok")
    }
}

@Suite("Agent tool builder from an app's point of view")
struct ToolBuilderConsumerTests {
    @Test("Accepts custom, agent-backed and dynamically listed tools")
    func dynamicTools() throws {
        let helper = try Agent("Help.")
        let listed: [any AnyJSONTool] = [RawTool()]
        let existential: any AnyJSONTool = RawTool()

        let custom = try Agent("Use tools.") { RawTool() }
        let boxed = try Agent("Use tools.") { existential }
        let array = try Agent("Use tools.") { listed }
        let agentTool = try Agent("Use tools.") {
            helper.asTool(name: "helper", description: "Asks the helper")
        }

        #expect(custom.tools.map(\.name) == ["raw"])
        #expect(boxed.tools.map(\.name) == ["raw"])
        #expect(array.tools.map(\.name) == ["raw"])
        #expect(agentTool.tools.map(\.name) == ["helper"])
    }
}
