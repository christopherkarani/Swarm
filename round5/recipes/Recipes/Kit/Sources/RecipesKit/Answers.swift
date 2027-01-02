import Foundation
import Swarm

/// The open recipe, as the agent sees it.
@Generable public struct Page {
    public var ingredients: [String]
    public var steps: [String]
    public var notes: [String]
    /// The step the person is at. The first one is 0.
    public var place: Int
}

@Generable public struct Picked {
    /// The numbers of the lines that answer the question. Empty if no line does.
    public var numbers: [Int]
}

/// Lines of the recipe that answer a question by its words alone.
public func linesAbout(_ question: String, _ page: Page) -> [String] {
    let words = Words.list(question)
    let common: Set = ["how", "much", "many", "what", "what's", "is", "are", "the", "a", "an", "of", "do", "does", "i", "we", "you", "need", "it", "in", "for", "to", "at", "should", "be", "have", "there", "put", "add", "use", "again", "was", "were", "that", "this", "which", "when", "with", "and", "or", "my", "me", "tell", "long", "some", "any", "on", "no", "can", "will", "go", "goes", "so", "please", "recipe", "step", "amount", "temperature", "hot", "cook", "time", "minutes", "about", "degrees", "then", "if", "not", "don't", "want", "know", "okay", "must"]
    let wanted = Set(words.filter { !common.contains($0) && $0.count > 1 }.map(stem))
    func about(_ lines: [String]) -> [String] {
        // Lines that name everything asked for come before those that name a part of it.
        let counts = lines.map { line in Set(Words.list(line).map(stem)).intersection(wanted).count }
        guard let most = counts.max(), most > 0, 2 * most >= wanted.count else { return [] }
        return zip(lines, counts).filter { $0.1 == most }.map(\.0)
    }
    let now = page.steps.indices.contains(page.place) ? [page.steps[page.place]] : []
    if words.contains("temperature") || words.contains("hot") || words.contains("degrees") {
        func isHot(_ line: String) -> Bool { line.range(of: #"\d\s*(°|º|degrees|[CF]\b)|gas mark"#, options: .regularExpression) != nil }
        return Array((now.filter(isHot) + (page.steps + page.notes).filter { isHot($0) && !now.contains($0) }).prefix(2))
    }
    if words.contains("long"), words.contains("how") {
        func isTimed(_ line: String) -> Bool { !Words.durations(line).isEmpty }
        if wanted.isEmpty { return now.filter(isTimed) }
        return Array(about((page.steps + page.notes).filter(isTimed)).prefix(2))
    }
    if wanted.isEmpty { return [] }
    let isAmount = words.contains("much") || words.contains("many") || words.contains("need")
    let found = about(page.ingredients)
    return Array((found.isEmpty && isAmount ? about(now + page.steps) : found).prefix(4))
}

private func stem(_ word: String) -> String {
    if word.hasSuffix("oes"), word.count > 4 { return String(word.dropLast(2)) }
    if word.hasSuffix("ies"), word.count > 4 { return word.dropLast(3) + "y" }
    return word.hasSuffix("s") && !word.hasSuffix("ss") && word.count > 3 ? String(word.dropLast()) : word
}

private func allLines(_ page: Page) -> [String] { page.ingredients + page.steps + page.notes }

/// The recipe with a number before each line, for the model to point at.
public func numberedLines(_ page: Page, _ question: String) -> String {
    "Question: \(question)\nThe person is at: \(page.steps.indices.contains(page.place) ? page.steps[page.place] : "the end")\n"
        + allLines(page).enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "\n")
}

public func pickedLines(_ picked: Picked, _ page: Page) -> [String] {
    let lines = allLines(page)
    return picked.numbers.prefix(3).filter { lines.indices.contains($0 - 1) }.map { lines[$0 - 1] }
}

public func readOut(_ lines: [String]) -> String {
    lines.isEmpty ? notFoundText : lines.map { $0.last.map { ".!?".contains($0) } == true ? $0 : $0 + "." }.joined(separator: " ")
}

public func ingredientsOf(_ page: Page) -> String {
    page.ingredients.isEmpty ? "This recipe has no list of ingredients." : "Here is the list. " + readOut(page.ingredients)
}

public func allSaid(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: " ") }

public let helpText = "You can say next, go back, repeat, go to step three, or ingredients. For a timer, say: timer for ten minutes. You can also ask how much of something you need."
public let notFoundText = "I didn't find that in the recipe."
