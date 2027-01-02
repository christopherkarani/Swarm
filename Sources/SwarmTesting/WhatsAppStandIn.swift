import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Swarm

/// Behaves like WhatsApp in a test. It calls the bot's port on this machine, with the right signature, and calls again
/// until the bot took the message.
///
/// ```swift
/// let whatsapp = WhatsAppStandIn(port: 18080)
/// let messenger = WhatsApp(token: "t", number: "1", appSecret: "secret", verifyToken: "v", transport: whatsapp.transport)
/// let bots = Task { try await Bots(world, on: [messenger], agent: shopHelper, owner: "whatsapp:254700000001", port: 18080).run() }
/// whatsapp.says("I want my money back", from: "254700000002")
/// try await whatsapp.waits(for: "Yes", to: "254700000001")
/// ```
///
/// Use the number "1" and the app secret "secret".
public final class WhatsAppStandIn: Sendable {
    public struct Sent: Sendable, Hashable {
        public let text: String
        public let buttons: [String]
        /// The template's name, if it was one.
        public let template: String?
        let data: [String]
    }

    fileprivate struct State {
        var port: Int
        var next = 1
        var chats: [String: [Sent]] = [:]
        var files: [String: Data] = [:]
        var outage = 0
        var wrote: [String: Date] = [:]
        var typing: [String] = []
    }

    private let state: Locked<State>
    public init(port: Int) { state = Locked(State(port: port)) }
    package func moves(to port: Int) { state.with { $0.port = port } }

    // MARK: What people do

    public func says(_ text: String, from person: String, name: String = "Ada", times: Int = 1) {
        call(person, name, ["type": "text", "text": ["body": .string(text)]], times: times)
    }

    public func sends(voice: Data, from person: String, name: String = "Ada") {
        call(person, name, ["type": "audio", "audio": ["id": file(voice), "mime_type": "audio/ogg; codecs=opus", "voice": true]])
    }

    public func sends(photo: Data, saying text: String = "", from person: String, name: String = "Ada") {
        call(person, name, ["type": "image", "image": ["id": file(photo), "mime_type": "image/jpeg", "caption": .string(text)]])
    }

    /// Presses the newest button with this label. Returns false if there is none.
    @discardableResult
    public func taps(_ label: String, as person: String) -> Bool {
        guard let message = messages(to: person).last(where: { $0.buttons.contains(label) }), let index = message.buttons.firstIndex(of: label) else { return false }
        let kind = message.buttons.count > 3 ? "list_reply" : "button_reply"
        call(person, "", ["type": "interactive", "interactive": ["type": .string(kind), .init(stringLiteral: kind): ["id": .string(message.data[index]), "title": .string(label)]]])
        return true
    }

    /// The next calls of the bot fail, as when WhatsApp is away.
    public func fails(next calls: Int) { state.with { $0.outage = calls } }

    private func file(_ data: Data) -> Value {
        let id = "media\(UUID().uuidString)"
        state.with { $0.files[id] = data }
        return .string(id)
    }

    private func call(_ person: String, _ name: String, _ message: [String: Value], times: Int = 1) {
        let (id, port) = state.with { state in
            state.next += 1
            state.wrote[person] = Date()
            return ("wamid.\(state.next)", state.port)
        }
        var message = message, contact: [String: Value] = ["profile": ["name": .string(name)]]
        message["id"] = .string(id)
        // People with a username have no number here.
        if person.contains(".") {
            message["from_user_id"] = .string(person)
            contact["user_id"] = .string(person)
        } else {
            message["from"] = .string(person)
            contact["wa_id"] = .string(person)
        }
        let body = Data(Value.record(["object": "whatsapp_business_account", "entry": [["id": "0", "changes": [["field": "messages", "value": [
            "messaging_product": "whatsapp", "metadata": ["phone_number_id": "1"], "contacts": [.record(contact)], "messages": [.record(message)],
        ]]]]]]).json.utf8)
        Task {
            for _ in 0 ..< times {
                for _ in 0 ..< 100 where await !Self.post(body, port) { try? await Task.sleep(for: .milliseconds(100)) }
            }
        }
    }

    private static func post(_ body: Data, _ port: Int) async -> Bool {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/whatsapp")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("sha256=" + SHA256.hmac(Array(body), secret: Array("secret".utf8)).map { String(format: "%02x", $0) }.joined(), forHTTPHeaderField: "X-Hub-Signature-256")
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    // MARK: What the bot did

    public func messages(to person: String) -> [Sent] { state.with { $0.chats[person] ?? [] } }
    /// The messages under which it showed that it is typing.
    public var typing: [String] { state.with { $0.typing } }

    /// Waits until a message to this person has this text, or a button with it.
    public func waits(for text: String, to person: String, seconds: Double = 10) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !messages(to: person).contains(where: { $0.text.contains(text) || $0.buttons.contains(text) }) {
            guard Date() < end else { throw Failure(problem: "“\(text)” never came. \(person) got: \(messages(to: person).map(\.text))") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: The service

    public var transport: Transport {
        { request in
            let last = request.url!.lastPathComponent
            func answer(_ status: Int, _ body: Data) -> (Data, HTTPURLResponse) { (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
            if request.url!.path.hasPrefix("/file/") { return answer(200, self.state.with { $0.files[String(last.dropLast())] } ?? Data()) }
            if last.hasPrefix("media") { return answer(200, Data(#"{"url":"https://files.invalid/file/\#(last)x"}"#.utf8)) }
            let body = (try? JSONDecoder().decode(Value.self, from: request.httpBody ?? Data())) ?? .null
            let (status, reply) = self.state.with { $0.take(body) }
            return answer(status, Data(reply.json.utf8))
        }
    }
}

extension WhatsAppStandIn.State {
    fileprivate mutating func take(_ body: Value) -> (Int, Value) {
        func problem(_ code: Int, _ text: String, _ status: Int = 400) -> (Int, Value) { (status, ["error": ["code": .int(code), "message": .string(text)]]) }
        if outage > 0 { outage -= 1; return problem(2, "Service temporarily unavailable", 500) }
        if body["status"] != nil { typing.append(body["message_id"]?.text ?? ""); return (200, ["success": true]) }
        guard let person = (body["to"] ?? body["recipient"])?.text, (body["recipient"] != nil) == person.contains(".") else { return problem(100, "Invalid parameter") }
        var buttons: [String] = [], data: [String] = [], text = body["text"]?["body"]?.text ?? ""
        if let interactive = body["interactive"] {
            text = interactive["body"]?["text"]?.text ?? ""
            var rows: [Value] = []
            if case .list(let all)? = interactive["action"]?["buttons"] { rows = all.compactMap { $0["reply"] } }
            if case .list(let sections)? = interactive["action"]?["sections"] { for case .list(let all)? in sections.map({ $0["rows"] }) { rows += all } }
            buttons = rows.compactMap { $0["title"]?.text }
            data = rows.compactMap { $0["id"]?.text }
            if text.count > 1024 || text.isEmpty || buttons.contains(where: { $0.count > 24 || $0.isEmpty }) { return problem(131009, "Parameter value is not valid") }
        }
        if text.count > 4096 { return problem(131009, "Parameter value is not valid") }
        chats[person, default: []].append(.init(text: text, buttons: buttons, template: body["template"]?["name"]?.text, data: data))
        return (200, ["messages": [["id": "wamid.out"]]])
    }
}
