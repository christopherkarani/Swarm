import Foundation
import Observation
import Swarm

/// The state of one chat: the messages, the reply in progress and what to do when
/// a reply fails.
@MainActor
@Observable
public final class ChatModel {
    public struct Message: Identifiable, Equatable, Sendable {
        public enum Role: Sendable { case user, assistant }

        public let id: UUID
        public let role: Role
        public var text: String

        init(id: UUID = UUID(), role: Role, text: String) {
            self.id = id
            self.role = role
            self.text = text
        }
    }

    public private(set) var messages: [Message] = []
    public private(set) var isReplying = false
    /// Why the last message got no reply. ``retry()`` sends that message again.
    public private(set) var problem: String?

    private let session: any Session
    private let conversation: Conversation
    private var reply: Task<Void, Never>?
    private var unanswered: String?

    /// - Parameters:
    ///   - agent: The agent that answers. Several chats can share one.
    ///   - session: Where this chat is stored. Use a ``FileSession`` with an id
    ///     per chat to have the messages back after a restart.
    public init(agent: Agent, session: any Session) {
        self.session = session
        conversation = Conversation(with: agent, session: session)
    }

    /// Shows the messages of an earlier launch.
    public func load() async {
        guard messages.isEmpty, let stored = try? await session.getAllItems() else { return }
        messages = stored.compactMap { item in
            switch item.role {
            case .user: Message(role: .user, text: item.content)
            case .assistant where !item.content.isEmpty: Message(role: .assistant, text: item.content)
            default: nil
            }
        }
    }

    public func send(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isReplying else { return }
        messages.append(Message(role: .user, text: text))
        answer(text)
    }

    /// Sends the last message again after a problem.
    public func retry() {
        guard let unanswered, !isReplying else { return }
        answer(unanswered)
    }

    /// Stops the reply in progress. Call it when the user taps Stop, leaves the
    /// screen or puts the app in the background.
    public func stop() {
        reply?.cancel()
    }

    /// Waits for the reply in progress.
    public func finishReply() async {
        await reply?.value
    }

    private func answer(_ text: String) {
        isReplying = true
        problem = nil
        unanswered = text
        reply = Task {
            let id = UUID()
            do {
                for try await event in conversation.stream(text) {
                    switch event {
                    case let .output(.token(token)):
                        show(token, in: id, replacing: false)
                    case let .lifecycle(.completed(result)):
                        // The final text, also when a guardrail changed the streamed one.
                        show(result.output, in: id, replacing: true)
                    default:
                        break
                    }
                }
                try Task.checkCancellation()
                unanswered = nil
            } catch {
                messages.removeAll { $0.id == id }
                problem = explain(error)
            }
            isReplying = false
        }
    }

    private func show(_ text: String, in id: UUID, replacing: Bool) {
        if let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index].text = replacing ? text : messages[index].text + text
        } else {
            messages.append(Message(id: id, role: .assistant, text: text))
        }
    }

    private func explain(_ error: any Error) -> String {
        switch error {
        case is CancellationError, AgentError.cancelled: "The reply was stopped."
        case AgentError.timeout: "The reply took too long."
        default: error.localizedDescription
        }
    }
}
