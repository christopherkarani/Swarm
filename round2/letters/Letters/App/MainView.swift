import LettersKit
import PhotosUI
import Swarm
import SwarmApple
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import VisionKit
#endif

struct MainView: View {
    @State private var letter = LiveRun(schoolLetter, in: world)
    @State private var text = ""
    @State private var photos: [PhotosPickerItem] = []
    @State private var isReading = false
    @State private var isScanning = false
    @State private var isChoosingFile = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                if let problem = OnDevice().problem {
                    Label("\(problem). Letters needs it to read on your phone.", systemImage: "exclamationmark.triangle")
                }
                Section {
                    #if os(iOS)
                    if VNDocumentCameraViewController.isSupported {
                        Button("Scan a letter", systemImage: "doc.viewfinder") { isScanning = true }
                    }
                    #endif
                    PhotosPicker(selection: $photos, matching: .images) { Label("Choose photos", systemImage: "photo") }
                    Button("Choose a file", systemImage: "doc") { isChoosingFile = true }
                    if isReading { ProgressView("Reading") }
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                }
                .disabled(isOccupied)
                Section {
                    TextField("Or paste the letter here", text: $text, axis: .vertical).lineLimit(3 ... 12).disabled(isOccupied)
                } header: {
                    Text("Letter")
                } footer: {
                    Text("Your letters stay on this device. Nothing is added before you say yes.")
                }
                Section {
                    Button("Find the dates") { letter.start(text) }
                        .disabled(isOccupied || text.allSatisfy(\.isWhitespace))
                    if case .failed(let problem) = letter.phase {
                        Text(inWords(problem))
                    } else {
                        RunStatus(letter) { report in Text(report) }
                    }
                }
            }
            .navigationTitle("Letters")
        }
        #if os(iOS)
        .fullScreenCover(isPresented: $isScanning) {
            Scanner { pages in
                isScanning = false
                if !pages.isEmpty { read { pages } }
            }
            .ignoresSafeArea()
        }
        #endif
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.pdf, .image]) { result in
            guard case .success(let file) = result else { return }
            read {
                let isAllowed = file.startAccessingSecurityScopedResource()
                defer { if isAllowed { file.stopAccessingSecurityScopedResource() } }
                return (try? Data(contentsOf: file)).map { [$0] } ?? []
            }
        }
        .onChange(of: photos) {
            guard !photos.isEmpty else { return }
            let chosen = photos
            photos = []
            read {
                var pages: [Data] = []
                for photo in chosen { if let page = try? await photo.loadTransferable(type: Data.self) { pages.append(page) } }
                return pages
            }
        }
        .task {
            await tidyLetters()
            // What was open when the app last closed goes on.
            letter.carryOn()
        }
    }

    /// While a question is open, a new letter would hide it.
    private var isOccupied: Bool {
        if case .asking = letter.phase { return true }
        return letter.isBusy || isReading
    }

    /// Puts the words in the text field, where the person can see and correct them before anything else happens.
    private func read(_ pages: @escaping @MainActor () async -> [Data]) {
        isReading = true
        problem = nil
        Task {
            let found = await words(in: pages())
            isReading = false
            if hasWords(found) { text = found } else { problem = noWords }
        }
    }
}
