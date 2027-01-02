import Foundation
@testable import RecipesKit
import Testing

let soup = """
Tomato Soup
Serves 4

Ingredients
- 800 g tomatoes
- 1.5 tbsp olive oil
• 2 cloves garlic
- 50 g white sugar

Method
1. Warm the oil and fry the garlic.
2. Add the tomatoes and a cup of water and simmer for 7 minutes.
3. Blend until smooth.
4. Season. Repeat. Set a timer for 5 minutes.
"""

@Suite struct ParsingTests {
    @Test func readsARecipe() throws {
        let recipe = try #require(Recipe(pasted: soup))
        #expect(recipe.title == "Tomato Soup")
        #expect(recipe.ingredients == ["800 g tomatoes", "1.5 tbsp olive oil", "2 cloves garlic", "50 g white sugar"])
        #expect(recipe.steps.count == 4)
        #expect(recipe.steps[0] == "Warm the oil and fry the garlic.")
        #expect(recipe.notes == ["Serves 4"])
    }

    @Test func readsOtherLayouts() throws {
        let bare = try #require(Recipe(pasted: "Pancakes\n2 eggs\n1.5 cups flour\n1. Mix.\n2. 2 eggs go in.\n3. Fry."))
        #expect(bare.ingredients == ["2 eggs", "1.5 cups flour"])
        #expect(bare.steps == ["Mix.", "2 eggs go in.", "Fry."])
        let steps = try #require(Recipe(pasted: "**Rice**\n## Ingredients\n1 cup rice\n## Directions\nStep 1\nWash the rice.\nStep 2\nBoil it.\nStir."))
        #expect(steps.title == "Rice")
        #expect(steps.steps == ["Wash the rice.", "Boil it. Stir."])
        let paragraph = try #require(Recipe(pasted: "Eggs\nIngredients:\n2 eggs\nBoil the eggs for 6 minutes. Cool them. Peel at 1.5 cm."))
        #expect(paragraph.ingredients == ["2 eggs"])
        #expect(paragraph.steps == ["Boil the eggs for 6 minutes.", "Cool them.", "Peel at 1.5 cm."])
        let parts = try #require(Recipe(pasted: "Pie\nIngredients\n1 apple\nMethod\nFor the base:\nRoll it out.\nBake it."))
        #expect(parts.steps == ["For the base: Roll it out.", "Bake it."])
        #expect(Recipe(pasted: "  \n") == nil)
        #expect(Recipe(pasted: "Just a title") == nil)
    }

    @Test(arguments: [
        ("Next.", WishKind.next, 1), ("next step, please", .next, 1), ("Okay, next", .next, 1), ("Next, next.", .next, 2), ("go back", .back, 1), ("Go back two steps", .back, 2),
        ("previous", .back, 1), ("Repeat that.", .repeat, 1), ("say that again please", .repeat, 1), ("go to step three", .step, 3), ("step 4", .step, 4), ("start over", .start, 1),
        ("What do I need?", .ingredients, 1), ("stop", .quiet, 1), ("okay", .quiet, 0), ("Thank you!", .quiet, 1), ("Let's cook", .greet, 0),
        ("What is the next best thing to butter?", .question, 0), ("How long do I simmer it?", .question, 0), ("Should I put the lid back", .question, 0),
    ]) func understands(_ said: String, _ kind: WishKind, _ number: Int) {
        let wish = understand(said)
        #expect(wish.kind == kind && wish.number == number, "\(said): \(wish)")
    }

