import Foundation
import Logging
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import NIOPosix
import Swarm

/// A call to one of your web addresses.
public struct WebRequest: Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
    /// With lowercase names.
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }
}

public struct WebReply: Sendable, Hashable {
    public let status: Int
    public let text: String
    public init(_ status: Int, _ text: String = "") {
        self.status = status
        self.text = text
    }
}

/// Takes the calls that services make to a bot. It speaks plain HTTP, and belongs behind something that speaks HTTPS.
struct WebServer: Sendable {
    /// Meta sends up to 3 MB.
    static let most = 4 << 20
    let port: Int
    let logger: Logger
    let reply: @Sendable (WebRequest) async -> WebReply

    /// Runs until the task is cancelled. `ready` hears the port, which differs from the given one if that is 0.
    func run(ready: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
        // Not an async channel: that one ends the process if a connection is still waiting when the server stops.
        let server = try await ServerBootstrap(group: .singletonMultiThreadedEventLoopGroup)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(Handler(reply))
                }
            }
            .bind(host: "0.0.0.0", port: port).get()
        ready(server.localAddress?.port ?? port)
        logger.info("Listening on port \(server.localAddress?.port ?? port)")
        try await withTaskCancellationHandler { try await server.closeFuture.get() } onCancel: { server.close(promise: nil) }
        try Task.checkCancellation()
    }

    /// Gathers a request and answers it. The pipeline before it holds the next one back until then.
    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart
        private let reply: @Sendable (WebRequest) async -> WebReply
        private var head: HTTPRequestHead?
        private var body = ByteBuffer()

        init(_ reply: @escaping @Sendable (WebRequest) async -> WebReply) { self.reply = reply }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let found):
                head = found
                body.clear()
            case .body(var more):
                guard body.readableBytes + more.readableBytes <= WebServer.most else { return context.close(promise: nil) }
                body.writeBuffer(&more)
            case .end:
                guard let head else { return }
                let request = WebServer.request(head, body), reply = reply, channel = context.channel
                Task {
                    let answer = await reply(request), bytes = ByteBuffer(string: answer.text)
                    let headers: HTTPHeaders = ["content-type": "text/plain; charset=utf-8", "content-length": "\(bytes.readableBytes)", "connection": head.isKeepAlive ? "keep-alive" : "close"]
                    channel.write(HTTPServerResponsePart.head(.init(version: .http1_1, status: .init(statusCode: answer.status), headers: headers)), promise: nil)
                    channel.write(HTTPServerResponsePart.body(.byteBuffer(bytes)), promise: nil)
                    try? await channel.writeAndFlush(HTTPServerResponsePart.end(nil))
                    if !head.isKeepAlive { try? await channel.close() }
                }
            }
        }

        func errorCaught(context: ChannelHandlerContext, error: any Error) { context.close(promise: nil) }
    }

    private static func request(_ head: HTTPRequestHead, _ body: ByteBuffer) -> WebRequest {
        let parts = URLComponents(string: head.uri)
        return WebRequest(
            method: head.method.rawValue, path: parts?.path ?? "/",
            query: Dictionary((parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first },
            headers: Dictionary(head.headers.map { ($0.name.lowercased(), $0.value) }) { first, _ in first },
            body: Data(buffer: body)
        )
    }
}

enum Signature {
    static func hmac(_ body: Data, _ secret: Data) -> Data { Data(SHA256.hmac(Array(body), secret: Array(secret))) }

    /// Meta's `X-Hub-Signature-256: sha256=<hex>`.
    static func isMeta(_ header: String?, _ body: Data, _ secret: String) -> Bool {
        guard let header, header.hasPrefix("sha256=") else { return false }
        return same(Data(header.dropFirst(7).utf8), Data(hmac(body, Data(secret.utf8)).map { String(format: "%02x", $0) }.joined().utf8))
    }

    /// Standard Webhooks, as OpenAI signs them: `v1,<base64>` over `id.timestamp.body`.
    static func isStandard(_ request: WebRequest, _ secret: String, now: Date = Date()) -> Bool {
        guard let id = request.headers["webhook-id"], let time = request.headers["webhook-timestamp"], let seconds = Double(time),
              abs(now.timeIntervalSince1970 - seconds) < 300, let given = request.headers["webhook-signature"] else { return false }
        let key = Data(base64Encoded: String(secret.hasPrefix("whsec_") ? secret.dropFirst(6) : secret[...])) ?? Data(secret.utf8)
        let right = Data("v1,\(hmac(Data("\(id).\(time).".utf8) + request.body, key).base64EncodedString())".utf8)
        return given.split(separator: " ").contains { same(Data($0.utf8), right) }
    }

    /// Takes the same time wherever they differ.
    private static func same(_ one: Data, _ other: Data) -> Bool {
        one.count == other.count && zip(one, other).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
