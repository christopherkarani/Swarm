import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Swarm

/// Behaves like Telegram in a test, so a whole bot runs without a token or a network.
///
/// ```swift
/// let telegram = TelegramStandIn()
/// let bots = Task { try await Bots(world, on: [Telegram(token: "1:test", transport: telegram.transport)], agent: shopHelper, owner: "telegram:1001").run() }
/// telegram.says("I want my money back for 1182", from: 555)
/// try await telegram.waits(for: "Yes", to: 1001)
/// telegram.taps("Yes", as: 1001)
/// ```
public final class TelegramStandIn: Sendable {
    public struct Sent: Sendable, Hashable {
        public let id: Int
        /// As HTML, when the bot sent HTML.
        public internal(set) var text: String
        public internal(set) var buttons: [String]
        var data: [String]
    }

    fileprivate struct State {
        var updates: [(id: Int, body: Value)] = []
        var next = 1
        var chats: [Int: [Sent]] = [:]
        var drafts: [Int: [String]] = [:]
        var files: [String: Data] = [:]
        var outage = 0
        var repeats = 0
    }

    private let state = Locked(State())
    public init() {}

    // MARK: What people do

    public func says(_ text: String, from person: Int, name: String = "Ada") { add(person, name, ["text": .string(text)]) }
    public func sends(voice: Data, from person: Int, name: String = "Ada") { add(person, name, ["voice": ["file_id": file(voice), "mime_type": "audio/ogg"]]) }
    public func sends(photo: Data, saying text: String = "", from person: Int, name: String = "Ada") {
        add(person, name, ["photo": [["file_id": file(photo)]], "caption": .string(text)])
    }

    private func file(_ data: Data) -> Value {
        let id = UUID().uuidString
        state.with { $0.files[id] = data }
        return .string(id)
    }

    private func add(_ person: Int, _ name: String, _ body: [String: Value]) {
        state.with { state in
            var message = body
            message["message_id"] = .int(state.next)
            message["chat"] = ["id": .int(person), "type": "private"]
            message["from"] = ["id": .int(person), "first_name": .string(name)]
            state.updates.append((state.next, ["update_id": .int(state.next), "message": .record(message)]))
            state.next += 1
        }
    }

    /// Presses the newest button with this label. Returns false if there is none.
    @discardableResult
    public func taps(_ label: String, as person: Int) -> Bool {
        state.with { state in
            guard let message = state.chats[person]?.last(where: { $0.buttons.contains(label) }), let index = message.buttons.firstIndex(of: label) else { return false }
            state.updates.append((state.next, ["update_id": .int(state.next), "callback_query": [
                "id": .string("press\(state.next)"), "from": ["id": .int(person)], "data": .string(message.data[index]),
                "message": ["message_id": .int(message.id), "chat": ["id": .int(person), "type": "private"], "text": .string(message.text)],
            ]]))
            state.next += 1
            return true
        }
    }

    /// Presses stop while an answer is being written.
    public func stops(answer turn: Int, as person: Int) {
        state.with { state in
            state.updates.append((state.next, ["update_id": .int(state.next), "stopped_message_generation": ["chat": ["id": .int(person), "type": "private"], "draft_id": .int(turn)]]))
            state.next += 1
        }
    }

    // MARK: What goes wrong

    /// The next calls fail, as when Telegram is away.
    public func fails(next calls: Int) { state.with { $0.outage = calls } }
    /// The next updates are delivered again, although they were confirmed.
    public func repeats(next updates: Int) { state.with { $0.repeats = updates } }

    // MARK: What the bot did

    public func messages(to person: Int) -> [Sent] { state.with { $0.chats[person] ?? [] } }
    /// Each text that was shown while an answer was being written.
    public func drafts(to person: Int) -> [String] { state.with { $0.drafts[person] ?? [] } }

    /// Waits until a message to this person has this text, or a button with it.
    public func waits(for text: String, to person: Int, seconds: Double = 10) async throws {
        let end = Date(timeIntervalSinceNow: seconds)
        while !messages(to: person).contains(where: { $0.text.contains(text) || $0.buttons.contains(text) }) {
            guard Date() < end else { throw Failure(problem: "“\(text)” never came. \(person) got: \(messages(to: person).map(\.text))") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: The service

    public var transport: Transport {
        { request in
            let path = request.url!.path
            if let id = path.components(separatedBy: "/files/").dropFirst().first {
                return (self.state.with { $0.files[id] } ?? Data(), Self.response(request, 200))
            }
            let method = path.split(separator: "/").last.map(String.init) ?? "", body = (try? JSONDecoder().decode(Value.self, from: request.httpBody ?? Data())) ?? .null
            if method == "getUpdates" { return try await self.updates(after: Self.int(body["offset"]), request) }
            let result: Value? = self.state.with { $0.take(method, body) }
            guard let result else { return (Data(#"{"ok":false,"description":"Bad Gateway"}"#.utf8), Self.response(request, 502)) }
            return (Data(Value.record(["ok": true, "result": result]).json.utf8), Self.response(request, 200))
        }
    }

    private static func int(_ value: Value?) -> Int { if case .int(let number)? = value { number } else { 0 } }

    private func updates(after offset: Int, _ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for _ in 0 ..< 20 {
            let found = state.with { state -> [Value] in
                let from = state.repeats > 0 ? offset - state.repeats : offset
                state.repeats = 0
                return state.updates.filter { $0.id >= from }.map(\.body)
            }
            if !found.isEmpty { return (Data(Value.record(["ok": true, "result": .list(found)]).json.utf8), Self.response(request, 200)) }
            try await Task.sleep(for: .milliseconds(10))
        }
        return (Data(#"{"ok":true,"result":[]}"#.utf8), Self.response(request, 200))
    }

    private static func response(_ request: URLRequest, _ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}

extension TelegramStandIn.State {
    /// Nil stands for an outage.
    fileprivate mutating func take(_ method: String, _ body: Value) -> Value? {
        if outage > 0 { outage -= 1; return nil }
        guard case .int(let chat)? = body["chat_id"] else {
            if method == "getFile" { return ["file_path": .string("files/\(body["file_id"]?.text ?? "")")] }
            return true
        }
        switch method {
        case "sendMessage":
            var buttons: [String] = [], data: [String] = []
            if case .list(let rows)? = body["reply_markup"]?["inline_keyboard"] {
                for case .list(let row) in rows {
                    buttons += row.compactMap { $0["text"]?.text }
                    data += row.compactMap { $0["callback_data"]?.text }
                }
            }
            chats[chat, default: []].append(.init(id: next, text: body["text"]?.text ?? "", buttons: buttons, data: data))
            next += 1
            return ["message_id": .int(next - 1)]
        case "sendMessageDraft": drafts[chat, default: []].append(body["text"]?.text ?? "")
        case "editMessageText":
            if case .int(let id)? = body["message_id"], let index = chats[chat]?.firstIndex(where: { $0.id == id }) {
                chats[chat]![index].text = body["text"]?.text ?? ""
                chats[chat]![index].buttons = []
                chats[chat]![index].data = []
            }
        default: break
        }
        return true
    }
}
