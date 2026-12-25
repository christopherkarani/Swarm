// Logger+Swarm.swift
// Swarm Framework
//
// Cross-platform structured logging using swift-log.

import Foundation
import Logging

/// Structured logging for Swarm framework components.
///
/// Provides category-specific loggers for different framework subsystems.
/// Uses swift-log for cross-platform compatibility (Apple + Linux).
///
/// ## Usage
///
/// ```swift
/// Log.agents.info("Starting agent execution")
/// Log.memory.debug("Retrieved \(count) messages from memory")
/// Log.tracing.trace("Span started: \(spanName)")
/// ```
///
/// ## Bootstrap
///
/// Call `Log.bootstrap()` once at application startup to configure logging:
///
/// ```swift
/// // Default console logging
/// Log.bootstrap()
///
/// // Or with custom handler
/// Log.bootstrap { label in
///     MyCustomLogHandler(label: label)
/// }
/// ```
public enum Log {
    /// Logger for agent-related operations.
    public static let agents = Logger(label: "com.swarm.agents")

    /// Logger for memory system operations.
    public static let memory = Logger(label: "com.swarm.memory")

    /// Logger for observability and tracing events.
    public static let tracing = Logger(label: "com.swarm.tracing")

    /// Logger for metrics and performance data.
    public static let metrics = Logger(label: "com.swarm.metrics")

    /// Logger for multi-agent orchestration.
    public static let orchestration = Logger(label: "com.swarm.orchestration")

    /// Bootstrap the logging system with default console output.
    ///
    /// **Important**: This method must be called **exactly once** at application startup,
    /// before using any loggers. Calling it multiple times will trigger a fatal error.
    public static func bootstrap() {
        LoggingSystem.bootstrap(StreamLogHandler.standardOutput)
    }

    /// Bootstrap the logging system with a custom log handler factory.
    ///
    /// **Important**: This method must be called **exactly once** at application startup,
    /// before using any loggers. Calling it multiple times will trigger a fatal error.
    ///
    /// ```swift
    /// // In your app's main entry point
    /// Log.bootstrap { label in
    ///     var handler = StreamLogHandler.standardError(label: label)
    ///     handler.logLevel = .debug
    ///     return handler
    /// }
    /// ```
    ///
    /// - Parameter factory: A closure that creates a LogHandler for the given label.
    public static func bootstrap(_ factory: @escaping @Sendable (String) -> LogHandler) {
        LoggingSystem.bootstrap(factory)
    }
}
