import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Logging
import Swarm

/// A service that calls a web address of yours when something arrives.
public protocol WebMessenger: Messenger {
    /// Such as `/whatsapp`.
    var path: String { get }
    /// Answers one call. Says that it worked only after `take` returned for everything in it, so the service sends it again
    /// otherwise.
    func answer(_ request: WebRequest, _ take: @escaping @Sendable (Arrival) async throws -> Void) async -> WebReply
    /// How many hours after someone's last message they can still be written to. Nil for always.
    var hours: Double? { get }
    /// Asks someone to write first, after those hours. Returns false if that isn't set up.
    func knock(_ chat: String) async throws -> Bool
}

extension WebMessenger {
    public func receive(_ take: @escaping @Sendable (Arrival) async throws -> Void) async throws {
        // What arrives comes through `answer`, in every process.
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
}

/// WhatsApp, over Meta's Cloud API. It needs a WhatsApp Business account, and a public HTTPS address that leads to the port
/// of ``Bots``, with the path `/whatsapp`.
///
/// People can be written to only within 24 hours of their last message. Messages cost money beyond a monthly free amount,
/// and Meta allows bots that serve a business's own customers, not general assistants.
public struct WhatsApp: WebMessenger {
    public let name = "whatsapp"
    public var account: String { number }
    public let path = "/whatsapp"
    public let hours: Double? = 24
    private let token: String
    private let number: String
    private let appSecret: String
    private let verifyToken: String
    private let template: (name: String, language: String)?
    private let url: URL
    private let transport: Transport
    private let logger: Logger
    private let memory = Memory()

    /// - Parameters:
    ///   - token: A system user's access token.
    ///   - number: The phone number ID, not the phone number.
    ///   - appSecret: Of your Meta app. Calls that aren't signed with it are turned away.
    ///   - verifyToken: Any words of your own. Write the same ones where Meta asks for the address.
    ///   - template: An approved template without variables that asks someone to write, such as "There is news for
    ///     you. Reply to see it." It is sent when there is a question or an answer for someone who didn't write for 24 hours.
    public init(
        token: String, number: String, appSecret: String, verifyToken: String, template: (name: String, language: String)? = nil,
        url: URL = URL(string: "https://graph.facebook.com/v26.0")!, transport: @escaping Transport = Service.session,
        logger: Logger = Logger(label: "swarm.whatsapp")
    ) {
        self.logger = logger
        self.token = token
        self.number = number
        self.appSecret = appSecret
        self.verifyToken = verifyToken
        self.template = template
        self.url = url
        self.transport = transport
    }

    /// What doesn't have to outlive the process.
    private actor Memory {
        private var seen: [String] = []
        private var newest: [String: String] = [:]
        private var typing: [String: Date] = [:]

        func isNew(_ id: String) -> Bool { !seen.contains(id) }
        func took(_ id: String) { seen = seen.suffix(2000) + [id] }
        func arrived(_ id: String, in chat: String) { newest[chat] = id }

        /// The message to show typing under, at most every 20 seconds.
        func type(in chat: String) -> String? {
            guard let id = newest[chat], (typing[chat] ?? .distantPast).timeIntervalSinceNow < -20 else { return nil }
            typing[chat] = Date()
            return id
        }

        func typed(in chat: String) { typing[chat] = nil }
    }

    // MARK: Calls

