import Foundation
import MemosKit
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @State private var screen = MemoScreen()
    @State private var isChoosing = false
    private let recorder = Recorder.shared

    var body: some View {
        NavigationStack {
            List {
                if let problem = OnDevice().problem {
                    Label("\(problem). Memos are kept, and tasks are made once it is ready.", systemImage: "exclamationmark.triangle")
                }
                if let problem = recorder.problem { Label(problem, systemImage: "mic.slash") }
                Section {
                    ForEach(screen.memos) { memo in
                        MemoRow(memo: memo, live: screen.live(memo)) { Task { await screen.lookAgain(memo) } }
                            .swipeActions { Button("Delete", role: .destructive) { Task { await screen.remove(memo) } } }
                    }
                } footer: {
                    Text("Recordings and their words stay on this device. Tasks go to your list in Reminders. If that list is in iCloud, Apple syncs it as always.")
                }
            }
            .overlay {
                if screen.memos.isEmpty {
                    ContentUnavailableView("No memos yet", systemImage: "waveform", description: Text("Record one here, choose a file, or share a recording from Voice Memos to this app."))
                }
            }
            .navigationTitle("Memos")
            .toolbar { Button("Choose files", systemImage: "folder") { isChoosing = true } }
            .safeAreaInset(edge: .bottom) { recordButton.padding() }
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files): Task { for file in files { await screen.add(file) } }
            case .failure(let error): screen.problem = error.localizedDescription
            }
        }
        // From the share sheet of Voice Memos or Files. iOS gives the app a copy of its own.
        .onOpenURL { file in
            guard file.isFileURL else { return }
            Task { await screen.add(file, deleting: file.path.contains("/Inbox/")) }
        }
        .alert("Memos", isPresented: Binding { screen.problem != nil } set: { if !$0 { screen.problem = nil } }) {} message: { Text(screen.problem ?? "") }
        .task { await screen.watch() }
    }

    private var recordButton: some View {
        Button {
            if recorder.since == nil {
                Task { await recorder.start() }
            } else if let file = recorder.stop() {
                Task { await screen.add(file, name: "Recording", deleting: true) }
            }
        } label: {
            if let since = recorder.since {
                Label { Text(since, style: .timer).monospacedDigit() } icon: { SwiftUI.Image(systemName: "stop.fill") }
            } else {
                Label("Record", systemImage: "mic.fill")
            }
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.extraLarge)
        .tint(recorder.since == nil ? .accentColor : .red)
        .accessibilityLabel(recorder.since == nil ? "Record a memo" : "Stop recording")
    }
}

/// One memo: what it is doing, what it asks, or what came of it.
private struct MemoRow: View {
    let memo: SavedMemo
    let live: LiveRun<Memo, MemoResult>
    let lookAgain: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading) {
                Text(memo.name).font(.headline)
                Text(memo.recorded, format: .dateTime.day().month().year().hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
            if let end = memo.end { result(end) } else { status }
            if let words = memo.words, !words.isEmpty {
                DisclosureGroup("What was said") { Text(words).textSelection(.enabled) }.font(.callout)
            }
        }
        .buttonStyle(.borderless) // Otherwise a tap anywhere in a list's row presses every button in it.
    }

    @ViewBuilder private func result(_ end: SavedMemo.End) -> some View {
        switch end {
        case .added:
            Label("In Reminders", systemImage: "checkmark.circle")
            TaskLines(memo.tasks)
        case .already:
            Label("Its tasks were in Reminders already", systemImage: "checkmark.circle")
            TaskLines(memo.tasks)
        case .noTasks: again("No tasks in this memo")
        case .silent: again("Nothing was said in this memo")
        case .declined: again("Its tasks weren't added")
        }
    }

    private func again(_ text: String) -> some View {
        HStack {
            Text(text).foregroundStyle(.secondary)
            Spacer()
            Button("Look again", action: lookAgain)
        }
    }

    @ViewBuilder private var status: some View {
        switch live.phase {
        case .idle: Button("Find its tasks") { live.start(memo.memo) }
        case .working:
            HStack {
                ProgressView()
                Text(memo.words == nil ? "Writing it down" : "Looking for tasks")
                Spacer()
                Button("Stop") { live.stop() }
            }
        case .asking(let question):
            if question.kind == .approve, let new = try? question.changes.first?.input.decoded(as: TasksOfMemo.self) {
                TaskLines(new.tasks)
                HStack {
                    Button("Don't add") { live.answer(.no) }
                    Spacer()
                    Button("Add to Reminders") { live.answer(.yes) }.buttonStyle(.borderedProminent)
                }
            } else {
                QuestionCard(question) { live.answer($0) }
            }
        case .paused:
            HStack {
                Text("Paused")
                Spacer()
                Button("Go on") { live.start(memo.memo) }
            }
        case .done: EmptyView()
        case .failed(let problem):
            Label(problem, systemImage: "exclamationmark.triangle")
            Button("Try again") { live.start(memo.memo) }
        }
    }
}

private struct TaskLines: View {
    let tasks: [NewTask]
    init(_ tasks: [NewTask]) { self.tasks = tasks }

    var body: some View {
        ForEach(Array(tasks.enumerated()), id: \.offset) { _, task in
            VStack(alignment: .leading) {
                Text(task.title)
                if let when = when(task) { Text(when).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func when(_ task: NewTask) -> String? {
        guard let day = task.day else { return task.note }
        // Midday, so that no time zone makes it another day.
        let date = try? Date("\(day)T12:00:00Z", strategy: .iso8601)
        return [date?.formatted(.dateTime.weekday(.wide).day().month(.wide)) ?? day, task.time].compactMap(\.self).joined(separator: ", ")
    }
}
