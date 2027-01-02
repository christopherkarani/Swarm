import Foundation
@testable import MemosKit
import Testing

/// Recorded on Wednesday 6 January 2027 at 10:00 in Paris.
let wednesday = Memo(id: "abc", recordedAt: Date(timeIntervalSince1970: 1_799_226_000), zone: "Europe/Paris")

private func due(_ when: String?, _ sentence: String? = nil, _ memo: Memo = wednesday) -> String? { Due.find(when: when, sentence: sentence, memo: memo).due }

@Suite struct DueTests {
    @Test(arguments: [
        ("today", "Wednesday 6 January 2027"),
        ("tomorrow at 3", "Thursday 7 January 2027 at 15:00"),
        ("tomorrow at three thirty", "Thursday 7 January 2027 at 15:30"),
        ("the day after tomorrow", "Friday 8 January 2027"),
        ("tomorrow morning at 8", "Thursday 7 January 2027 at 08:00"),
        ("Friday", "Friday 8 January 2027"),
        ("by Friday at noon", "Friday 8 January 2027 at 12:00"),
        ("next Friday at 3 p.m.", "Friday 15 January 2027 at 15:00"),
        ("Friday next week", "Friday 15 January 2027"),
        ("on Wednesday", "Wednesday 13 January 2027"),
        ("on Monday at half past nine", "Monday 11 January 2027 at 09:30"),
        ("Tuesday at quarter to five", "Tuesday 12 January 2027 at 16:45"),
        ("Tuesday at ten past 9 in the evening", "Tuesday 12 January 2027 at 21:10"),
        ("tonight at eight", "Wednesday 6 January 2027 at 20:00"),
        ("at 8", "Wednesday 6 January 2027 at 20:00"),
        ("at 3pm", "Wednesday 6 January 2027 at 15:00"),
        ("at 9 a.m.", "Thursday 7 January 2027 at 09:00"),
        ("at 9:30 on Friday", "Friday 8 January 2027 at 09:30"),
        ("Friday at 15:45", "Friday 8 January 2027 at 15:45"),
        ("Friday at 3.30", "Friday 8 January 2027 at 15:30"),
        ("3 o'clock on Friday", "Friday 8 January 2027 at 15:00"),
        ("Friday at midnight", "Saturday 9 January 2027 at 00:00"),
        ("in two hours", "Wednesday 6 January 2027 at 12:00"),
        ("in half an hour", "Wednesday 6 January 2027 at 10:30"),
        ("in 20 minutes", "Wednesday 6 January 2027 at 10:20"),
        ("in three days", "Saturday 9 January 2027"),
        ("in two weeks", "Wednesday 20 January 2027"),
        ("a week from now", "Wednesday 13 January 2027"),
        ("on the 5th", "Friday 5 February 2027"),
        ("the twenty-first at two", "Thursday 21 January 2027 at 14:00"),
        ("the fifth of next month", "Friday 5 February 2027"),
        ("Friday the 15th", "Friday 15 January 2027"),
        ("January 31st", "Sunday 31 January 2027"),
        ("the 31st of January at 9", "Sunday 31 January 2027 at 09:00"),
        ("on 5 January", "Wednesday 5 January 2028"),
        ("by 5 February", "Friday 5 February 2027"),
        ("March 5th 2028", "Sunday 5 March 2028"),
        ("at the end of the month", "Sunday 31 January 2027"),
        ("from 3 to 5 pm on Friday", "Friday 8 January 2027 at 15:00"),
        ("this afternoon at 4", "Wednesday 6 January 2027 at 16:00"),
    ]) func countsFromTheRecording(said: String, expected: String) {
        #expect(due(said) == expected, "\(said)")
    }

    /// The words are then shown as they were said, and no day is made up.
    @Test(arguments: [
        "sometime in spring", "next week", "on Friday or Saturday", "a week from Friday", "the day before Friday", "last Friday",
        "Friday week", "the 30th of February", "Friday the 14th", "at the weekend", "next month", "first thing", "2027-01-09T25:00", "next week at 3",
    ]) func givesNoDayWhenItIsNotClear(said: String) {
        #expect(due(said) == nil, "\(said)")
        #expect(Due.find(when: said, sentence: nil, memo: wednesday).said == said)
    }

    @Test func theSentenceFillsInWhatTheModelLeftOut() {
        #expect(due(nil, "Call Kim tomorrow at 3") == "Thursday 7 January 2027 at 15:00")
        #expect(due("tomorrow", "Tomorrow I have to call Kim at 3") == "Thursday 7 January 2027 at 15:00")
        #expect(due("at 3", "Tomorrow I have to call Kim at 3") == "Thursday 7 January 2027 at 15:00")
        // Two days in one sentence: which one is the task's can't be known.
        #expect(due("at 3", "Call Kim tomorrow at 3 and Bo on Friday at 5") == nil)
        #expect(due("on Friday", "Call Kim tomorrow at 3 and Bo on Friday at 5") == "Friday 8 January 2027")
        #expect(due(nil, "We may march on, and I had a second coffee at home") == nil)
    }

    @Test func usesTheZoneItWasRecordedIn() {
        // 23:30 on Wednesday in Auckland, and still the morning in Paris.
        let late = Memo(id: "a", recordedAt: Date(timeIntervalSince1970: 1_799_231_400), zone: "Pacific/Auckland")
        #expect(due("tomorrow", nil, late) == "Thursday 7 January 2027")
        let later = Memo(id: "a", recordedAt: Date(timeIntervalSince1970: 1_799_234_000), zone: "Pacific/Auckland")
        #expect(due("tomorrow", nil, later) == "Friday 8 January 2027")
        // The clocks change on 28 March 2027 in Paris.
        let spring = Memo(id: "a", recordedAt: Date(timeIntervalSince1970: 1_806_145_200), zone: "Europe/Paris")
        #expect(due("tomorrow at 9", nil, spring) == "Sunday 28 March 2027 at 09:00")
    }

    @Test func theTextReadsBackAsADate() throws {
        func task(_ due: String?) -> NewTask { NewTask(title: "A", due: due, said: nil, from: "Voice memo, abc-1") }
        #expect(task("Friday 8 January 2027 at 15:05").dueParts == DateComponents(year: 2027, month: 1, day: 8, hour: 15, minute: 5))
        #expect(task("Friday 8 January 2027").dueParts == DateComponents(year: 2027, month: 1, day: 8))
        #expect(task(nil).dueParts == nil)
    }
}
