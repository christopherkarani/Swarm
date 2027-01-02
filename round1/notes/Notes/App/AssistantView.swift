import NotesKit
import SwiftUI

/// The chat with the assistant.
struct AssistantView: View {
    let assistant: Assistant
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss

    init(assistant: Assistant) { self.assistant = assistant }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if assistant.entries.isEmpty {
                        Text("Ask about your notes, such as “When was the boiler serviced?”, or say how you like things, such as “I like short answers.” Everything stays on this iPhone.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(assistant.entries) { EntryView(entry: $0) }
                    if !assistant.writing.isEmpty { Text(assistant.writing) } else if assistant.isBusy { ProgressView() }
                    if let problem = assistant.problem {
                        VStack(alignment: .leading) {
                            Label(problem, systemImage: "exclamationmark.triangle")
                            Button("Try again") { Task { await assistant.carryOn() } }
                        }
                    } else if let modelProblem {
                        Label(modelProblem, systemImage: "exclamationmark.triangle")
                    }
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .safeAreaInset(edge: .bottom) { input }
            .navigationTitle("Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink { RememberedView(assistant: assistant) } label: { Label("What it remembers", systemImage: "brain") }
                }
            }
        }
        // A task of its own, so that closing the sheet doesn't cut an answer off.
        .onAppear { Task { await assistant.carryOn() } }
    }

    private var input: some View {
        HStack {
            TextField("Ask about your notes", text: $text, axis: .vertical)
                .lineLimit(1 ... 5)
                .textFieldStyle(.roundedBorder)
            Button("Send", systemImage: "arrow.up.circle.fill") {
                let message = text
                text = ""
                Task { await assistant.send(message) }
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .disabled(assistant.isBusy || text.allSatisfy(\.isWhitespace))
        }
        .padding()
        .background(.bar)
    }
}

private struct EntryView: View {
    let entry: Assistant.Entry

    var body: some View {
        switch entry.who {
        case .person:
            Text(entry.text)
                .padding(10)
                .background(Color.accentColor.opacity(0.15), in: .rect(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            Text(entry.text).textSelection(.enabled)
        case .problem:
            Label(entry.text, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
        }
    }
}
