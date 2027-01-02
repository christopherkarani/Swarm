import Foundation
import Swarm

/// What there is to know before answering: read once for each thing that is said.
@Generable public struct Kitchen {
    public var recipes: [Title]
    public var open: Recipe?
    /// 0 before the first step.
    public var step: Int
    public var timers: [KitchenTimer]
}

@Generable public struct Title: Identifiable {
    public var id: String
    public var title: String
    /// Where they were lately.
    public var step: Int?
}

@Generable public struct Place {
    public var recipe: String
    public var step: Int
}

@Generable public struct NewTimer {
    public var label: String
    public var seconds: Int
}

@Generable public struct KitchenTimer: Identifiable {
    public var id: String
    public var label: String
    public var ends: Date
    /// Below zero when its time is up.
    public var secondsLeft: Int
    /// How often the person was told that its time is up.
    public var rang: Int
}

@Generable public enum WishKind: String {
    case next, back, again, goTo, open, startOver, ingredients, recipes, question, startTimer, timeLeft, stopTimer, quiet, help, unclear
}

/// What a model makes of words that the plain rules don't know. It holds no numbers or texts to say, only choices.
@Generable public struct Sorted {
    /// `next` and `back` move by one step, `again` repeats the step, `open` picks another recipe, `quiet` needs no answer.
    public var kind: WishKind
    /// For `open`: the exact title from the list, or nothing if none fits.
    public var recipe: String?
    /// For `question`: the numbers of the lines that answer it.
    public var lines: [Int]
}

/// What a model is shown.
@Generable public struct Situation {
    public var said: String
    public var titles: [String]
    public var step: Int
    /// The open recipe, as numbered lines.
    public var recipe: [String]
}

/// What the person wants, with everything in it taken from their own words or checked against the recipe.
@Generable public struct Wish {
    public var kind: WishKind
    public var recipes: [String] = []
    public var step: Int? = nil
    public var seconds: Int? = nil
    public var label: String? = nil
    public var lines: [Int] = []
    /// For "set a timer for ten minutes and go on": where to move as well.
    public var thenMove: WishKind? = nil
}

/// What happens, and what is said.
@Generable public struct Plan {
    public var goTo: Place? = nil
    public var start: NewTimer? = nil
    public var stop: [String] = []
    public var say: String
}
