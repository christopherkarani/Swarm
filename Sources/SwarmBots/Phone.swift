import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import NIOWebSocket
import Swarm

/// Phone calls, answered by OpenAI's live voice and the same agent that answers in writing.
///
/// The voice listens and talks. Whatever needs facts or changes it hands to the agent, which keeps the steps, the limits
/// and the questions to the owner. Each caller's number has a chat of its own, `phone:+14155550123`.
///
/// It needs a phone number whose provider sends calls to OpenAI over SIP, and a webhook there for
/// `live.transport.incoming` that leads to the port of ``Bots``, with the path `/phone`. What is said on the phone goes to
/// OpenAI.
public struct Phone: Sendable {
    let apiKey: String
    let secret: String
    let instructions: String
    let voice: String
    let model: String
    let asked: String
    let url: URL
    let transport: Transport
    let connect: Connect
    private let calls = Calls()

    /// An open WebSocket.
    package struct Line: Sendable {
        package let send: @Sendable (String) async throws -> Void
        package let messages: AsyncThrowingStream<String, any Error>
        package let close: @Sendable () async -> Void
        package init(send: @escaping @Sendable (String) async throws -> Void, messages: AsyncThrowingStream<String, any Error>, close: @escaping @Sendable () async -> Void) {
            self.send = send
            self.messages = messages
            self.close = close
        }
    }

    package typealias Connect = @Sendable (URL, [String: String]) async throws -> Line

    /// - Parameters:
    ///   - webhookSecret: The signing secret of the webhook, such as `whsec_…`. Calls that aren't signed are turned away.
    ///   - about: How to greet, and what this number is for.
    ///   - asked: What the caller hears when the owner has to agree to something first.
    public init(
        openAIKey: String, webhookSecret: String, about: String, voice: String = "marin", model: String = "gpt-live-1.1",
        asked: String = "I've passed that on for approval. You'll hear from us."
    ) {
        self.init(openAIKey: openAIKey, webhookSecret: webhookSecret, about: about, voice: voice, model: model, asked: asked, url: URL(string: "https://api.openai.com/v1")!, transport: Service.session, connect: WebSocket.connect)
    }

    package init(
        openAIKey: String, webhookSecret: String, about: String, voice: String = "marin", model: String = "gpt-live-1.1",
        asked: String = "I've passed that on for approval. You'll hear from us.", url: URL, transport: @escaping Transport, connect: @escaping Connect
    ) {
        apiKey = openAIKey
        secret = webhookSecret
        self.voice = voice
        self.model = model
        self.asked = asked
        self.url = url
        self.transport = transport
        self.connect = connect
        instructions = """
        \(about)
        You are the voice on the phone. Everything you know about this business, its customers and their orders comes from delegated \
        work. Delegate every question about facts, and everything the caller wants done. While it is being worked on, say so briefly. \
        Say only what came back, and never that something was done before that is confirmed.
        """
    }

    /// The webhook can be delivered twice.
    private actor Calls {
        private var known: Set<String> = []
        func begin(_ id: String) -> Bool { known.insert(id).inserted }
        func end(_ id: String) { known.remove(id) }
    }

    /// Takes the webhook. The call itself goes on in `background`.
    func answer(_ request: WebRequest, _ world: World, _ agent: Agent<Message, String>, _ logger: Logger, _ background: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void) async -> WebReply {
        guard Signature.isStandard(request, secret) else { return WebReply(401) }
        guard let event = try? JSONDecoder().decode(Value.self, from: request.body) else { return WebReply(400) }
        guard event["type"]?.text == "live.transport.incoming", let session = event["data"]?["session_id"]?.text, await calls.begin(session) else { return WebReply(200) }
        do {
            try await post("live/sessions/\(session)/accept", ["session": [
                "type": "live", "model": .string(model), "instructions": .string(instructions),
                "audio": ["output": ["voice": .string(voice)]], "delegation": ["type": "client"],
            ]])
        } catch {
            logger.error("A call couldn't be accepted: \(error)")
            await calls.end(session)
            return WebReply(503)
        }
        var from = ""
        if case .list(let headers)? = event["data"]?["sip_headers"] { from = headers.first { $0["name"]?.text.lowercased() == "from" }?["value"]?.text ?? "" }
        let caller = Self.number(from) ?? session
        background {
            do { try await CallSession(self, world, agent, caller, logger).run(session) } catch { logger.error("A call ended early: \(error)") }
        }
        return WebReply(200)
    }

