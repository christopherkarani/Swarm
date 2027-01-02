@testable import CookKit
import Foundation
import Swarm
import SwarmTesting
import Testing

@Suite struct Cooking {
    @Test func goesStepByStep() async throws {
        let talk = talk(try await store())
        #expect(try await talk.says("Let's make the pancakes") == "Pancakes. It has 7 ingredients and 5 steps. Shall we begin?")
        #expect(try await talk.says("Yes.") == "Step 1 of 5. Melt the 50 grams of butter and let it cool.")
        #expect(try await talk.says("Okay, next please")?.hasPrefix("Step 2 of 5.") == true)
        #expect(try await talk.says("Repeat that")?.hasPrefix("Step 2 of 5.") == true)
        #expect(try await talk.says("Go back")?.hasPrefix("Step 1 of 5.") == true)
        #expect(try await talk.says("back")?.hasPrefix("This is where it begins. Step 1") == true)
        #expect(try await talk.says("go to step five")?.hasPrefix("Step 5 of 5, the last one.") == true)
        #expect(try await talk.says("next") == "That was the last step. Enjoy your meal.")
        #expect(try await talk.says("step 99999999999999999999999") != nil)
        #expect(try await talk.says("what's the third step")?.hasPrefix("Step 3 of 5.") == true)
        #expect(try await talk.says("start over")?.hasPrefix("Step 1 of 5.") == true)
    }

    @Test func keepsThePlaceAfterTheAppCloses() async throws {
        let place = folder()
        do {
            let kitchen = try KitchenStore(place)
            try await kitchen.save(.sample)
            let talk = talk(kitchen)
            for text in ["pancakes", "next", "next", "next"] { try await talk.says(text) }
        }
        let kitchen = try KitchenStore(place)
        #expect(greeting(await kitchen.look()) == "Pancakes. Step 3 of 5. Let the batter rest for 20 minutes.")
        #expect(try await talk(kitchen).says("next")?.hasPrefix("Step 4") == true)
    }

    @Test func aQuestionDoesNotMoveThePlace() async throws {
        let talk = talk(try await store())
        for text in ["pancakes", "next", "next"] { try await talk.says(text) }
        #expect(try await talk.says("How much butter?") == "50 grams butter and 1 teaspoon butter for the pan.")
        #expect(try await talk.says("how many eggs do I need") == "2 eggs.")
        #expect(try await talk.says("How many people does it serve?") == "Serves 4 people.")
        #expect(try await talk.says("go on")?.hasPrefix("Step 3") == true)
        #expect(try await talk.says("how long does it take") == "Step 3 says: Let the batter rest for 20 minutes.")
    }

    @Test func keepsAPlaceInEachRecipeForTheDay() async throws {
        let clock = TestClock(), talk = talk(try await store([.sample, soup], clock: clock), clock: clock)
        for text in ["pancakes", "next", "next", "switch to the tomato soup", "next"] { try await talk.says(text) }
        #expect(try await talk.says("back to the pancakes")?.hasPrefix("Pancakes. Step 2") == true)
        clock.advance(days: 2)
        #expect(try await talk.says("repeat")?.hasPrefix("Step 2") == true)
        #expect(try await talk.says("let's cook tomato soup")?.hasSuffix("Shall we begin?") == true)
    }

    // MARK: Never invented

    @Test func aModelOnlyPointsAtLines() async throws {
        let kitchen = try await store()
        try await kitchen.go(to: Place(recipe: "sample", step: 1))
        let model = sorted(.question, [4, 99, 0, -3, 4])
        #expect(try await talk(kitchen, model).says("what liquid goes in there") == "300 millilitres milk.")
        let about = await model.requests[0].about
        #expect(about?["said"]?.text == "what liquid goes in there")
        #expect(try await talk(kitchen, sorted(.question)).says("How much vanilla?") == "The recipe doesn't say.")
        #expect(try await talk(kitchen, sorted(.question, [99])).says("How much vanilla?") == "The recipe doesn't say.")
    }

    @Test func aModelMayMoveButNotMakeUpATime() async throws {
        let kitchen = try await store()
        try await kitchen.go(to: Place(recipe: "sample", step: 1))
        #expect(try await talk(kitchen, sorted(.next)).says("I have done all of that by now")?.hasPrefix("Step 2") == true)
        #expect(try await talk(kitchen, sorted(.startTimer)).says("let me know when it's time") == "For how long?")
        #expect(try await talk(kitchen, sorted(.startTimer)).says("let me know when eight minutes have gone by")?.hasPrefix("8 minutes") == true)
        #expect(try await talk(kitchen, sorted(.open, recipe: "Lasagne")).says("I fancy lasagne")?.hasPrefix("I don't have that recipe.") == true)
    }

    @Test func worksWithoutAModel() async throws {
        let kitchen = try await store(), talk = talk(kitchen)
        #expect(try await talk.says("next") == "No recipe is open. You have Pancakes. Which one shall we cook?")
        try await talk.says("pancakes")
        #expect(try await talk.says("can I use oil instead of butter") == "I couldn't find that in the recipe.")
        #expect(try await talk.says("the cat is on the roof") == "Sorry, I didn't get that.")
        #expect(try await talk.says("next")?.hasPrefix("Step 1") == true)
    }

