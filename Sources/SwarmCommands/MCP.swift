import Foundation
import Swarm

/// A small MCP server over standard input and output, one JSON message on each line.
extension Commands {
    func serve() async -> Never {
        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty else { continue }
            if let reply = await answer(line) {
                FileHandle.standardOutput.write(Data((reply.json + "\n").utf8))
            }
        }
        exit(0)
    }

    /// Answers one message. Notifications get no answer.
    func answer(_ line: String) async -> Value? {
        guard let message = try? JSONDecoder().decode(Value.self, from: Data(line.utf8)) else {
            return ["jsonrpc": "2.0", "id": nil, "error": ["code": -32700, "message": "This isn't JSON"]]
        }
        guard let id = message["id"], id != .null else { return nil }
        func result(_ value: Value) -> Value { ["jsonrpc": "2.0", "id": id, "result": value] }
        switch message["method"]?.text {
        case "initialize":
            return result([
                "protocolVersion": message["params"]?["protocolVersion"] ?? "2025-06-18",
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": "swarm", "version": "1.0.0"],
            ])
        case "ping": return result([:])
        case "tools/list": return result(["tools": .list(Commands.tools)])
        case "tools/call":
            let given = message["params"]?["arguments"] ?? [:]
            func text(_ key: String) -> [String] { given[key].map { $0 == .null ? [] : [$0.text] } ?? [] }
            let arguments: [String]
            switch message["params"]?["name"]?.text {
            case "swarm_check": arguments = ["check"] + text("agent")
            case "swarm_run_scripted":
                arguments = ["run"] + text("agent") + [given["input"]?.json ?? "null", "--scripted", (given["script"] ?? [:]).json]
            case "swarm_show": arguments = ["show"] + text("run")
            case "swarm_why": arguments = ["why"] + text("run") + text("event")
            case "swarm_replay": arguments = ["replay"] + text("run") + text("agent")
            default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32602, "message": "There is no tool with this name"]]
            }
            let (output, worked) = await perform(arguments)
            return result(["content": [["type": "text", "text": .string(Commands.pretty(output))]], "isError": .bool(!worked)])
        default: return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Unknown method"]]
        }
    }

    private static func tool(_ name: String, _ about: String, _ fields: [String: Value], _ required: [Value]) -> Value {
        ["name": .string(name), "description": .string(about), "inputSchema": ["type": "object", "properties": .record(fields), "required": .list(required)]]
    }

    private static let tools: [Value] = {
        let agent: Value = ["type": "string", "description": "The agent's name"], run: Value = ["type": "string", "description": "The run's id"]
        return [
            tool("swarm_check", "Find everything that would stop an agent from working, with the line and the fix, and list what it can read, change and send. Without a name, checks all agents.", ["agent": agent], []),
            tool("swarm_run_scripted", "Run an agent with written model replies and tool results. Nothing real is touched.", [
                "agent": agent, "input": ["description": "The agent's input"],
                "script": ["type": "object", "description": "{\"replies\": [one JSON value per model reply, or {\"use\": [{\"tool\": …, \"input\": …}]}], \"tools\": {\"tool_name\": [results in order]}}"],
            ], ["agent", "input", "script"]),
            tool("swarm_show", "List everything that happened in a run.", ["run": run], ["run"]),
            tool("swarm_why", "Show only what led to one event, to each use of a tool, or to the end of the run.", ["run": run, "event": ["type": "string", "description": "An event number or the name of a tool"]], ["run"]),
            tool("swarm_replay", "Compare a saved run with what the agent, as it is written now, would have done.", ["run": run, "agent": agent], ["run"]),
        ]
    }()
}
