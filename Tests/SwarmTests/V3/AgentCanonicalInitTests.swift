// AgentCanonicalInitTests.swift
// SwarmTests
//
// TDD tests for canonical Agent init with @ToolBuilder trailing closure.

import Testing
@testable import Swarm

@Suite("Agent Canonical Init")
struct AgentCanonicalInitTests {
    @Test("minimal init - instructions only")
    func minimalInit() throws {
        let agent = try Agent("Be helpful.")
        #expect(agent.instructions == "Be helpful.")
        #expect(agent.name == "Agent")
    }

    @Test("init with custom name via configuration")
    func initWithName() throws {
        let agent = try Agent("Be helpful.", configuration: .default.name("Helper"))
        #expect(agent.instructions == "Be helpful.")
        #expect(agent.name == "Helper")
    }

    @Test("existing labeled init still works")
    func existingInitStillWorks() throws {
        let agent = try Agent(tools: [], instructions: "Old style.")
        #expect(agent.instructions == "Old style.")
    }

    @Test("V3 init with all parameters")
    func initWithAllParameters() throws {
        let agent = try Agent(
            "Full config.",
            configuration: .default.name("Full").maxIterations(5),
            inputGuardrails: [],
            outputGuardrails: [],
            handoffs: []
        ) {
            MockTool(name: "tool_c")
        }
        #expect(agent.instructions == "Full config.")
        #expect(agent.name == "Full")
        #expect(agent.tools.count == 1)
    }
}
