import Foundation
import Swarm

/// A recipe as it was pasted, cut into lines. Nothing in it is ever reworded.
@Generable public struct Recipe {
    public var id: String
    public var title: String
    public var ingredients: [String]
    public var steps: [String]
    /// What is neither, such as "Serves 4".
    public var notes: [String]
}

extension Recipe {
    /// Every line, in the order in which they are numbered for the model.
    var lines: [String] { ingredients + steps + notes }

    /// Reads pasted text. Nil when there is no step in it.
    public init?(pasted text: String, id: String = UUID().uuidString) {
        enum Part { case top, ingredients, method, notes }
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let hasIngredients = lines.contains { Self.heading($0) == "ingredients" }
        let hasMethod = lines.contains { Self.heading($0) == "method" }
        var title: String?, ingredients: [String] = [], steps: [String] = [], notes: [String] = []
        var part = Part.top, isNumbered = false, prefix = ""

        func addStep(_ line: String) {
            let (text, hasNumber) = Self.withoutNumber(line, inMethod: true)
            let bare = Self.withoutBullet(text)
            if hasNumber {
                isNumbered = true
                steps.append(prefix + bare)
                prefix = ""
            } else if bare.hasSuffix(":"), bare.count < 50 {
                prefix = bare + " "
            } else if isNumbered, prefix.isEmpty, !steps.isEmpty {
                // The rest of a numbered step, on a line of its own.
                steps[steps.count - 1] += (steps[steps.count - 1].isEmpty ? "" : " ") + bare
            } else {
                steps.append(prefix + bare)
                prefix = ""
            }
        }

        for line in lines {
            switch Self.heading(line) {
            case "ingredients": part = .ingredients; continue
            case "method": part = .method; continue
            case "notes": part = .notes; continue
            default: break
            }
            if title == nil, part == .top, !Self.withoutNumber(line, inMethod: false).hasNumber {
                title = line.trimmingCharacters(in: CharacterSet(charactersIn: "#* "))
                continue
            }
            switch part {
            case .method: addStep(line)
            case .notes: notes.append(Self.withoutBullet(line))
            case .ingredients:
                if !hasMethod, Self.withoutNumber(line, inMethod: false).hasNumber || Self.isSentence(line) {
                    part = .method
                    addStep(line)
                } else { ingredients.append(Self.withoutBullet(line)) }
            case .top:
                if hasIngredients || (hasMethod && !Self.isAmount(line)) {
                    notes.append(line)
                } else if Self.withoutNumber(line, inMethod: false).hasNumber {
                    if !hasMethod { part = .method }
                    addStep(line)
                } else if Self.isAmount(line) {
                    ingredients.append(Self.withoutBullet(line))
                } else { addStep(line) }
            }
        }
        steps.removeAll { $0.isEmpty }
        // One paragraph for everything can't be cooked step by step.
        if steps.count == 1, !isNumbered { steps = Self.sentences(steps[0]) }
        guard !steps.isEmpty else { return nil }
        self.init(id: id, title: title ?? "Recipe", ingredients: ingredients, steps: steps, notes: notes)
    }

    private static func heading(_ line: String) -> String? {
        let word = line.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#*:_ "))
        switch word {
        case "ingredients", "you will need", "you'll need", "what you need": return "ingredients"
        case "method", "directions", "instructions", "steps", "preparation", "how to make it", "cooking instructions": return "method"
        case "notes", "note", "tips", "nutrition", "recipe notes", "chef's notes": return "notes"
        default: return nil
        }
    }

    private static func withoutNumber(_ line: String, inMethod: Bool) -> (text: String, hasNumber: Bool) {
        // "1. Mix" and "Step 1", but "1.5 cups" is an amount.
        let patterns = [#"^[#*\s]*step\s+\d{1,2}\b[\s.:)*–-]*"#, inMethod ? #"^\d{1,2}\s*[.):](?:\s+|(?!\d))"# : #"^\d{1,2}\s*[.):]\s*(?![\d\s])"#]
        for pattern in patterns {
            if let found = line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) { return (String(line[found.upperBound...]), true) }
        }
        return (line, false)
    }

    private static func withoutBullet(_ line: String) -> String {
        line.replacingOccurrences(of: #"^[-–—•·*▢□☐◦]+\s*"#, with: "", options: .regularExpression)
    }

    private static func isAmount(_ line: String) -> Bool {
        line.count < 70 && !isSentence(line) && line.range(of: #"^([-–—•·*▢□☐◦]|\d|[½¼¾⅓⅔⅛])"#, options: .regularExpression) != nil
    }

    private static func isSentence(_ line: String) -> Bool {
        line.hasSuffix(".") && line.split(separator: " ").count > 4 && line.first?.isLetter == true
    }

    /// Cut where a full stop is followed by a space and a capital letter.
    static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: #"([.!?])\s+(?=[A-Z])"#, with: "$1\n", options: .regularExpression)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}
