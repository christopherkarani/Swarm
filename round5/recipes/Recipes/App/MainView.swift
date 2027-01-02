import RecipesKit
import SwiftUI

struct MainView: View {
    @Environment(Cooking.self) private var cooking
    @State private var isAdding = false

    var body: some View {
        NavigationStack {
            List {
                if let problem = cooking.problem { Text(problem).foregroundStyle(.red) }
                TimerRows()
                ForEach(cooking.book.recipes) { recipe in
                    NavigationLink(value: recipe.id) {
                        VStack(alignment: .leading) {
                            Text(recipe.title).font(.headline)
                            Text(place(in: recipe)).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { places in
                    let ids = places.map { cooking.book.recipes[$0].id }
                    Task { await cooking.change { for id in ids { try await kitchen.remove(id) } } }
                }
            }
            .overlay {
                if cooking.book.recipes.isEmpty {
                    ContentUnavailableView {
                        Label("No recipes yet", systemImage: "book")
                    } description: {
                        Text("Paste one, and it is read to you step by step.")
                    } actions: {
                        Button("Add a recipe") { isAdding = true }.buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Recipes")
            .navigationDestination(for: String.self) { CookView(id: $0) }
            .toolbar { Button("Add a recipe", systemImage: "plus") { isAdding = true } }
            .sheet(isPresented: $isAdding) { EditView(id: nil, text: "") }
        }
    }

    private func place(in recipe: Recipe) -> String {
        let place = cooking.book.places[recipe.id] ?? 0
        if place == 0 { return "\(recipe.steps.count) steps" }
        return place >= recipe.steps.count ? "Cooked" : "At step \(place + 1) of \(recipe.steps.count)"
    }
}

/// The timers that run, or that are over and weren't announced yet.
struct TimerRows: View {
    @Environment(Cooking.self) private var cooking

    var body: some View {
        ForEach(cooking.book.timers) { timer in
            HStack {
                Label(timer.title, systemImage: "timer")
                Spacer()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if timer.ends > context.date {
                        Text(timer.ends, style: .timer).monospacedDigit()
                    } else {
                        Text("Over").bold().foregroundStyle(.red)
                    }
                }
                Button("Remove the timer", systemImage: "xmark.circle.fill") {
                    Task {
                        await bell.cancel(timer)
                        await cooking.change { try await kitchen.removeTimer(timer.id) }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
        }
    }
}

/// A new recipe, or a change to one. It shows what will be read before it is saved.
struct EditView: View {
    @Environment(Cooking.self) private var cooking
    @Environment(\.dismiss) private var dismiss
    let id: String?
    @State var text: String

    private var recipe: Recipe? { id.map { Recipe(pasted: text, id: $0) } ?? Recipe(pasted: text) }

    var body: some View {
        NavigationStack {
            Form {
                Section("Recipe") {
                    PasteButton(payloadType: String.self) { texts in
                        let pasted = texts.joined(separator: "\n")
                        Task { @MainActor in text = pasted }
                    }
                    TextEditor(text: $text).frame(minHeight: 160)
                }
                if let recipe {
                    Section("Title") { Text(recipe.title) }
                    Section("Ingredients") {
                        if recipe.ingredients.isEmpty { Text("None found. Put the word Ingredients above them.").foregroundStyle(.secondary) }
                        ForEach(Array(recipe.ingredients.enumerated()), id: \.offset) { Text($0.element) }
                    }
                    Section("Steps") {
                        ForEach(Array(recipe.steps.enumerated()), id: \.offset) { Text("\($0.offset + 1). \($0.element)") }
                    }
                } else if !text.isEmpty {
                    Text("There are no steps in this yet. Put the word Method above them.").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(id == nil ? "New recipe" : "Change the recipe")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard let recipe else { return }
                        Task {
                            await cooking.change { try await kitchen.save(recipe) }
                            if cooking.problem == nil { dismiss() }
                        }
                    }
                    .disabled(recipe == nil)
                }
            }
        }
    }
}
