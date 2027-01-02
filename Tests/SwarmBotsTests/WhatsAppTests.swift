import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Logging
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOWebSocket
@testable import Swarm
@testable import SwarmBots
import SwarmTesting
import Testing

private let refund = Tool<Refund, Nothing>("refund", "Pays an order back.", does: .changes, sends: .nowhere)
private let helper = #Agent("shop_helper") { (message: Message) in try await reply("Help.", to: message, with: [refund]) }
private let model = Scripted { request in
    let text = request.about?["text"]?.text ?? ""
    if text.contains("money back"), request.turns.isEmpty { return .call(refund, Refund(order: "1182", cents: 2000)) }
    return .answer(request.turns.isEmpty ? "You said \(text)" : "Your money is **on its way**")
}

@Suite struct WhatsAppTests {
    private let service = WhatsAppStandIn(port: 1)
    private let log = ToolLog()
    private let ada = "254700000002", boss = "254700000001"

    private func with(_ world: World, template: (String, String)? = nil, phone: Phone? = nil, _ body: (Int) async throws -> Void) async throws {
        let messenger = WhatsApp(token: "t", number: "1", appSecret: "secret", verifyToken: "v", template: template.map { (name: $0.0, language: $0.1) }, transport: service.transport)
        let (ports, found) = AsyncStream.makeStream(of: Int.self)
        let bots = Bots(
            world, on: [messenger], agent: helper, owner: Person("whatsapp:\(boss)"), phone: phone, listening: Listening { String(decoding: $0.data, as: UTF8.self) + " " + $0.type },
            port: 0, leaseSeconds: 1, checkingEvery: 0.02, listeningOn: { found.yield($0) }
        )
        let running = Task { do { try await bots.run() } catch is CancellationError {} catch { Issue.record("The bot ended: \(error)"); found.finish() } }
        defer { running.cancel() }
        guard let port = await ports.first(where: { _ in true }) else { return }
        service.moves(to: port)
        try await body(port)
        running.cancel()
        await running.value
    }

    private func world(_ store: any RunStore = MemoryStore()) -> World { World("shop", models: [.standard: model], store: store).faking(refund, log) }

    @Test(.timeLimit(.minutes(1))) func answersAndAsksTheOwner() async throws {
        try await with(world()) { _ in
            service.says("hi", from: boss, name: "Boss")
            try await service.waits(for: "You said hi", to: boss)
            service.fails(next: 1)
            // Delivered three times, and answered once.
            service.says("hello", from: ada, times: 3)
            try await service.waits(for: "You said hello", to: ada)
            service.says("I want my money back", from: ada)
            try await service.waits(for: "Yes", to: boss)
            #expect(service.messages(to: boss).last?.buttons == ["Yes", "No", "Answer myself"])
            service.taps("Yes", as: boss)
            try await service.waits(for: "Your money is *on its way*", to: ada)
            try await service.waits(for: "✔ Yes", to: boss)
            #expect(await log.inputs(of: refund).count == 1)
            #expect(service.messages(to: ada).filter { $0.text == "You said hello" }.count == 1)
            #expect(!service.typing.isEmpty)
        }
    }

