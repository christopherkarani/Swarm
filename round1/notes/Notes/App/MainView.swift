import NotesKit
import SwiftUI

/// The list of notes, with a search and the assistant.
struct MainView: View {
    @State private var assistant = Assistant(in: world)
    @State private var notes: [Note] = []
    @State private var search = ""
    @State private var path: [Int] = []
    @State private var isAsking = false
    @State private var problem: String?

    private var shown: [Note] { NoteSearch.best(notes, for: search) }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
                ForEach(shown) { note in
                    NavigationLink(value: note.id) {
                        VStack(alignment: .leading) {
                            Text(note.title).font(.headline).lineLimit(1)
                            Text(note.changed, style: .date).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { places in
                    let ids = Set(places.map { shown[$0].id })
                    Task {
                        do { try await book.delete(ids) } catch { problem = error.localizedDescription }
                        await load()
                    }
                }
            }
            .overlay {
                if notes.isEmpty, problem == nil {
                    ContentUnavailableView("No notes yet", systemImage: "note.text", description: Text("Tap the pencil to write one."))
                }
            }
            .searchable(text: $search)
            .navigationTitle("Notes")
            .navigationDestination(for: Int.self) { id in NoteView(id: id) { await load() } }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New note", systemImage: "square.and.pencil") { Task { await addNote() } }
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("Ask the assistant", systemImage: "sparkles") { isAsking = true }.labelStyle(.titleAndIcon)
                }
            }
        }
        .sheet(isPresented: $isAsking) { AssistantView(assistant: assistant) }
        .task { await load() }
    }

    private func load() async {
        do {
            notes = try await book.all()
            problem = nil
        } catch {
            problem = "The notes can't be read: \(error.localizedDescription)"
        }
    }

    private func addNote() async {
        do {
            let note = try await book.add("")
            path.append(note.id)
        } catch {
            problem = error.localizedDescription
        }
    }
}

/// One note. It is saved while the person writes, and goes away if it is left empty.
struct NoteView: View {
    let id: Int
    let closed: () async -> Void
    @State private var text = ""
    @State private var isLoaded = false
    @State private var problem: String?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(alignment: .leading) {
            if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            TextEditor(text: $text).disabled(!isLoaded)
        }
        .padding(.horizontal)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !isLoaded else { return }
            do {
                text = try await book.note(id)?.text ?? ""
                isLoaded = true
            } catch {
                problem = error.localizedDescription
            }
        }
        .task(id: text) {
            // Waits for a pause in the writing.
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            await save()
        }
        .onChange(of: phase) { if phase != .active { Task { await save() } } }
        .onDisappear {
            // Taken now, as the view's state is gone a moment later.
            let last = text, isLoaded = isLoaded
            Task {
                if isLoaded, last.allSatisfy(\.isWhitespace) { try? await book.delete([id]) } else if isLoaded { try? await book.change(id, to: last) }
                await closed()
            }
        }
    }

    private func save() async {
        guard isLoaded else { return }
        do {
            try await book.change(id, to: text)
            problem = nil
        } catch {
            problem = "This isn't saved: \(error.localizedDescription)"
        }
    }
}
