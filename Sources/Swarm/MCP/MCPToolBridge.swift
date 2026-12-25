// MCPToolBridge.swift
// Swarm Framework
//
// Bridges MCP tools to Swarm Tool protocol.

import Foundation

// MARK: - MCPToolBridge

/// An actor that bridges Model Context Protocol (MCP) tools to Swarm Tool protocol.
///
/// MCPToolBridge provides seamless integration between MCP servers and Swarm
/// by converting MCP tool schemas into native Tool implementations that can be
/// used with agents, registries, and orchestrators.
///
public actor MCPToolBridge {
    // MARK: Public

    // MARK: - Initialization

    /// Creates a new MCP tool bridge for the given server.
    ///
    /// - Parameter server: The MCP server to bridge tools from.
    public init(server: any MCPServerConnection) {
        self.server = server
    }

    // MARK: - Public Methods

    /// Converts all MCP tools to Swarm tools.
    ///
    /// This method retrieves all tool schemas from the MCP server and
    /// wraps each one in an `MCPBridgedTool` that delegates execution back
    /// to the server.
    ///
    /// - Returns: An array of ``AnyJSONTool`` values that delegate to the MCP server.
    ///   `AnyJSONTool` is the public type-erased interoperability seam used by
    ///   ``Agent`` and ``ToolRegistry``. Prefer ``Tool`` or `@Tool` for
    ///   type-safe application-authored tools.
    /// - Throws: `MCPError.methodNotFound` if the server does not support tools.
    ///           `MCPError.internalError` if listing tools fails.
    ///
    /// ## Example
    /// ```swift
    /// let bridge = MCPToolBridge(server: fileServer)
    /// let tools = try await bridge.bridgeTools()
    ///
    /// for tool in tools {
    ///     print("Bridged tool: \(tool.name)")
    /// }
    /// ```
    public func bridgeTools() async throws -> [any AnyJSONTool] {
        let schemas = try await server.listTools()
        return schemas.map { schema in
            MCPBridgedTool(schema: schema, server: server)
        }
    }

    // MARK: Private

    /// The MCP server providing the tools.
    private let server: any MCPServerConnection
}

// MARK: - MCPBridgedTool

/// A Tool implementation that delegates execution to an MCP server.
///
/// MCPBridgedTool wraps an MCP tool schema and routes all execution
/// calls to the underlying MCP server. This enables MCP tools to be used
/// seamlessly within the Swarm framework.
struct MCPBridgedTool: AnyJSONTool, Sendable {
    /// The tool schema from the MCP server.
    let schema: ToolSchema

    /// The MCP server to delegate execution to.
    let server: any MCPServerConnection

    /// Optional display name used when this tool must be disambiguated.
    let displayNameOverride: String?

    /// Original server-side tool name used for execution calls.
    let serverToolName: String

    init(
        schema: ToolSchema,
        server: any MCPServerConnection,
        displayName: String? = nil,
        serverToolName: String? = nil
    ) {
        self.schema = schema
        self.server = server
        displayNameOverride = displayName
        self.serverToolName = serverToolName ?? schema.name
    }

    // MARK: - Tool Protocol

    /// The unique name of the tool.
    var name: String {
        displayNameOverride ?? schema.name
    }

    /// A description of what the tool does.
    var description: String {
        schema.description
    }

    /// The parameters this tool accepts.
    var parameters: [ToolParameter] {
        schema.parameters
    }

    /// Executes the tool by delegating to the MCP server.
    ///
    /// - Parameter arguments: The arguments passed to the tool.
    /// - Returns: The result of the tool execution from the MCP server.
    /// - Throws: `MCPError.methodNotFound` if the tool does not exist on the server.
    ///           `MCPError.invalidParams` if the arguments are invalid.
    ///           `MCPError.internalError` if execution fails.
    public func execute(arguments: [String: SendableValue]) async throws -> SendableValue {
        try await server.callTool(name: serverToolName, arguments: arguments)
    }
}
