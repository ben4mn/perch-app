import XCTest
@testable import PerchKit

/// Quick add's chips: what the parser found in the text, where, and taking a token back out.
final class QuickAddTokenTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()
    /// Wednesday 16 December 2026.
    private var today: Date { DayMath.date(from: "2026-12-16", calendar: calendar)! }
    private let areas = ["✈️ Acme", "Personal"]

    private func analyze(_ text: String) -> QuickAdd.Analysis {
        QuickAdd.analyze(text, areas: areas, today: today, calendar: calendar)
    }

    private func words(_ text: String) -> [String] {
        analyze(text).tokens.map { $0.text(in: text) }
    }

    func testEachThingFoundIsATokenInTheOrderItWasTyped() {
        let text = "Call the vet tomorrow 5pm #Personal !p2 @claude #home"
        let analysis = analyze(text)
        XCTAssertEqual(analysis.parsed.title, "Call the vet")
        XCTAssertEqual(analysis.tokens.map(\.kind), [.date, .time, .area, .priority, .owner, .label("home")])
        XCTAssertEqual(words(text), ["tomorrow", "5pm", "#Personal", "!p2", "@claude", "#home"])
    }

    func testRemovingATokenTakesOnlyItsWordsOut() {
        let text = "Call the vet tomorrow 5pm #Personal !p2 @claude"
        let tokens = analyze(text).tokens
        func without(_ kind: QuickAddToken.Kind) -> String {
            QuickAdd.removing(tokens.first { $0.kind == kind }!, from: text)
        }
        XCTAssertEqual(without(.date), "Call the vet 5pm #Personal !p2 @claude")
        XCTAssertEqual(without(.time), "Call the vet tomorrow #Personal !p2 @claude")
        XCTAssertEqual(without(.area), "Call the vet tomorrow 5pm !p2 @claude")
        XCTAssertEqual(without(.priority), "Call the vet tomorrow 5pm #Personal @claude")
        XCTAssertEqual(without(.owner), "Call the vet tomorrow 5pm #Personal !p2")
        // What is left still parses to the rest.
        let left = analyze(without(.date)).parsed
        XCTAssertEqual(left.time, "17:00")
        XCTAssertEqual(left.due, "2026-12-16", "a time alone is today")
        XCTAssertEqual(left.area, "Personal")
    }

    func testPhrasesOfSeveralWordsAreOneToken() {
        let text = "Team sync next fri at 3pm"
        XCTAssertEqual(words(text), ["next fri", "at 3pm"])
        let tokens = analyze(text).tokens
        XCTAssertEqual(QuickAdd.removing(tokens[0], from: text), "Team sync at 3pm")
        XCTAssertEqual(QuickAdd.removing(tokens[1], from: text), "Team sync next fri")
    }

    func testADateSplitByATagIsStillOneTokenWithTwoParts() {
        let text = "Lunch next #Acme fri"
        let analysis = analyze(text)
        XCTAssertEqual(analysis.parsed.due, "2026-12-25")
        let date = analysis.tokens.first { $0.kind == .date }!
        XCTAssertEqual(date.ranges.count, 2)
        XCTAssertEqual(QuickAdd.removing(date, from: text), "Lunch #Acme")
    }

    func testARepeatCarriesItsOwnFirstDate() {
        let text = "Water the plants every monday"
        let analysis = analyze(text)
        XCTAssertEqual(analysis.tokens.map(\.kind), [.repeating], "no second chip for the date the repeat starts on")
        XCTAssertEqual(analysis.parsed.recurrence, "every monday")
        XCTAssertEqual(analysis.parsed.due, "2026-12-21")
        XCTAssertEqual(QuickAdd.removing(analysis.tokens[0], from: text), "Water the plants")
    }

    func testTheSameKindTwiceIsOneChipThatTakesBothOut() {
        let text = "Ship it !p1 later !p3"
        let analysis = analyze(text)
        XCTAssertEqual(analysis.parsed.priority, 3, "the last one wins, as before")
        XCTAssertEqual(analysis.tokens.map(\.kind), [.priority])
        XCTAssertEqual(QuickAdd.removing(analysis.tokens[0], from: text), "Ship it later")
        XCTAssertEqual(analyze("Thing #a #b").tokens.map(\.kind), [.label("a"), .label("b")], "each label is its own")
    }

    func testTextAroundTheTokenIsKeptAsTyped() {
        // Emoji, accents and a trailing space for the next word.
        let text = "Café ☕️ with Zoë tomorrow "
        let token = analyze(text).tokens[0]
        XCTAssertEqual(token.text(in: text), "tomorrow")
        XCTAssertEqual(QuickAdd.removing(token, from: text), "Café ☕️ with Zoë ")
        XCTAssertEqual(QuickAdd.removing(analyze("tomorrow call mum").tokens[0], from: "tomorrow call mum"), "call mum")
    }

    func testTitlesComeOutAsBefore() {
        // Checked against the parser before tokens, on 56,670 random lines, when this was written.
        XCTAssertEqual(analyze("  spaced   out  words  ").parsed.title, "spaced out words")
        XCTAssertEqual(analyze("@ # !").parsed.title, "@ # !")
        XCTAssertEqual(analyze("Thing !4").parsed, QuickAdd(title: "Thing", priority: 4))
        XCTAssertEqual(analyze("Standup every weekday 9:30am").parsed.recurrence, "every weekday")
        XCTAssertEqual(analyze("Standup every weekday 9:30am").parsed.title, "Standup")
        XCTAssertEqual(analyze("next 5pm fri").parsed.due, "2026-12-25", "a phrase with a time inside it still reads")
    }
}

