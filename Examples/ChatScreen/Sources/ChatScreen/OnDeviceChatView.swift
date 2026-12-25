#if canImport(SwiftUI) && canImport(FoundationModels)
import FoundationModels
import Swarm
import SwiftUI

/// A chat with Apple's on-device model, or what to do when it isn't available.
public struct OnDeviceChatView: View {
    private let model = SystemLanguageModel.default
    @State private var chat: Result<ChatModel, any Error>

    /// - Parameter chatID: The chat to open. Use a new id for a new chat.
    public init(chatID: String) {
        _chat = State(initialValue: Result { try Self.makeChat(id: chatID) })
    }

    public var body: some View {
        // `SystemLanguageModel` is observable, so the chat appears once it's ready.
        switch model.availability {
        case .available:
            switch chat {
            case let .success(chat): ChatView(model: chat)
            case let .failure(error): unavailable("The chat didn't open", error.localizedDescription)
            }
        case .unavailable(.appleIntelligenceNotEnabled):
            unavailable("Apple Intelligence is off", "Turn it on in Settings to use the chat.")
        case .unavailable(.modelNotReady):
            unavailable("The model isn't ready", "It may still be downloading. Try again later.")
        case .unavailable:
            unavailable("This device can't run the chat", "It needs a device that supports Apple Intelligence.")
        }
    }

    private func unavailable(_ title: String, _ description: String) -> some View {
        ContentUnavailableView(title, systemImage: "bubble.left", description: SwiftUI.Text(description))
    }

    private static func makeChat(id: String) throws -> ChatModel {
        let agent = try Agent(
            "You are a friendly assistant. Answer in one or two sentences.",
            configuration: .default.name("Chat"),
            inferenceProvider: .foundationModels()
        )
        let folder = URL.applicationSupportDirectory.appending(path: "Chats")
        return ChatModel(agent: agent, session: FileSession(sessionId: id, directory: folder))
    }
}
#endif
