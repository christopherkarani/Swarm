import NotesKit
import SwiftUI

struct NotesView: View {
    @State private var notes: [Note] = []
    @State private var path: [Note] = []
    @State private var problem: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(notes) { note in
                    NavigationLink(value: note) {
                        VStack(alignment: .leading) {
                            Text(note.title).lineLimit(1)
                            Text(note.changed, format: .dateTime.day().month().year()).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { places in
                    let gone = places.map { notes[$0].id }
                    change { for id in gone { try await noteBook.remove(id) } }
                }
            }
            .overlay { if notes.isEmpty { ContentUnavailableView("No notes yet", systemImage: "note.text") } }
            .navigationTitle("Notes")
            .navigationDestination(for: Note.self) { note in
                NoteEditor(note: note) { edited in change { try await noteBook.save(edited) } }
            }
            .toolbar {
                Button("New note", systemImage: "square.and.pencil") { path.append(Note()) }
            }
        }
        .task { change {} }
        .alert("That didn't work", isPresented: Binding { problem != nil } set: { if !$0 { problem = nil } }) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
    }

    private func change(_ body: @escaping () async throws -> Void) {
        Task {
            do {
                try await body()
                notes = try await noteBook.all()
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// Saves a moment after the person stops typing, and when they leave.
private struct NoteEditor: View {
    let note: Note
    let save: (Note) -> Void
    @State private var text: String
    @State private var saved: String

    init(note: Note, save: @escaping (Note) -> Void) {
        self.note = note
        self.save = save
        _text = State(initialValue: note.text)
        _saved = State(initialValue: note.text)
    }

    var body: some View {
        TextEditor(text: $text)
            .padding(.horizontal)
            .navigationTitle("Note")
            .task(id: text) {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { saveIfChanged() }
            }
            .onDisappear { saveIfChanged() }
    }

    private func saveIfChanged() {
        guard text != saved else { return }
        saved = text
        save(Note(id: note.id, text: text, changed: Date()))
    }
}
