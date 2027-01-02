import RecipesKit
import Swarm
import SwarmApple
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// One step at a time, in letters that can be read from across a kitchen.
struct CookView: View {
    @Environment(Cooking.self) private var cooking
    @Environment(\.scenePhase) private var scene
    let id: String
    @State private var isEditing = false
    /// Whether to go on talking when the app is back.
    @State private var wasTalking = false

    private var recipe: Recipe? { cooking.book.open == id ? cooking.book.recipe : nil }

    var body: some View {
        VStack(spacing: 0) {
            if let problem = cooking.problem { Text(problem).foregroundStyle(.red).padding() }
            ScrollView {
                if let recipe {
                    let place = cooking.book.place
                    VStack(alignment: .leading, spacing: 20) {
                        TimerRows()
                        if place < recipe.steps.count {
                            Text("Step \(place + 1) of \(recipe.steps.count)").font(.headline).foregroundStyle(.secondary)
                            Text(recipe.steps[place]).font(.largeTitle)
                        } else {
                            Text("That was the last step. Enjoy your meal.").font(.largeTitle)
                        }
                        if !recipe.ingredients.isEmpty {
                            DisclosureGroup("Ingredients") {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { Text($0.element) }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                }
            }
            controls
        }
        .navigationTitle(recipe?.title ?? "")
        .toolbar {
            Button("Change", systemImage: "pencil") {
                cooking.stopTalking()
                isEditing = true
            }
        }
        .sheet(isPresented: $isEditing) { EditView(id: id, text: recipe?.text ?? "") }
        .task {
            await cooking.change { try await kitchen.open(id) }
            await cooking.talk()
        }
        .onDisappear { cooking.stopTalking() }
        .onChange(of: cooking.voice.isOn, initial: true) { _, isOn in keepAwake(isOn) }
        .onChange(of: scene) { _, phase in
            // In the background iOS takes the microphone away. Timers ring as notifications there.
            if phase == .background {
                wasTalking = cooking.voice.isOn
                cooking.stopTalking()
            } else if phase == .active, wasTalking {
                wasTalking = false
                Task { await cooking.talk() }
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            Text(status).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(3).frame(minHeight: 44)
            HStack(spacing: 24) {
                Button("Go back", systemImage: "backward.fill") { cooking.press("go back", Order(.walk, -1)) }
                Button("Repeat", systemImage: "arrow.counterclockwise") { cooking.press("repeat", Order(.walk, 0)) }
                Button(cooking.voice.isOn ? "Stop talking" : "Talk", systemImage: cooking.voice.isOn ? "stop.fill" : "mic.fill") {
                    if cooking.voice.isOn { cooking.stopTalking() } else { Task { await cooking.talk() } }
                }
                .tint(cooking.voice.isOn ? Color.red : Color.accentColor)
                Button("Next", systemImage: "forward.fill") { cooking.press("next", Order(.walk, 1)) }
            }
            .labelStyle(.iconOnly)
            .font(.title)
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var status: String {
        switch cooking.voice.phase {
        case .off: "Tap the microphone to be read to."
        case .listening: "Say next, go back, repeat, or timer for ten minutes."
        case .hearing(let text), .speaking(let text), .problem(let text): text
        case .thinking: "…"
        }
    }

    private func keepAwake(_ isOn: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = isOn
        #endif
    }
}
