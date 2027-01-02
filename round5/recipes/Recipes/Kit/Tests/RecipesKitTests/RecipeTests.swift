import Foundation
@testable import RecipesKit
import Testing

let pancakes = """
Pancakes
Serves 4

Ingredients
- 250 g flour
- 2 eggs
- 1 1/2 cups milk
For the sauce:
• 1/2 tsp salt
• 20 g butter

Method
1. Whisk the flour, eggs and milk until smooth, and let it
rest for 10 minutes.
2. Melt the butter at 180 °C.
3. Fry each pancake for 2 to 3 minutes.
4. Turn it over and fry it for 1 minute more, then stir the sauce well before you go on.
5. Serve.

Notes
Keeps for a day.
"""

@Suite struct RecipeTests {
    @Test func readsHeadingsNumbersAndBrokenLines() throws {
        let recipe = try #require(Recipe(pasted: pancakes))
        #expect(recipe.title == "Pancakes")
        #expect(recipe.ingredients == ["250 g flour", "2 eggs", "1 1/2 cups milk", "For the sauce: 1/2 tsp salt", "For the sauce: 20 g butter"])
        #expect(recipe.steps.count == 5)
        #expect(recipe.steps[0] == "Whisk the flour, eggs and milk until smooth, and let it rest for 10 minutes.")
        #expect(recipe.notes == ["Serves 4", "Keeps for a day."])
    }

    @Test func readsOneWithoutHeadings() throws {
        let recipe = try #require(Recipe(pasted: "Rice\n200 g rice\n½ tsp salt\nRinse the rice.\nBoil it for 12 minutes."))
        #expect(recipe.ingredients == ["200 g rice", "½ tsp salt"])
        #expect(recipe.steps == ["Rinse the rice.", "Boil it for 12 minutes."])
    }

    @Test func cutsOneParagraph() throws {
        let recipe = try #require(Recipe(pasted: "Tea\n\nDirections:\nBoil 1.5 dl water. Add the tea. Wait 3 min. and then pour."))
        #expect(recipe.steps == ["Boil 1.5 dl water.", "Add the tea.", "Wait 3 min. and then pour."])
    }

    @Test func keepsNumbersThatArentStepNumbers() throws {
        let recipe = try #require(Recipe(pasted: "X\nIngredients:\n2.5 dl cream\n1 egg\nSteps\nStep 1\n2 eggs go in first.\nStep 2: Add 2.5 dl cream.\n3) 1 more egg."))
        #expect(recipe.ingredients == ["2.5 dl cream", "1 egg"])
        #expect(recipe.steps == ["2 eggs go in first.", "Add 2.5 dl cream.", "1 more egg."])
    }

    @Test func saysSoWhenThereIsNothingToRead() {
        #expect(Recipe(pasted: " \n ") == nil)
        #expect(Recipe(pasted: "Soup\nIngredients\n1 leek") == nil)
    }
}

struct Saying: Sendable {
    let said: String, orders: [Order]
    init(_ said: String, _ orders: [Order]) { self.said = said; self.orders = orders }
}

