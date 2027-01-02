@testable import MemosKit
import Testing

// 2027-01-02 is a Saturday.
private func task(_ title: String, when: String? = nil, day: String? = nil, time: String? = nil) -> SpokenTask {
    SpokenTask(title: title, when: when, day: day, time: time)
}

@Test func namesTheNextTwoWeeks() {
    let days = nextDays("2027-01-02").split(separator: "\n")
    #expect(days.count == 14)
    #expect(days.first == "Saturday 2027-01-02")
    #expect(days.last == "Friday 2027-01-15")
}

@Test func putsEachSentenceOnItsLine() {
    #expect(sentences("Buy milk. Call Kim at 3.30 pm!  Then\nrest") == "Buy milk.\nCall Kim at 3.30 pm!\nThen\nrest")
    #expect(sentences("買牛奶。打電話!") == "買牛奶。\n打電話!")
    #expect(sentences(" \n ... ") == "")
}

@Test(arguments: [
    ("tomorrow", "2027-01-08", "2027-01-03"), // The model miscounted.
    ("by Friday", "2027-01-07", "2027-01-08"),
    ("next Friday", "2027-01-15", "2027-01-15"),
    ("on Saturday", nil, "2027-01-09"),
    ("this evening", nil, "2027-01-02"),
    ("the day after tomorrow", "2027-01-04", "2027-01-04"),
    ("am Freitag", "2027-01-08", "2027-01-08"),
    ("on 31 January", "2027-01-31", "2027-01-31"),
] as [(String, String?, String)])
func findsTheDay(when: String, guess: String?, day: String) {
    #expect(tidy([task("A", when: when, day: guess)], "2027-01-02") == [NewTask(title: "A", day: day, time: nil, note: nil)])
}

@Test func dropsDaysThatCantBe() {
    for day in ["2026-12-31", "2027-02-30", "Friday", "2099-01-01"] {
        #expect(tidy([task("A", when: "before Easter", day: day)], "2027-01-02") == [NewTask(title: "A", day: nil, time: nil, note: "before Easter")])
    }
    // Nothing was said about when.
    #expect(tidy([task("A", day: "2027-01-02")], "2027-01-02").first?.day == nil)
    #expect(tidy([task("A", when: "on the 5th")], "2027-01-02").first?.day == nil)
}

@Test func keepsATimeWithItsDay() {
    #expect(tidy([task("Call Kim", when: "at three", time: "15:00")], "2027-01-02") == [NewTask(title: "Call Kim", day: "2027-01-02", time: "15:00", note: nil)])
    #expect(tidy([task("Call Kim", when: "tomorrow at 9", time: "9:00")], "2027-01-02") == [NewTask(title: "Call Kim", day: "2027-01-03", time: "09:00", note: nil)])
    #expect(tidy([task("Call Kim", when: "tomorrow", time: "25:00")], "2027-01-02").first?.time == nil)
}

@Test func mergesWhatWasSaidTwice() {
    let tasks = tidy([task("Buy milk."), task(" "), task("Call Kim"), task("buy  milk", when: "tomorrow")], "2027-01-02")
    #expect(tasks.map(\.title) == ["buy  milk", "Call Kim"])
    #expect(tasks.first?.day == "2027-01-03")
}
