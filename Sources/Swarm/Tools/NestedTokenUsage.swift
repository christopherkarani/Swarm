// NestedTokenUsage.swift
// Swarm Framework
//
// Carries the tokens of an agent used as a tool to the run that called it.

/// Lets a tool that runs an agent add that agent's tokens to the calling run.
enum NestedTokenUsage {
    /// Adds usage to the result of the innermost run that is executing a tool.
    /// `nil` outside a tool call.
    @TaskLocal static var record: (@Sendable (TokenUsage) -> Void)?
}
