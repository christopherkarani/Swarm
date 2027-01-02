import CookKit
import Swarm
import SwarmApple
import SwiftUI

/// The person's recipes. Tapping one begins to cook, and to talk.
struct MainView: View {
    @State private var cooking = Cooking()
    @State private var editing: Recipe?
    @State private var path: [String] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(cooking.now.recipes) { recipe in
                    NavigationLink(value: recipe.id) {
                        VStack(alignment: .leading) {
                            Text(recipe.title).font(.headline)
                            if let step = recipe.step, step > 0 { Text("You were at step \(step)").font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { cooking.remove(recipe.id) }
                        Button("Edit") { edit(recipe.id) }
                    }
                    .contextMenu { Button("Edit") { edit(recipe.id) } }
                }
            }
            .overlay {
                if cooking.now.recipes.isEmpty {
                    ContentUnavailableView {
                        Label("No recipes yet", systemImage: "fork.knife")
                    } description: {
                        Text("Paste or type one of yours. Then put the phone down and cook.")
                    } actions: {
                        Button("Add a recipe") { editing = Recipe(text: "") }.buttonStyle(.borderedProminent)
                        Button("Try it with pancakes") { cooking.save(.sample) }
                    }
                }
            }
            .navigationTitle("Recipes")
            .toolbar { Button("Add a recipe", systemImage: "plus") { editing = Recipe(text: "") } }
            .navigationDestination(for: String.self) { CookView(cooking: cooking, recipe: $0) }
        }
        .sheet(item: $editing) { recipe in RecipeEditor(recipe) { cooking.save($0) } }
        .alert("Something went wrong", isPresented: Binding { cooking.problem != nil } set: { _ in cooking.dismissProblem() }) {} message: { Text(cooking.problem ?? "") }
        .task { await cooking.follow() }
        .task { await cooking.followInterruptions() }
        // `.inactive` is only a banner or the control centre.
        .onChange(of: scenePhase) { _, now in if now != .inactive { cooking.appIsActive(now == .active) } }
    }

    private func edit(_ id: String) { Task { editing = await kitchen.recipes.first { $0.id == id } } }
}

/// One step, large enough to read from across the kitchen.
struct CookView: View {
    let cooking: Cooking
    let recipe: String
    @State private var showsIngredients = false

    var body: some View {
        let open = cooking.now.open, step = cooking.now.step
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let open {
                    if open.steps.indices.contains(step - 1) {
                        Text("Step \(step) of \(open.steps.count)").font(.title3).foregroundStyle(.secondary)
                        Text(open.steps[step - 1]).font(.largeTitle)
                    } else {
                        ingredients(open)
                    }
                    if step > 0 { DisclosureGroup("Ingredients", isExpanded: $showsIngredients) { ingredients(open) } }
                }
                ForEach(cooking.now.timers) { TimerRow(timer: $0) { cooking.stopTimer($0) } }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle(open?.title ?? "")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Text(status).multilineTextAlignment(.center).frame(minHeight: 44)
                HStack(spacing: 40) {
                    Button("Previous step", systemImage: "backward.end.fill") { cooking.go(to: step - 1) }.disabled(step <= 1)
                    Button(cooking.isOn ? "Stop listening" : "Listen", systemImage: cooking.isOn ? "stop.fill" : "mic.fill") { cooking.isOn ? cooking.stop() : cooking.start() }
                        .buttonStyle(.borderedProminent)
                    Button("Next step", systemImage: "forward.end.fill") { cooking.go(to: step + 1) }.disabled(step >= open?.steps.count ?? 0)
                }
                .labelStyle(.iconOnly)
                .font(.title)
                .controlSize(.large)
            }
            .padding()
            .background(.bar)
        }
        .task {
            // Opened first, so the greeting is about this recipe.
            if cooking.now.open?.id != recipe { try? await kitchen.go(to: Place(recipe: recipe, step: cooking.now.recipes.first { $0.id == recipe }?.step ?? 0)) }
            cooking.start()
        }
        .onDisappear { cooking.stop() }
        #if os(iOS)
        // With a dark screen the microphone would be off too.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        #endif
    }

    private func ingredients(_ recipe: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 8) { ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { Text($0.element).font(.title3) } }
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var status: String {
        switch cooking.phase {
        case .off: "Tap the microphone to talk"
        case .listening: "Say “next”, “go back”, “how much butter?” or “set a timer for ten minutes”"
        case .hearing(let text), .speaking(let text), .problem(let text): text
        case .thinking: "…"
        }
    }
}

struct TimerRow: View {
    let timer: KitchenTimer
    let stop: (String) -> Void

    var body: some View {
        HStack {
            Image(systemName: "timer")
            Text(timer.label)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { time in
                if timer.ends > time.date { Text(timerInterval: time.date ... timer.ends, countsDown: true).monospacedDigit() } else { Text("Time's up").bold() }
            }
            Button("Stop", systemImage: "xmark.circle.fill") { stop(timer.id) }.labelStyle(.iconOnly)
        }
        .font(.title2)
    }
}

/// Takes a whole recipe as text, and shows how it was understood before it is saved.
struct RecipeEditor: View {
    private let id: String
    private let save: (Recipe) -> Void
    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    init(_ recipe: Recipe, save: @escaping (Recipe) -> Void) {
        id = recipe.id
        self.save = save
        _text = State(initialValue: recipe.title.isEmpty ? "" : recipe.text)
    }

    var body: some View {
        let recipe = Recipe(text: text, id: id)
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 220)
                } footer: {
                    Text("The name first. Then “Ingredients” with one on each line, and “Steps” with one on each line.")
                }
                if !recipe.ingredients.isEmpty { Section("\(recipe.ingredients.count) ingredients") { lines(recipe.ingredients) } }
                if !recipe.steps.isEmpty { Section("\(recipe.steps.count) steps") { lines(recipe.steps) } }
            }
            .navigationTitle(recipe.title.isEmpty ? "New recipe" : recipe.title)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(recipe); dismiss() }.disabled(recipe.problem != nil)
                }
            }
        }
    }

    private func lines(_ all: [String]) -> some View { ForEach(Array(all.enumerated()), id: \.offset) { Text("\($0.offset + 1). \($0.element)") } }
}