    @Test(.timeLimit(.minutes(1))) func anOwnerWhoWasAwayIsAskedLater() async throws {
        try await with(world(), template: ("needs_you", "en")) { _ in
            service.says("I want my money back", from: "US.13491208655302741918")
            try await wait { service.messages(to: boss).last?.template == "needs_you" }
            service.says("ok", from: boss, name: "Boss")
            try await service.waits(for: "Yes", to: boss)
            service.taps("Yes", as: boss)
            try await service.waits(for: "on its way", to: "US.13491208655302741918")
            #expect(service.messages(to: boss).filter { $0.buttons.contains("Yes") }.count == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func anAnswerWaitsUntilThePersonWrites() async throws {
        let clock = Locked(Date(timeIntervalSinceNow: -30 * 3600))
        var world = world()
        world.now = { clock.with { $0 } }
        try await with(world, template: ("news", "en")) { _ in
            service.says("hi", from: boss, name: "Boss")
            service.says("I want my money back", from: ada)
            try await service.waits(for: "Yes", to: boss)
            try await service.waits(for: "asked", to: ada)
            clock.with { $0 = Date() }
            service.taps("Yes", as: boss)
            try await wait { service.messages(to: ada).last?.template == "news" }
            try await Task.sleep(for: .milliseconds(200))
            #expect(!service.messages(to: ada).contains { $0.text.contains("on its way") })
            service.says("yes?", from: ada)
            try await service.waits(for: "on its way", to: ada)
            #expect(service.messages(to: ada).filter { $0.template != nil }.count == 1)
        }
    }

    @Test(.timeLimit(.minutes(1))) func readsVoiceAndTurnsStrangersAway() async throws {
        try await with(world()) { port in
            service.sends(voice: Data("open today".utf8), from: ada)
            try await service.waits(for: "You said open today audio/ogg", to: ada)
            func status(_ path: String, _ body: String?) async throws -> (Int, String) {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
                if let body { request.httpMethod = "POST"; request.httpBody = Data(body.utf8); request.setValue("sha256=00", forHTTPHeaderField: "X-Hub-Signature-256") }
                let (data, response) = try await URLSession.shared.data(for: request)
                return ((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))
            }
            #expect(try await status("/whatsapp", "{}") == (401, ""))
            #expect(try await status("/whatsapp?hub.mode=subscribe&hub.verify_token=v&hub.challenge=42", nil) == (200, "42"))
            #expect(try await status("/whatsapp?hub.mode=subscribe&hub.verify_token=x&hub.challenge=42", nil).0 == 403)
            #expect(try await status("/health", nil) == (200, "ok"))
            #expect(try await status("/else", nil).0 == 404)
        }
    }

    @Test(.timeLimit(.minutes(1))) func aPhoneCallAsksTheAgent() async throws {
        let calls = Locked<[(String, Value)]>([]), sent = Locked<[Value]>([])
        let (events, send) = AsyncThrowingStream.makeStream(of: String.self)
        let phone = Phone(openAIKey: "k", webhookSecret: "whsec_" + Data("shh".utf8).base64EncodedString(), about: "You answer for a shop.", url: URL(string: "https://voice.invalid/v1")!, transport: { request in
            try calls.with { $0.append((request.url!.path, try JSONDecoder().decode(Value.self, from: request.httpBody!))) }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, connect: { url, headers in
            #expect(url.absoluteString == "wss://voice.invalid/v1/live/sessions/live_1/attach" && headers["Authorization"] == "Bearer k")
            return Phone.Line(send: { text in try sent.with { $0.append(try JSONDecoder().decode(Value.self, from: Data(text.utf8))) } }, messages: events, close: {})
        })
        func says(_ text: String, as id: String, isCaller: Bool = true) {
            send.yield(#"{"type":"session.\#(isCaller ? "input" : "output")_transcript.delta","event_id":"\#(id)","delta":"\#(text)"}"#)
        }
        func delegates(_ id: String) { send.yield(#"{"type":"session.delegation.created","event_id":"e\#(id)","delegation":{"id":"\#(id)","type":"delegation","target":"client"}}"#) }

        try await with(world(), phone: phone) { port in
            service.says("hi", from: boss, name: "Boss")
            try await service.waits(for: "You said hi", to: boss)
            let body = Data(#"{"type":"live.transport.incoming","data":{"type":"sip","session_id":"live_1","sip_headers":[{"name":"From","value":"\"Ada\" <sip:+14155550123@sip.example.com>"}]}}"#.utf8)
            let time = "\(Int(Date().timeIntervalSince1970))"
            func ring(_ signature: String) async throws -> Int {
                var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/phone")!)
                request.httpMethod = "POST"
                request.httpBody = body
                for (name, value) in ["webhook-id": "w1", "webhook-timestamp": time, "webhook-signature": signature] { request.setValue(value, forHTTPHeaderField: name) }
                return (try await URLSession.shared.data(for: request).1 as! HTTPURLResponse).statusCode
            }
            let right = "v1," + Signature.hmac(Data("w1.\(time).".utf8) + body, Data("shh".utf8)).base64EncodedString()
            #expect(try await ring("v1,AAAA") == 401)
            #expect(try await ring(right) == 200)
            // Delivered twice.
            #expect(try await ring(right) == 200)
            #expect(calls.with { $0.map(\.0) } == ["/v1/live/sessions/live_1/accept"])
            #expect(calls.with { $0[0].1["session"]?["delegation"]?["type"]?.text } == "client")

            says("Where is my ", as: "1")
            says("order?", as: "2")
            says("order?", as: "2")
            delegates("d1")
            try await wait { sent.with { $0.last?["content"]?.text } == "You said Where is my order?" }
            #expect(sent.with { $0.last?["delegation_id"]?.text } == "d1")
            says("Which one?", as: "3", isCaller: false)
            says("1182", as: "4")
            delegates("d2")
            try await wait { sent.with { $0.last?["content"]?.text } == "You said You, on the phone: Which one?\nCaller: 1182" }
            says("I want my money back", as: "5")
            delegates("d3")
            try await wait { sent.with { $0.last?["content"]?.text.contains("approval") } == true }
            try await service.waits(for: "Yes", to: boss)
            #expect(service.messages(to: boss).last?.text.contains("+14155550123 wants this") == true)
            send.finish()
        }
    }

    @Test(.timeLimit(.minutes(1))) func controlsACallOverAWebSocket() async throws {
        /// Says everything back, then closes.
        final class Echo: ChannelInboundHandler {
            typealias InboundIn = WebSocketFrame
            typealias OutboundOut = WebSocketFrame
            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                let frame = unwrapInboundIn(data)
                guard frame.opcode == .text else { return }
                let text = String(buffer: frame.unmaskedData)
                if text == "bye" { return context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .connectionClose, data: ByteBuffer())), promise: nil) }
                // In two pieces, with a ping between them.
                context.write(wrapOutboundOut(WebSocketFrame(fin: false, opcode: .text, data: ByteBuffer(string: "You said "))), promise: nil)
                context.write(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .ping, data: ByteBuffer())), promise: nil)
                context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .continuation, data: ByteBuffer(string: text))), promise: nil)
            }
        }
        let paths = Locked<[String]>([])
        let server = try await ServerBootstrap(group: .singletonMultiThreadedEventLoopGroup).childChannelInitializer { channel in
            channel.eventLoop.makeCompletedFuture {
                let upgrader = NIOWebSocketServerUpgrader(
                    shouldUpgrade: { channel, head in
                        paths.with { $0.append(head.uri + " " + (head.headers.first(name: "authorization") ?? "")) }
                        return channel.eventLoop.makeSucceededFuture(head.uri == "/no" ? nil : [:])
                    },
                    upgradePipelineHandler: { channel, _ in channel.eventLoop.makeCompletedFuture { try channel.pipeline.syncOperations.addHandler(Echo()) } }
                )
                try channel.pipeline.syncOperations.configureHTTPServerPipeline(withServerUpgrade: (upgraders: [upgrader], completionHandler: { _ in }))
            }
        }.bind(host: "127.0.0.1", port: 0).get()
        let port = server.localAddress!.port!
        let line = try await WebSocket.connect(URL(string: "ws://127.0.0.1:\(port)/attach")!, ["Authorization": "Bearer k"])
        try await line.send("hi")
        var heard: [String] = []
        for try await text in line.messages {
            heard.append(text)
            try await line.send("bye")
        }
        await line.close()
        #expect(heard == ["You said hi"] && paths.with { $0 } == ["/attach Bearer k"])
        // One that is hung up from this side.
        let other = try await WebSocket.connect(URL(string: "ws://127.0.0.1:\(port)/attach")!, [:])
        await other.close()
        // One that never answers.
        await #expect(throws: (any Error).self) { try await WebSocket.open(URL(string: "ws://127.0.0.1:\(port)/no")!, [:], seconds: 1) }
        try await server.close()
        await #expect(throws: (any Error).self) { try await WebSocket.connect(URL(string: "ws://127.0.0.1:\(port)/attach")!, [:]) }
    }

    private func wait(_ done: () -> Bool) async throws {
        for _ in 0 ..< 1000 where !done() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(done())
    }

    @Test func signsLikeTheStandard() {
        // RFC 4231, test case 2.
        #expect(Signature.hmac(Data("what do ya want for nothing?".utf8), Data("Jefe".utf8)).map { String(format: "%02x", $0) }.joined() == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        #expect(Phone.number("<sip:anonymous@anonymous.invalid>") == nil)
        #expect(WhatsApp.formatted("# Hi\n**a** [x](https://e.com)") == "*Hi*\n*a* x: https://e.com")
    }
}
