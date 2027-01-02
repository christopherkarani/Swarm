import RecipesKit
import SwiftUI

/// All recipes.
struct MainView: View {
    @Environment(Cooking.self) private var cooking
    @State private var isAdding = false

    var body: some View {
        @Bindable var cooking = cooking
        NavigationStack {
            List {
                ForEach(cooking.recipes) { entry in
                    NavigationLink(value: entry.id) {
                        VStack(alignment: .leading) {
                            Text(entry.recipe.title).font(.headline)
                            Text(entry.isUnderWay ? "At step \(entry.shown) of \(entry.recipe.steps.count)" : "\(entry.recipe.steps.count) steps")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { rows in
                    let ids = rows.map { cooking.recipes[$0].id }
                    Task { await cooking.remove(ids) }
                }
            }
            .overlay {
                if cooking.recipes.isEmpty {
                    ContentUnavailableView("No recipes yet", systemImage: "fork.knife", description: Text("Copy a recipe from anywhere, and paste it here. It stays on this phone."))
                }
            }
            .navigationTitle("Recipes")
            .navigationDestination(for: String.self) { CookView(id: $0) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Add a recipe", systemImage: "plus") { isAdding = true } }
            }
        }
        .sheet(isPresented: $isAdding) { AddRecipeView() }
        .alert("That didn't work", isPresented: Binding(get: { cooking.problem != nil }, set: { if !$0 { cooking.problem = nil } })) {
            Button("OK") {}
        } message: { Text(cooking.problem ?? "") }
        .task { await cooking.refresh() }
    }
}

struct AddRecipeView: View {
    @Environment(Cooking.self) private var cooking
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("The title first, then the ingredients, then each step on a line of its own.").font(.subheadline).foregroundStyle(.secondary)
                PasteButton(payloadType: String.self) { pasted in
                    let all = pasted.joined(separator: "\n")
                    Task { @MainActor in text = all }
                }
                TextEditor(text: $text)
                    .accessibilityLabel("Recipe")
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(.quaternary) }
                if let problem { Text(problem).foregroundStyle(.red) }
            }
            .padding()
            .navigationTitle("Add a recipe")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            problem = await cooking.add(text)
                            if problem == nil { dismiss() }
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
