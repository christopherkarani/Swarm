#if canImport(SwiftUI)
import Swarm
import SwiftUI

/// A chat with one agent.
public struct ChatView: View {
    // SwiftUI's `Environment`. Swarm's own wrapper is `AgentEnvironmentValue`.
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: ChatModel
    @State private var draft = ""

    public init(model: ChatModel) {
        _model = State(initialValue: model)
    }

    public var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(model.messages) { message in
                    SwiftUI.Text(message.text)
                        .padding(10)
                        .background(.quaternary, in: .rect(cornerRadius: 12))
                        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
                }
                if let problem = model.problem {
                    SwiftUI.Text(problem).foregroundStyle(.secondary)
                    Button("Try again") { model.retry() }
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .safeAreaInset(edge: .bottom) {
            HStack {
                TextField("Message", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                if model.isReplying {
                    Button("Stop", systemImage: "stop.circle.fill") { model.stop() }
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .disabled(draft.isEmpty)
                }
            }
            .labelStyle(.iconOnly)
            .padding()
            .background(.bar)
        }
        .task { await model.load() }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            // iOS suspends the app soon after this, in the middle of the reply. Stop
            // it now, so the user finds "Try again" instead of a timeout.
            if phase == .background { model.stop() }
        }
    }

    private func send() {
        model.send(draft)
        draft = ""
    }
}
#endif
