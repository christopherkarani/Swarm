#if SWARM_MACROS
#if canImport(FoundationModels)
// On-device apps import both modules, and both declare a `Tool` protocol.
import FoundationModels
#endif
import Foundation
import Swarm
import Testing

// The README's first example, unchanged.
@Tool("Looks up a stock price")
struct PriceTool {
    @Parameter("Ticker symbol") var ticker: String

    func execute() async throws -> String {
        "AAPL: $182.50"
    }
}

@Tool("Echoes every supported parameter type")
struct EveryTypeTool {
    @Parameter("Text") var text: String
    @Parameter("Whole number") var count: Int
    @Parameter("Fraction") var ratio: Double
    @Parameter("Single precision") var small: Float
    @Parameter("Flag") var flag: Bool
    @Parameter("List") var tags: [String]
    @Parameter("Choice", oneOf: ["low", "high"]) var level: String
    @Parameter("Note") var note: String?
    // swiftlint:disable:next syntactic_sugar
    @Parameter("Long-form optional") var remark: Optional<String>
    @Parameter("Limit") var limit: Int = 5
    @Parameter("Default only in the attribute", default: "celsius") var units: String

    func execute() async throws -> String {
        "\(text) \(count) \(ratio) \(small) \(flag) \(tags) \(level) \(note ?? "-") \(remark ?? "-") \(limit) \(units)"
    }
}

actor NoteStore {
    private(set) var notes: [String] = []
    func add(_ note: String) { notes.append(note) }
}

@Tool("Saves a note")
struct SaveNoteTool {
    private let store: NoteStore
    let format: @Sendable (String) -> String
    @Parameter("The note") var text: String

    func execute() async throws -> String {
        await store.add(format(text))
        return "Saved"
    }
}

@Tool("Searches the FAQ")
struct SearchFAQTool {
    func execute() async throws -> String { "" }
}

@Tool("Loads a page")
struct HTTPGetTool {
    func execute() async throws -> String { "" }
}

@Tool("Finds the nearest shop")
struct FindAShop2GoTool {
    func execute() async throws -> String { "" }
}

@Tool("Finds articles in the help center", name: "search-help_2")
struct HelpCenterSearch {
    func execute() async throws -> String { "" }
}

@Suite("@Tool from an app's point of view")
struct ToolMacroConsumerTests {
    @Test("Required parameters stay required and reach execute()")
    func requiredParameter() async throws {
        let tool = PriceTool()
        #expect(tool.parameters.map(\.isRequired) == [true])
        let output = try await tool.asAnyJSONTool().execute(arguments: ["ticker": .string("AAPL")])
        #expect(output == .string("AAPL: $182.50"))
    }

    @Test("A missing required argument is an error, not a placeholder value")
    func missingArgument() async throws {
        await #expect(throws: AgentError.self) {
            try await SaveNoteTool(store: NoteStore(), format: { $0 }).asAnyJSONTool().execute(arguments: [:])
        }
    }

    @Test("Every supported parameter type compiles without a default")
    func everyType() async throws {
        let tool = EveryTypeTool()
        let required = tool.parameters.filter(\.isRequired).map(\.name)
        #expect(required == ["text", "count", "ratio", "small", "flag", "tags", "level"])
        let output = try await tool.asAnyJSONTool().execute(arguments: [
            "text": .string("a"), "count": .int(1), "ratio": .double(0.5), "small": .double(0.25),
            "flag": .bool(true), "tags": .array([.string("x")]), "level": .string("low"),
        ])
        #expect(output == .string("a 1 0.5 0.25 true [\"x\"] low - - 5 celsius"))
    }

    @Test("The model sees a readable tool name")
    func toolNames() {
        #expect(SearchFAQTool().name == "search_faq")
        #expect(HTTPGetTool().name == "http_get")
        #expect(FindAShop2GoTool().name == "find_a_shop2_go")
        #expect(HelpCenterSearch().name == "search-help_2")
    }

    @Test("Dependencies become initializer arguments")
    func dependencies() async throws {
        let store = NoteStore()
        let tool = SaveNoteTool(store: store, format: { $0.uppercased() })
        _ = try await tool.asAnyJSONTool().execute(arguments: ["text": .string("milk")])
        #expect(await store.notes == ["MILK"])
    }

    @Test("#Tool builds a tool from a closure")
    func inlineTool() async throws {
        let greet = #Tool("greet", "Greets a person") { (name: String, age: Int) in
            "Hello, \(name)! You are \(age)."
        }
        let ping = #Tool("ping", "Returns pong") { () in "pong" }
        let agent = try Agent("Greet people.") {
            greet
            ping
        }
        #expect(agent.tools.map(\.name) == ["greet", "ping"])
        let output = try await agent.tools[0].execute(arguments: ["name": .string("Ada"), "age": .int(36)])
        #expect(output == .string("Hello, Ada! You are 36."))
    }
}
#endif
