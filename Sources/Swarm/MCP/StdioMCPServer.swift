// StdioMCPServer.swift
// Swarm Framework
//
// Stdio client transport: launch a child MCP server and speak newline-delimited JSON-RPC.

import Foundation
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

// MARK: - StdioMCPServer

/// A stdio client for Model Context Protocol (MCP) servers.
///
/// `StdioMCPServer` launches a child process and speaks newline-delimited
/// JSON-RPC over the child's stdin/stdout — the deployment used by most
/// filesystem, git, and local MCP servers. Stderr is captured for
/// diagnostics. The process is terminated on ``close()`` and unexpected
/// exits fail in-flight requests.
///
/// ## Example
///
/// ```swift
/// let server = try StdioMCPServer(
///     command: "/opt/homebrew/bin/npx",
///     arguments: ["-y", "@modelcontextprotocol/server-filesystem", "/tmp"],
///     name: "filesystem"
/// )
/// let capabilities = try await server.initialize()
/// let tools = try await server.listTools()
/// try await server.close()
/// ```
///
/// ## Security
///
/// Spawning a child process is privileged. `StdioMCPServer` hardens the
/// launch in three ways:
///
/// - **Absolute binary path required.** `command` must start with `/`.
///   `PATH` lookup (including the old `/usr/bin/env` fallback) is disabled,
///   so a poisoned `PATH` cannot redirect the launch. The path must also
///   exist and be executable when ``initialize()`` runs.
/// - **Minimal environment.** The child never inherits the full parent
///   environment. It receives only ``defaultEnvironmentAllowlist`` keys
///   present in the parent, a restricted `PATH` fallback
///   (``defaultSandboxPATH``), explicitly inherited keys, and the
///   `environment` overlay (which wins). Pass secrets only via `environment`.
/// - **Working-directory limits.** `workingDirectory` must be an absolute
///   file URL; ``initialize()`` verifies it is an existing directory. When
///   `allowedWorkingDirectoryRoot` is set, the working directory must stay
///   inside it (checked lexically at `init`, re-checked with symlinks
///   resolved at launch) and defaults to it when omitted.
///
/// ## Thread Safety
///
/// `StdioMCPServer` is an actor. All process and pipe state is isolated.
///
/// Stdio transport needs `Foundation.Process`, which exists on macOS and Linux
/// only. On iOS, tvOS, watchOS, and visionOS, ``initialize()`` throws
/// ``MCPError/internalError(_:)`` and tells the caller to use an HTTP MCP
/// server instead.
public actor StdioMCPServer: MCPServerConnection {
    // MARK: Public

    /// The name of this MCP server connection.
    public let name: String

    /// Capabilities cached after a successful ``initialize()``.
    public var capabilities: MCPCapabilities {
        cachedCapabilities ?? MCPCapabilities()
    }

    /// The protocol version negotiated during ``initialize()``.
    public var negotiatedProtocolVersion: String? {
        cachedProtocolVersion
    }

    /// Captured stderr from the child process, newest content last.
    ///
    /// Useful when initialize or a request fails and the server logged
    /// a diagnostic to stderr.
    public var stderrLog: String {
        String(data: stderrBuffer, encoding: .utf8) ?? ""
    }

    /// Parent environment keys passed through to the child by default.
    ///
    /// Everything else from the parent environment is dropped. Notably `PATH`
    /// is not inherited: the child gets ``defaultSandboxPATH`` unless the
    /// caller overrides it via `environment` or opts the host value back in
    /// with `inheritedEnvironmentKeys`.
    public static let defaultEnvironmentAllowlist: Set<String> = [
        "HOME", "LANG", "LC_ALL", "LC_CTYPE", "LOGNAME",
        "USER", "SHELL", "TMPDIR", "TZ", "TERM",
    ]

    /// Restricted `PATH` given to the child when neither the parent
    /// allowlist selection nor the `environment` overlay provides one.
    public static let defaultSandboxPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// Default cap, in bytes, on a single newline-delimited message read from
    /// the child's stdout (16 MB).
    public static let defaultMaxMessageSize = 16 * 1024 * 1024

    /// Creates a stdio MCP client that will launch `command` on initialize.
    ///
    /// - Parameters:
    ///   - command: Absolute path of the executable to launch. Bare names
    ///     and relative paths are rejected (`PATH` lookup is disabled).
    ///   - arguments: Arguments passed to the executable.
    ///   - environment: Optional environment overlay applied on top of the
    ///     minimal inherited environment. Values here always win, including
    ///     for `PATH`. This is the only way to give the child secrets —
    ///     they are never inherited implicitly.
    ///   - inheritedEnvironmentKeys: Additional parent environment keys to
    ///     pass through beyond ``defaultEnvironmentAllowlist``.
    ///   - workingDirectory: Optional working directory for the child. Must
    ///     be an absolute file URL (existence as a directory is verified when
    ///     `initialize()` launches the child), and must stay inside
    ///     `allowedWorkingDirectoryRoot` when one is set.
    ///   - allowedWorkingDirectoryRoot: Optional sandbox root for the
    ///     working directory. When set and `workingDirectory` is `nil`, the
    ///     child runs with this root as its working directory.
    ///   - name: A name for this connection (used for identification).
    ///   - timeout: Per-request timeout in seconds. Default: 30.0
    ///   - maxMessageSize: Largest single stdout message, in bytes, the client
    ///     buffers while waiting for its terminating newline. When the child
    ///     exceeds it, in-flight requests fail, the child is terminated, and
    ///     later requests fail until ``close()``. Default:
    ///     ``defaultMaxMessageSize``.
    /// - Throws: `MCPError.invalidParams` when `command` is not absolute, the
    ///   working-directory URLs are not absolute file URLs inside the sandbox
    ///   root, or `maxMessageSize` is not positive.
    public init(
        command: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        inheritedEnvironmentKeys: Set<String> = [],
        workingDirectory: URL? = nil,
        allowedWorkingDirectoryRoot: URL? = nil,
        name: String,
        timeout: TimeInterval = 30.0,
        maxMessageSize: Int = StdioMCPServer.defaultMaxMessageSize
    ) throws {
        guard maxMessageSize > 0 else {
            throw MCPError.invalidParams("StdioMCPServer maxMessageSize must be positive (got \(maxMessageSize)).")
        }
        try Self.validateCommand(command)
        try Self.validateDirectoryURL(workingDirectory, label: "workingDirectory")
        try Self.validateDirectoryURL(allowedWorkingDirectoryRoot, label: "allowedWorkingDirectoryRoot")
        try Self.validateWorkdirContainment(
            workingDirectory: workingDirectory,
            sandboxRoot: allowedWorkingDirectoryRoot
        )
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.inheritedEnvironmentKeys = inheritedEnvironmentKeys
        self.workingDirectory = workingDirectory
        self.allowedWorkingDirectoryRoot = allowedWorkingDirectoryRoot
        self.name = name
        self.timeout = timeout
        self.maxMessageSize = maxMessageSize
        encoder = JSONEncoder()
        decoder = JSONDecoder()
    }

    // MARK: - MCPServerConnection

    /// Launches the child process (if needed), sends `initialize`, and
    /// negotiates the protocol version.
    ///
    /// - Returns: The capabilities advertised by the server.
    /// - Throws: `MCPError` if the process cannot be started, the handshake
    ///   fails, or the server speaks an unsupported protocol version.
    public func initialize() async throws -> MCPCapabilities {
        try startProcessIfNeeded()

        let request = try MCPRequest(method: "initialize", params: MCPWireCodec.initializeParameters())
        let response = try await sendRequest(request)
        let result = try requireResult(response, context: "initialize")
        let version = try MCPWireCodec.negotiatedVersion(from: result)
        let capabilities = try MCPWireCodec.parseCapabilities(from: result)

        cachedProtocolVersion = version
        try await sendNotification(try MCPNotification(method: "notifications/initialized"))
        cachedCapabilities = capabilities
        return capabilities
    }

    public func listTools() async throws -> [ToolSchema] {
        try await MCPWireCodec.listAll(
            method: "tools/list",
            send: { try await requireResult(sendRequest($0), context: "tools/list") },
            parse: MCPWireCodec.parseTools
        )
    }

    /// Calls a tool and returns unwrapped content blocks.
    public func callTool(name: String, arguments: [String: SendableValue]) async throws -> SendableValue {
        try await invokeTool(name: name, arguments: arguments, style: .unwrappedContent)
    }

    /// Calls a tool and returns the raw `tools/call` envelope.
    public func callToolRaw(name: String, arguments: [String: SendableValue]) async throws -> SendableValue {
        try await invokeTool(name: name, arguments: arguments, style: .rawEnvelope)
    }

    public func listResources() async throws -> [MCPResource] {
        try await MCPWireCodec.listAll(
            method: "resources/list",
            send: { try await requireResult(sendRequest($0), context: "resources/list") },
            parse: MCPWireCodec.parseResources
        )
    }

    public func readResource(uri: String) async throws -> MCPResourceContent {
        let response = try await sendRequest(
            try MCPRequest(method: "resources/read", params: ["uri": .string(uri)])
        )
        return try MCPWireCodec.parseResourceContent(from: requireResult(response, context: "resources/read"))
    }

    /// Terminates the child process and fails any in-flight requests.
    ///
    /// Sends SIGTERM, waits briefly, then SIGKILL if the process is still
    /// alive. Safe to call multiple times.
    public func close() async throws {
        failPending(MCPError.internalError("Stdio MCP connection closed"))
        readerTask?.cancel()
        readerTask = nil
        stderrTask?.cancel()
        stderrTask = nil

        stdinHandle?.closeFile()
        stdinHandle = nil
        stdoutHandle?.readabilityHandler = nil
        stdoutHandle?.closeFile()
        stdoutHandle = nil
        stderrHandle?.readabilityHandler = nil
        stderrHandle?.closeFile()
        stderrHandle = nil

        if let process, process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
            }
            if process.isRunning {
                killProcess(process)
            }
        }

        process = nil
        cachedCapabilities = nil
        cachedProtocolVersion = nil
        stdoutBuffer.removeAll()
        connectionFailure = nil
    }

    // MARK: Private

    private let command: String
    private let arguments: [String]
    private let environment: [String: String]?
    private let inheritedEnvironmentKeys: Set<String>
    private let workingDirectory: URL?
    private let allowedWorkingDirectoryRoot: URL?
    private let timeout: TimeInterval
    private let maxMessageSize: Int
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    #if os(macOS) || os(Linux)
        private var process: Process?
    #else
        private var process: StdioUnavailableProcess?
    #endif
    private var stdinHandle: FileHandle?
    private var stdoutHandle: FileHandle?
    private var stderrHandle: FileHandle?
    private var readerTask: Task<Void, Never>?
    private var stderrTask: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<MCPResponse, Error>] = [:]
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    /// Set when the connection failed in a way that must not be retried on
    /// the same child (an oversized stdout message). Cleared by ``close()``.
    private var connectionFailure: MCPError?
    private var cachedCapabilities: MCPCapabilities?
    private var cachedProtocolVersion: String?

    /// The working directory the child will run with: the explicit
    /// `workingDirectory`, or the sandbox root when no explicit directory
    /// was pinned. Exposed internally so tests can verify sandbox defaulting.
    var resolvedWorkingDirectoryURL: URL? {
        workingDirectory ?? allowedWorkingDirectoryRoot
    }

    /// Builds the child's environment from an explicit host snapshot.
    ///
    /// Keeps only ``defaultEnvironmentAllowlist`` plus
    /// `additionalInheritedKeys`, fills a restricted `PATH` fallback, then
    /// applies `overlay` last so caller-provided values always win.
    static func resolvedChildEnvironment(
        host: [String: String],
        overlay: [String: String]?,
        additionalInheritedKeys: Set<String>
    ) -> [String: String] {
        var child: [String: String] = [:]
        for key in defaultEnvironmentAllowlist.union(additionalInheritedKeys) {
            if let value = host[key] {
                child[key] = value
            }
        }
        if child["PATH"] == nil {
            child["PATH"] = defaultSandboxPATH
        }
        if let overlay {
            for (key, value) in overlay {
                child[key] = value
            }
        }
        return child
    }

    private static func validateCommand(_ command: String) throws {
        guard command.hasPrefix("/") else {
            throw MCPError.invalidParams(
                "StdioMCPServer command must be an absolute path (got '\(command)'). PATH lookup is disabled; resolve the executable to an absolute path first."
            )
        }
    }

    private static func validateDirectoryURL(_ url: URL?, label: String) throws {
        guard let url else { return }
        guard url.isFileURL, url.path.hasPrefix("/") else {
            throw MCPError.invalidParams(
                "StdioMCPServer \(label) must be an absolute file URL (got '\(url.absoluteString)')."
            )
        }
    }

    private static func validateWorkdirContainment(
        workingDirectory: URL?,
        sandboxRoot: URL?,
        resolveSymlinks: Bool = false
    ) throws {
        guard let workingDirectory, let sandboxRoot else { return }
        let workdir: String
        let root: String
        if resolveSymlinks {
            // Launch-time check: resolve symlinks so a workdir that lexically
            // sits under the root cannot escape through a link (or a symlinked
            // ancestor such as /tmp on macOS).
            workdir = workingDirectory.resolvingSymlinksInPath().standardizedFileURL.path
            root = sandboxRoot.resolvingSymlinksInPath().standardizedFileURL.path
        } else {
            // Init-time fast fail: lexical check only, since the paths may
            // not exist yet and have nothing to resolve against.
            workdir = workingDirectory.standardizedFileURL.path
            root = sandboxRoot.standardizedFileURL.path
        }
        guard workdir == root || workdir.hasPrefix(root.hasSuffix("/") ? root : root + "/") else {
            throw MCPError.invalidParams(
                "StdioMCPServer workingDirectory '\(workdir)' escapes allowedWorkingDirectoryRoot '\(root)'."
            )
        }
    }

    private func startProcessIfNeeded() throws {
        #if os(macOS) || os(Linux)
        if let connectionFailure {
            throw connectionFailure
        }
        if let process, process.isRunning {
            return
        }

        try Self.validateCommand(command)
        guard FileManager.default.isExecutableFile(atPath: command) else {
            throw MCPError.invalidParams(
                "StdioMCPServer command '\(command)' does not exist or is not executable."
            )
        }
        let resolvedWorkdir = resolvedWorkingDirectoryURL
        if let resolvedWorkdir {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolvedWorkdir.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else {
                throw MCPError.invalidParams(
                    "StdioMCPServer workingDirectory '\(resolvedWorkdir.path)' does not exist or is not a directory."
                )
            }
            try Self.validateWorkdirContainment(
                workingDirectory: resolvedWorkdir,
                sandboxRoot: allowedWorkingDirectoryRoot,
                resolveSymlinks: true
            )
        }

        let child = Process()
        child.executableURL = URL(fileURLWithPath: command)
        child.arguments = arguments
        // Never leave `environment` nil: a nil environment inherits the
        // entire parent process environment. Always install the minimal set.
        child.environment = Self.resolvedChildEnvironment(
            host: ProcessInfo.processInfo.environment,
            overlay: environment,
            additionalInheritedKeys: inheritedEnvironmentKeys
        )
        if let resolvedWorkdir {
            child.currentDirectoryURL = resolvedWorkdir
        }

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = stderr

        child.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { [weak self] in
                await self?.handleProcessExit(status: status)
            }
        }

        do {
            try child.run()
        } catch {
            throw MCPError.internalError("Failed to launch MCP stdio server '\(command)': \(error.localizedDescription)")
        }

        #if canImport(Darwin)
            // A write after the child closed its stdin then fails with EPIPE
            // instead of raising SIGPIPE, which would end the host process.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif

        process = child
        stdinHandle = stdin.fileHandleForWriting
        stdoutHandle = stdout.fileHandleForReading
        stderrHandle = stderr.fileHandleForReading

        let stdoutStream = makeDataStream(from: stdout.fileHandleForReading)
        readerTask = Task { [weak self] in
            for await chunk in stdoutStream {
                await self?.consumeStdout(chunk)
            }
        }

        let stderrStream = makeDataStream(from: stderr.fileHandleForReading)
        stderrTask = Task { [weak self] in
            for await chunk in stderrStream {
                await self?.consumeStderr(chunk)
            }
        }
        #else
        throw MCPError.internalError(
            "Stdio MCP servers are unavailable on this platform. Use an HTTP MCP server instead."
        )
        #endif
    }

    /// Streams the bytes of `handle` as they arrive, until end of file or until
    /// the consumer stops.
    func makeDataStream(from handle: FileHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            #if os(Linux)
            // FileHandle.readabilityHandler does not reliably deliver pipe
            // bytes on Linux. A blocking read on a detached thread is the
            // portable path; without it initialize() waits forever and the
            // actor-isolated write/timeout cannot make progress.
            //
            // The thread reads its own descriptor, because close() may close
            // the handle's while the thread still waits on it.
            let descriptor = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
            guard descriptor >= 0 else {
                continuation.finish()
                return
            }
            let stop = Pipe()
            continuation.onTermination = { _ in
                try? stop.fileHandleForWriting.write(contentsOf: Data([0]))
            }
            Thread.detachNewThread {
                while let data = Self.readAvailable(
                    from: descriptor,
                    stop: stop.fileHandleForReading.fileDescriptor
                ) {
                    continuation.yield(data)
                }
                _ = Glibc.close(descriptor)
                continuation.finish()
                // Both ends of `stop` stay open while the stream can write to it.
                withExtendedLifetime(stop) {}
            }
            #else
            handle.readabilityHandler = { fileHandle in
                let data = fileHandle.availableData
                if data.isEmpty {
                    continuation.finish()
                    fileHandle.readabilityHandler = nil
                } else {
                    continuation.yield(data)
                }
            }
            continuation.onTermination = { _ in
                handle.readabilityHandler = nil
            }
            #endif
        }
    }

    #if os(Linux)
        /// Waits for bytes and returns the ones that are there, however few.
        ///
        /// `FileHandle.read(upToCount:)` waits for the full count or end of
        /// file instead, so a short reply would never arrive.
        ///
        /// - Returns: The bytes, or `nil` at end of file, on a read error, or
        ///   once `stop` is readable.
        private static func readAvailable(from descriptor: Int32, stop: Int32) -> Data? {
            var descriptors = [
                pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0),
                pollfd(fd: stop, events: Int16(POLLIN), revents: 0),
            ]
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                if poll(&descriptors, nfds_t(descriptors.count), -1) < 0 {
                    guard errno == EINTR else { return nil }
                    continue
                }
                guard descriptors[1].revents == 0 else { return nil }
                let count = read(descriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR || errno == EAGAIN {
                    continue
                }
                return count > 0 ? Data(buffer[..<count]) : nil
            }
        }
    #endif

    private func consumeStdout(_ chunk: Data) {
        guard connectionFailure == nil else { return }
        stdoutBuffer.append(chunk)
        while let newline = stdoutBuffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = stdoutBuffer[..<newline]
            guard line.count <= maxMessageSize else {
                failOversizedMessage()
                return
            }
            stdoutBuffer.removeSubrange(...newline)
            guard !line.isEmpty else { continue }
            handleMessage(Data(line))
        }
        if stdoutBuffer.count > maxMessageSize {
            failOversizedMessage()
        }
    }

    /// Fails the connection when the child sends more than `maxMessageSize`
    /// bytes without a newline, so a misbehaving server cannot grow the
    /// buffer without bound.
    private func failOversizedMessage() {
        let error = MCPError.internalError(
            "MCP stdio server '\(name)' sent a message larger than the \(maxMessageSize)-byte limit; connection closed"
        )
        connectionFailure = error
        stdoutBuffer = Data()
        failPending(error)
        readerTask?.cancel()
        readerTask = nil
        if let process, process.isRunning {
            process.terminate()
        }
    }

    private func consumeStderr(_ chunk: Data) {
        stderrBuffer.append(chunk)
        if stderrBuffer.count > 16_384 {
            stderrBuffer = stderrBuffer.suffix(16_384)
        }
    }

    private func handleMessage(_ data: Data) {
        do {
            let response = try decoder.decode(MCPResponse.self, from: data)
            if let continuation = pending.removeValue(forKey: response.id) {
                continuation.resume(returning: response)
            }
        } catch {
            // Notifications or malformed lines are ignored at the session layer.
        }
    }

    private func handleProcessExit(status: Int32) {
        let detail = stderrLog.isEmpty
            ? "exit status \(status)"
            : "exit status \(status); stderr: \(stderrLog)"
        failPending(MCPError.internalError("MCP stdio server '\(name)' exited unexpectedly (\(detail))"))
        process = nil
    }

    private func failPending(_ error: MCPError) {
        let waiting = pending
        pending.removeAll()
        for (_, continuation) in waiting {
            continuation.resume(throwing: error)
        }
    }

    private func sendRequest(_ request: MCPRequest) async throws -> MCPResponse {
        try await withThrowingTaskGroup(of: MCPResponse.self) { group in
            group.addTask {
                try await self.performSend(request)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(self.timeout))
                await self.cancelPending(
                    id: request.id,
                    error: MCPError.internalError(
                        "Timed out waiting for MCP stdio response to '\(request.method)'"
                    )
                )
                throw MCPError.internalError("Timed out waiting for MCP stdio response to '\(request.method)'")
            }
            guard let result = try await group.next() else {
                throw MCPError.internalError("MCP stdio request produced no response")
            }
            group.cancelAll()
            return result
        }
    }

    private func performSend(_ request: MCPRequest) async throws -> MCPResponse {
        try await withTaskCancellationHandler {
            try await awaitResponse(to: request)
        } onCancel: {
            // Runs on the actor after `awaitResponse` registered the
            // continuation, or finds nothing and `awaitResponse` sees the
            // cancellation itself.
            Task { await self.cancelPending(id: request.id, error: CancellationError()) }
        }
    }

    private func awaitResponse(to request: MCPRequest) async throws -> MCPResponse {
        try await withCheckedThrowingContinuation { continuation in
            if Task.isCancelled {
                continuation.resume(throwing: CancellationError())
                return
            }
            if let connectionFailure {
                continuation.resume(throwing: connectionFailure)
                return
            }
            if process?.isRunning != true {
                continuation.resume(
                    throwing: MCPError.internalError("MCP stdio server '\(name)' is not running")
                )
                return
            }
            pending[request.id] = continuation
            do {
                try writeLine(encoder.encode(request))
            } catch {
                pending.removeValue(forKey: request.id)
                continuation.resume(throwing: error)
            }
        }
    }

    private func cancelPending(id: String, error: any Error) {
        if let continuation = pending.removeValue(forKey: id) {
            continuation.resume(throwing: error)
        }
    }

    private func sendNotification(_ notification: MCPNotification) async throws {
        try writeLine(encoder.encode(notification))
    }

    private func writeLine(_ data: Data) throws {
        guard let stdinHandle, process?.isRunning == true else {
            throw MCPError.internalError("MCP stdio server '\(name)' is not running")
        }
        var payload = data
        payload.append(UInt8(ascii: "\n"))
        do {
            try Self.withoutBrokenPipeSignal {
                try stdinHandle.write(contentsOf: payload)
            }
        } catch {
            throw MCPError.internalError("Failed to write to MCP stdio server '\(name)': \(error.localizedDescription)")
        }
    }

    /// Runs `write` so that a closed pipe fails with an error instead of
    /// ending the process with SIGPIPE.
    ///
    /// Linux has no per-pipe switch like Darwin's `F_SETNOSIGPIPE`. The write
    /// raises the signal on the calling thread, so it is blocked there and the
    /// one the write raised is taken back. Other threads and the process-wide
    /// signal handler stay as the host app set them.
    private static func withoutBrokenPipeSignal(_ write: () throws -> Void) rethrows {
        #if os(Linux)
            var brokenPipe = sigset_t()
            sigemptyset(&brokenPipe)
            sigaddset(&brokenPipe, SIGPIPE)

            var pendingBefore = sigset_t()
            sigpending(&pendingBefore)
            // A signal that already waits belongs to the host app.
            guard sigismember(&pendingBefore, SIGPIPE) == 0 else {
                try write()
                return
            }

            var previousMask = sigset_t()
            pthread_sigmask(SIG_BLOCK, &brokenPipe, &previousMask)
            defer {
                var immediately = timespec()
                while sigtimedwait(&brokenPipe, nil, &immediately) == -1, errno == EINTR {}
                pthread_sigmask(SIG_SETMASK, &previousMask, nil)
            }
            try write()
        #else
            try write()
        #endif
    }

    private func invokeTool(
        name: String,
        arguments: [String: SendableValue],
        style: MCPToolResultStyle
    ) async throws -> SendableValue {
        try MCPWireCodec.requireToolName(name)
        let response = try await sendRequest(
            try MCPRequest(
                method: "tools/call",
                params: [
                    "name": .string(name),
                    "arguments": .dictionary(arguments)
                ]
            )
        )
        let result = try requireResult(response, context: "tools/call")
        return try MCPWireCodec.toolCallResult(result, toolName: name, style: style)
    }

    private func requireResult(_ response: MCPResponse, context: String) throws -> SendableValue {
        if let error = response.error {
            throw MCPError(code: error.code, message: error.message, data: error.data)
        }
        guard let result = response.result else {
            throw MCPError.internalError("No result in \(context) response")
        }
        return result
    }

    #if os(macOS) || os(Linux)
        private func killProcess(_ process: Process) {
            let pid = process.processIdentifier
            guard pid > 0 else { return }
            _ = kill(pid, SIGKILL)
        }
    #else
        private func killProcess(_ process: StdioUnavailableProcess) {
            _ = process
        }
    #endif
}

#if !os(macOS) && !os(Linux)
    /// `Foundation.Process` is unavailable on iOS, tvOS, watchOS, and visionOS.
    private struct StdioUnavailableProcess: Sendable {
        var isRunning: Bool { false }
        var processIdentifier: Int32 { 0 }
        func terminate() {}
    }
#endif
