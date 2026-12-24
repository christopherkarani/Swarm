#if canImport(SwiftUI)
// SwiftUI has an `Environment` too. Both have to work in one file.
import SwiftUI
#endif
import Swarm
import SwarmTesting
import Testing

private struct ShowMemoryTool: AnyJSONTool {
    @AgentEnvironmentValue(\.memory) private var memory

    let name = "show_memory"
    let description = "Says whether the agent has a memory"
    let parameters: [ToolParameter] = []

    func execute(arguments _: [String: SendableValue]) async throws -> SendableValue {
        .string(memory == nil ? "no memory" : "memory")
    }
}

#if canImport(SwiftUI)
private struct ChatView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SwiftUI.Text(colorScheme == .dark ? "dark" : "light")
    }
}
#endif

@Test("A tool reads the agent's environment")
func agentEnvironmentValue() async throws {
    let model = ScriptedProvider(.toolCall("show_memory"), "Done.")
    let agent = try Agent("Help.", inferenceProvider: model) { ShowMemoryTool() }

    let result = try await agent
        .environment(\.memory, ConversationMemory(maxMessages: 4))
        .run("Do you have a memory?")

    #expect(result.toolResults.map(\.output) == [.string("memory")])
}
