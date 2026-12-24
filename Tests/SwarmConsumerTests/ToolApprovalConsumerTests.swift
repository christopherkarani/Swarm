import Foundation
import Swarm
import SwarmTesting
import Testing

/// Deletes a file, after the user said yes.
private struct DeleteTool: AnyJSONTool {
    let name = "delete"
    let description = "Deletes a file"
    let parameters = [
        ToolParameter(name: "path", description: "The file", type: .string),
        ToolParameter(name: "copies", description: "How many", type: .int, isRequired: false, defaultValue: .int(1)),
    ]
    let executionSemantics = ToolExecutionSemantics(
        sideEffectLevel: .externalMutation,
        approvalRequirement: .always
    )
    let deleted: Log
    var delay: Duration = .zero

    func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        try await Task.sleep(for: delay)
        await deleted.add(arguments["path"]?.stringValue ?? "?")
        return .string("deleted")
    }
}

@Tool("Sends a message")
private struct SendTool {
    @Parameter("The recipient")
    var to: String

    var executionSemantics: ToolExecutionSemantics {
        ToolExecutionSemantics(sideEffectLevel: .externalMutation, approvalRequirement: .always)
    }

    func execute() async throws -> String {
        "sent to \(to)"
    }
}

private actor Log {
    private(set) var entries: [String] = []

    func add(_ entry: String) {
        entries.append(entry)
    }
}

@Suite("Tool approval from an app's point of view")
struct ToolApprovalConsumerTests {
    @Test("An approved call runs, with the arguments the app was shown")
    func approve() async throws {
        let deleted = Log()
        let asked = Log()
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Done.")
        let agent = try Agent("Manage files.", provider: model) { DeleteTool(deleted: deleted) }
            .withToolApproval { request in
                await asked.add("\(request.toolDescription) \(request.call.arguments["path"]?.stringValue ?? "") x\(request.call.arguments["copies"]?.intValue ?? 0)")
                return .approve
            }

        let result = try await agent.run("Delete a.txt")

        #expect(result.output == "Done.")
        #expect(await asked.entries == ["Deletes a file a.txt x1"])
        #expect(await deleted.entries == ["a.txt"])
    }

    @Test("A denied call does not run, and the model learns why")
    func deny() async throws {
        let deleted = Log()
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "I left it alone.")
        let agent = try Agent(
            "Manage files.",
            configuration: AgentConfiguration.default.stopOnToolError(true),
            inferenceProvider: model
        ) { DeleteTool(deleted: deleted) }
            .withToolApproval { _ in .deny(reason: "I still need it") }

        let result = try await agent.run("Delete a.txt")