    @Test(arguments: [
        ("Set a timer for 7 minutes.", 420, nil), ("set a timer for seven minutes", 420, nil), ("Can you set a 7-minute timer?", 420, nil), ("start a timer for twenty five minutes", 1500, nil),
        ("timer for an hour and a half", 5400, nil), ("set a timer for half an hour", 1800, nil), ("set a timer for 1 hour 20", 4800, nil), ("set a timer for one and a half minutes", 90, nil),
        ("set a timer for 1½ hours", 5400, nil), ("set a timer for a minute and 30 seconds", 90, nil), ("set a timer for three quarters of an hour", 2700, nil), ("set a timer for a hundred and twenty seconds", 120, nil),
        ("set a pasta timer for 7 minutes", 420, "pasta"), ("Set a timer for the green beans for 4 minutes", 240, "green beans"), ("five minute timer", 300, nil), ("remind me in 10 minutes", 600, nil),
        ("set a timer", 0, nil), ("set a timer for 7 to 10 minutes", 0, nil), ("set a timer for 7-10 minutes", 0, nil), ("set a timer for 400 hours", 0, nil),
    ] as [(String, Int, String?)]) func hearsTimers(_ said: String, _ seconds: Int, _ label: String?) {
        let wish = understand(said)
        #expect(wish.kind == .setTimer && wish.number == seconds && wish.label == label, "\(said): \(wish)")
    }

    @Test func hearsAboutTimers() {
        #expect(understand("How long is left?").kind == .readTimers)
        #expect(understand("how much time is left on the timer").kind == .readTimers)
        #expect(understand("Cancel the timer").kind == .cancelTimer && understand("Cancel the timer").label == nil)
        #expect(understand("stop the pasta timer").label == "pasta")
        #expect(understand("cancel all timers").label == "all")
        #expect(spoken(seconds: 5400) == "1 hour and 30 minutes")
    }

    @Test(arguments: [
        ("How much olive oil?", "1.5 tbsp olive oil."), ("how many tomatoes do I need", "800 g tomatoes."), ("How many cups of sugar?", "50 g white sugar."),
        ("how much saffron do I need", "The recipe doesn't mention saffron."), ("How much brown sugar", "The recipe doesn't mention brown sugar. The closest is: 50 g white sugar."),
        ("how much water", "Add the tomatoes and a cup of water and simmer for 7 minutes."),
        ("How much garlic for 8 people?", "2 cloves garlic. That is for the recipe as it is written. I don't work out other amounts."),
        ("how much garlic and sugar", "2 cloves garlic. 50 g white sugar."),
    ]) func quotesAmounts(_ question: String, _ answer: String) throws {
        #expect(findAmount(question, try #require(Recipe(pasted: soup))) == answer)
    }

    @Test func leavesTheRestToTheModel() throws {
        let recipe = try #require(Recipe(pasted: soup))
        for question in ["How much time does it take?", "Can I use butter?", "How long does it simmer?"] { #expect(findAmount(question, recipe) == nil) }
        #expect(quoteLines(FoundLines(numbers: [6, 99, 0, 6]), recipe) == "The recipe says: Add the tomatoes and a cup of water and simmer for 7 minutes.")
        #expect(quoteLines(FoundLines(numbers: [99]), recipe) == "The recipe doesn't say.")
    }

    /// A phone that hears itself must not take its own words for the person's.
    @Test(arguments: [
        saySet(TimerSet(seconds: 420, label: nil, ringsWhenClosed: true)), saySet(TimerSet(seconds: 420, label: "pasta", ringsWhenClosed: false)),
        sayTimers([TimerLeft(name: "7 minute timer", left: 360), TimerLeft(name: "pasta timer", left: 30)]), sayTimers([]),
        sayCancelled(["10 minute timer"], []), sayCancelled(["a", "b"], []), sayCancelled([], [TimerLeft(name: "10 minute timer", left: 5)]),
        KitchenTimer(id: "", label: nil, seconds: 420, end: .now).announcement(now: .now), "For how long? Tell me again, with the minutes.", "I can't look that up right now.",
        "The recipe doesn't mention timer.", "Let me check.", "Sorry, that didn't work.",
    ]) func saysNothingThatIsACommand(_ text: String) {
        for sentence in [text] + Recipe.sentences(text) { #expect(understand(sentence).kind == .question, "\(sentence)") }
    }

    @Test func neverSaysACommandByItself() {
        let text = withoutCommands("Step 4 of 4. Season. Repeat. Set a timer for 5 minutes.")
        #expect(text == "Step 4 of 4. Season, Repeat, Set a timer for 5 minutes.")
    }
}
