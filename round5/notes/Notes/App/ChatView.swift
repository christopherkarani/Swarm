import NotesKit
import SwiftUI

struct ChatView: View {
    @Bindable var screen: ChatScreen
    @State private var text = ""
    @State private var showsMemory = false
    @State private var asksToClear = false

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(screen.bubbles) { BubbleView(who: $0.who, text: $0.text) }
                    switch screen.phase {
                    case .idle: EmptyView()
                    case .answering(let soFar):
                        if soFar.isEmpty {
                            ProgressView().frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            BubbleView(who: .assistant, text: soFar)
                        }
                    case .paused(let why):
                        HStack {
                            Text("\(why). Everything is saved.").font(.footnote).foregroundStyle(.secondary)
                            Spacer()
                            Button("Go on") { screen.goOn() }
                        }
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .overlay {
                if screen.bubbles.isEmpty, screen.phase == .idle {
                    ContentUnavailableView("Ask about your notes", systemImage: "text.magnifyingglass", description: Text("You can also say how you like your answers. Everything stays on this device."))
                }
            }
            .safeAreaInset(edge: .bottom) { field }
            .navigationTitle("Assistant")
            .toolbar {
                ToolbarItem { Button("What I remember", systemImage: "brain") { showsMemory = true } }
                ToolbarItem {
                    Button("Clear the chat", systemImage: "trash") { asksToClear = true }
                        .disabled(!screen.canDelete || screen.bubbles.isEmpty)
                        .confirmationDialog("Clear the chat?", isPresented: $asksToClear, titleVisibility: .visible) {
                            Button("Clear the chat", role: .destructive) { Task { await screen.clearChat() } }
                        } message: {
                            Text("What the assistant remembers about you stays.")
                        }
                }
            }
            .sheet(isPresented: $showsMemory) { MemoryView(screen: screen) }
            // The sheet shows its own.
            .problemAlert(screen, isActive: !showsMemory)
        }
    }

    private var field: some View {
        HStack(alignment: .bottom) {
            TextField("Message", text: $text, axis: .vertical).lineLimit(1 ... 5).textFieldStyle(.roundedBorder)
            Button("Send", systemImage: "arrow.up.circle.fill") { if screen.send(text) { text = "" } }
                .labelStyle(.iconOnly)
                .font(.title)
                .disabled(screen.isAnswering || text.allSatisfy(\.isWhitespace))
        }
        .padding()
        .background(.bar)
    }
}

private struct BubbleView: View {
    let who: ChatScreen.Bubble.Who
    let text: String

    var body: some View {
        Text(text)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .foregroundStyle(who == .person ? AnyShapeStyle(.white) : who == .problem ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .background(who == .person ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: RoundedRectangle(cornerRadius: 18))
            .frame(maxWidth: .infinity, alignment: who == .person ? .trailing : .leading)
            .accessibilityLabel(who == .person ? "You: \(text)" : "Assistant: \(text)")
    }
}

extension View {
    func problemAlert(_ screen: ChatScreen, isActive: Bool) -> some View {
        alert("Please note", isPresented: Binding { isActive && screen.problem != nil } set: { if !$0, isActive { screen.problem = nil } }) {
            Button("OK") {}
        } message: {
            Text(screen.problem ?? "")
        }
    }
}
