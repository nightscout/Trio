import Foundation
import Testing

@testable import Trio

@Suite("Stats chart windows") struct StatsTimeIntervalWindowTests {
    private typealias Interval = Stat.StateModel.StatsTimeInterval

    private let berlin = Self.calendar("Europe/Berlin")

    private static func calendar(_ timeZone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZone)!
        return calendar
    }

    private func date(_ month: Int, _ day: Int, hour: Int = 0, second: Int = 0, in calendar: Calendar? = nil) -> Date {
        (calendar ?? berlin).date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, second: second))!
    }

    @Test("A scroll position just past midnight starts the window at that midnight (#1181)") func roundsToMidnight() {
        #expect(Interval.day.window(at: date(12, 9, second: 1), calendar: berlin) == date(12, 9) ..< date(12, 10))
    }

    @Test("The latest window ends with today") func latestWindow() {
        let now = date(12, 9, hour: 14)
        #expect(Interval.day.latestWindow(now: now, calendar: berlin) == date(12, 9) ..< date(12, 10))
        #expect(Interval.week.latestWindow(now: now, calendar: berlin) == date(12, 3) ..< date(12, 10))
        #expect(Interval.twoWeeks.latestWindow(now: now, calendar: berlin) == date(11, 26) ..< date(12, 10))
    }

    @Test("A week across the spring clock change ends at midnight seven days later") func weekAcrossDST() {
        let window = Interval.week.window(at: date(3, 26), calendar: berlin)
        #expect(window == date(3, 26) ..< date(4, 2))
        #expect(window.upperBound.timeIntervalSince(window.lowerBound) == 167 * 60 * 60)
    }

    @Test("Where daylight saving starts at midnight, the day starts at 01:00") func dayStartingAtOneAM() {
        let santiago = Self.calendar("America/Santiago")
        let expected = date(9, 6, hour: 1, in: santiago) ..< date(9, 7, in: santiago)
        #expect(Interval.day.window(at: expected.lowerBound, calendar: santiago) == expected)
    }

    @Test("The day before a midnight clock change keeps its weekday") func labelBeforeMidnightDST() {
        let santiago = Self.calendar("America/Santiago")
        let window = Interval.day.window(at: date(9, 5, in: santiago), calendar: santiago)
        let dayLabel = window.lowerBound.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        #expect(Interval.day.label(for: window, calendar: santiago) == dayLabel)
    }

    @Test("Scrolling stops at today and at 90 days back, and always spans a window") func scrollDomain() {
        let now = date(12, 9, hour: 14)
        let domain = { (earliest: Date?) in Interval.week.scrollDomain(from: earliest, now: now, calendar: berlin) }
        #expect(domain(date(1, 1)) == date(9, 11) ... date(12, 10))
        #expect(domain(date(12, 8)) == date(12, 3) ... date(12, 10))
        #expect(domain(nil) == date(12, 3) ... date(12, 10))
    }

    @Test("A range shorter than a day is labelled with its day") func subDayLabel() {
        // Calendar.current, because the label formats in the current time zone.
        let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: .now)!
        let hour = Interval.day.bucket(containing: noon)
        #expect(Interval.day.label(for: hour) == Interval.day.label(for: Interval.day.latestWindow(now: noon)))
    }
}