        #expect(result.output == "I left it alone.")
        #expect(await deleted.entries.isEmpty)
        let answer = try #require(await model.requests.last?.messages.last { $0.role == .tool })
        #expect(answer.content.contains("declined"))
        #expect(answer.content.contains("I still need it"))
    }

    @Test("A denied call never looks started, finished or failed")
    func denyEvents() async throws {
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "I left it alone.")
        let agent = try Agent("Manage files.", provider: model) { DeleteTool(deleted: Log()) }
            .withToolApproval { _ in .deny(reason: "I still need it") }

        var events: [String] = []
        var result: AgentResult?
        for try await event in agent.stream("Delete a.txt") {
            switch event {
            case .tool(.approvalRequested(let call)): events.append("asked \(call.toolName)")
            case .tool(.denied(let call, let reason)): events.append("denied \(call.toolName): \(reason ?? "")")
            case .tool(.started), .tool(.completed), .tool(.failed): events.append("ran")
            case .lifecycle(.completed(let finished)): result = finished
            default: break
            }
        }

        #expect(events == ["asked delete", "denied delete: I still need it"])
        #expect(result?.toolCalls.map(\.toolName) == ["delete"])
        #expect(result?.toolResults.map(\.isSuccess) == [false])
    }

    @Test("A @Tool struct can ask for approval")
    func macroTool() async throws {
        let asked = Log()
        let model = ScriptedProvider(.toolCall("send", ["to": "Ana"]), "Sent.")
        let agent = try Agent("Send messages.", provider: model) { SendTool() }
            .withToolApproval { request in
                await asked.add("\(request.toolDescription) to \(request.call.arguments["to"]?.stringValue ?? "")")
                return .approve
            }

        _ = try await agent.run("Tell Ana")

        #expect(await asked.entries == ["Sends a message to Ana"])
    }

    @Test("Without a handler the tool never runs and the run fails")
    func noHandler() async throws {
        let deleted = Log()
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Done.")
        let agent = try Agent("Manage files.", provider: model) { DeleteTool(deleted: deleted) }

        await #expect(throws: AgentError.toolApprovalUnavailable(toolName: "delete")) {
            try await agent.run("Delete a.txt")
        }
        #expect(await deleted.entries.isEmpty)
    }

    @Test("The time a person takes to answer does not count against the timeout")
    func slowAnswer() async throws {
        let deleted = Log()
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Done.")
        let agent = try Agent(
            "Manage files.",
            configuration: AgentConfiguration.default.timeout(.milliseconds(500)),
            inferenceProvider: model
        ) { DeleteTool(deleted: deleted) }
            .withToolApproval { _ in
                try? await Task.sleep(for: .milliseconds(1200))
                return .approve
            }

        let result = try await agent.run("Delete a.txt")

        #expect(result.output == "Done.")
        #expect(await deleted.entries == ["a.txt"])
    }

    @Test("A slow tool still times out after a slow answer")
    func slowTool() async throws {
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Done.")
        let agent = try Agent(
            "Manage files.",
            configuration: AgentConfiguration.default.timeout(.milliseconds(400)),
            inferenceProvider: model
        ) { DeleteTool(deleted: Log(), delay: .seconds(30)) }
            .withToolApproval { _ in
                try? await Task.sleep(for: .milliseconds(600))
                return .approve
            }

        await #expect(throws: AgentError.timeout(duration: .milliseconds(400))) {
            try await agent.run("Delete a.txt")
        }
    }

    @Test("Asks one question at a time and streams it")
    func oneQuestionAtATime() async throws {
        let deleted = Log()
        let steps = Log()
        let model = ScriptedProvider(
            .toolCalls([
                .init(id: "1", name: "delete", arguments: ["path": "a.txt"]),
                .init(id: "2", name: "delete", arguments: ["path": "b.txt"]),
            ]),
            "Done."
        )
        let agent = try Agent(
            "Manage files.",
            configuration: AgentConfiguration.default.parallelToolCalls(true),
            inferenceProvider: model
        ) { DeleteTool(deleted: deleted) }
            .withToolApproval { _ in
                await steps.add("ask")
                try? await Task.sleep(for: .milliseconds(30))
                await steps.add("answer")
                return .approve
            }

        var requested: [String] = []
        for try await event in agent.stream("Delete both") {
            if case .tool(.approvalRequested(let call)) = event {
                requested.append(call.arguments["path"]?.stringValue ?? "?")
            }
        }

        #expect(requested == ["a.txt", "b.txt"])
        #expect(await steps.entries == ["ask", "answer", "ask", "answer"])
        #expect(await deleted.entries == ["a.txt", "b.txt"])
    }

    @Test("An agent used as a tool asks the outer agent's handler")
    func nestedAgent() async throws {
        let deleted = Log()
        let asked = Log()
        let cleaner = try Agent(
            "Clean up.",
            configuration: AgentConfiguration.default.name("Cleaner"),
            inferenceProvider: ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Cleaned.")
        ) { DeleteTool(deleted: deleted) }
        let agent = try Agent(
            "Delegate.",
            configuration: AgentConfiguration.default.timeout(.milliseconds(500)),
            inferenceProvider: ScriptedProvider(.toolCall("cleaner", ["input": "Delete a.txt"]), "Done.")
        ) { cleaner.asTool(name: "cleaner") }
            .withToolApproval { request in
                try? await Task.sleep(for: .milliseconds(700))
                await asked.add(request.agentName)
                return .approve
            }

        let result = try await agent.run("Clean up")

        #expect(result.output == "Done.")
        #expect(await asked.entries == ["Cleaner"])
        #expect(await deleted.entries == ["a.txt"])
    }

    @Test("An agent that takes over the run asks the first agent's handler")
    func handoffTarget() async throws {
        let deleted = Log()
        let asked = Log()
        let cleaner = try Agent(
            "Clean up.",
            configuration: AgentConfiguration.default.name("Cleaner"),
            inferenceProvider: ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Cleaned.")
        ) { DeleteTool(deleted: deleted) }
        let agent = try Agent(
            "Pass the user on.",
            inferenceProvider: ScriptedProvider(.toolCall("handoff_to_cleaner", ["reason": "Delete a.txt"])),
            handoffs: [cleaner.asHandoff()]
        )
        .withToolApproval { request in
            await asked.add(request.agentName)
            return .approve
        }

        let result = try await agent.run("Clean up")

        #expect(result.output == "Cleaned.")
        #expect(await asked.entries == ["Cleaner"])
        #expect(await deleted.entries == ["a.txt"])
    }

    @Test("Cancelling while the question is open does not run the tool")
    func cancelWhileAsking() async throws {
        let deleted = Log()
        let asked = Log()
        let model = ScriptedProvider(.toolCall("delete", ["path": "a.txt"]), "Done.")
        let agent = try Agent("Manage files.", provider: model) { DeleteTool(deleted: deleted) }
            .withToolApproval { _ in
                await asked.add("ask")
                try? await Task.sleep(for: .seconds(30))
                return .approve
            }

        let run = Task { try await agent.run("Delete a.txt") }
        while await asked.entries.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        run.cancel()

        await #expect(throws: (any Error).self) { try await run.value }
        try await Task.sleep(for: .milliseconds(50))
        #expect(await deleted.entries.isEmpty)
    }
}
