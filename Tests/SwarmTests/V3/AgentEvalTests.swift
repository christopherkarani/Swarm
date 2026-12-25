// AgentEvalTests.swift
// SwarmTests
//
// V3 AI Agent Eval — validates the API from an AI coding agent's perspective.
// These tests simulate what an AI agent would generate when asked to "create an agent".

import Testing
@testable import Swarm

// MARK: - Minimal Tool conformer for eval tests

/// Lightweight Tool conformer used by eval tests.
private struct EvalTool: Tool {
    struct Input: Codable, Sendable { let query: String }
    typealias Output = String

    let name = "eval_tool"
    let description = "Eval helper tool"
    let parameters: [ToolParameter] = [
        ToolParameter(name: "query", description: "Query string", type: .string)
    ]

    func execute(_ input: Input) async throws -> String { input.query }
}

// MARK: - V3 AI Agent Eval Tests

@Suite("V3 Agent Eval — AI Agent Perspective")
struct AgentEvalTests {

    // MARK: - Eval 8: Modifier chaining preserves all state
    // Prompt: "Create a fully configured agent"

    @Test("Chaining modifiers preserves all configuration")
    func eval08_chainingPreservesState() throws {
        let provider = MockInferenceProvider()
        let agent = try Agent("test", inferenceProvider: provider) {
            EvalTool()
        }
        .withMemory(.conversation())
        .withGuardrails(input: [InputGuard.notEmpty()], output: [OutputGuard.maxLength(2000)])

        #expect(agent.instructions == "test")
        #expect(agent.tools.count >= 1)
        #expect(agent.memory != nil)
        #expect(agent.inputGuardrails.count == 1)
        #expect(agent.outputGuardrails.count == 1)
    }
}
