import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Swarm

/// Ordinary HTTP calls, without a model.
public enum Service {
    public static let session: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }
}

/// Telegram, over its Bot API. Get a token from @BotFather. It needs no public web address.
///
/// Only private chats are answered. A bot has one process that receives: start a second one, and it waits its turn.
public struct Telegram: Messenger {
    public let name = "telegram"
    public var account: String { String(token.prefix { $0 != ":" }) }
    private let token: String
    private let url: URL
    private let transport: Transport
    private let waitSeconds: Int
    private let drafts = Drafts()

    /// - Parameters:
    ///   - url: For a Bot API server of your own.
    ///   - transport: Replace it in tests, such as with a `TelegramStandIn`.
    public init(token: String, url: URL = URL(string: "https://api.telegram.org")!, transport: @escaping Transport = Service.session) {
        self.init(token: token, url: url, waitSeconds: 25, transport: transport)
    }

    package init(token: String, url: URL = URL(string: "https://api.telegram.org")!, waitSeconds: Int, transport: @escaping Transport = Service.session) {
        self.token = token
        self.url = url
        self.waitSeconds = waitSeconds
        self.transport = transport
    }

    // MARK: Calls

    private struct Refused: Error {
        let status: Int
        let why: String
        let after: Double?
    }

    /// The address holds the token, so it is never put in an error.
    private func call(_ method: String, _ body: Value, seconds: Double = 20) async throws -> Value {
        var request = URLRequest(url: url.appendingPathComponent("bot\(token)/\(method)"), timeoutInterval: seconds)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.json.utf8)
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport(request) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Refused(status: 0, why: "Telegram can't be reached", after: nil)
        }
        let reply = try? JSONDecoder().decode(Value.self, from: data)
        guard response.statusCode == 200, let result = reply?["result"] else {
            throw Refused(status: response.statusCode, why: reply?["description"]?.text ?? "HTTP \(response.statusCode)", after: reply?["parameters"]?["retry_after"]?.double)
        }
        return result
    }

    private func file(_ id: String) async throws -> Data {
        guard let path = try await call("getFile", ["file_id": .string(id)])["file_path"]?.text else { throw Refused(status: 404, why: "no file", after: nil) }
        let (data, response) = try await transport(URLRequest(url: url.appendingPathComponent("file/bot\(token)/\(path)"), timeoutInterval: 60))
        guard response.statusCode == 200 else { throw Refused(status: response.statusCode, why: "the file can't be read", after: nil) }
        return data
    }

    // MARK: Receiving

    public func receive(_ take: @escaping @Sendable (Arrival) async throws -> Void) async throws {
        let wanted: Value = ["message", "callback_query", "stopped_message_generation"]
        var offset = 0, trouble = 0
        _ = try? await call("setMyCommands", ["commands": [["command": "start", "description": "Say hello"], ["command": "delete", "description": "Delete my data"]]])
        while true {
            try Task.checkCancellation()
            do {
                let updates = try await call("getUpdates", ["offset": .int(offset), "timeout": .int(waitSeconds), "allowed_updates": wanted], seconds: Double(waitSeconds + 15))
                trouble = 0
                guard case .list(let all) = updates else { continue }
                for update in all {
                    if let arrival = arrival(update) { try await take(arrival) }
                    // Telegram drops it when it next hears this number.
                    if case .int(let id)? = update["update_id"] { offset = id + 1 }
                }
            } catch let refused as Refused {
                if refused.status == 401 || refused.status == 404 { throw Failure(problem: "Telegram doesn't know this token", fix: "Copy it again from @BotFather") }
                // 409 means that an old process is still receiving.
                trouble += 1
                try await Task.sleep(for: .seconds(refused.after ?? min(30, pow(2, Double(trouble)) / 4)))
            }
        }
    }

    private func arrival(_ update: Value) -> Arrival? {
        func chat(_ value: Value?) -> String? { value?["type"]?.text == "private" ? value?["id"]?.text : nil }
        if let message = update["message"] {
            guard let chat = chat(message["chat"]), let person = message["from"]?["id"]?.text, let id = message["message_id"]?.text else { return nil }
            let photo: Value? = if case .list(let sizes)? = message["photo"] { sizes.last } else { nil }
            let voice = message["voice"] ?? message["audio"]
            let text = (message["text"] ?? message["caption"])?.text ?? ""
            guard !text.isEmpty || photo != nil || voice != nil else {
                return .message(Received(id: id, chat: chat, person: person, name: name(message["from"]), text: "(Sent something that can't be read here)") { ([], nil) })
            }
            return .message(Received(id: id, chat: chat, person: person, name: name(message["from"]), text: text) {
                var images: [Image] = [], note: Voice?
                if let id = photo?["file_id"]?.text { images = [Image(try await file(id), type: "image/jpeg")] }
                if let id = voice?["file_id"]?.text { note = Voice(try await file(id), type: voice?["mime_type"]?.text ?? "audio/ogg") }
                return (images, note)
            })
        }
        if let press = update["callback_query"] {
            guard let id = press["id"]?.text, let chat = chat(press["message"]?["chat"]), let person = press["from"]?["id"]?.text, let data = press["data"]?.text else { return nil }
            return .press(Press(id: id, chat: chat, person: person, data: data, message: press["message"]?["message_id"]?.text ?? "", text: press["message"]?["text"]?.text ?? ""))
        }
        if let stop = update["stopped_message_generation"], let chat = chat(stop["chat"]), case .int(let turn)? = stop["draft_id"] { return .stop(chat: chat, turn: turn) }
        return nil
    }

    private func name(_ person: Value?) -> String {
        [person?["first_name"], person?["last_name"]].compactMap { $0?.text }.joined(separator: " ")
    }

    // MARK: Sending

    public func send(_ text: String, to chat: String, buttons: [[Button]]) async throws {
        let parts = Self.parts(text)
        for (index, part) in parts.enumerated() {
            var body: [String: Value] = ["chat_id": Self.id(chat), "text": .string(Markup.html(part)), "parse_mode": "HTML", "link_preview_options": ["is_disabled": true]]
            if index == parts.count - 1, !buttons.isEmpty { body["reply_markup"] = Self.keyboard(buttons) }
            do {
                try await deliver("sendMessage", body)
            } catch NotDelivered.never(let why) where why.contains("parse") {
                body["text"] = .string(part)
                body["parse_mode"] = nil
                try await deliver("sendMessage", body)
            }
        }
    }

    private func deliver(_ method: String, _ body: [String: Value]) async throws {
        do {
            _ = try await call(method, .record(body))
        } catch let refused as Refused {
            switch refused.status {
            case 400, 403, 404, 413: throw NotDelivered.never(refused.why)
            case 401: throw NotDelivered.later(60, refused.why)
            default: throw NotDelivered.later(refused.after ?? 2, refused.why)
            }
        }
    }

    public func preview(_ text: String?, in chat: String, turn: Int) async {
        await drafts.show(text, chat) { text in
            // Telegram shows "Thinking…" for an empty one.
            _ = try? await call("sendMessageDraft", [
                "chat_id": Self.id(chat), "draft_id": .int(turn), "text": .string(String(Markup.plain(text).prefix(4000))), "can_stop": true, "keep_on_stop": true,
            ], seconds: 5)
        }
    }

    public func settle(_ press: Press, showing text: String) async {
        _ = try? await call("answerCallbackQuery", ["callback_query_id": .string(press.id)])
        _ = try? await call("editMessageText", ["chat_id": Self.id(press.chat), "message_id": Self.id(press.message), "text": .string(String(text.prefix(4000)))])
    }

    private static func id(_ text: String) -> Value { Int(text).map(Value.int) ?? .string(text) }

    private static func keyboard(_ buttons: [[Button]]) -> Value {
        ["inline_keyboard": .list(buttons.map { .list($0.map { ["text": .string($0.label), "callback_data": .string($0.data)] }) })]
    }

    /// Telegram takes 4,096 letters at once. This cuts at the end of a paragraph or a line.
    static func parts(_ text: String, most: Int = 3500) -> [String] {
        var rest = text[...], parts: [String] = []
        while rest.count > most {
            let head = rest.prefix(most)
            let end = head.range(of: "\n\n", options: .backwards)?.lowerBound ?? head.lastIndex(of: "\n") ?? head.lastIndex(of: " ") ?? head.endIndex
            let cut = end > rest.startIndex ? end : head.endIndex
            parts.append(String(rest[..<cut]))
            rest = rest[cut...].drop { $0.isWhitespace }
        }
        if !rest.isEmpty || parts.isEmpty { parts.append(rest.isEmpty ? "…" : String(rest)) }
        return parts
    }
}

