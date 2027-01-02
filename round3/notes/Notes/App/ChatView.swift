import NotesKit
import SwiftUI

struct ChatView: View {
    @Bindable var assistant: Assistant
    @State private var draft = ""
    @State private var showsRemembered = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(assistant.bubbles) { BubbleView(who: $0.who, text: $0.text) }
                    if assistant.isAnswering {
                        if assistant.writing.isEmpty {
                            ProgressView().frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel("The assistant is answering")
                        } else {
                            BubbleView(who: .assistant, text: assistant.writing)
                        }
                    }
                    if let why = assistant.paused {
                        HStack {
                            Text("\(why). Your message is saved.").font(.callout).foregroundStyle(.secondary)
                            Spacer()
                            Button("Try again") { Task { await assistant.goOn() } }
                        }
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .overlay {
                if assistant.bubbles.isEmpty, !assistant.isAnswering {
                    ContentUnavailableView("Ask about your notes", systemImage: "bubble.left.and.bubble.right", description: Text("Or say how you like things, such as “I like short answers”. It all stays on this device."))
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(alignment: .bottom) {
                    TextField("Message", text: $draft, axis: .vertical).lineLimit(1 ... 5).textFieldStyle(.roundedBorder).onSubmit(send)
                    Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                        .labelStyle(.iconOnly).font(.title2)
                        .disabled(assistant.isAnswering || draft.allSatisfy(\.isWhitespace))
                }
                .padding()
                .background(.bar)
            }
            .navigationTitle("Assistant")
            .toolbar {
                Button("What I remember", systemImage: "brain") { showsRemembered = true }
            }
            .sheet(isPresented: $showsRemembered) { RememberedView(assistant: assistant) }
            // While the sheet is open, it shows problems itself.
            .problemAlert(Binding(get: { showsRemembered ? nil : assistant.problem }, set: { assistant.problem = $0 }))
        }
    }

    private func send() {
        let text = draft
        guard !assistant.isAnswering, !text.allSatisfy(\.isWhitespace) else { return }
        draft = ""
        Task {
            // It comes back if it couldn't be saved, unless the person is writing something else by now.
            if await !assistant.send(text), assistant.problem != nil, draft.isEmpty { draft = text }
        }
    }
}

struct BubbleView: View {
    let who: Bubble.Who
    let text: String

    var body: some View {
        // `verbatim`, so that text from a note can't become a link.
        Text(verbatim: text)
            .textSelection(.enabled)
            .padding(10)
            .foregroundStyle(who == .person ? AnyShapeStyle(.white) : who == .problem ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .background(who == .person ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 16))
            .frame(maxWidth: .infinity, alignment: who == .person ? .trailing : .leading)
    }
}
