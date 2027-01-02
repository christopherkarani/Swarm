import PhotosUI
import SchoolLettersKit
import Swarm
import SwarmApple
import SwiftUI

struct MainView: View {
    @State private var letter = LiveRun(schoolLetter, in: world)
    @State private var text = ""
    @State private var picked: PhotosPickerItem?
    @State private var photo: Swarm.Image?
    @State private var photoProblem: String?

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// While a question is open, a new letter would hide it.
    private var isOpen: Bool {
        switch letter.phase {
        case .working, .asking: true
        default: false
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                if let problem = OnDevice().problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
                Section {
                    TextField("Paste it here", text: $text, axis: .vertical).lineLimit(3 ... 10)
                    PhotosPicker(photo == nil ? "Or choose a photo" : "A photo is chosen", selection: $picked, matching: .images)
                    if let photoProblem { Text(photoProblem).foregroundStyle(.red) }
                    if hasText || photo != nil { Button("Clear", role: .destructive, action: clear) }
                } header: {
                    Text("Letter")
                } footer: {
                    Text("The letter is read on this device. Nothing is added before you say yes.")
                }
                .disabled(isOpen)
                Button("Find its dates") { letter.start(Letter(text: hasText ? text : nil, photo: photo)) }
                    .disabled(isOpen || !hasText && photo == nil)
                RunStatus(letter) { report in Text(report) }
            }
            .navigationTitle("School letters")
        }
        .onChange(of: picked) { _, item in
            photo = nil
            photoProblem = nil
            guard let item else { return }
            Task {
                let data = try? await item.loadTransferable(type: Data.self)
                // Another one may have been chosen meanwhile.
                guard picked == item else { return }
                if let data { photo = Swarm.Image(data) } else { photoProblem = "This photo couldn't be opened" }
            }
        }
        .task {
            // What was open when the app last closed goes on.
            letter.carryOn()
            await clearOldLetters()
        }
    }

    private func clear() {
        text = ""
        picked = nil
        photo = nil
        photoProblem = nil
    }
}
