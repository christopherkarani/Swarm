import Foundation
@testable import Swarm
import Testing

@Suite("Observability Privacy Tests")
struct ObservabilityPrivacyTests {
    @Test("public trace log sanitizer removes sensitive content from messages metadata and errors")
    func publicTraceLogSanitizerRedactsSensitiveContent() {
        let traceId = UUID()
        let spanId = UUID()
        let secret = "sk-live-secret raw thought plan tool args"
        let event = TraceEvent(
            traceId: traceId,
            spanId: spanId,
            kind: .toolError,
            level: .error,
            message: "Tool failed with \(secret)",
            metadata: [
                "thought": .string(secret),
                "plan": .string(secret),
                "arguments": .dictionary(["api_key": .string(secret)]),
                "error_message": .string(secret),
                "safe_count": .int(2)
            ],
            agentName: "ResearchAgent",
            toolName: "websearch",
            error: ErrorInfo(
                type: "FetchError",
                message: secret,
                stackTrace: ["frame with \(secret)"],
                underlyingError: secret
            )
        )

        let message = TraceEventPublicLogSanitizer.message(for: event)
        let metadata = TraceEventPublicLogSanitizer.metadata(for: event)
        let error = TraceEventPublicLogSanitizer.errorSummary(for: event.error)

        #expect(message.contains(secret) == false)
        #expect(metadata.description.contains(secret) == false)
        #expect(error.contains(secret) == false)
        #expect(metadata["safe_count"] == .int(2))
        #expect(metadata["arguments"] == .string("[redacted]"))
        #expect(metadata["thought"] == .string("[redacted]"))
        #expect(error == "FetchError: [redacted]")
    }

    @Test("public trace log sanitizer redacts credential-bearing metadata keys")
    func publicTraceLogSanitizerRedactsCredentialKeys() {
        let secret = "[REDACTED] credential value"
        let event = TraceEvent(
            traceId: UUID(),
            spanId: UUID(),
            kind: .toolCall,
            level: .info,
            message: "Tool call",
            metadata: [
                "api_key": .string(secret),
                "apiKey": .string(secret),
                "Authorization": .string("Bearer \(secret)"),
                "token": .string(secret),
                "mcp-session-id": .string(secret),
                "cookie": .string(secret),
                "client_secret": .string(secret),
                "safe_count": .int(2),
                "input_tokens": .int(11),
                "output_tokens": .int(7),
                "total_tokens": .int(18)
            ],
            agentName: "ResearchAgent",
            toolName: "websearch",
            error: nil
        )

        let metadata = TraceEventPublicLogSanitizer.metadata(for: event)

        #expect(metadata.description.contains(secret) == false)
        #expect(metadata["api_key"] == .string("[redacted]"))
        #expect(metadata["apiKey"] == .string("[redacted]"))
        #expect(metadata["Authorization"] == .string("[redacted]"))
        #expect(metadata["token"] == .string("[redacted]"))
        #expect(metadata["mcp-session-id"] == .string("[redacted]"))
        #expect(metadata["cookie"] == .string("[redacted]"))
        #expect(metadata["client_secret"] == .string("[redacted]"))
        #expect(metadata["safe_count"] == .int(2))
        #expect(metadata["total_tokens"] == .int(18))
        // `input_tokens` / `output_tokens` match the long-standing
        // `input` / `output` content tokens, so they stay redacted.
        #expect(metadata["input_tokens"] == .string("[redacted]"))
        #expect(metadata["output_tokens"] == .string("[redacted]"))
    }

    @Test("Logs name the kind of error, without its text")
    func errorKindHasNoText() async {
        enum NoteError: Error { case full, rejected(String) }
        struct Described: Error, CustomStringConvertible { let description = "secret" }
        let kind = TraceEventPublicLogSanitizer.kind(of:)

        #expect(kind(AgentError.generationFailed(reason: "secret")) == "AgentError.generationFailed")
        #expect(kind(AgentError.rateLimitExceeded(retryAfter: 2)) == "AgentError.rateLimitExceeded")
        #expect(kind(AgentError.toolCallingUnsupported) == "AgentError.toolCallingUnsupported")
        #expect(kind(URLError(.cannotConnectToHost)) == "URLError -1004")
        #expect(kind(NoteError.full) == "NoteError.full")
        #expect(kind(NoteError.rejected("secret")) == "NoteError.rejected")
        #expect(kind(Described()) == "Described")

        let tracer = SpyTracer()
        let tracing = TracingHelper(tracer: tracer, agentName: "Notes")
        await tracing.traceError(AgentError.generationFailed(reason: "secret"))
        let event = await tracer.events.first
        let metadata = event.map(TraceEventPublicLogSanitizer.metadata(for:))
        #expect(metadata?["failure"] == .string("AgentError.generationFailed"))
        #expect(metadata?.description.contains("secret") == false)
    }

    private actor SpyTracer: Tracer {
        private(set) var events: [TraceEvent] = []
        func trace(_ event: TraceEvent) async { events.append(event) }
        func flush() async {}
    }
}
