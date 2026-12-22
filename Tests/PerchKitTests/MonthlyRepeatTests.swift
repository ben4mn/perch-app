import XCTest
@testable import PerchKit
@testable import PerchUI

/// Fixes after the 0.3.0 user test, in quick add: "pay rent every month on the 1st" kept only "every month"
/// and lost "on the 1st"; "next fri" read as a week on with nothing to say which day; and the notch cut its
/// fourth chip off.
final class MonthlyRepeatTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }()

    private func day(_ string: String) -> Date { DayMath.date(from: string, calendar: calendar)! }
    /// Wednesday 16 December 2026, the day of the user test.
    private var today: Date { day("2026-12-16") }

    private func parse(_ text: String, on date: String = "2026-12-16") -> QuickAdd {
        QuickAdd.parse(text, today: day(date), calendar: calendar)
    }

    private func next(_ rule: String, after due: String) -> String? {
        Recurrence.next(rule: rule, after: due, calendar: calendar)
    }

    // MARK: The rule

    func testEveryMonthOnADayKeepsThatDay() {
        XCTAssertEqual(next("every month on the 1st", after: "2027-01-01"), "2027-02-01")
        XCTAssertEqual(next("every month on the 15th", after: "2027-01-15"), "2027-02-15")
        XCTAssertEqual(next("every 2 months on the 2nd", after: "2027-01-02"), "2027-03-02")
        XCTAssertEqual(next("every other month on the 3rd", after: "2027-01-03"), "2027-03-03")
        XCTAssertTrue(Recurrence.isSupported("every month on the 1st"))
    }

    func testTheLastDaysOfTheMonthAreClampedAndComeBack() {
        XCTAssertEqual(next("every month on the 31st", after: "2027-01-31"), "2027-02-28")
        XCTAssertEqual(next("every month on the 31st", after: "2027-02-28"), "2027-03-31", "plain every month drifts to the 28th here")
        XCTAssertEqual(next("every month on the 31st", after: "2027-03-31"), "2027-04-30")
        XCTAssertEqual(next("every month on the 30th", after: "2028-01-30"), "2028-02-29")
        XCTAssertEqual(next("every month", after: "2027-02-28"), "2027-03-28", "unchanged: no day named")
    }

    func testATaskMovedOffItsDayGoesBackToItNextMonth() {
        XCTAssertEqual(next("every month on the 1st", after: "2027-01-04"), "2027-02-01")
    }

    func testDaysThatDontExistAreNotRules() {
        XCTAssertNil(next("every month on the 32nd", after: "2027-01-01"))
        XCTAssertNil(next("every month on the 0th", after: "2027-01-01"))
        XCTAssertNil(next("every week on the 1st", after: "2027-01-01"))
    }

    func testCompletingKeepsTheDay() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("perch-monthly-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = TaskStore(vault: Vault(root: root))
        var task = PerchTask(id: "tr000001", path: "Personal/Tasks/Pay rent tr000001.md", title: "Pay rent")
        task.due = "2027-01-31"
        task.recurrence = "every month on the 31st"
        try store.save(task)
        XCTAssertFalse(store.needsManualNextDate(task))
        let first = try store.complete(task, today: day("2027-01-31"), calendar: calendar)
        XCTAssertEqual(first.due, "2027-02-28")
        XCTAssertEqual(first.status, .open)
        let second = try store.complete(first, today: day("2027-02-28"), calendar: calendar)
        XCTAssertEqual(second.due, "2027-03-31")
    }

    // MARK: Quick add

    func testPayRentEveryMonthOnTheFirst() {
        let parsed = parse("pay rent every month on the 1st")
        XCTAssertEqual(parsed.title, "pay rent")
        XCTAssertEqual(parsed.recurrence, "every month on the 1st")
        XCTAssertEqual(parsed.due, "2027-01-01", "the next 1st")
    }

    func testTheOtherDaysAndMonthly() {
        XCTAssertEqual(parse("pay rent every month on the 2nd").due, "2027-01-02")
        XCTAssertEqual(parse("pay rent every month on the 15th").due, "2027-01-15", "the 15th has passed this month")
        XCTAssertEqual(parse("pay rent every month on the 16th").due, "2026-12-16", "today is the 16th")
        XCTAssertEqual(parse("pay rent every month on the 31st").due, "2026-12-31")
        XCTAssertEqual(parse("pay rent every month on the 31st", on: "2027-02-10").due, "2027-02-28", "clamped to the month's last day")
        let monthly = parse("water the ficus monthly on the 15th")
        XCTAssertEqual(monthly.title, "water the ficus")
        XCTAssertEqual(monthly.recurrence, "every month on the 15th")
        XCTAssertEqual(monthly.due, "2027-01-15")
        XCTAssertEqual(parse("invoice every 2 months on the 1st").recurrence, "every 2 months on the 1st")
    }

    func testPlainEveryMonthIsUnchanged() {
        let parsed = parse("pay rent every month")
        XCTAssertEqual(parsed.recurrence, "every month")
        XCTAssertEqual(parsed.due, "2026-12-16")
        XCTAssertEqual(parse("pay rent every month on the 32nd").title, "pay rent on the 32nd", "not a day, so the words stay")
    }

    func testTheWholePhraseIsOneChipThatSaysTheFirstDate() {
        let text = "pay rent every month on the 1st"
        let analysis = QuickAdd.analyze(text, today: today, calendar: calendar)
        XCTAssertEqual(analysis.tokens.map(\.kind), [.repeating])
        XCTAssertEqual(analysis.tokens[0].text(in: text), "every month on the 1st")
        XCTAssertEqual(QuickAdd.removing(analysis.tokens[0], from: text), "pay rent")
        let label = QuickAddChipText.label(for: analysis.tokens[0], in: analysis, today: "2026-12-16").text
        XCTAssertTrue(label.hasPrefix("every month on the 1st"), label)
        XCTAssertTrue(label.contains("Fri"), "1 January 2027 is a Friday: \(label)")
        XCTAssertTrue(label.contains("1"), label)
    }

    // MARK: The weekday in every date chip

    func testADateChipSaysItsWeekday() {
        let text = "review deck next fri"
        let analysis = QuickAdd.analyze(text, today: today, calendar: calendar)
        XCTAssertEqual(analysis.parsed.due, "2026-12-25", "next week's Friday, as before")
        let date = analysis.tokens.first { $0.kind == .date }!
        let label = QuickAddChipText.label(for: date, in: analysis, today: "2026-12-16").text
        XCTAssertTrue(label.contains("Fri"), label)
        XCTAssertTrue(label.contains("25"), label)
    }

    func testTodayAndTomorrowKeepTheirWords() {
        let analysis = QuickAdd.analyze("call Sam tomorrow", today: today, calendar: calendar)
        let label = QuickAddChipText.label(for: analysis.tokens[0], in: analysis, today: "2026-12-16").text
        XCTAssertEqual(label, "Tomorrow")
    }

    func testATimeAloneSaysTodayAndARepeatOnAWeekdaySaysItsFirstDay() {
        let time = QuickAdd.analyze("call Sam 3pm", today: today, calendar: calendar)
        XCTAssertEqual(QuickAddChipText.label(for: time.tokens[0], in: time, today: "2026-12-16").text, "Today 15:00")
        let weekly = QuickAdd.analyze("water every monday", today: today, calendar: calendar)
        let label = QuickAddChipText.label(for: weekly.tokens[0], in: weekly, today: "2026-12-16").text
        XCTAssertTrue(label.hasPrefix("every monday"), label)
        XCTAssertTrue(label.contains("Mon") && label.contains("21"), label)
    }

    func testTheTypedDatePreviewSaysTheWeekday() {
        let preview = TaskDetailView.describe(ParsedWhen(date: "2026-12-25"), today: "2026-12-16")
        XCTAssertTrue(preview.contains("Fri"), preview)
        XCTAssertTrue(preview.contains("25"), preview)
    }
}
