// ToolCollectionTests.swift
// SwarmTests
//
// TDD tests for ToolCollection and bridgeToolToAnyJSON (V3 API).

import Testing
@testable import Swarm

// MARK: - Mock Tool for Tests

/// A minimal concrete Tool implementation used exclusively in these tests.
private struct GreetingTool: Tool {
    struct Input: Codable, Sendable {
        let name: String
    }

    typealias Output = String

    let name = "greeting"
    let description = "Greets a person by name"
    let parameters: [ToolParameter] = [
        ToolParameter(name: "name", description: "The person's name", type: .string)
    ]

    func execute(_ input: Input) async throws -> String {
        "Hello, \(input.name)!"
    }
}

// MARK: - ToolCollection Tests

@Suite("ToolCollection")
struct ToolCollectionTests {

    // MARK: - Empty Collection

    @Test("ToolCollection.empty has zero tools in storage")
    func emptyCollectionHasZeroStorage() {
        let collection = ToolCollection.empty
        #expect(collection.storage.isEmpty)
    }

    // MARK: - Bridge Helper: Concrete Generic Path

    @Test("bridgeToolToAnyJSON works with a concrete Tool type")
    func bridgeConcreteToolToAnyJSON() {
        let tool = GreetingTool()
        let bridged: any AnyJSONTool = bridgeToolToAnyJSON(tool)

        #expect(bridged.name == "greeting")
        #expect(bridged.description == "Greets a person by name")
        #expect(bridged.parameters.count == 1)
        #expect(bridged.parameters.first?.name == "name")
    }

    // MARK: - Bridge Helper: Existential Opening Path

    @Test("bridgeToolToAnyJSON works with an `any Tool` existential via existential opening")
    func bridgeExistentialToolToAnyJSON() {
        // `any Tool` existential — the compiler opens it to infer the concrete T.
        let tool: any Tool = GreetingTool()
        // Swift 5.7+ existential opening: passing `any Tool` to a generic <T: Tool>
        // opens the existential and infers T as the underlying GreetingTool.
        let bridged = bridgeToolToAnyJSON(tool)

        #expect(bridged.name == "greeting")
    }

    // MARK: - Bridge Helper: Execution Correctness

    @Test("A bridged tool executes correctly and returns the expected result")
    func bridgedToolExecutesCorrectly() async throws {
        let tool = GreetingTool()
        let bridged: any AnyJSONTool = bridgeToolToAnyJSON(tool)

        let arguments: [String: SendableValue] = ["name": .string("World")]
        let result = try await bridged.execute(arguments: arguments)

        #expect(result == .string("Hello, World!"))
    }
}
