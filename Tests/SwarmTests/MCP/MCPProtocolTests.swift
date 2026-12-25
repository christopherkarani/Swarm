// MCPProtocolTests.swift
// SwarmTests
//
// Tests for MCP protocol types: MCPRequest, MCPResponse, MCPError, MCPCapabilities, MCPResource.

import Foundation
@testable import Swarm
import Testing

@Suite("MCPRequest Tests")
struct MCPRequestTests {
    @Test("request encoding includes required JSON-RPC fields")
    func requestEncoding() throws {
        let request = try MCPRequest(id: "test-123", method: "tools/list")
        let encoder = JSONEncoder()
        let data = try encoder.encode(request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]

        #expect(json?["jsonrpc"] as? String == "2.0")
        #expect(json?["id"] as? String == "test-123")
        #expect(json?["method"] as? String == "tools/list")
    }

    @Test("request generates UUID by default")
    func requestDefaultId() throws {
        let request = try MCPRequest(method: "initialize")

        #expect(!request.id.isEmpty)
        #expect(UUID(uuidString: request.id) != nil)
        #expect(request.jsonrpc == "2.0")
        #expect(request.method == "initialize")
    }

    @Test("request with params encodes parameters")
    func requestWithParams() throws {
        let params: [String: SendableValue] = [
            "name": .string("calculator"),
            "arguments": .dictionary(["x": .int(10)])
        ]
        let request = try MCPRequest(method: "tools/call", params: params)

        #expect(request.params != nil)
        #expect(request.params?["name"] == .string("calculator"))

        let encoded = try JSONDecoder().decode([String: SendableValue].self, from: JSONEncoder().encode(request))
        let encodedParams = encoded["params"]?.dictionaryValue
        #expect(encodedParams?["name"] == .string("calculator"))
        #expect(encodedParams?["arguments"]?.dictionaryValue?["x"] == .int(10))
    }

    @Test("request with empty id is given a UUID fallback")
    func requestSanitizesEmptyId() throws {
        let request = try MCPRequest(id: "", method: "tools/list")

        #expect(!request.id.isEmpty)
        #expect(UUID(uuidString: request.id) != nil)
        #expect(request.method == "tools/list")
        #expect(request.jsonrpc == "2.0")
    }

    @Test("request with empty method throws")
    func requestEmptyMethodThrows() async {
        #expect(throws: MCPError.self) {
            _ = try MCPRequest(method: "")
        }
    }
}

@Suite("MCPResponse Tests")
struct MCPResponseTests {
    @Test("response decodes result correctly")
    func responseWithResult() throws {
        let response = try MCPResponse.success(id: "resp-1", result: .dictionary(["tools": .array([])]))

        #expect(response.jsonrpc == "2.0")
        #expect(response.id == "resp-1")
        #expect(response.result == .dictionary(["tools": .array([])]))
        #expect(response.error == nil)

        let encoder = JSONEncoder()
        let data = try encoder.encode(response)
        let decoded = try JSONDecoder().decode(MCPResponse.self, from: data)

        #expect(decoded.jsonrpc == "2.0")
        #expect(decoded.id == "resp-1")
        #expect(decoded.result == response.result)
        #expect(decoded.error == nil)
    }

    @Test("response decodes error correctly")
    func responseWithError() throws {
        let jsonString = """
        {
            "jsonrpc": "2.0",
            "id": "resp-2",
            "error": {
                "code": -32601,
                "message": "Method not found"
            }
        }
        """
        let data = jsonString.data(using: .utf8)!
        let response = try JSONDecoder().decode(MCPResponse.self, from: data)

        #expect(response.jsonrpc == "2.0")
        #expect(response.id == "resp-2")
        #expect(response.result == nil)
        #expect(response.error?.code == -32601)
        #expect(response.error?.message == "Method not found")
    }

    @Test("failure factory creates valid error response")
    func failureFactory() throws {
        let errorObj = MCPErrorObject(code: -32600, message: "Invalid request")
        let response = try MCPResponse.failure(id: "fail-1", error: errorObj)

        #expect(response.jsonrpc == "2.0")
        #expect(response.id == "fail-1")
        #expect(response.result == nil)
        #expect(response.error?.code == -32600)
        #expect(response.error?.message == "Invalid request")
    }

    @Test("response rejects invalid jsonrpc")
    func responseRejectsInvalidJSONRPC() throws {
        let jsonString = """
        {
            "jsonrpc": "1.0",
            "id": "resp-3",
            "result": "ok"
        }
        """
        let data = jsonString.data(using: .utf8)!
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MCPResponse.self, from: data)
        }
    }

    @Test("response rejects empty id")
    func responseRejectsEmptyId() throws {
        let jsonString = """
        {
            "jsonrpc": "2.0",
            "id": "",
            "result": "ok"
        }
        """
        let data = jsonString.data(using: .utf8)!
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(MCPResponse.self, from: data)
        }
    }

    @Test("response decodes numeric JSON-RPC id")
    func responseDecodesNumericID() throws {
        let jsonString = """
        {
            "jsonrpc": "2.0",
            "id": 7,
            "result": "ok"
        }
        """
        let data = jsonString.data(using: .utf8)!
        let response = try JSONDecoder().decode(MCPResponse.self, from: data)
        #expect(response.id == "7")
        #expect(response.result == .string("ok"))
    }

    @Test("success factory rejects empty id")
    func successFactoryRejectsEmptyID() {
        #expect(throws: MCPError.self) {
            _ = try MCPResponse.success(id: "", result: .string("ok"))
        }
    }

    @Test("failure factory rejects empty id")
    func failureFactoryRejectsEmptyID() {
        #expect(throws: MCPError.self) {
            _ = try MCPResponse.failure(
                id: "",
                error: MCPErrorObject(code: -32600, message: "invalid")
            )
        }
    }
}

