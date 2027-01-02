import Foundation

/// What a person wrote in a chat. An agent that takes one can sit behind an app, a bot or a voice call.
public struct Message: Generable {
    public let text: String
    public let images: [Image]?

    public init(_ text: String, images: [Image] = []) {
        self.text = text
        self.images = images.isEmpty ? nil : images
    }

    public static var shape: Shape {
        .record("Message", about: "", [.init("text", "What the person wrote.", .text), .init("images", "", .optional(.list(.image)))])
    }

    /// Several messages that arrived together, as one.
    static func joined(_ messages: [Message]) -> Message {
        Message(messages.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n"), images: messages.flatMap { $0.images ?? [] })
    }
}

/// One thing that was said earlier, as a model sees it.
public struct Said: Codable, Sendable, Hashable {
    public enum Who: String, Codable, Sendable {
        case person, agent
        /// Something that happened, such as a question that is still open.
        case note
    }

    public let who: Who
    public let text: String
    public init(_ who: Who, _ text: String) {
        self.who = who
        self.text = text
    }
}
