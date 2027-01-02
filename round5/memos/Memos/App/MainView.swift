import AVFoundation
import Foundation
import MemosKit
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @State private var run = LiveRun(memoTasks, in: world)
    @State private var recorder = Recorder.shared
    @State private var memos: [Memo] = []
    @State private var done: Set<String> = []
    @State private var isImporting = false
    @State private var note: String?

    private var isOpen: Bool {
        if case .asking = run.phase { true } else { run.isBusy }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let problem = OnDevice().problem { Label(problem, systemImage: "exclamationmark.triangle") }
                    recordButton
                    Button("Import a memo", systemImage: "square.and.arrow.down") { isImporting = true }
                        .disabled(recorder.isRecording)
                    if let note { Text(note).foregroundStyle(.secondary) }
                }
                if case .idle = run.phase {} else { Section("Tasks") { status } }
                Section("Memos") {
                    if memos.isEmpty { Text("Nothing recorded yet").foregroundStyle(.secondary) }
                    ForEach(memos, id: \.code) { memo in row(memo) }
                        .onDelete(perform: delete)
                }
            }
            .navigationTitle("Memos")
        }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let file): take(file)
            case .failure(let problem): note = problem.localizedDescription
            }
        }
        // Shared from Voice Memos or Files.
        .onOpenURL { file in if file.isFileURL { take(file) } }
        #if os(iOS)
        // A phone call ends the recording. What was said until then is kept.
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { news in
            let kind = news.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if kind == AVAudioSession.InterruptionType.began.rawValue { stopRecording() }
        }
        #endif
        .task {
            await keepLostRecordings(except: recorder.file)
            await reload()
            // What was open when the app last closed goes on.
            run.carryOn()
            try? await world.clearRuns(endedBefore: Date(timeIntervalSinceNow: -30 * 86400))
        }
        .onChange(of: isOpen) { Task { await reload() } }
    }

    // MARK: Parts

    @ViewBuilder private var recordButton: some View {
        if let began = recorder.began {
            Button(role: .destructive) { stopRecording() } label: {
                HStack {
                    Label("Stop", systemImage: "stop.circle.fill")
                    Spacer()
                    Text(began, style: .timer).monospacedDigit()
                }
            }
        } else {
            Button("Record a memo", systemImage: "mic.circle.fill") {
                Task {
                    note = nil
                    do { try await recorder.start() } catch { note = words(error) }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        if case .asking(let question) = run.phase, question.kind == .approve, let list = try? question.changes.first?.input.decoded(as: TodoList.self) {
            TodoCard(list: list) { run.answer($0) }
        } else if case .declined = run.phase {
            Label("OK, nothing was added.", systemImage: "hand.raised")
        } else {
            RunStatus(run) { outcome in Text(outcome.message) }
        }
    }

    @ViewBuilder private func row(_ memo: Memo) -> some View {
        if done.contains(memo.code) {
            LabeledContent(memo.recordedAt.formatted(date: .abbreviated, time: .shortened)) {
                Label("Added", systemImage: "checkmark").foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading) {
                // "Tomorrow" counts from this date, and a file can have the wrong one.
                DatePicker("Recorded", selection: recorded(memo), in: ...Date())
                Button("Find tasks") {
                    note = nil
                    run.start(memo)
                }
                .buttonStyle(.bordered)
            }
            .disabled(isOpen || recorder.isRecording)
        }
    }

    private func recorded(_ memo: Memo) -> Binding<Date> {
        Binding { memo.recordedAt } set: { date in
            if let index = memos.firstIndex(where: { $0.code == memo.code }) { memos[index].recordedAt = date }
            Task { try? await library.setRecorded(memo.code, date) }
        }
    }

    // MARK: Doing

    private func stopRecording() {
        guard let recording = recorder.stop() else { return }
        Task {
            do {
                let (memo, _) = try await keep(recording.file, recordedAt: recording.began)
                try? FileManager.default.removeItem(at: recording.file)
                await reload()
                find(memo)
            } catch { note = words(error) }
        }
    }

    private func take(_ file: URL) {
        note = nil
        Task {
            do {
                let (memo, isDateSure) = try await keep(file)
                await reload()
                if isDateSure {
                    find(memo)
                } else {
                    note = "This file doesn't say when it was recorded. Check its date below, then find its tasks."
                }
            } catch { note = words(error) }
        }
    }

    private func find(_ memo: Memo) {
        if isOpen { note = "The new memo is in the list. Finish this one first." } else { run.start(memo) }
    }

    private func delete(_ rows: IndexSet) {
        let gone = rows.map { memos[$0] }
        Task {
            for memo in gone { try? await library.remove(memo) }
            await reload()
        }
    }

    private func reload() async {
        do {
            memos = try await library.all()
            done = try await once.all()
        } catch { note = words(error) }
    }

    private func words(_ error: any Error) -> String { (error as? Failure)?.problem ?? error.localizedDescription }
}

/// The tasks of one memo, for a yes.
private struct TodoCard: View {
    let list: TodoList
    let answer: (Answer) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add to Reminders?").font(.headline)
            Text("From the memo of \(list.memo)").font(.caption).foregroundStyle(.secondary)
            ForEach(Array(list.tasks.enumerated()), id: \.offset) { _, todo in
                Label {
                    VStack(alignment: .leading) {
                        Text(todo.task)
                        if let when = todo.when { Text(when).font(.caption).foregroundStyle(.secondary) }
                    }
                } icon: {
                    SwiftUI.Image(systemName: "circle")
                }
            }
            HStack {
                Button("Don't add", role: .cancel) { answer(.no) }.buttonStyle(.bordered)
                Button(list.tasks.count == 1 ? "Add 1 task" : "Add \(list.tasks.count) tasks") { answer(.yes) }.buttonStyle(.borderedProminent)
            }
        }
    }
}