@Suite("MCPProtocolVersion Tests")
struct MCPProtocolVersionTests {
    @Test("negotiates supported current and legacy versions")
    func negotiatesSupportedVersions() throws {
        #expect(try MCPProtocolVersion.negotiate(serverReported: MCPProtocolVersion.current) == "2025-11-25")
        #expect(try MCPProtocolVersion.negotiate(serverReported: MCPProtocolVersion.legacy) == "2024-11-05")
        #expect(try MCPProtocolVersion.negotiate(serverReported: "2025-06-18") == "2025-06-18")
    }

    @Test("unsupported or missing versions fail loudly")
    func unsupportedVersionsFail() {
        #expect(throws: MCPError.self) {
            _ = try MCPProtocolVersion.negotiate(serverReported: "1999-01-01")
        }
        #expect(throws: MCPError.self) {
            _ = try MCPProtocolVersion.negotiate(serverReported: nil)
        }
        #expect(throws: MCPError.self) {
            _ = try MCPProtocolVersion.negotiate(serverReported: "")
        }
    }
}

@Suite("MCPError Tests")
struct MCPErrorTests {
    @Test("Factories use the JSON-RPC error codes", arguments: [
        (MCPError.parseError(), -32700),
        (.invalidRequest(), -32600),
        (.methodNotFound("unknown"), -32601),
        (.invalidParams("Missing name"), -32602),
        (.internalError(), -32603),
    ])
    func factoryCodes(_ error: MCPError, _ code: Int) {
        #expect(error.code == code)
    }

    @Test("Factories keep the caller's message")
    func factoryMessages() {
        #expect(MCPError.methodNotFound("unknown").message.contains("unknown"))
        #expect(MCPError.invalidParams("Missing name").message == "Missing name")
    }

    @Test("error description conforms to LocalizedError")
    func testErrorDescription() {
        let error = MCPError(code: -32000, message: "Custom error")

        #expect(error.errorDescription?.contains("Custom error") == true)
        #expect(error.errorDescription?.contains("-32000") == true)
    }
}

@Suite("MCPResource Tests")
struct MCPResourceTests {
    @Test("resource content with text has isText true")
    func resourceContentText() throws {
        let content = try MCPResourceContent(
            uri: "file:///readme.md",
            mimeType: "text/markdown",
            text: "# Hello"
        )

        #expect(content.isText == true)
        #expect(content.isBinary == false)
        #expect(content.text == "# Hello")
    }

    @Test("resource content with blob has isBinary true")
    func resourceContentBinary() throws {
        let content = try MCPResourceContent(
            uri: "file:///image.png",
            mimeType: "image/png",
            blob: "iVBORw0KGgoAAAANSUhEUg=="
        )

        #expect(content.isText == false)
        #expect(content.isBinary == true)
        #expect(content.blob == "iVBORw0KGgoAAAANSUhEUg==")
    }

    @Test("resource content throws when both text and blob are provided")
    func resourceContentBothSetThrows() async {
        #expect(throws: MCPError.self) {
            _ = try MCPResourceContent(
                uri: "file:///broken",
                mimeType: "text/plain",
                text: "hello",
                blob: "aGVsbG8="
            )
        }
    }

    @Test("resource content throws when neither text nor blob are provided")
    func resourceContentNeitherSetThrows() async {
        #expect(throws: MCPError.self) {
            _ = try MCPResourceContent(uri: "file:///broken")
        }
    }

    @Test("resource content debugDescription renders short text")
    func resourceContentDebugDescriptionText() throws {
        let content = try MCPResourceContent(
            uri: "file:///readme.md",
            mimeType: "text/markdown",
            text: "# Hello"
        )

        #expect(content.debugDescription == "MCPResourceContent(uri: \"file:///readme.md\", mimeType: \"text/markdown\", text: \"# Hello\")")
    }

    @Test("resource content debugDescription truncates long text at 50 chars")
    func resourceContentDebugDescriptionLongText() throws {
        let long = String(repeating: "a", count: 60)
        let content = try MCPResourceContent(uri: "file:///long.txt", text: long)

        #expect(content.debugDescription == "MCPResourceContent(uri: \"file:///long.txt\", text: \"\(String(repeating: "a", count: 50))...\")")
    }

    @Test("resource content debugDescription renders blob size")
    func resourceContentDebugDescriptionBlob() throws {
        let content = try MCPResourceContent(
            uri: "file:///image.png",
            mimeType: "image/png",
            blob: "iVBORw0KGgoAAAANSUhEUg=="
        )

        #expect(content.debugDescription == "MCPResourceContent(uri: \"file:///image.png\", mimeType: \"image/png\", blob: <24 chars>)")
    }
}

@Suite("MCPWireCodec Tests")
struct MCPWireCodecTests {
    @Test("unwrapped isError envelopes throw")
    func unwrappedIsErrorThrows() {
        let envelope: SendableValue = .dictionary([
            "content": .array([.dictionary(["type": .string("text"), "text": .string("boom")])]),
            "isError": .bool(true)
        ])

        #expect(throws: MCPError.self) {
            _ = try MCPWireCodec.toolCallResult(envelope, toolName: "explode", style: .unwrappedContent)
        }
    }

    @Test("rawEnvelope returns isError envelopes")
    func rawEnvelopeReturnsIsError() throws {
        let envelope: SendableValue = .dictionary([
            "content": .array([.dictionary(["type": .string("text"), "text": .string("boom")])]),
            "isError": .bool(true)
        ])

        let raw = try MCPWireCodec.toolCallResult(envelope, toolName: "explode", style: .rawEnvelope)
        #expect(raw == envelope)
    }
}
