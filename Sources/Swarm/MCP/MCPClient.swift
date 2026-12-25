// MCPClient.swift
// Swarm Framework
//
// A client for managing multiple MCP server connections and aggregating their tools and resources.

import Foundation

// MARK: - MCPClient

/// A client that manages multiple Model Context Protocol (MCP) server connections.
///
/// MCPClient provides a unified interface for working with multiple MCP servers,
/// aggregating their tools and resources into a single point of access. It handles
/// server lifecycle management, tool caching, and resource discovery.
///
/// ## Example Usage
///
/// ```swift
/// // Create the client
/// let client = MCPClient()
///
/// // Add servers
/// let filesystemServer = try HTTPMCPServer(url: filesystemURL, name: "filesystem")
/// let databaseServer = try HTTPMCPServer(url: databaseURL, name: "database")
///
/// try await client.addServer(filesystemServer)
/// try await client.addServer(databaseServer)
///
/// // Discover all available tools
/// let tools = try await client.getAllTools()
/// print("Available tools: \(tools.map { $0.name })")
///
/// // Access resources
/// let resources = try await client.getAllResources()
/// for resource in resources {
///     let content = try await client.readResource(uri: resource.uri)
///     print("\(resource.name): \(content)")
/// }
///
/// // Clean up when done
/// try await client.closeAll()
/// ```
public actor MCPClient {
    // MARK: Public

    /// The names of all currently connected servers.
    ///
    /// Use this property to check which servers are registered with the client.
    public var connectedServers: [String] {
        Array(servers.keys)
    }

    // MARK: - Initialization

    /// Creates a new MCP client with no connected servers.
    ///
    /// After creating the client, use `addServer(_:)` to connect to MCP servers.
    public init() {}

    // MARK: - Server Management

    /// Adds and initializes an MCP server.
    ///
    /// This method initializes the server connection and registers it with the client.
    /// The server becomes available for tool and resource queries after this call completes.
    ///
    /// - Parameter server: The MCP server to add.
    /// - Throws: `MCPError` if the server fails to initialize.
    ///
    /// ## Note
    /// Adding a server with the same name as an existing server will replace
    /// the existing server after closing it.
    public func addServer(_ server: any MCPServerConnection) async throws {
        if let existing = servers[server.name] {
            try? await existing.close()
        }

        _ = try await server.initialize()

        servers[server.name] = server

        invalidateToolCacheState()
        invalidateResourceCacheState()
    }

    /// Removes and closes an MCP server by name.
    ///
    /// This method gracefully closes the server connection and removes it
    /// from the client's registry. Tools from this server will no longer
    /// be available after this call.
    ///
    /// - Parameter name: The name of the server to remove.
    /// - Throws: `MCPError` if the server fails to close cleanly.
    ///
    /// ## Note
    /// If no server with the given name exists, this method completes
    /// silently without throwing an error.
    public func removeServer(named name: String) async throws {
        guard let server = servers[name] else {
            return
        }

        try await server.close()

        servers.removeValue(forKey: name)

        invalidateToolCacheState()
        invalidateResourceCacheState()
    }

    // MARK: - Tool Discovery

    /// Returns all tools from all connected servers.
    ///
    /// This method aggregates tools from all registered MCP servers. Results
    /// are cached for performance; subsequent calls return the cached tools
    /// until the cache is invalidated (by adding or removing servers).
    ///
    /// - Returns: An array of ``AnyJSONTool`` values from all connected servers.
    ///   `AnyJSONTool` is Swarm's public type-erased interoperability seam; use
    ///   ``Tool`` or `@Tool` for type-safe application-authored tools.
    /// - Throws: `MCPError` if tool discovery fails for any server.
    ///
    /// ## Names
    /// A tool keeps the name its server gave it. When two servers offer the same
    /// name, both tools get the server's name in front, such as `github_search`.
    /// Characters that model providers reject, such as `.` or `/`, become `_`.
    ///
    /// ## Caching Behavior
    /// Tools are cached after the first call. Use `refreshTools()` or
    /// `invalidateCache()` to force a refresh.
    public func getAllTools() async throws -> [any AnyJSONTool] {
        if cacheValid {
            return Array(toolCache.values)
        }

        // Dedup: if a refresh is already in progress, await its result instead of
        // launching a duplicate. Actor isolation guarantees that all callers in this
        // window see the same `refreshTask`. The `toolCacheGeneration` check guards
        // the case where `invalidateToolCacheState()` was called while we were
        // awaiting — if so, the awaited result is stale and we recurse to refresh.
        if let ongoing = refreshTask {
            let observedGeneration = toolCacheGeneration
            let result = try await ongoing.value
            if toolCacheGeneration != observedGeneration {
                return try await getAllTools()
            }
            return result
        }

        let refreshGeneration = toolCacheGeneration

        let task = Task<[any AnyJSONTool], Error> {
            // Collect tools from all servers first so we can resolve name collisions.
            var discoveredTools: [DiscoveredTool] = []
            for serverName in servers.keys.sorted() {
                guard let server = servers[serverName] else {
                    continue
                }

                let capabilities = await server.capabilities
                guard capabilities.tools else {
                    continue
                }

                let toolSchemas = try await server.listTools()
                for definition in toolSchemas.sorted(by: { $0.name < $1.name }) {
                    discoveredTools.append(
                        DiscoveredTool(
                            serverName: serverName,
                            schema: definition,
                            server: server
                        )
                    )
                }
            }

            // Detect cross-server base-name collisions.
            var baseNameCounts: [String: Int] = [:]
            for tool in discoveredTools {
                baseNameCounts[tool.schema.name, default: 0] += 1
            }

            // Build deterministic, unique client-visible names.
            var usedNames: Set<String> = []
            var discoveredCache: [String: any AnyJSONTool] = [:]
            for discovered in discoveredTools {
                let baseName = discovered.schema.name
                let hasCollision = (baseNameCounts[baseName] ?? 0) > 1
                let preferredName = hasCollision
                    ? "\(discovered.serverName)_\(baseName)"
                    : baseName
                let visibleName = reserveUniqueToolName(
                    preferred: preferredName,
                    usedNames: &usedNames
                )

                let bridgedTool = MCPBridgedTool(
                    schema: discovered.schema,
                    server: discovered.server,
                    displayName: visibleName,
                    serverToolName: baseName
                )
                discoveredCache[visibleName] = bridgedTool
            }

            // Commit only if no invalidation happened while this refresh was in flight.
            if toolCacheGeneration == refreshGeneration {
                toolCache = discoveredCache
                cacheValid = true
            }

            return Array(discoveredCache.values)
        }

        refreshTask = task

        do {
            let result = try await task.value
            refreshTask = nil
            if toolCacheGeneration != refreshGeneration {
                return try await getAllTools()
            }
            return result
        } catch {
            refreshTask = nil
            throw error
        }
    }

    /// Refreshes the tool cache and returns all available tools.
    ///
    /// This method invalidates the current cache and performs a fresh
    /// discovery of tools from all connected servers. Use this when you
    /// need to ensure the tool list is up-to-date.
    ///
    /// - Returns: An array of ``AnyJSONTool`` values from all connected servers.
    ///   `AnyJSONTool` is Swarm's public type-erased interoperability seam; use
    ///   ``Tool`` or `@Tool` for type-safe application-authored tools.
    /// - Throws: `MCPError` if tool discovery fails for any server.
    public func refreshTools() async throws -> [any AnyJSONTool] {
        invalidateToolCacheState()
        return try await getAllTools()
    }

    /// Invalidates the tool cache.
    ///
    /// After calling this method, the next call to `getAllTools()` will
    /// perform a fresh discovery of tools from all servers.
    public func invalidateCache() {
        invalidateToolCacheState()
    }

    // MARK: - Resource Access

    /// Returns all resources from all connected servers.
    ///
    /// This method aggregates resources from all registered MCP servers. Results
    /// are cached for performance based on the configured TTL; subsequent calls
    /// return cached resources until the cache expires or is invalidated.
    ///
    /// - Returns: An array of all available resources from all connected servers.
    /// - Throws: `MCPError` if resource discovery fails for any server.
    ///
    /// ## Caching Behavior
    ///
    /// Resources are cached after the first call for the duration specified by
    /// the TTL (default: 60 seconds). The cache is automatically invalidated when:
    /// - The TTL expires
    /// - A server is added or removed
    /// - `refreshResources()` or `invalidateResourceCache()` is called
    ///
    /// To disable caching entirely, set the TTL to 0 via `setResourceCacheTTL(0)`.
    /// For indefinite caching, set TTL to `.infinity`.
    ///
    /// ## Thread Safety
    /// This method is safe to call concurrently. Concurrent calls during a cache
    /// refresh will wait for the same refresh task rather than triggering
    /// duplicate server queries.
    public func getAllResources() async throws -> [MCPResource] {
        if resourceCacheTTL == 0 {
            return try await refreshResourcesInternal()
        }

        if resourceCacheValid, let timestamp = resourceCacheTimestamp {
            let elapsed = Date().timeIntervalSince(timestamp)
            if elapsed < resourceCacheTTL {
                return Array(resourceCache.values)
            }
            resourceCacheValid = false
        }

        // If a refresh is already in progress, wait for it instead of starting a new one.
        // This prevents concurrent cache rebuilds (race condition).
        if let ongoing = resourceRefreshTask {
            let observedGeneration = resourceCacheGeneration
            let result = try await ongoing.value
            if resourceCacheGeneration != observedGeneration {
                return try await getAllResources()
            }
            return result
        }

        let refreshGeneration = resourceCacheGeneration

        let task = Task<[MCPResource], Error> {
            try await refreshResourcesInternal(refreshGeneration: refreshGeneration)
        }

        resourceRefreshTask = task

        do {
            let result = try await task.value
            resourceRefreshTask = nil
            if resourceCacheGeneration != refreshGeneration {
                return try await getAllResources()
            }
            return result
        } catch {
            resourceRefreshTask = nil
            throw error
        }
    }

    /// Refreshes the resource cache and returns all available resources.
    ///
    /// This method invalidates the current cache and performs a fresh
    /// discovery of resources from all connected servers. Use this when you
    /// need to ensure the resource list is up-to-date, regardless of TTL.
    ///
    /// - Returns: An array of all available resources from all connected servers.
    /// - Throws: `MCPError` if resource discovery fails for any server.
    ///
    /// ## Note
    /// This method resets the cache timestamp, starting a new TTL period.
    public func refreshResources() async throws -> [MCPResource] {
        invalidateResourceCacheState()
        return try await getAllResources()
    }

    /// Invalidates the resource cache.
    ///
    /// After calling this method, the next call to `getAllResources()` will
    /// perform a fresh discovery of resources from all servers.
    public func invalidateResourceCache() {
        invalidateResourceCacheState()
    }

    /// Sets the time-to-live (TTL) for the resource cache.
    ///
    /// - Parameter ttl: The cache TTL in seconds. Set to 0 to disable caching,
    ///   or `.infinity` for indefinite caching.
    public func setResourceCacheTTL(_ ttl: TimeInterval) {
        resourceCacheTTL = ttl
    }

    /// Reads the content of a resource by URI.
    ///
    /// This method searches all connected servers for a resource matching
    /// the given URI and returns its content. The first server that
    /// successfully returns the resource content is used.
    ///
    /// - Parameter uri: The URI of the resource to read.
    /// - Returns: The content of the resource.
    /// - Throws: `MCPError.invalidParams` only when all attempted servers report not-found.
    ///           Preserves non-not-found server errors and aggregates multiple failures.
    public func readResource(uri: String) async throws -> MCPResourceContent {
        var notFoundServers: [String] = []
        var nonNotFoundFailures: [(serverName: String, error: Error)] = []
        var attemptedServers: [String] = []

        for serverName in servers.keys.sorted() {
            guard let server = servers[serverName] else {
                continue
            }

            let capabilities = await server.capabilities
            guard capabilities.resources else {
                continue
            }
            attemptedServers.append(serverName)

            do {
                let content = try await server.readResource(uri: uri)
                return content
            } catch {
                if isResourceNotFound(error) {
                    notFoundServers.append(serverName)
                } else {
                    nonNotFoundFailures.append((serverName: serverName, error: error))
                }
            }
        }

        if attemptedServers.isEmpty {
            throw MCPError.methodNotFound("resources/read - no connected server supports resources")
        }

        if nonNotFoundFailures.isEmpty {
            // Every attempted server reported not-found.
            throw MCPError.invalidParams("Resource not found: \(uri)")
        }

        if nonNotFoundFailures.count == 1, let singleFailure = nonNotFoundFailures.first {
            // Preserve original semantics for a single concrete failure.
            throw singleFailure.error
        }

        // Log detailed error info internally; expose only opaque message to callers
        for failure in nonNotFoundFailures {
            Log.agents.error("MCP readResource failed on server '\(failure.serverName)': \(failure.error)")
        }
        throw MCPError(
            code: MCPError.internalErrorCode,
            message: "Failed to read resource '\(uri)' from \(nonNotFoundFailures.count) server(s)",
            data: .dictionary([
                "uri": .string(uri),
                "failureCount": .int(nonNotFoundFailures.count)
            ])
        )
    }

    /// Closes all server connections and clears all state.
    ///
    /// This method gracefully closes all connected servers and clears
    /// the server registry and tool cache. After calling this method,
    /// the client is ready for new server connections.
    ///
    /// - Throws: `MCPError` if any server fails to close cleanly.
    ///           The error includes details about all servers that failed,
    ///           not just the last one. All servers are attempted to close
    ///           even if some fail.
    ///
    /// ## Error Handling
    /// If multiple servers fail to close, the thrown error contains aggregated
    /// failure information in its `data` field for debugging purposes.
    public func closeAll() async throws {
        var errors: [(serverName: String, error: Error)] = []

        try await withThrowingTaskGroup(of: (String, Error?).self) { group in
            for (name, server) in servers {
                group.addTask {
                    do {
                        try await server.close()
                        return (name, nil)
                    } catch {
                        return (name, error)
                    }
                }
            }

            for try await (name, error) in group {
                if let error {
                    errors.append((serverName: name, error: error))
                }
            }
        }

        // Always clear state regardless of errors
        servers.removeAll()
        toolCache.removeAll()
        invalidateToolCacheState()
        resourceCache.removeAll()
        resourceCacheValid = false
        resourceCacheTimestamp = nil

        if !errors.isEmpty {
            let errorDetails = errors.map { "\($0.serverName): \($0.error.localizedDescription)" }
                .joined(separator: "; ")
            let failedServers = errors.map(\.serverName)

            throw MCPError(
                code: MCPError.internalErrorCode,
                message: "Failed to close \(errors.count) server(s): \(failedServers.joined(separator: ", "))",
                data: .dictionary([
                    "failureCount": .int(errors.count),
                    "failedServers": .array(failedServers.map { .string($0) }),
                    "details": .string(errorDetails)
                ])
            )
        }
    }

    // MARK: Private

    /// Registry of connected MCP servers, keyed by server name.
    private var servers: [String: any MCPServerConnection] = [:]

    /// Cache of tools from all connected servers, keyed by client-visible tool name.
    private var toolCache: [String: any AnyJSONTool] = [:]

    /// Whether the tool cache is currently valid.
    private var cacheValid: Bool = false

    /// Monotonic version used to discard refreshes that raced with invalidation.
    private var toolCacheGeneration = 0

    /// Ongoing tool refresh task to prevent concurrent cache rebuilds.
    private var refreshTask: Task<[any AnyJSONTool], Error>?

    /// Cache of resources from all connected servers, keyed by resource URI.
    /// URIs are used as keys since they uniquely identify resources across servers.
    private var resourceCache: [String: MCPResource] = [:]

    /// Whether the resource cache is currently valid.
    private var resourceCacheValid: Bool = false

    /// Timestamp when the resource cache was last refreshed.
    private var resourceCacheTimestamp: Date?

    /// Monotonic version used to discard resource refreshes that raced with invalidation.
    private var resourceCacheGeneration = 0

    /// Time-to-live (TTL) for the resource cache in seconds.
    /// Default: 60 seconds (resources change more frequently than tools).
    private var resourceCacheTTL: TimeInterval = 60

    /// Ongoing resource refresh task to prevent concurrent cache rebuilds.
    private var resourceRefreshTask: Task<[MCPResource], Error>?

    private func invalidateToolCacheState() {
        toolCacheGeneration += 1
        cacheValid = false
        refreshTask = nil
    }

    private func invalidateResourceCacheState() {
        resourceCacheGeneration += 1
        resourceCacheValid = false
        resourceCacheTimestamp = nil
        resourceRefreshTask = nil
    }

    /// Internal method that performs the actual resource discovery and cache update.
    /// This is called by both `getAllResources()` and `refreshResources()`.
    private func refreshResourcesInternal(refreshGeneration: Int? = nil) async throws -> [MCPResource] {
        var discoveredResources: [String: MCPResource] = [:]
        for (_, server) in servers {
            let capabilities = await server.capabilities
            guard capabilities.resources else {
                continue
            }

            let resources = try await server.listResources()
            for resource in resources {
                discoveredResources[resource.uri] = resource
            }
        }

        if refreshGeneration == nil || resourceCacheGeneration == refreshGeneration {
            resourceCache = discoveredResources
            resourceCacheValid = true
            resourceCacheTimestamp = Date()
        }

        return Array(discoveredResources.values)
    }

    private struct DiscoveredTool {
        let serverName: String
        let schema: ToolSchema
        let server: any MCPServerConnection
    }

    /// Reserves a tool name that model providers accept: ASCII letters, digits,
    /// `_` and `-`, at most 64 characters.
    private func reserveUniqueToolName(
        preferred: String,
        usedNames: inout Set<String>
    ) -> String {
        let allowed = String(preferred.map { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "-") ? character : "_"
        })
        var candidate = String(allowed.prefix(64))
        var suffix = 2
        while !usedNames.insert(candidate).inserted {
            let ending = "_\(suffix)"
            candidate = allowed.prefix(64 - ending.count) + ending
            suffix += 1
        }
        return candidate
    }

    private func isResourceNotFound(_ error: Error) -> Bool {
        guard let mcpError = error as? MCPError else {
            return false
        }

        if mcpError.code == MCPError.methodNotFoundCode {
            return true
        }

        if mcpError.code == MCPError.invalidParamsCode {
            let message = mcpError.message.lowercased()
            return message.contains("not found") || message.contains("does not exist")
        }

        return false
    }
}