private let sayings: [Saying] = [
    Saying("Next.", [Order(.walk, 1)]), Saying("next next, next", [Order(.walk, 3)]), Saying("Okay, next step please", [Order(.walk, 1)]), Saying("What's next?", [Order(.walk, 1)]),
    Saying("next\nnext", [Order(.walk, 2)]), Saying("go back", [Order(.walk, -1)]), Saying("Go back two steps.", [Order(.walk, -2)]), Saying("go back go back", [Order(.walk, -2)]),
    Saying("Repeat that, please", [Order(.walk, 0)]), Saying("say that again", [Order(.walk, 0)]), Saying("repeat repeat", [Order(.walk, 0)]), Saying("next, go back", [Order(.walk, 0)]),
    Saying("go to step three", [Order(.goTo, 3)]), Saying("go back to step 2", [Order(.goTo, 2)]), Saying("start over", [Order(.goTo, 1)]),
    Saying("stop", [Order(.pause)]), Saying("continue", [Order(.goOn)]), Saying("thank you", [Order(.nothing)]), Saying("uh next one mate", [Order(.walk, 1)]),
    Saying("Set a timer for 10 minutes.", [Order(.timer, 600)]), Saying("set a ten-minute timer", [Order(.timer, 600)]), Saying("timer twenty five minutes", [Order(.timer, 1500)]),
    Saying("start a timer for an hour and a half", [Order(.timer, 5400)]), Saying("set a timer for half an hour", [Order(.timer, 1800)]), Saying("timer for 1 hour and 20 minutes", [Order(.timer, 4800)]),
    Saying("one and a half hours timer", [Order(.timer, 5400)]), Saying("ten minutes", [Order(.timer, 600)]), Saying("set a pasta timer for 8 minutes", [Order(.timer, 480, "pasta")]),
    Saying("set a timer for 8 minutes for the pasta", [Order(.timer, 480, "pasta")]), Saying("set a timer for the pasta for 8 minutes", [Order(.timer, 480, "pasta")]),
    Saying("remind me in 5 minutes to stir the sauce", [Order(.timer, 300, "stir the sauce")]), Saying("set a timer", [Order(.timer)]), Saying("set a timer for the eggs", [Order(.timer, 0, "eggs")]),
    Saying("next and set a timer for 90 seconds", [Order(.walk, 1), Order(.timer, 90)]), Saying("set a timer for 5 minutes and next", [Order(.timer, 300), Order(.walk, 1)]),
    Saying("set a timer for 2 minutes and 30 seconds", [Order(.timer, 150)]), Saying("cancel the timer", [Order(.cancelTimer)]), Saying("stop the pasta timer", [Order(.cancelTimer, 0, "pasta")]),
    Saying("cancel the ten minute timer", [Order(.cancelTimer, 600)]), Saying("cancel all timers", [Order(.cancelTimer, 0, "all")]), Saying("how much time is left on the timer?", [Order(.timeLeft)]),
    Saying("what are the ingredients?", [Order(.ingredients)]),
    Saying("how much flour?", [Order(.question, 0, "how much flour?")]), Saying("don't go back", [Order(.question, 0, "don't go back")]),
]

@Suite struct OrderTests {
    @Test(arguments: sayings) func understands(_ saying: Saying) { #expect(ordersIn(saying.said) == saying.orders) }

    @Test(arguments: ["Next step", "go back 3 steps", "next next", "repeat that", "go to step 12", "what's in it", "start over", "stop", "go on", "set a timer", "help", "cancel all timers", "how long is left", "okay next"])
    func commandsAreAlwaysHeard(_ said: String) throws {
        let plain = try #require(plainCommand(said))
        #expect(alwaysHeard.contains(plain), "\(plain)")
        #expect(ordersIn(plain) == ordersIn(said))
    }

    @Test(arguments: ["timer for 1 hour and 30 minutes for the bread", "set a pasta timer for 8 minutes", "cancel the 10 minute timer", "next, and timer for 5 minutes", "cancel the egg timer"])
    func plainWordsMeanTheSame(_ said: String) throws { #expect(ordersIn(try #require(plainCommand(said))) == ordersIn(said)) }

    /// If the microphone hears the voice, nothing may happen.
    @Test func itsOwnWordsArentCommands() {
        let timer = CookTimer(id: "1", name: "", seconds: 600, ends: .now), pasta = CookTimer(id: "2", name: "pasta", seconds: 600, ends: .now)
        for text in [timer.announcement(at: .now), pasta.announcement(at: .now), "Your 10 minute timer is over.", timer.announcement(at: .now + 300), helpText, notFoundText, "I'll call you in 10 minutes.", "I'll call you in 10 minutes, for pasta.",
                     "For how long? Say it like this: timer for ten minutes.", "That was the last step. Enjoy your meal.", "Step 2 of 5.", "The 10 minute timer has 4 minutes to go.", "The pasta timer is off.", "Let it rest for 10 minutes."] {
            #expect(plainCommand(text) == nil, "\(text)")
        }
    }

    @Test func findsTimesInSteps() {
        #expect(Words.durations("Fry for 2 to 3 minutes, then bake 1 hour 10 min.") == [120, 4200])
        #expect(Words.durations("Simmer 10–12 minutes at 180 °C") == [600])
        #expect(Words.durations("Add 2 eggs and a pinch of salt") == [])
    }

    @Test func findsLinesForQuestions() throws {
        let recipe = try #require(Recipe(pasted: pancakes))
        let page = Page(ingredients: recipe.ingredients, steps: recipe.steps, notes: recipe.notes, place: 2)
        #expect(linesAbout("How much flour do I need?", page) == ["250 g flour"])
        #expect(linesAbout("how many eggs", page) == ["2 eggs"])
        #expect(linesAbout("how much butter goes in the sauce", page) == ["For the sauce: 20 g butter"])
        #expect(linesAbout("what temperature?", page) == ["Melt the butter at 180 °C."])
        #expect(linesAbout("how long?", page) == ["Fry each pancake for 2 to 3 minutes."])
        #expect(linesAbout("how much sugar", page) == [])
    }
}
