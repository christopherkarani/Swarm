import NotesKit
import SwiftUI

struct MainView: View {
    let notebook: Notebook
    let assistant: Assistant

    var body: some View {
        TabView {
            Tab("Notes", systemImage: "note.text") { NotesView(notebook: notebook) }
            Tab("Assistant", systemImage: "bubble.left.and.bubble.right") { ChatView(assistant: assistant) }
        }
    }
}

struct NotesView: View {
    let notebook: Notebook
    @State private var path: [Note] = []
    @State private var problem: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(notebook.notes) { note in
                    NavigationLink(value: note) {
                        VStack(alignment: .leading) {
                            Text(note.title).lineLimit(1)
                            Text(note.changed, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { places in
                    let ids = places.map { notebook.notes[$0].id }
                    do { for id in ids { try notebook.delete(id) } } catch { problem = error.localizedDescription }
                }
            }
            .overlay {
                if notebook.notes.isEmpty { ContentUnavailableView("No notes yet", systemImage: "note.text", description: Text("Write one, then ask the assistant about it.")) }
            }
            .navigationTitle("Notes")
            .navigationDestination(for: Note.self) { NoteEditor(note: $0, notebook: notebook) }
            .toolbar {
                Button("New note", systemImage: "square.and.pencil") { path.append(Note(text: "")) }
            }
            .problemAlert($problem)
        }
    }
}

struct NoteEditor: View {
    @State var note: Note
    let notebook: Notebook
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        TextEditor(text: $note.text)
            .padding(.horizontal)
            .navigationTitle(note.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            // Starts again with every letter, so it saves once the person stops typing for a moment.
            .task(id: note.text) {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                save()
            }
            .onChange(of: phase) { if phase != .active { save() } }
            .onDisappear { save() }
            .problemAlert($problem)
    }

    private func save() {
        do { try notebook.save(Note(id: note.id, text: note.text)) } catch { problem = error.localizedDescription }
    }
}

extension View {
    /// Shows what went wrong, until the person has read it.
    func problemAlert(_ problem: Binding<String?>) -> some View {
        alert("That didn't work", isPresented: Binding(get: { problem.wrappedValue != nil }, set: { if !$0 { problem.wrappedValue = nil } })) {
            Button("OK") {}
        } message: {
            Text(problem.wrappedValue ?? "")
        }
    }
}
