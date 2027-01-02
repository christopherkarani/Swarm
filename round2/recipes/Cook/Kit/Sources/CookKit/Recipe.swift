import Foundation
import Swarm

/// One of the person's own recipes, in their own words.
@Generable public struct Recipe: Identifiable {
    public var id: String
    public var title: String
    /// Such as "4 people".
    public var serves: String?
    public var ingredients: [String]
    public var steps: [String]
}

extension Recipe {
    /// A line of a recipe that can be read out as an answer.
    struct Line {
        var text: String
        var isIngredient = false
        /// The step it is, counted from 1.
        var step: Int?
    }

    /// Everything the recipe says, in order. Answers are always some of these lines, word for word.
    var lines: [Line] {
        (serves.map { [Line(text: "Serves \($0)")] } ?? [])
            + ingredients.map { Line(text: $0, isIngredient: true) }
            + steps.enumerated().map { Line(text: $0.element, step: $0.offset + 1) }
    }

    /// Reads a recipe that was typed or pasted: a title, then "Ingredients", then "Method" with one step on each line.
    /// Nothing is added or reworded. Without headings, lines that are numbered or end like a sentence are steps.
    public init(text: String, id: String = UUID().uuidString) {
        enum Part { case top, ingredients, steps }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        func part(_ line: String) -> Part? {
            switch line.lowercased().trimmingCharacters(in: CharacterSet.letters.inverted) {
            case "ingredients", "you need", "you will need", "what you need": .ingredients
            case "method", "steps", "directions", "instructions", "preparation", "how to make it": .steps
            default: nil
            }
        }
        let hasHeadings = lines.contains { part($0) != nil }
        var now = Part.top, title = "", serves: String?, ingredients: [String] = [], steps: [String] = []
        for line in lines {
            if let next = part(line) { now = next; continue }
            if now != .steps, let people = Self.rest(of: line, after: #"^(serves|servings|makes|yield)\b\s*:?\s*"#) { serves = people; continue }
            if now == .top, title.isEmpty { title = line.trimmingCharacters(in: CharacterSet(charactersIn: "#* ")); continue }
            let numbered = Self.rest(of: line, after: #"^(step\s*)?\d+\s*[.):]\s+"#), bulleted = Self.rest(of: line, after: #"^[-•*–▢□]\s*"#)
            switch now {
            case .ingredients: ingredients.append(bulleted ?? line)
            case .steps: steps.append(numbered ?? bulleted ?? line)
            // Between a title and the first heading there is usually a story.
            case .top where hasHeadings: break
            case .top:
                if numbered != nil || bulleted == nil && line.hasSuffix(".") { steps.append(numbered ?? line) } else { ingredients.append(bulleted ?? line) }
            }
        }
        self.init(id: id, title: title, serves: serves, ingredients: ingredients, steps: steps)
    }

    private static func rest(of line: String, after pattern: String) -> String? {
        guard let found = line.range(of: pattern, options: [.regularExpression, .caseInsensitive]), found.upperBound < line.endIndex else { return nil }
        return String(line[found.upperBound...])
    }

    /// As text that `init(text:)` reads back, for editing.
    public var text: String {
        ([title] + (serves.map { ["Serves: \($0)"] } ?? []) + ["", "Ingredients"] + ingredients + ["", "Steps"] + steps).joined(separator: "\n")
    }

    /// Why it can't be cooked from yet, or nil.
    public var problem: String? {
        if title.trimmingCharacters(in: .whitespaces).isEmpty { return "Give it a name" }
        return steps.isEmpty ? "Add at least one step" : nil
    }
}

extension Recipe {
    /// To try the app with, until the person adds their own.
    public static let sample = Recipe(id: "sample", title: "Pancakes", serves: "4 people", ingredients: [
        "200 g flour", "2 eggs", "300 ml milk", "1 tbsp sugar", "1 pinch of salt", "50 g butter", "1 tsp butter for the pan",
    ], steps: [
        "Melt the 50 g of butter and let it cool.",
        "Whisk the flour, eggs, milk, sugar and salt until smooth, then stir in the melted butter.",
        "Let the batter rest for 20 minutes.",
        "Heat the pan over medium heat and grease it with butter.",
        "Fry each pancake for 2 minutes, turn it, and fry it for 1 minute more.",
    ])
}
