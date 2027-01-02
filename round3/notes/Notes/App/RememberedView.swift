import NotesKit
import SwiftUI

/// Everything the assistant remembers, to look at, correct and delete.
struct RememberedView: View {
    @Bindable var assistant: Assistant
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Preference?
    @State private var clears: Clearing?

    private enum Clearing { case chat, everything }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(assistant.known) { one in
                        NavigationLink(value: one) {
                            VStack(alignment: .leading) {
                                Text(verbatim: one.topic).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim: one.wish)
                            }
                        }
                        .swipeActions { Button("Delete") { deleting = one }.tint(.red) }
                        .contextMenu { Button("Delete", systemImage: "trash") { deleting = one } }
                    }
                    if assistant.known.isEmpty { Text("Nothing yet. Tell the assistant how you like things.").foregroundStyle(.secondary) }
                    if assistant.isLearning { HStack { ProgressView(); Text("Reading what you said last").foregroundStyle(.secondary) } }
                } footer: {
                    Text("Only what you say yourself in the chat is remembered, never what a note says. It stays on this device. Tap to correct.")
                }
                Section {
                    Button("Clear the chat") { clears = .chat }
                    Button("Delete the chat and everything remembered", role: .destructive) { clears = .everything }
                }
            }
            .navigationTitle("What I remember")
            .navigationDestination(for: Preference.self) { PreferenceEditor(old: $0, assistant: assistant) }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete this?", isPresented: isShown($deleting), titleVisibility: .visible, presenting: deleting) { one in
                Button("Delete", role: .destructive) { Task { await assistant.forget(one) } }
                Button("Delete with the whole chat", role: .destructive) { Task { await assistant.forget(one, withChat: true) } }
            } message: { one in
                Text("“\(one.wish)” goes, with the messages where you said it and those that share a word with it. If you also said it in quite different words, delete the whole chat too. Your notes stay.")
            }
            .confirmationDialog(clears == .chat ? "Clear the chat?" : "Delete all of it?", isPresented: isShown($clears), titleVisibility: .visible, presenting: clears) { what in
                switch what {
                case .chat: Button("Clear the chat", role: .destructive) { Task { await assistant.clearChat() } }
                case .everything: Button("Delete all of it", role: .destructive) { Task { await assistant.forgetEverything() } }
                }
            } message: { what in
                Text(what == .chat ? "What is remembered and your notes stay." : "Your notes stay.")
            }
            .problemAlert($assistant.problem)
        }
    }

    private func isShown<Item: Sendable>(_ item: Binding<Item?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }
}

struct PreferenceEditor: View {
    let old: Preference
    let assistant: Assistant
    @State private var topic: String
    @State private var wish: String
    @Environment(\.dismiss) private var dismiss

    init(old: Preference, assistant: Assistant) {
        self.old = old
        self.assistant = assistant
        _topic = State(initialValue: old.topic)
        _wish = State(initialValue: old.wish)
    }

    var body: some View {
        Form {
            TextField("About", text: $topic)
            TextField("What you want", text: $wish, axis: .vertical).lineLimit(1 ... 6)
        }
        .navigationTitle("Correct it")
        .toolbar {
            Button("Save") { Task { if await assistant.correct(old, topic: topic, wish: wish) { dismiss() } } }
                .disabled(topic.allSatisfy(\.isWhitespace) || wish.allSatisfy(\.isWhitespace))
        }
    }
}
