import AVFAudio
import Combine
import RecipesKit
import SwarmApple
import SwiftUI

/// One recipe while it is cooked. Large enough to read from the other side of the kitchen.
struct CookView: View {
    let id: String
    @Environment(Cooking.self) private var cooking

    var body: some View {
        content
            .task { await cooking.choose(id) }
            // The place and the timers may have changed after each thing that was said.
            .task(id: cooking.voice.phase) { await cooking.refresh() }
            .onDisappear { cooking.stop() }
            #if os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { note in
                // A phone call, for example.
                guard let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:)) else { return }
                if type == .began { cooking.breakOff() } else { Task { await cooking.goOn() } }
            }
            #endif
    }

    @ViewBuilder private var content: some View {
        if let entry = cooking.open, entry.id == id {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Step \(entry.shown) of \(entry.recipe.steps.count)").font(.headline).foregroundStyle(.secondary)
                    Text(entry.recipe.steps[entry.shown - 1]).font(.largeTitle)
                    ForEach(cooking.timers) { timer in TimerRow(timer: timer) }
                    if !entry.recipe.ingredients.isEmpty {
                        DisclosureGroup("Ingredients") { LinesView(lines: entry.recipe.ingredients) }
                    }
                    if !entry.recipe.notes.isEmpty {
                        DisclosureGroup("Notes") { LinesView(lines: entry.recipe.notes) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle(entry.recipe.title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Start over", systemImage: "arrow.counterclockwise") { Task { await cooking.press("start over") } }
                }
            }
            .safeAreaInset(edge: .bottom) { controls }
        } else {
            ProgressView()
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Text(status).font(.callout).multilineTextAlignment(.center).lineLimit(3).frame(minHeight: 44)
            HStack(spacing: 16) {
                command("Back", "backward.fill", "go back")
                command("Repeat", "repeat", "repeat")
                command("Next", "forward.fill", "next")
            }
            Button {
                if cooking.voice.isOn { cooking.stop() } else { Task { await cooking.start() } }
            } label: {
                Label(cooking.voice.isOn ? "Stop listening" : "Cook hands-free", systemImage: cooking.voice.isOn ? "stop.fill" : "mic.fill").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
        .background(.bar)
    }

    private func command(_ title: String, _ image: String, _ said: String) -> some View {
        Button { Task { await cooking.press(said) } } label: { Label(title, systemImage: image).frame(maxWidth: .infinity) }
            .buttonStyle(.bordered)
            .controlSize(.large)
            // Without a conversation, nothing is read out.
            .disabled(said == "repeat" && !cooking.voice.isOn)
    }

    private var status: String {
        switch cooking.voice.phase {
        case .off: "Say next, go back, repeat, how much flour, or set a timer for 7 minutes."
        case .listening: "I'm listening"
        case .hearing(let text), .speaking(let text), .problem(let text): text
        case .thinking: "…"
        }
    }
}

private struct LinesView: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in Text(line) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
    }
}

private struct TimerRow: View {
    let timer: KitchenTimer
    @Environment(Cooking.self) private var cooking

    var body: some View {
        HStack {
            Label(timer.name, systemImage: "timer")
            Spacer()
            Text(timerInterval: min(Date(), timer.end) ... timer.end, countsDown: true).monospacedDigit().font(.title2)
            Button("Cancel the \(timer.name)", systemImage: "xmark.circle.fill") { Task { await cooking.cancel(timer) } }.labelStyle(.iconOnly)
        }
        .padding()
        .background(.quaternary, in: .rect(cornerRadius: 12))
    }
}
