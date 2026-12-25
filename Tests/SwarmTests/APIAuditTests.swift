// APIAuditTests.swift
// SwarmTests
//
// Tests for API improvements: FunctionTool, AgentTool, isEnabled, handoffs.

import Foundation
@testable import Swarm
import XCTest

// MARK: - DisabledTool

/// A disabled tool for testing `isEnabled` filtering.
private struct DisabledTool: AnyJSONTool {
    let name = "disabled"
    let description = "A disabled tool"
    let parameters: [ToolParameter] = []

    var isEnabled: Bool { false }

    func execute(arguments _: [String: SendableValue]) async throws -> SendableValue {
        .null
    }
}

// MARK: - APIAuditTests

final class APIAuditTests: XCTestCase {
    // MARK: - Tool isEnabled Tests

    func testToolIsEnabledDefaultsToTrue() {
        let tool = MockTool(name: "enabled_tool", result: .string("ok"))
        XCTAssertTrue(tool.isEnabled)
    }

    func testToolRegistryRejectsDisabledToolExecution() async throws {
        let disabledTool = DisabledTool()
        let registry = try ToolRegistry(tools: [disabledTool])

        do {
            _ = try await registry.execute(toolNamed: "disabled", arguments: [:])
            XCTFail("Expected toolNotFound error for disabled tool")
        } catch {
            XCTAssertEqual(error as? AgentError, .toolNotFound(name: "disabled"))
        }
    }

    func testAgentNameAccessedViaRuntimeProperty() async throws {
        let agent = try Agent("test", configuration: .default.name("RuntimeName"))
        let name = agent.name
        XCTAssertEqual(name, "RuntimeName")
    }

    // MARK: - Agent asHandoff() Tests

    func testAgentDefaultHandoffsUseConfiguredNames() async throws {
        let billing = try Agent("Handle billing", configuration: .default.name("Billing"))
        let support = try Agent("Handle support", configuration: .default.name("Support"))

        let triage = try Agent(
            "Route requests",
            configuration: .default.name("Triage"),
            handoffs: [billing.asHandoff(), support.asHandoff()]
        )

        XCTAssertEqual(triage.handoffs.map(\.effectiveToolName), ["handoff_to_billing", "handoff_to_support"])
    }

    // MARK: - AgentRuntime.asHandoff() Tests

    func testAgentAsHandoffReturnsCorrectTarget() async throws {
        let agent = try Agent(
            "Handle billing",
            configuration: .default.name("Billing"),
            inferenceProvider: MockInferenceProvider()
        )

        let handoff = agent.asHandoff()
        XCTAssertEqual(handoff.targetAgent.name, "Billing")
    }

    func testAgentAsHandoffWithCustomConfiguration() async throws {
        let agent = try Agent(
            "Handle support",
            configuration: .default.name("Support"),
            inferenceProvider: MockInferenceProvider()
        )

        let handoff = agent.asHandoff {
            $0.name("transfer_to_support")
                .description("Transfer to support team")
        }

        XCTAssertEqual(handoff.toolNameOverride, "transfer_to_support")
        XCTAssertEqual(handoff.toolDescription, "Transfer to support team")
    }

    func testAgentAsHandoffDefaultsNilOverrides() async throws {
        let agent = try Agent(
            "Work",
            configuration: .default.name("Worker"),
            inferenceProvider: MockInferenceProvider()
        )

        let handoff = agent.asHandoff()
        XCTAssertNil(handoff.toolNameOverride)
        XCTAssertNil(handoff.toolDescription)
        XCTAssertNil(handoff.onTransfer)
        XCTAssertNil(handoff.transform)
        XCTAssertNil(handoff.when)
        XCTAssertFalse(handoff.nestHandoffHistory)
        XCTAssertEqual(handoff.history, .none)
    }

    // MARK: - AgentContext Basic Tests

    func testAgentContextInitialValues() async {
        let context = AgentContext(
            input: "test",
            initialValues: ["key": .string("value")]
        )
        let value = await context.get("key")
        XCTAssertEqual(value, .string("value"))
    }

    // MARK: - AgentConfiguration.defaultTracingEnabled Tests

    func testDefaultTracingEnabledDefaultsToTrue() {
        let config = AgentConfiguration()
        XCTAssertTrue(config.defaultTracingEnabled)
    }

    // MARK: - ToolRegistry with Mixed Enabled/Disabled Tools

    func testToolRegistryMixedEnabledDisabled() async throws {
        let tool1 = MockTool(name: "tool_a", result: .string("a"))
        let tool2 = DisabledTool()
        let tool3 = MockTool(name: "tool_c", result: .string("c"))

        let registry = try ToolRegistry(tools: [tool1, tool2, tool3])

        // allTools should include all
        let allTools = await registry.allTools
        XCTAssertEqual(allTools.count, 3)

        // schemas should exclude disabled
        let schemas = await registry.schemas
        XCTAssertEqual(schemas.count, 2)
        let schemaNames = schemas.map(\.name)
        XCTAssertTrue(schemaNames.contains("tool_a"))
        XCTAssertTrue(schemaNames.contains("tool_c"))
        XCTAssertFalse(schemaNames.contains("disabled"))
    }
}