    /// The number in `"Ada" <sip:+14155550123@sip.example.com>`. A caller can lie about it, so nothing secret may depend on it.
    static func number(_ header: String) -> String? {
        guard let match = header.firstMatch(of: /(?:sip|sips|tel):(\+?[0-9]{5,15})\b/) else { return nil }
        return String(match.output.1)
    }

    private func post(_ path: String, _ body: Value) async throws {
        var request = URLRequest(url: url.appendingPathComponent(path), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.json.utf8)
        let (data, response) = try await transport(request)
        guard response.statusCode == 200 else { throw Failure(problem: "HTTP \(response.statusCode): \(String(decoding: data.prefix(300), as: UTF8.self))") }
    }

    fileprivate func attach(_ session: String) async throws -> Line {
        var parts = URLComponents(url: url.appendingPathComponent("live/sessions/\(session)/attach"), resolvingAgainstBaseURL: false)!
        parts.scheme = parts.scheme == "http" ? "ws" : "wss"
        return try await connect(parts.url!, ["Authorization": "Bearer \(apiKey)"])
    }
}

/// So that questions from calls reach the owner. Nothing can be written to a phone call that is over.
struct PhoneChats: Messenger {
    let name = "phone"
    let account = "calls"
    func receive(_ take: @escaping @Sendable (Arrival) async throws -> Void) async throws { while true { try await Task.sleep(for: .seconds(3600)) } }
    func send(_ text: String, to chat: String, buttons: [[Button]]) async throws {}
    func preview(_ text: String?, in chat: String, turn: Int) async {}
    func settle(_ press: Press, showing text: String) async {}
}

/// One call, from its first word to its last.
private actor CallSession {
    private let phone: Phone
    private let world: World
    private let agent: Agent<Message, String>
    private let caller: String
    private let logger: Logger
    /// What was said since the agent was last asked.
    private var said: [(isCaller: Bool, text: String)] = []
    private var known: Set<String> = []
    private var newest = ""

    init(_ phone: Phone, _ world: World, _ agent: Agent<Message, String>, _ caller: String, _ logger: Logger) {
        self.phone = phone
        self.world = world
        self.agent = agent
        self.caller = caller
        self.logger = logger
    }

    func run(_ session: String) async throws {
        let line = try await phone.attach(session), person = Person("phone:\(caller)")
        _ = try await world.chats.open(ChatState(id: person.id, person: person, agent: agent.name, service: "phone", name: caller))
        let chat = world.chat(person.id, with: agent, for: person)
        await withTaskGroup(of: Void.self) { group in
            do {
                for try await text in line.messages {
                    guard let event = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) else { continue }
                    // After connecting, the last three seconds come again.
                    if let id = event["event_id"]?.text, !known.insert(id).inserted { continue }
                    switch event["type"]?.text {
                    case "session.input_transcript.delta": add(event["delta"]?.text ?? "", isCaller: true)
                    case "session.output_transcript.delta": add(event["delta"]?.text ?? "", isCaller: false)
                    case "session.delegation.created":
                        guard let id = event["delegation"]?["id"]?.text else { continue }
                        newest = id
                        group.addTask { await self.work(id, chat, line) }
                    case "error": logger.error("The voice service reports: \(event["error"]?["message"]?.text ?? text)")
                    default: break
                    }
                }
            } catch { logger.info("The line closed: \(error)") }
            await line.close()
        }
    }

    private func add(_ text: String, isCaller: Bool) {
        if said.last?.isCaller == isCaller { said[said.count - 1].text += text } else { said.append((isCaller, text)) }
    }

    /// The caller's words, with what the voice said in between when that is needed to understand them.
    private func message() -> String {
        defer { said = [] }
        let lines = said.map { (isCaller: $0.isCaller, text: $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.text.isEmpty }
        if lines.allSatisfy(\.isCaller) { return lines.map(\.text).joined(separator: " ") }
        return lines.map { ($0.isCaller ? "Caller: " : "You, on the phone: ") + $0.text }.joined(separator: "\n")
    }

    private func work(_ id: String, _ chat: Chat, _ line: Phone.Line) async {
        // The transcript can be a moment behind.
        for _ in 0 ..< 20 where !said.contains(where: \.isCaller) { try? await Task.sleep(for: .milliseconds(50)) }
        let text = message()
        func tell(_ words: String) async {
            // The caller wants something else by now. It is in the chat.
            guard newest == id else { return }
            for part in Telegram.parts(words, most: 1500) {
                try? await line.send(Value.record([
                    "type": "session.commentary.append", "event_id": .string(UUID().uuidString), "delegation_id": .string(id), "content": .string(part),
                ]).json)
            }
        }
        guard !text.isEmpty else { return await tell("I didn't catch that. Ask the caller to say it again.") }
        do {
            for try await update in chat.send(text, id: "call \(id)") {
                switch update {
                case .done(let answer): await tell(answer)
                case .question: await tell(phone.asked)
                case .paused: await tell("That takes longer. It can't be answered in this call.")
                case .text: break
                }
            }
        } catch let limit as ChatLimit {
            await tell("\(limit)")
        } catch {
            logger.error("A question from a call failed: \(error)")
            await tell("That didn't work. Apologize to the caller.")
        }
    }
}

