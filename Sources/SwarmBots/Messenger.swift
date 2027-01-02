import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Swarm

/// A messaging service that people write to a bot on, such as ``Telegram``.
public protocol Messenger: Sendable {
    /// Lowercase, such as `telegram`. Chats and people are called `telegram:1001`.
    var name: String { get }
    /// Tells different bots on the same service apart.
    var account: String { get }
    /// Receives until the task is cancelled. Each thing that arrives goes to `take`, and the service is told that it
    /// arrived only after `take` returns, so that nothing is lost when the process dies.
    func receive(_ take: @escaping @Sendable (Arrival) async throws -> Void) async throws
    /// Sends one message. Throws a ``NotDelivered``.
    func send(_ text: String, to chat: String, buttons: [[Button]]) async throws
    /// Shows what is being written. Nil once the answer is there. It may do nothing.
    func preview(_ text: String?, in chat: String, turn: Int) async
    /// Ends the press of a button, and puts `text` in place of the message that had it.
    func settle(_ press: Press, showing text: String) async
}

public struct Button: Sendable, Hashable {
    public let label: String
    /// At most 64 letters.
    public let data: String
}

/// Something a person did.
public enum Arrival: Sendable {
    case message(Received)
    case press(Press)
    /// The person doesn't want the rest of an answer.
    case stop(chat: String, turn: Int)
}

public struct Received: Sendable {
    /// The service's own id for it, the same each time it is delivered.
    public let id: String
    public let chat: String
    public let person: String
    /// What the person is called.
    public let name: String
    public let text: String
    /// Gets pictures and a voice note. Called once, before the message is saved.
    public let load: @Sendable () async throws -> (images: [Image], voice: Voice?)

    public init(id: String, chat: String, person: String, name: String, text: String, load: @escaping @Sendable () async throws -> (images: [Image], voice: Voice?)) {
        self.id = id
        self.chat = chat
        self.person = person
        self.name = name
        self.text = text
        self.load = load
    }
}

public struct Press: Sendable {
    public let id: String
    public let chat: String
    public let person: String
    public let data: String
    /// The message with the button, and what it says.
    public let message: String
    public let text: String

    public init(id: String, chat: String, person: String, data: String, message: String, text: String) {
        self.id = id
        self.chat = chat
        self.person = person
        self.data = data
        self.message = message
        self.text = text
    }
}

public struct Voice: Sendable {
    public let data: Data
    /// Such as `audio/ogg`.
    public let type: String
    public init(_ data: Data, type: String) {
        self.data = data
        self.type = type
    }
}

/// Why the service didn't take a message.
public enum NotDelivered: Error, Sendable, Hashable {
    /// Worth another try after some seconds.
    case later(Double, String)
    /// The person blocked the bot, or the chat is gone.
    case never(String)
}

/// Writes down what a voice note says.
public struct Listening: Sendable {
    let words: @Sendable (Voice) async throws -> String
    /// For a model of your own, such as one on the server.
    public init(_ words: @escaping @Sendable (Voice) async throws -> String) { self.words = words }

    /// OpenAI, or a service or local server that works like it.
    public static func openAI(apiKey: String, model: String = "gpt-4o-mini-transcribe", url: URL = URL(string: "https://api.openai.com/v1/audio/transcriptions")!, transport: @escaping Transport = Service.session) -> Listening {
        Listening { voice in
            let mark = "swarm-\(UUID().uuidString)", ending = voice.type.split(separator: "/").last ?? "ogg"
            var body = Data("--\(mark)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n".utf8)
            body += Data("--\(mark)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"voice.\(ending)\"\r\nContent-Type: \(voice.type)\r\n\r\n".utf8)
            body += voice.data + Data("\r\n--\(mark)--\r\n".utf8)
            var request = URLRequest(url: url, timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("multipart/form-data; boundary=\(mark)", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            let (data, response) = try await transport(request)
            guard response.statusCode == 200, let text = (try? JSONDecoder().decode(Value.self, from: data))?["text"]?.text else {
                throw Failure(problem: "The voice note couldn't be written down: HTTP \(response.statusCode)")
            }
            return text
        }
    }
}