/// The phrases the date popover's "Type a date" field and quick add both understand.
final class NaturalDatePhraseTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()
    /// Wednesday 16 December 2026.
    private var today: Date { DayMath.date(from: "2026-12-16", calendar: calendar)! }

    private func when(_ text: String) -> ParsedWhen { NaturalDates.extract(from: text, today: today, calendar: calendar).when }
    private func rest(_ text: String) -> String { NaturalDates.extract(from: text, today: today, calendar: calendar).remainder }

    func testThePhrasesTheBriefNames() {
        XCTAssertEqual(when("next fri 3pm"), ParsedWhen(date: "2026-12-25", time: "15:00"))
        XCTAssertEqual(when("in 2 weeks").date, "2026-12-30")
        XCTAssertEqual(when("dec 20").date, "2026-12-20")
        XCTAssertEqual(when("tomorrow").date, "2026-12-17")
    }

    func testDayBeforeMonth() {
        XCTAssertEqual(when("20 dec").date, "2026-12-20")
        XCTAssertEqual(when("20th December").date, "2026-12-20")
        XCTAssertEqual(when("3 jan").date, "2027-01-03", "a day already past this year is next year")
        XCTAssertEqual(when("1 march 2027").date, "2027-03-01")
        XCTAssertEqual(rest("Send 20 dec report"), "Send report")
        XCTAssertNil(when("Buy 2 apples").date, "a number before a word that isn't a month is left alone")
    }

    func testInMonthsYearsAndA() {
        XCTAssertEqual(when("in a week").date, "2026-12-23")
        XCTAssertEqual(when("in a day").date, "2026-12-17")
        XCTAssertEqual(when("in 1 month").date, "2027-01-16")
        XCTAssertEqual(when("in 3 months").date, "2027-03-16")
        XCTAssertEqual(when("in a month").date, "2027-01-16")
        XCTAssertEqual(when("in 2 years").date, "2028-12-16")
        XCTAssertEqual(rest("Renew passport in 3 months"), "Renew passport")
    }

    func testThisWeekdayAndTheWeekend() {
        XCTAssertEqual(when("this fri").date, "2026-12-18")
        XCTAssertEqual(when("this weekend").date, "2026-12-19")
        XCTAssertEqual(when("weekend").date, "2026-12-19")
        XCTAssertEqual(rest("Clean the car this weekend"), "Clean the car")
    }

    func testNoon() {
        XCTAssertEqual(when("tomorrow noon"), ParsedWhen(date: "2026-12-17", time: "12:00"))
        XCTAssertEqual(when("at noon").time, "12:00")
        XCTAssertEqual(rest("Lunch at noon"), "Lunch")
    }

    func testTypedDateForThePopover() {
        XCTAssertEqual(TypedDate.read("next fri 3pm", today: today, calendar: calendar), .when(ParsedWhen(date: "2026-12-25", time: "15:00"), ignored: ""))
        XCTAssertEqual(TypedDate.read("  ", today: today, calendar: calendar), .empty)
        XCTAssertEqual(TypedDate.read("no date", today: today, calendar: calendar), .clear)
        XCTAssertEqual(TypedDate.read("None", today: today, calendar: calendar), .clear)
        XCTAssertEqual(TypedDate.read("whenever", today: today, calendar: calendar), .unknown)
        XCTAssertEqual(TypedDate.read("dec 20 please", today: today, calendar: calendar), .when(ParsedWhen(date: "2026-12-20"), ignored: "please"))
        XCTAssertEqual(TypedDate.read("every monday", today: today, calendar: calendar),
                       .when(ParsedWhen(date: "2026-12-21", recurrence: "every monday"), ignored: ""))
    }
}
