import NotesKit
import SwiftUI

/// What the assistant knows about the person, to see, correct and delete.
struct MemoryView: View {
    @Bindable var screen: ChatScreen
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Preference?
    @State private var wish = ""
    @State private var deleting: Preference?
    @State private var deletesAll = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(screen.facts, id: \.topic) { fact in
                        Button {
                            wish = fact.wish
                            editing = fact
                        } label: {
                            VStack(alignment: .leading) {
                                Text(fact.topic).font(.caption).foregroundStyle(.secondary)
                                Text(fact.wish).foregroundStyle(.primary)
                            }
                        }
                        .accessibilityHint("Correct it")
                        .swipeActions {
                            Button("Delete", systemImage: "trash") { deleting = fact }.tint(.red).disabled(!screen.canDelete)
                        }
                        .contextMenu {
                            Button("Delete", systemImage: "trash", role: .destructive) { deleting = fact }.disabled(!screen.canDelete)
                        }
                    }
                } footer: {
                    if screen.isLearning {
                        Text("Looking through your last message…")
                    } else if !screen.facts.isEmpty {
                        Text("Tap to correct, swipe to delete. It is only on this device.")
                    }
                }
                Section {
                    Button("Delete all of it, and the chat", role: .destructive) { deletesAll = true }
                        .disabled(!screen.canDelete)
                        .confirmationDialog("Delete everything the assistant keeps?", isPresented: $deletesAll, titleVisibility: .visible) {
                            Button("Delete everything", role: .destructive) { Task { await screen.forgetEverything() } }
                        } message: {
                            Text("Your notes stay.")
                        }
                }
            }
            .overlay {
                if screen.facts.isEmpty, !screen.isLearning {
                    ContentUnavailableView("Nothing yet", systemImage: "brain", description: Text("Tell the assistant how you like things."))
                        .allowsHitTesting(false)
                }
            }
            .navigationTitle("What I remember")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert(editing?.topic ?? "", isPresented: Binding { editing != nil } set: { if !$0 { editing = nil } }, presenting: editing) { fact in
                TextField("How you like it", text: $wish)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let corrected = wish
                    Task { await screen.correct(fact, to: corrected) }
                }
            }
            .confirmationDialog("Delete this?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }, titleVisibility: .visible, presenting: deleting) { fact in
                Button("Delete it and clear the chat", role: .destructive) { Task { await screen.forget(fact, clearingChat: true) } }
                Button("Delete it, keep the rest of the chat", role: .destructive) { Task { await screen.forget(fact, clearingChat: false) } }
            } message: { fact in
                Text("“\(fact.wish)”\nWith the chat, nothing of it is left. Without, the messages where you said it and everything with these words go, but something said in other words stays in the chat.")
            }
            .problemAlert(screen, isActive: true)
        }
    }
}