    private func call(_ address: URL, _ body: Value?, seconds: Double = 20) async throws -> Value {
        var request = URLRequest(url: address, timeoutInterval: seconds)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.json.utf8)
        }
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport(request) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw NotDelivered.later(2, "WhatsApp can't be reached")
        }
        let reply = (try? JSONDecoder().decode(Value.self, from: data)) ?? .null
        if response.statusCode == 200 { return reply }
        let why = reply["error"]?["message"]?.text ?? "HTTP \(response.statusCode)"
        let code: Int = if case .int(let code)? = reply["error"]?["code"] { code } else { 0 }
        switch code {
        // Too many at once, to everyone or to one person.
        case 4, 80007, 130429, 131048, 131056: throw NotDelivered.later(10, why)
        // The token is wrong or ran out. Someone has to look at it.
        case 0 where response.statusCode == 401, 190: throw NotDelivered.later(60, why)
        default: throw response.statusCode >= 500 || code == 1 || code == 2 ? NotDelivered.later(2, why) : NotDelivered.never(why)
        }
    }

    private func post(_ body: [String: Value], to chat: String) async throws {
        var body = body
        body["messaging_product"] = "whatsapp"
        body["recipient_type"] = "individual"
        // People with a username have an id such as US.13491208655302741918, and maybe no number.
        body[chat.contains(".") ? "recipient" : "to"] = .string(chat)
        _ = try await call(url.appendingPathComponent("\(number)/messages"), .record(body))
    }

    private func file(_ id: String) async throws -> Data {
        guard let link = try await call(url.appendingPathComponent(id), nil)["url"]?.text, let address = URL(string: link) else { throw NotDelivered.never("no file") }
        var request = URLRequest(url: address, timeoutInterval: 60)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard response.statusCode == 200 else { throw NotDelivered.never("the file can't be read") }
        return data
    }

    // MARK: Receiving

    public func answer(_ request: WebRequest, _ take: @escaping @Sendable (Arrival) async throws -> Void) async -> WebReply {
        if request.method == "GET" {
            let isMine = request.query["hub.mode"] == "subscribe" && request.query["hub.verify_token"] == verifyToken
            return isMine ? WebReply(200, request.query["hub.challenge"] ?? "") : WebReply(403)
        }
        guard Signature.isMeta(request.headers["x-hub-signature-256"], request.body, appSecret) else { return WebReply(401) }
        guard let body = try? JSONDecoder().decode(Value.self, from: request.body) else { return WebReply(400) }
        do {
            for entry in list(body["entry"]) {
                for change in list(entry["changes"]) where change["field"]?.text == "messages" {
                    guard let value = change["value"], value["metadata"]?["phone_number_id"]?.text == number else { continue }
                    for status in list(value["statuses"]) where status["status"]?.text == "failed" {
                        // Some refusals arrive only here.
                        logger.error("WhatsApp didn't deliver a message: \(list(status["errors"]).map { $0["title"]?.text ?? $0["message"]?.text ?? "?" }.joined(separator: ", "))")
                    }
                    for message in list(value["messages"]) {
                        guard let id = message["id"]?.text, await memory.isNew(id) else { continue }
                        if let arrival = await arrival(message, id, list(value["contacts"])) { try await take(arrival) }
                        await memory.took(id)
                    }
                }
            }
            return WebReply(200)
        } catch {
            return WebReply(503)
        }
    }

    private func list(_ value: Value?) -> [Value] { if case .list(let items)? = value { items } else { [] } }

    private func arrival(_ message: Value, _ id: String, _ contacts: [Value]) async -> Arrival? {
        let sender = message["from_user_id"]?.text ?? message["from"]?.text
        let contact = contacts.first { [$0["user_id"]?.text, $0["wa_id"]?.text].contains(sender) } ?? contacts.first
        // The id stays when someone takes a username and hides the number. Groups aren't answered.
        guard message["group_id"] == nil, let person = message["from_user_id"]?.text ?? contact?["user_id"]?.text ?? message["from"]?.text else { return nil }
        let name = contact?["profile"]?["name"]?.text ?? ""
        await memory.arrived(id, in: person)
        func received(_ text: String, photo: Value? = nil, voice: Value? = nil) -> Arrival {
            .message(Received(id: id, chat: person, person: person, name: name, text: text) {
                var images: [Image] = [], note: Voice?
                if let file = photo?["id"]?.text { images = [Image(try await self.file(file), type: photo?["mime_type"]?.text ?? "image/jpeg")] }
                if let file = voice?["id"]?.text {
                    let type = voice?["mime_type"]?.text ?? "audio/ogg"
                    note = Voice(try await self.file(file), type: String(type.prefix { $0 != ";" }))
                }
                return (images, note)
            })
        }
        switch message["type"]?.text {
        case "text": return received(message["text"]?["body"]?.text ?? "")
        case "image": return received(message["image"]?["caption"]?.text ?? "", photo: message["image"])
        case "audio": return received("", voice: message["audio"])
        case "interactive":
            guard let pressed = message["interactive"]?["button_reply"] ?? message["interactive"]?["list_reply"], let data = pressed["id"]?.text else { return nil }
            return .press(Press(id: id, chat: person, person: person, data: data, message: message["context"]?["id"]?.text ?? "", text: ""))
        // The button of the template.
        case "button": return received(message["button"]?["text"]?.text ?? "")
        // Nothing was asked.
        case "reaction", "system": return nil
        default: return received("(Sent something that can't be read here)")
        }
    }

    // MARK: Sending

    public func send(_ text: String, to chat: String, buttons: [[Button]]) async throws {
        await memory.typed(in: chat)
        let all = buttons.flatMap(\.self)
        var parts = Telegram.parts(Self.formatted(text))
        // Text with buttons is short.
        let last = all.isEmpty ? nil : parts.last.map { $0.count <= 1000 ? $0 : "👇" }
        if let last, parts.last == last { parts.removeLast() }
        for part in parts { try await post(["type": "text", "text": ["body": .string(part), "preview_url": false]], to: chat) }
        guard let last else { return }
        let action: Value = all.count <= 3
            ? ["buttons": .list(all.map { ["type": "reply", "reply": ["id": .string($0.data), "title": .string(String($0.label.prefix(20)))]] })]
            : ["button": "…", "sections": [["rows": .list(all.prefix(10).map { ["id": .string($0.data), "title": .string(String($0.label.prefix(24)))] })]]]
        try await post(["type": "interactive", "interactive": ["type": all.count <= 3 ? "button" : "list", "body": ["text": .string(last)], "action": action]], to: chat)
    }

    public func preview(_ text: String?, in chat: String, turn: Int) async {
        // There is no way to show the text itself before it is done.
        guard text != nil, let id = await memory.type(in: chat) else { return }
        _ = try? await call(url.appendingPathComponent("\(number)/messages"), [
            "messaging_product": "whatsapp", "status": "read", "message_id": .string(id), "typing_indicator": ["type": "text"],
        ], seconds: 5)
    }

    public func settle(_ press: Press, showing text: String) async {
        // Messages can't be changed, so this is a new one.
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { try? await send(text, to: press.chat, buttons: []) }
    }

    public func knock(_ chat: String) async throws -> Bool {
        guard let template else { return false }
        try await post(["type": "template", "template": ["name": .string(template.name), "language": ["code": .string(template.language)]]], to: chat)
        return true
    }

    /// WhatsApp has one star where Markdown has two, and no titles or named links.
    static func formatted(_ text: String) -> String {
        text.replacing(/(?m)^#+ +(.+)$/) { "*\($0.output.1)*" }
            .replacing(/\*\*([^*\n]+)\*\*/) { "*\($0.output.1)*" }
            .replacing(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/) { "\($0.output.1): \($0.output.2)" }
    }
}
