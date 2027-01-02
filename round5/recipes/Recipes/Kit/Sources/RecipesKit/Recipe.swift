import Foundation

/// A recipe as it was pasted. Its lines are cut and sorted, and never rewritten, so every amount is the recipe's own.
public struct Recipe: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var title: String
    public var ingredients: [String]
    public var steps: [String]
    /// Everything else, such as servings and tips.
    public var notes: [String]
    /// The text as it was pasted.
    public var text: String

    /// Nil when there is nothing in it to read step by step.
    public init?(pasted text: String, id: String = UUID().uuidString) {
        var lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        let hasHeadings = lines.contains { Part(heading: $0) == .steps || Part(heading: $0) == .ingredients }
        guard let first = lines.first else { return nil }
        var title = "Recipe"
        if Part(heading: first) == nil, !Self.isNumbered(first), lines.count > 1 {
            title = first.trimmingCharacters(in: CharacterSet(charactersIn: "#*_ "))
            lines.removeFirst()
        }

        var part = hasHeadings ? Part.notes : .ingredients
        var ingredients: [String] = [], steps: [String] = [], notes: [String] = []
        var group = ""
        // Text copied from a page or a PDF often breaks in the middle of a sentence. Numbers show where steps begin.
        var isNumbered = false
        for line in lines {
            if let next = Part(heading: line) {
                part = next
                group = ""
                isNumbered = false
                continue
            }
            if !hasHeadings, part == .ingredients, !Self.looksLikeIngredient(line), !Self.isGroup(line) { part = .steps }
            let plain = Self.withoutBullet(line)
            if part != .notes, Self.isGroup(plain) {
                group = plain + " "
                continue
            }
            switch part {
            case .ingredients: ingredients.append(group + plain)
            case .notes: notes.append(plain)
            case .steps:
                let startsHere = Self.isNumbered(line)
                if startsHere { isNumbered = true }
                if isNumbered, !startsHere, !steps.isEmpty, group.isEmpty {
                    steps[steps.count - 1] += " " + plain
                } else if let step = Self.withoutNumber(plain) {
                    steps.append(group + step)
                    group = ""
                }
            }
        }
        // One long paragraph is read sentence by sentence.
        if steps.count == 1 { steps = Self.sentences(steps[0]) }
        guard !steps.isEmpty else { return nil }
        self.id = id
        self.title = title
        self.ingredients = ingredients
        self.steps = steps
        self.notes = notes
        self.text = text
    }

    private enum Part {
        case ingredients, steps, notes

        init?(heading line: String) {
            let words = line.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
            switch words {
            case "ingredients", "ingredient list", "you need", "you will need", "what you need", "what youll need", "youll need", "shopping list": self = .ingredients
            case "method", "directions", "direction", "instructions", "instruction", "preparation", "steps", "procedure", "how to make it", "what to do", "cooking instructions", "cooking method": self = .steps
            case "notes", "note", "tips", "tip", "nutrition", "nutrition facts", "nutritional information", "recipe notes", "storage", "equipment": self = .notes
            default: return nil
            }
        }
    }

    /// Such as "For the sauce:".
    private static func isGroup(_ line: String) -> Bool { line.hasSuffix(":") && line.split(separator: " ").count <= 6 }

    private static func isNumbered(_ line: String) -> Bool { line.range(of: #"^(?:[sS]tep\s+)?\d{1,2}\s*[.):]\s+\S|^[sS]tep\s+\d{1,2}\b"#, options: .regularExpression) != nil }

    /// Nil for a line that is only a number, such as "Step 2".
    private static func withoutNumber(_ line: String) -> String? {
        let rest = line.replacingOccurrences(of: #"^(?:[sS]tep\s+\d{1,2}\b\s*[.):–-]*|\d{1,2}\s*[.):]\s)\s*"#, with: "", options: .regularExpression)
        return rest.contains { $0.isLetter || $0.isNumber } ? rest : nil
    }

    private static func withoutBullet(_ line: String) -> String {
        line.replacingOccurrences(of: #"^(?:[•▢☐□◦‣·*–—-]|\[[ xX]?\])\s*(?=\S)"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    private static func looksLikeIngredient(_ line: String) -> Bool {
        if isNumbered(line) { return false }
        let plain = withoutBullet(line)
        let isShort = plain.split(separator: " ").count <= 12 && !plain.hasSuffix(".")
        return isShort && (plain != line || plain.first.map { $0.isNumber } == true)
    }

    private static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"(?<=[a-z\d)°][.!?])\s+(?=[A-Z])"#, with: "\n", options: .regularExpression).components(separatedBy: "\n")
    }
}
