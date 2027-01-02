import LettersKit
import PhotosUI
import Swarm
import SwarmApple
import SwiftUI

struct MainView: View {
    @State private var letter = LiveRun(schoolLetter, in: world)
    @State private var text = ""
    @State private var picked: [PhotosPickerItem] = []
    @State private var isScanning = false
    @State private var isReadingPhoto = false
    @State private var photoProblem: String?
    @FocusState private var isWriting: Bool

    private var isAsking: Bool { if case .asking = letter.phase { true } else { false } }
    private var isOccupied: Bool { letter.isBusy || isAsking || isReadingPhoto }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Paste the letter here", text: $text, axis: .vertical)
                        .lineLimit(4 ... 12)
                        .focused($isWriting)
                    #if os(iOS)
                    if PageScanner.isSupported {
                        Button("Take a photo of it", systemImage: "doc.viewfinder") { isScanning = true }
                    }
                    #endif
                    PhotosPicker(selection: $picked, maxSelectionCount: 10, selectionBehavior: .ordered, matching: .images) {
                        Label("Choose photos of it", systemImage: "photo")
                    }
                    if isReadingPhoto {
                        HStack { ProgressView(); Text("Reading the photo") }
                    }
                    if let photoProblem { Label(photoProblem, systemImage: "exclamationmark.triangle") }
                    if !text.isEmpty {
                        Button("Clear", systemImage: "xmark", role: .destructive) { text = ""; photoProblem = nil }
                    }
                } header: {
                    Text("Letter")
                } footer: {
                    Text("Everything is read on this device. You see each date before it is added.")
                }
                .disabled(isOccupied)

                Section {
                    Button("Find the dates") {
                        isWriting = false
                        letter.start(text)
                    }
                    .disabled(isOccupied || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                status
            }
            .navigationTitle("Letters")
        }
        .onChange(of: picked) {
            guard !picked.isEmpty else { return }
            let items = picked
            picked = []
            read {
                var pages: [Data] = []
                for item in items { if let page = try? await item.loadTransferable(type: Data.self) { pages.append(page) } }
                return pages
            }
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isScanning) {
            PageScanner { pages in
                isScanning = false
                if !pages.isEmpty { read { pages } }
            }
            .ignoresSafeArea()
        }
        #endif
        // What was open when the app last closed goes on.
        .task {
            letter.carryOn()
            await forgetOldLetters()
        }
    }

    @ViewBuilder private var status: some View {
        if case .asking(let question) = letter.phase, let events = Self.events(question) {
            EventsToAdd(events: events) { letter.answer($0) }
        } else {
            RunStatus(letter) { answer in Text(answer) }
                // In a form, one tap would otherwise press every button of a row.
                .buttonStyle(.borderless)
        }
    }

    /// Nil for another question, such as whether an event was added when the app was cut off.
    private static func events(_ question: Question) -> [SchoolEvent]? {
        guard question.kind == .approve else { return nil }
        let events = question.changes.compactMap { try? $0.input.decoded(as: SchoolEvent.self) }
        return events.count == question.changes.count ? events : nil
    }

    /// Puts the words of the photos into the text field, where the person can check them.
    private func read(_ pages: @escaping @MainActor () async -> [Data]) {
        isReadingPhoto = true
        photoProblem = nil
        Task {
            let words = await LetterPhoto.words(in: pages())
            isReadingPhoto = false
            if words.isEmpty {
                photoProblem = "I couldn't read any words in this photo. Nothing was added. Try again with more light, and hold the phone straight above the letter."
            } else {
                text = text.isEmpty ? words : text + "\n" + words
            }
        }
    }
}

/// Everything that a yes would add, as it will be on the calendar.
struct EventsToAdd: View {
    let events: [SchoolEvent]
    let answer: (Answer) -> Void

    var body: some View {
        Section(events.count == 1 ? "Add this to your calendar?" : "Add these \(events.count) to your calendar?") {
            ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                VStack(alignment: .leading, spacing: 4) {
                    Text(event.title).font(.headline)
                    Text(event.until.map { "\(event.day) to \($0)" } ?? event.day)
                    Text(event.starts.map { starts in event.ends.map { "\(starts) to \($0)" } ?? "\(starts), for an hour" } ?? "All day")
                    Text("“\(event.letter)”").font(.footnote).foregroundStyle(.secondary)
                    if let note = event.note { Label(note, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange) }
                }
                .accessibilityElement(children: .combine)
            }
            Button(events.count == 1 ? "Add it" : "Add all") { answer(.yes) }
            Button("Don't add", role: .cancel) { answer(.no) }
        }
    }
}
