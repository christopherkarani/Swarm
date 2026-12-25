import Foundation
@testable import Swarm
import Testing

/// Values that models send and that must never crash or block a tool.
@Suite("Tool argument processing")
struct ToolArgumentProcessorTests {
    private let limit = [ToolParameter(name: "limit", description: "Most items", type: .int)]

    @Test("A number outside the Int range is an error, not a crash", arguments: [
        9_223_372_036_854_775_808.0, -9_223_372_036_854_777_856.0, 1e300, .infinity, .nan, 2.5,
    ])
    func rejectsNumbersThatAreNotInts(number: Double) {
        #expect(throws: AgentError.self) {
            try ToolArgumentProcessor.normalize(toolName: "list", parameters: limit, arguments: ["limit": .double(number)])
        }
        #expect(throws: AgentError.self) {
            try ToolArgumentProcessor.validate(toolName: "list", parameters: limit, arguments: ["limit": .double(number)])
        }
    }

    @Test("A flag written as 0 or 1 is accepted, other numbers are not")
    func acceptsNumericFlags() throws {
        let flag = [ToolParameter(name: "flag", description: "Switch", type: .bool)]
        for (number, expected) in [(0, false), (1, true)] {
            let arguments = try ToolArgumentProcessor.normalize(toolName: "list", parameters: flag, arguments: ["flag": .int(number)])
            #expect(arguments == ["flag": .bool(expected)])
        }
        #expect(throws: AgentError.self) {
            try ToolArgumentProcessor.normalize(toolName: "list", parameters: flag, arguments: ["flag": .int(2)])
        }
    }

    @Test("A whole number written as a decimal is accepted")
    func acceptsWholeDecimals() throws {
        let arguments = try ToolArgumentProcessor.normalize(
            toolName: "list",
            parameters: limit,
            arguments: ["limit": .double(-9_223_372_036_854_775_808)]
        )
        #expect(arguments == ["limit": .int(.min)])
    }

    @Test("null means absent for an optional parameter")
    func nullIsAbsent() throws {
        let parameters = [
            ToolParameter(name: "query", description: "Text", type: .string),
            ToolParameter(name: "limit", description: "Most items", type: .int, isRequired: false),
            ToolParameter(name: "sort", description: "Order", type: .string, isRequired: false, defaultValue: "newest"),
            ToolParameter(name: "extra", description: "Anything", type: .any, isRequired: false),
            ToolParameter(
                name: "filter",
                description: "Nested",
                type: .object(properties: [
                    ToolParameter(name: "tag", description: "Tag", type: .string, isRequired: false),
                ]),
                isRequired: false
            ),
        ]
        let arguments = try ToolArgumentProcessor.normalize(
            toolName: "search",
            parameters: parameters,
            arguments: [
                "query": "swift", "limit": .null, "sort": .null, "extra": .null, "filter": ["tag": .null],
            ]
        )
        #expect(arguments == ["query": "swift", "sort": "newest", "extra": .null, "filter": [:]])
    }

    @Test("null for a required parameter is still an error")
    func nullForRequiredParameter() {
        #expect(throws: AgentError.self) {
            try ToolArgumentProcessor.normalize(toolName: "list", parameters: limit, arguments: ["limit": .null])
        }
    }
}