    // MARK: Timers

    @Test func startsNamedTimers() async throws {
        let clock = TestClock(), alarm = AlarmLog(), kitchen = try await store(alarm: alarm, clock: clock), talk = talk(kitchen, clock: clock)
        #expect(try await talk.says("Set a timer for ten minutes for the pasta") == "10 minutes for pasta, starting now.")
        #expect(try await talk.says("Set a timer") == "For how long?")
        #expect(try await talk.says("an hour and a half") == "1 hour and 30 minutes, starting now.")
        clock.advance(minutes: 4)
        #expect(try await talk.says("how long is left on the pasta timer?") == "6 minutes left for pasta.")
        #expect(try await talk.says("How much time is left?") == "6 minutes left for pasta. 1 hour and 26 minutes left for your timer.")
        #expect(try await talk.says("stop the timer")?.hasPrefix("Say which one to stop.") == true)
        #expect(try await talk.says("cancel the pasta timer") == "Stopped the timer for pasta.")
        #expect(await kitchen.look().timers.count == 1)
        #expect(alarm.set == ["pasta", "your timer"] && alarm.cancelled == 1)
    }

    @Test func takesTheTimeFromTheStep() async throws {
        let kitchen = try await store([soup]), talk = talk(kitchen)
        for text in ["tomato soup", "next", "next"] { try await talk.says(text) }
        #expect(try await talk.says("start the timer and go on")?.hasPrefix("30 minutes, starting now. Step 3 of 3, the last one.") == true)
        #expect(try await talk.says("start a timer") == "This step has 10 minutes and 5 minutes. Which one?")
        #expect(try await talk.says("ten minutes") == "10 minutes, starting now.")
        #expect(try await talk.says("what temperature?") == "Step 3 says: Bake at 180 degrees Celsius for 10 minutes, then rest for 5 minutes. Serve.")
        #expect(await kitchen.look().timers.map(\.label) == ["step 2", "step 3"])
    }

    @Test func stopMeansTheTimerThatRings() async throws {
        let clock = TestClock(), kitchen = try await store(clock: clock), talk = talk(kitchen, clock: clock)
        try await kitchen.start(NewTimer(label: "eggs", seconds: 60))
        try await kitchen.start(NewTimer(label: "pasta", seconds: 600))
        clock.advance(minutes: 1)
        let due = await kitchen.due(every: 20)
        #expect(due.map(timesUp) == ["Time's up: eggs."])
        try await kitchen.rang(due[0].id)
        #expect(await kitchen.due(every: 20).isEmpty)
        #expect(try await talk.says("Stop the timer") == "Okay.")
        #expect(await kitchen.look().timers.map(\.label) == ["pasta"])
        clock.advance(minutes: 14)
        #expect(await kitchen.due(every: 20).map(timesUp) == ["Time was up 5 minutes ago: pasta."])
    }

    @Test func oneWishMakesOneTimer() async throws {
        let kitchen = try await store()
        for _ in 1 ... 2 { try await kitchen.start(NewTimer(label: "eggs", seconds: 60), key: "same") }
        #expect(await kitchen.look().timers.count == 1)
    }

    // MARK: Recipes

    @Test func readsAPastedRecipe() {
        let recipe = Recipe(text: """
        # Grandma's Scones
        My grandmother made these each Sunday.
        Serves: 6

        Ingredients:
        - 225 g flour
        • 1½ tsp baking powder

        Method
        1. Rub in the butter.
        Step 2: Bake for 12–15 minutes.
        """, id: "a")
        #expect(recipe == Recipe(id: "a", title: "Grandma's Scones", serves: "6", ingredients: ["225 g flour", "1½ tsp baking powder"], steps: ["Rub in the butter.", "Bake for 12–15 minutes."]))
        #expect(Recipe(text: recipe.text, id: "a") == recipe)
        #expect(Recipe(text: Recipe.sample.text, id: "sample") == .sample)
        let plain = Recipe(text: "Toast\n2 slices bread\nToast the bread.\nEat it.", id: "b")
        #expect(plain.ingredients == ["2 slices bread"] && plain.steps.count == 2)
        #expect(Recipe(text: "Toast").problem == "Add at least one step")
    }

    @Test func understandsTimes() {
        func seconds(_ text: String) -> [Int] { durations(words(text)).map(\.seconds) }
        #expect(seconds("half an hour") == [1800])
        #expect(seconds("three quarters of an hour") == [2700])
        #expect(seconds("a quarter of an hour") == [900])
        #expect(seconds("2 and a half minutes") == [150])
        #expect(seconds("1½ hours") == [5400])
        #expect(seconds("an hour and twenty-five minutes") == [5100])
        #expect(seconds("8–10 min, then 90 seconds") == [480, 90])
        #expect(seconds("a 10-minute rest") == [600])
        #expect(seconds("add a second egg and 2 onions").isEmpty)
        #expect(seconds("a few minutes").isEmpty)
    }

    @Test func keepsWhatItCannotRead() async throws {
        let place = folder()
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("{broken".utf8).write(to: place.appendingPathComponent("kitchen.json"))
        #expect(await (try KitchenStore(place)).recipes.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: place.path).contains { $0.hasPrefix("unreadable") })
    }
}
