import MemosKit
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers

struct MainView: View {
    @State private var live = LiveRun(memoToTasks, in: world)
    @State private var recorder = Recorder()
    @State private var memos: [SavedMemo] = []
    @State private var isChoosing = false
    @State private var brought: SoundFile?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    recordButton
                    Button("Bring in a sound file", systemImage: "square.and.arrow.down") { isChoosing = true }
                        .disabled(recorder.startedAt != nil)
                    if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
                    if let missing = OnDevice().problem { Label(missing, systemImage: "exclamationmark.triangle") }
                } footer: {
                    Text("Memos are written down and read on this device. Tasks go to your list in Reminders, which syncs if you let it.")
                }
                if !isIdle {
                    Section("Tasks") { RunStatus(live) { text in Text(text) } }
                }
                Section("Memos") {
                    if memos.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(memos) { memo in
                        MemoRow(memo: memo, canStart: !live.isBusy, canChange: isSettled) {
                            live.start(memo.memo)
                        } readAgain: {
                            change(memo) { try await library.forgetTasks($0); live.start(memo.memo) }
                        } delete: {
                            change(memo) { try await library.delete($0) }
                        }
                    }
                }
            }
            .navigationTitle("Memos")
        }
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.audio]) { result in
            switch result {
            case .success(let file): bring(file)
            case .failure(let error): problem = error.localizedDescription
            }
        }
        // A recording shared from Voice Memos or another app.
        .onOpenURL { bring($0) }
        .sheet(item: $brought) { file in
            BringView(file: file) { date in
                brought = nil
                Task { await add(file.copy, name: file.name, recordedAt: date) }
            } cancel: {
                brought = nil
                try? FileManager.default.removeItem(at: file.copy)
            }
        }
        // A phone call ends the recording. What was said until then is kept.
        .onReceive(NotificationCenter.default.publisher(for: Recorder.interruption)) { _ in finishRecording() }
        // What was open when the app last closed goes on.
        .task { live.carryOn() }
        .task(id: live.isBusy) { await reload() }
    }

    @ViewBuilder private var recordButton: some View {
        if let startedAt = recorder.startedAt {
            Button { finishRecording() } label: {
                Label {
                    HStack {
                        Text("Stop")
                        Spacer()
                        Text(startedAt, style: .timer).monospacedDigit()
                    }
                } icon: {
                    SwiftUI.Image(systemName: "stop.circle.fill")
                }
            }
            .tint(.red)
        } else {
            Button("Record a memo", systemImage: "mic.circle.fill") {
                problem = nil
                Task { do { try await recorder.start() } catch { problem = explain(error) } }
            }
        }
    }

    private var isIdle: Bool { if case .idle = live.phase { true } else { false } }

    /// Whether no run is under way or waiting for an answer.
    private var isSettled: Bool {
        switch live.phase {
        case .idle, .done, .declined, .failed: true
        case .working, .asking, .paused: false
        }
    }

    private func finishRecording() {
        guard let (file, startedAt) = recorder.stop() else { return }
        let name = "Recording of \(startedAt.formatted(date: .abbreviated, time: .shortened))"
        Task { await add(file, name: name, recordedAt: startedAt) }
    }

    private func bring(_ file: URL) {
        problem = nil
        Task { do { brought = try await SoundFile.bring(file) } catch { problem = explain(error) } }
    }

    /// Saves the memo first, then looks for its tasks. With another memo's question still open, it waits in the list.
    private func add(_ file: URL, name: String, recordedAt: Date) async {
        do {
            let memo = try await library.add(file, name: name, recordedAt: recordedAt)
            try? FileManager.default.removeItem(at: file)
            await reload()
            if isSettled { live.start(memo.memo) }
        } catch {
            problem = explain(error)
        }
    }

    private func change(_ memo: SavedMemo, _ body: @escaping @MainActor (String) async throws -> Void) {
        Task {
            do { try await body(memo.id) } catch { problem = explain(error) }
            await reload()
        }
    }

    private func reload() async {
        do { memos = try await library.list() } catch { problem = explain(error) }
    }

    private func explain(_ error: any Error) -> String { (error as? Failure)?.description ?? error.localizedDescription }
}

/// One memo: what is known about it, its words, and what can be done with it.
private struct MemoRow: View {
    let memo: SavedMemo
    let canStart: Bool
    let canChange: Bool
    let start: () -> Void
    let readAgain: () -> Void
    let delete: () -> Void

    var body: some View {
        DisclosureGroup {
            if let words = memo.words { Text(words).font(.callout).textSelection(.enabled) }
            if memo.added.isEmpty || memo.added.count < memo.tasks?.count ?? 0 {
                Button("Find its tasks", systemImage: "checklist", action: start).disabled(!canStart)
            }
            if memo.added.isEmpty, memo.tasks != nil {
                Button("Read it again", systemImage: "arrow.clockwise", action: readAgain).disabled(!canChange)
            }
            Button("Delete", systemImage: "trash", role: .destructive, action: delete).disabled(!canChange)
        } label: {
            VStack(alignment: .leading) {
                Text(memo.name)
                Text(memo.memo.recordedAt, format: .dateTime.weekday().day().month().hour().minute()).font(.caption)
                Text(state).font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.borderless)
    }

    private var state: String {
        let found = memo.tasks?.count ?? 0
        if !memo.added.isEmpty { return "\(memo.added.count) in Reminders" }
        if found > 0 { return found == 1 ? "1 task found, not added" : "\(found) tasks found, not added" }
        return memo.words == nil ? "Not written down yet" : "Written down"
    }
}

/// Asks when a sound file was recorded, because "tomorrow" in it is counted from then.
private struct BringView: View {
    let file: SoundFile
    let add: (Date) -> Void
    let cancel: () -> Void
    @State private var date: Date

    init(file: SoundFile, add: @escaping (Date) -> Void, cancel: @escaping () -> Void) {
        self.file = file
        self.add = add
        self.cancel = cancel
        _date = State(initialValue: file.recordedAt)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Recorded", selection: $date, in: ...Date.now)
                } footer: {
                    Text("\u{201C}Tomorrow\u{201D} in this memo is counted from this day.")
                }
            }
            .navigationTitle(file.name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) }
                ToolbarItem(placement: .confirmationAction) { Button("Find its tasks") { add(date) } }
            }
        }
        .interactiveDismissDisabled()
    }
}