/// Sends at most one draft a second for each chat, and none after the answer itself.
private actor Drafts {
    private var newest: [String: String] = [:]
    private var working: [String: Task<Void, Never>] = [:]

    func show(_ text: String?, _ chat: String, _ send: @escaping @Sendable (String) async -> Void) async {
        newest[chat] = text
        guard text != nil else {
            // Waits for one that is on its way, or it would show up after the answer.
            let last = working.removeValue(forKey: chat)
            last?.cancel()
            await last?.value
            return
        }
        guard working[chat] == nil else { return }
        working[chat] = Task {
            var shown: String?
            while !Task.isCancelled, let text = newest[chat], text != shown {
                shown = text
                await send(text)
                try? await Task.sleep(for: .seconds(1))
            }
            if !Task.isCancelled { working[chat] = nil }
        }
    }
}

/// Models write a little Markdown. Telegram wants HTML.
enum Markup {
    static func html(_ text: String) -> String {
        var result: [String] = [], code: [Substring]?
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("```") {
                if let lines = code { result.append("<pre>\(escape(lines.joined(separator: "\n")))</pre>"); code = nil } else { code = [] }
                continue
            }
            if code != nil { code!.append(line); continue }
            let isTitle = line.hasPrefix("#") && line.drop { $0 == "#" }.hasPrefix(" ")
            let words = inline(isTitle ? String(line.drop { $0 == "#" || $0 == " " }) : String(line))
            result.append(isTitle ? "<b>\(words)</b>" : words)
        }
        if let code { result.append("<pre>\(escape(code.joined(separator: "\n")))</pre>") }
        return result.joined(separator: "\n")
    }

    static func plain(_ text: String) -> String { text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "```", with: "") }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func inline(_ line: String) -> String {
        // Code first, so that nothing inside it is changed.
        line.components(separatedBy: "`").enumerated().map { index, part in
            let isLastOpen = index % 2 == 1 && index == line.components(separatedBy: "`").count - 1
            if isLastOpen { return "`" + escape(part) }
            if index % 2 == 1 { return "<code>\(escape(part))</code>" }
            var text = escape(part)
            text = text.replacing(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/) { "<a href=\"\($0.output.2)\">\($0.output.1)</a>" }
            return text.replacing(/\*\*([^*]+)\*\*/) { "<b>\($0.output.1)</b>" }
        }.joined()
    }
}

extension Value {
    var double: Double? {
        switch self {
        case .int(let number): Double(number)
        case .number(let number): number
        default: nil
        }
    }
}
