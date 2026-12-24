// ToolMacroTests.swift
// SwarmMacrosTests
//
// Tests for the @Tool macro expansion.

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

#if canImport(SwarmMacros)
    import SwarmMacros

    private func toolMacros() -> [String: Macro.Type] {
        [
        "Tool": ToolMacro.self,
        "Parameter": ParameterMacro.self
        ]
    }
#endif

// MARK: - ToolMacroTests

final class ToolMacroTests: XCTestCase {
    // MARK: - Basic Tool Tests

    func testBasicToolExpansion() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Calculates mathematical expressions")
                struct CalculatorTool {
                    @Parameter("The expression to evaluate")
                    var expression: String

                    func execute() async throws -> Double {
                        return 42.0
                    }
                }
                """,
                expandedSource: """
                struct CalculatorTool {
                    var expression: String

                    func execute() async throws -> Double {
                        return 42.0
                    }

                    public let name: String = "calculator"

                    public let description: String = "Calculates mathematical expressions"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "expression",
                            description: "The expression to evaluate",
                            type: .string,
                            isRequired: true
                        )
                        ]

                    public init() {
                        self.expression = ""
                    }

                    public struct Input: Codable, Sendable {
                        public var expression: String
                    }

                    public typealias Output = Double

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.expression = input.expression
                        return try await toolCopy.execute()
                    }
                }

                extension CalculatorTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolWithMultipleParameters() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Gets weather for a location")
                struct WeatherTool {
                    @Parameter("City name")
                    var location: String

                    @Parameter("Temperature units", default: "celsius")
                    var units: String = "celsius"

                    func execute() async throws -> String {
                        return "Sunny"
                    }
                }
                """,
                expandedSource: """
                struct WeatherTool {
                    var location: String
                    var units: String = "celsius"

                    func execute() async throws -> String {
                        return "Sunny"
                    }

                    public let name: String = "weather"

                    public let description: String = "Gets weather for a location"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "location",
                            description: "City name",
                            type: .string,
                            isRequired: true
                        ),
                                ToolParameter(
                            name: "units",
                            description: "Temperature units",
                            type: .string,
                            isRequired: false, defaultValue: .string("celsius")
                        )
                        ]

                    public init() {
                        self.location = ""
                    }

                    public struct Input: Codable, Sendable {
                        public var location: String
                        public var units: String? = "celsius"
                    }

                    public typealias Output = String

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.location = input.location
                            toolCopy.units = input.units ?? "celsius"
                        return try await toolCopy.execute()
                    }
                }

                extension WeatherTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolWithOneOfParameter() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Formats output")
                struct FormatTool {
                    @Parameter("Output format", oneOf: ["json", "xml", "text"])
                    var format: String

                    func execute() async throws -> String {
                        return "{}"
                    }
                }
                """,
                expandedSource: """
                struct FormatTool {
                    var format: String

                    func execute() async throws -> String {
                        return "{}"
                    }

                    public let name: String = "format"

                    public let description: String = "Formats output"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "format",
                            description: "Output format",
                            type: .oneOf(["json", "xml", "text"]),
                            isRequired: true
                        )
                        ]

                    public init() {
                        self.format = ""
                    }

                    public struct Input: Codable, Sendable {
                        public var format: String
                    }

                    public typealias Output = String

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.format = input.format
                        return try await toolCopy.execute()
                    }
                }

                extension FormatTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolParameterLiteralsAreEscaped() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                #"""
                @Tool("Finds \"quoted\" text")
                struct SearchTool {
                    @Parameter("Search for a \"quoted\" phrase", oneOf: ["exact \"phrase\"", "loose"])
                    var query: String

                    func execute() async throws -> String {
                        return query
                    }
                }
                """#,
                expandedSource: """
                struct SearchTool {
                    var query: String

                    func execute() async throws -> String {
                        return query
                    }

                    public let name: String = "search"

                    public let description: String = #"Finds "quoted" text"#

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "query",
                            description: "Search for a \\"quoted\\" phrase",
                            type: .oneOf(["exact \\"phrase\\"", "loose"]),
                            isRequired: true
                        )
                        ]

                    public init() {
                        self.query = ""
                    }

                    public struct Input: Codable, Sendable {
                        public var query: String
                    }

                    public typealias Output = String

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.query = input.query
                        return try await toolCopy.execute()
                    }
                }

                extension SearchTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolParameterUnicodeEscapesDoNotKeepClosingBrace() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                #"""
                @Tool("Smile \u{1F600}")
                struct EmojiTool {
                    @Parameter("Mood \u{1F600}")
                    var mood: String

                    func execute() async throws -> String {
                        return mood
                    }
                }
                """#,
                expandedSource: """
                struct EmojiTool {
                    var mood: String

                    func execute() async throws -> String {
                        return mood
                    }

                    public let name: String = "emoji"

                    public let description: String = "Smile 😀"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "mood",
                            description: "Mood 😀",
                            type: .string,
                            isRequired: true
                        )
                        ]

                    public init() {
                        self.mood = ""
                    }

                    public struct Input: Codable, Sendable {
                        public var mood: String
                    }

                    public typealias Output = String

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.mood = input.mood
                        return try await toolCopy.execute()
                    }
                }

                extension EmojiTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolWithIntParameter() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Counts items")
                struct CountTool {
                    @Parameter("Number of items")
                    var count: Int

                    func execute() async throws -> Int {
                        return count * 2
                    }
                }
                """,
                expandedSource: """
                struct CountTool {
                    var count: Int

                    func execute() async throws -> Int {
                        return count * 2
                    }

                    public let name: String = "count"

                    public let description: String = "Counts items"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "count",
                            description: "Number of items",
                            type: .int,
                            isRequired: true
                        )
                        ]

                    public init() {
                        self.count = 0
                    }

                    public struct Input: Codable, Sendable {
                        public var count: Int
                    }

                    public typealias Output = Int

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.count = input.count
                        return try await toolCopy.execute()
                    }
                }

                extension CountTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolWithBoolParameter() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Toggles a flag")
                struct ToggleTool {
                    @Parameter("Enable the feature", default: false)
                    var enabled: Bool = false

                    func execute() async throws -> Bool {
                        return !enabled
                    }
                }
                """,
                expandedSource: """
                struct ToggleTool {
                    var enabled: Bool = false

                    func execute() async throws -> Bool {
                        return !enabled
                    }

                    public let name: String = "toggle"

                    public let description: String = "Toggles a flag"

                    public let parameters: [ToolParameter] = [
                                ToolParameter(
                            name: "enabled",
                            description: "Enable the feature",
                            type: .bool,
                            isRequired: false, defaultValue: .bool(false)
                        )
                        ]

                    public init() {
                    }

                    public struct Input: Codable, Sendable {
                        public var enabled: Bool? = false
                    }

                    public typealias Output = Bool

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        toolCopy.enabled = input.enabled ?? false
                        return try await toolCopy.execute()
                    }
                }

                extension ToggleTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    // MARK: - Error Cases

    func testToolRequiresDescription() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool
                struct InvalidTool {
                    func execute() async throws -> String {
                        return ""
                    }
                }
                """,
                expandedSource: """
                struct InvalidTool {
                    func execute() async throws -> String {
                        return ""
                    }
                }
                """,
                diagnostics: [
                    DiagnosticSpec(message: "@Tool requires a description string argument", line: 1, column: 1)
                ],
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    func testToolOnlyAppliesToStruct() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Not valid")
                class InvalidTool {
                    func execute() async throws -> String {
                        return ""
                    }
                }
                """,
                expandedSource: """
                class InvalidTool {
                    func execute() async throws -> String {
                        return ""
                    }
                }
                """,
                diagnostics: [
                    DiagnosticSpec(message: "@Tool can only be applied to structs", line: 1, column: 1)
                ],
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    // MARK: - Explicit Tool Name

    func testInvalidToolNames() throws {
        #if canImport(SwarmMacros)
            for (argument, message) in [
                (#""search docs""#, #""search docs" is not a valid tool name. Use 1 to 64 ASCII letters, digits, "_" or "-""#),
                ("makeName()", "The name of a @Tool must be a string literal"),
            ] {
                assertMacroExpansion(
                    """
                    @Tool("Searches", name: \(argument))
                    struct SearchTool {
                        func execute() async throws -> String {
                            return ""
                        }
                    }
                    """,
                    expandedSource: """
                    struct SearchTool {
                        func execute() async throws -> String {
                            return ""
                        }
                    }
                    """,
                    diagnostics: [DiagnosticSpec(message: message, line: 1, column: 1)],
                    macros: toolMacros()
                )
            }
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }

    // MARK: - Tool Name Derivation

    func testToolNameDerivation() throws {
        #if canImport(SwarmMacros)
            assertMacroExpansion(
                """
                @Tool("Simple tool")
                struct MyAwesomeTool {
                    func execute() async throws -> String {
                        return ""
                    }
                }
                """,
                expandedSource: """
                struct MyAwesomeTool {
                    func execute() async throws -> String {
                        return ""
                    }

                    public let name: String = "my_awesome"

                    public let description: String = "Simple tool"

                    public let parameters: [ToolParameter] = []

                    public init() {
                    }

                    public struct Input: Codable, Sendable {
                    }

                    public typealias Output = String

                    public func execute(_ input: Input) async throws -> Output {
                        var toolCopy = self
                        return try await toolCopy.execute()
                    }
                }

                extension MyAwesomeTool: SwarmTool, Sendable {
                }
                """,
                macros: toolMacros()
            )
        #else
            throw XCTSkip("macros are only supported when running tests for the host platform")
        #endif
    }
}
