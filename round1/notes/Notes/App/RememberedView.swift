import NotesKit
import SwiftUI

/// Everything the assistant remembers about the person, to correct and to delete.
struct RememberedView: View {
    private struct Draft: Identifiable {
        let id = UUID()
        var old: Preference?
        var topic = ""
        var wish = ""
    }

    let assistant: Assistant
    @State private var draft: Draft?
    @State private var isDeleting = false

    init(assistant: Assistant) { self.assistant = assistant }

    var body: some View {
        List {
            Section {
                ForEach(assistant.remembered, id: \.topic) { one in
                    Button { draft = Draft(old: one, topic: one.topic, wish: one.wish) } label: {
                        VStack(alignment: .leading) {
                            Text(one.topic).font(.headline)
                            Text(one.wish)
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { places in
                    let gone = places.map { assistant.remembered[$0] }
                    Task { for one in gone { await assistant.forget(one) } }
                }
                Button("Add", systemImage: "plus") { draft = Draft() }
            } footer: {
                Text("The assistant learns this from what you write to it, a moment after it answers. Deleting one also removes the messages it came from.")
            }
            if let problem = assistant.problem { Label(problem, systemImage: "exclamationmark.triangle") }
            Section {
                Button("Delete the chat and everything remembered", role: .destructive) { isDeleting = true }.disabled(assistant.isBusy)
            } footer: {
                Text("Your notes stay. A note you delete can still be quoted in the chat until you do this.")
            }
        }
        .navigationTitle("What it remembers")
        .task { await assistant.refreshRemembered() }
        .confirmationDialog("Delete the chat and everything remembered?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await assistant.forgetEverything() } }
        }
        .sheet(item: $draft) { start in
            WishForm(topic: start.topic, wish: start.wish) { topic, wish in
                Task { await assistant.remember(Preference(topic: topic, wish: wish), insteadOf: start.old) }
            }
        }
    }
}

private struct WishForm: View {
    @State var topic: String
    @State var wish: String
    let save: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("About, such as food", text: $topic)
                TextField("What you like, such as no meat", text: $wish, axis: .vertical)
            }
            .navigationTitle("How you like it")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save(topic.trimmingCharacters(in: .whitespaces), wish.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(topic.allSatisfy(\.isWhitespace) || wish.allSatisfy(\.isWhitespace))
                }
            }
        }
    }
}