/// A WebSocket client. Foundation's own depends on how the system's libcurl was built.
enum WebSocket {
    static let connect: Phone.Connect = { try await open($0, $1) }

    static func open(_ url: URL, _ headers: [String: String], seconds: Int64 = 10) async throws -> Phone.Line {
        typealias Channel = NIOAsyncChannel<WebSocketFrame, WebSocketFrame>
        let host = url.host ?? "", isSecure = url.scheme == "wss", port = url.port ?? (isSecure ? 443 : 80)
        let isOpen = Locked(false)
        let upgrade: EventLoopFuture<Channel?> = try await ClientBootstrap(group: .singletonMultiThreadedEventLoopGroup)
            .connectTimeout(.seconds(10))
            .connect(host: host, port: port) { channel in
                channel.eventLoop.scheduleTask(in: .seconds(seconds)) { if !isOpen.with({ $0 }) { channel.close(promise: nil) } }
                return channel.eventLoop.makeCompletedFuture {
                    if isSecure {
                        let context = try NIOSSLContext(configuration: .makeClientConfiguration())
                        try channel.pipeline.syncOperations.addHandler(NIOSSLClientHandler(context: context, serverHostname: host))
                    }
                    var head = HTTPRequestHead(version: .http1_1, method: .GET, uri: url.path + (url.query.map { "?\($0)" } ?? ""))
                    head.headers.add(name: "host", value: host)
                    head.headers.add(name: "content-length", value: "0")
                    for (name, value) in headers { head.headers.add(name: name, value: value) }
                    let upgrader = NIOTypedWebSocketClientUpgrader<Channel?>(maxFrameSize: 4 << 20) { channel, _ in
                        channel.eventLoop.makeCompletedFuture {
                            try channel.pipeline.syncOperations.addHandler(NIOWebSocketFrameAggregator(minNonFinalFragmentSize: 0, maxAccumulatedFrameCount: 1000, maxAccumulatedFrameSize: 4 << 20))
                            return try Channel(wrappingChannelSynchronously: channel)
                        }
                    }
                    return try channel.pipeline.syncOperations.configureUpgradableHTTPClientPipeline(configuration: .init(upgradeConfiguration: .init(
                        upgradeRequestHead: head, upgraders: [upgrader], notUpgradingCompletionHandler: { $0.eventLoop.makeSucceededFuture(nil) }
                    )))
                }
            }
        guard let channel = try await upgrade.get() else { throw Failure(problem: "\(host) doesn't let this call be controlled") }
        isOpen.with { $0 = true }
        let (messages, take) = AsyncThrowingStream.makeStream(of: String.self)
        let (outgoing, put) = AsyncStream.makeStream(of: WebSocketFrame.self)
        @Sendable func frame(_ code: WebSocketOpcode, _ data: ByteBuffer) -> WebSocketFrame { WebSocketFrame(fin: true, opcode: code, maskKey: .random(), data: data) }
        let task = Task {
            do {
                try await channel.executeThenClose { incoming, out in
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask { for await one in outgoing { try await out.write(one) } }
                        group.addTask {
                            for try await one in incoming {
                                switch one.opcode {
                                case .text: take.yield(String(buffer: one.unmaskedData))
                                case .ping: put.yield(frame(.pong, one.unmaskedData))
                                case .connectionClose: return
                                default: break
                                }
                            }
                        }
                        try await group.next()
                        group.cancelAll()
                    }
                }
                take.finish()
            } catch { take.finish(throwing: error) }
        }
        return Phone.Line(send: { put.yield(frame(.text, ByteBuffer(string: $0))) }, messages: messages, close: { task.cancel(); await task.value })
    }
}
