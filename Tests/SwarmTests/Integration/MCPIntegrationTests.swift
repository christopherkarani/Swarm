// MCPIntegrationTests.swift
// SwarmTests
//
// Integration tests for MCP tool bridging, client discovery, model settings, and AgentBuilder.

import Foundation
@testable import Swarm
import Testing

// MARK: - IntegrationTestMCPServer

/// A mock MCP server for integration testing.
actor IntegrationTestMCPServer: MCPServerConnection {
    // MARK: Internal

    let name: String
    var toolsToReturn: [ToolSchema] = []
    private(set) var initializeCalled = false
    private(set) var callToolHistory: [(name: String, arguments: [String: SendableValue])] = []

    nonisolated var capabilities: MCPCapabilities {
        get async { await _capabilities }
    }

    init(name: String, capabilities: MCPCapabilities = MCPCapabilities(tools: true, resources: true)) {
        self.name = name
        _capabilities = capabilities
    }

    func initialize() async throws -> MCPCapabilities {
        initializeCalled = true
        return _capabilities
    }

    func listTools() async throws -> [ToolSchema] {
        toolsToReturn
    }

    func callTool(name: String, arguments: [String: SendableValue]) async throws -> SendableValue {
        callToolHistory.append((name: name, arguments: arguments))
        return .string("result-from-\(self.name):\(name)")
    }

    func listResources() async throws -> [MCPResource] { [] }

    func readResource(uri: String) async throws -> MCPResourceContent {
        try MCPResourceContent(uri: uri, text: "")
    }

    func close() async throws {}

    func setTools(_ tools: [ToolSchema]) {
        toolsToReturn = tools
    }

    // MARK: Private

    private let _capabilities: MCPCapabilities
}

// MARK: - MCPToolBridgeIntegrationTests

@Suite("MCP Tool Bridge Integration")
struct MCPToolBridgeIntegrationTests {
    @Test("Bridge tools from server correctly")
    func bridgeToolsFromServer() async throws {
        let server = IntegrationTestMCPServer(name: "test-server")
        await server.setTools([
            ToolSchema(name: "read_file", description: "Read a file", parameters: []),
            ToolSchema(name: "write_file", description: "Write a file", parameters: [])
        ])

        let bridge = MCPToolBridge(server: server)
        let tools = try await bridge.bridgeTools()

        #expect(tools.count == 2)
        #expect(tools.map(\.name).contains("read_file"))
        #expect(tools.map(\.name).contains("write_file"))
    }

    @Test("Bridged tool execution calls server")
    func bridgedToolExecution() async throws {
        let server = IntegrationTestMCPServer(name: "exec-server")
        await server.setTools([
            ToolSchema(name: "search", description: "Search", parameters: [])
        ])

        let bridge = MCPToolBridge(server: server)
        let tools = try await bridge.bridgeTools()

        #expect(tools.count == 1)
        let searchTool = tools[0]

        let result = try await searchTool.execute(arguments: ["query": .string("swift")])

        #expect(result == .string("result-from-exec-server:search"))
        let history = await server.callToolHistory
        #expect(history.count == 1)
        #expect(history[0].name == "search")
        #expect(history[0].arguments["query"] == .string("swift"))
    }
}
