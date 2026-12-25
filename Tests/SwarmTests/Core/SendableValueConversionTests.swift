// SendableValueConversionTests.swift
// SwarmTests
//
// Conversions between SendableValue, Codable types and JSON objects.

import Foundation
@testable import Swarm
import Testing

@Suite("SendableValue Conversion")
struct SendableValueConversionTests {
    private enum Color: String, Codable {
        case red
    }

    private struct Holder: Codable, Equatable {
        let count: Int
        let on: Bool
        let ratios: [Double]
    }

    // MARK: - JSON objects

    @Test("JSON numbers stay numbers and JSON booleans stay booleans", arguments: [
        ("0", .int(0)),
        ("1", .int(1)),
        ("0.0", .int(0)),
        ("1.0", .int(1)),
        ("2.0", .int(2)),
        ("-1", .int(-1)),
        ("0.5", .double(0.5)),
        ("9223372036854775807", .int(.max)),
        ("9223372036854775808", .double(9_223_372_036_854_775_808)),
        ("18446744073709551615", .double(18_446_744_073_709_551_615)),
        ("1e30", .double(1e30)),
        ("true", .bool(true)),
        ("false", .bool(false)),
        ("null", .null),
        (#"{"a":[1,true,0,false]}"#, .dictionary(["a": .array([.int(1), .bool(true), .int(0), .bool(false)])])),
    ] as [(String, SendableValue)])
    func fromJSON(json: String, expected: SendableValue) throws {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [.fragmentsAllowed])
        #expect(SendableValue.fromJSONValue(object) == expected)
    }

    @Test("Native Swift scalars convert like parsed ones")
    func fromNativeScalars() {
        #expect(SendableValue.fromJSONValue(true) == .bool(true))
        #expect(SendableValue.fromJSONValue(1) == .int(1))
        #expect(SendableValue.fromJSONValue(1.5) == .double(1.5))
    }

    @Test("Tool arguments of 0 and 1 are accepted for number parameters")
    func zeroAndOneToolArguments() throws {
        let arguments = try #require(OpenAICompatibleCodec.decodeArguments(#"{"count":1,"offset":0,"flag":true}"#))
        #expect(arguments == ["count": .int(1), "offset": .int(0), "flag": .bool(true)])
    }

    // MARK: - Encoding

    @Test("Values that encode to a single JSON value are supported")
    func encodeScalars() throws {
        #expect(try SendableValue(encoding: Color.red) == .string("red"))
        #expect(try SendableValue(encoding: Int64(1)) == .int(1))
        #expect(try SendableValue(encoding: UInt64.max) == .double(Double(UInt64.max)))
        #expect(try SendableValue(encoding: Float(0.5)) == .double(0.5))
        #expect(try SendableValue(encoding: #require(URL(string: "https://example.com"))) == .string("https://example.com"))
        #expect(try SendableValue(encoding: Date(timeIntervalSinceReferenceDate: 0.5)) == .double(0.5))
        #expect(try SendableValue(encoding: String?.none) == .null)
        #expect(try SendableValue(encoding: SendableValue.double(2)) == .double(2))
        #expect(try SendableValue(encoding: SendableValue.null) == .null)
    }

    @Test("Numbers 0 and 1 inside encoded values stay numbers")
    func encodeNested() throws {
        #expect(try SendableValue(encoding: [1, 2, 0]) == .array([.int(1), .int(2), .int(0)]))
        #expect(try SendableValue(encoding: Holder(count: 1, on: true, ratios: [0.5])) == .dictionary([
            "count": .int(1),
            "on": .bool(true),
            "ratios": .array([.double(0.5)]),
        ]))
    }

    // MARK: - Decoding

    @Test("Single values decode into other types")
    func decodeScalars() throws {
        let color: Color = try SendableValue.string("red").decode()
        #expect(color == .red)
        let wide: Int64 = try SendableValue.int(1).decode()
        #expect(wide == 1)
        let same: SendableValue = try SendableValue.bool(true).decode()
        #expect(same == .bool(true))
        let missing: Int? = try SendableValue.null.decode()
        #expect(missing == nil)
        let holder: Holder = try SendableValue.dictionary([
            "count": .int(1),
            "on": .bool(false),
            "ratios": .array([.int(1), .double(0.1)]),
        ]).decode()
        #expect(holder == Holder(count: 1, on: false, ratios: [1, 0.1]))
    }

    @Test("Values that don't fit the type throw instead of crashing", arguments: [
        .string("blue"),
        .int(1),
        .bool(true),
        .null,
        .double(.nan),
        .dictionary(["a": .double(.infinity)]),
    ] as [SendableValue])
    func decodeMismatchThrows(value: SendableValue) {
        #expect(throws: SendableValue.ConversionError.self) {
            let _: Color = try value.decode()
        }
    }

    // MARK: - Typed tools

    private struct PaintTool: Tool {
        struct Input: Codable {
            let coats: Int
        }

        let name = "paint"
        let description = "Paints"
        let parameters: [ToolParameter] = []

        func execute(_: Input) async throws -> Color {
            .red
        }
    }

    @Test("A typed tool can return an enum")
    func typedToolReturningEnum() async throws {
        let result = try await PaintTool().asAnyJSONTool().execute(arguments: ["coats": .int(1)])
        #expect(result == .string("red"))
    }
}
