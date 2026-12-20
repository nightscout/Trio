import Foundation
import Testing

@testable import Trio

@Suite("Daily glucose profiles") struct DailyGlucoseProfilesTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        return calendar
    }

    private var dayStart: Date { Date(timeIntervalSince1970: 1_765_756_800) }

    @Test("Readings are averaged into 5-minute buckets") func bucketing() throws {
        let readings: [(date: Date, value: Double)] = [
            (dayStart.addingTimeInterval(60), 100),
            (dayStart.addingTimeInterval(120), 120),
            (dayStart.addingTimeInterval(360), 150)
        ]
        let profiles = Stat.StateModel.dailyProfiles(from: readings, calendar: calendar)
        let profile = try #require(profiles[dayStart])

        #expect(profile.segments.count == 1)
        #expect(profile.segments[0].map(\.value) == [110, 150])
        #expect(profile.segments[0].map(\.secondsOfDay) == [150, 450])
    }

    @Test("Gaps over 20 minutes split the trace") func gaps() throws {
        let readings: [(date: Date, value: Double)] = [
            (dayStart.addingTimeInterval(0), 100),
            (dayStart.addingTimeInterval(300), 100),
            (dayStart.addingTimeInterval(3600), 100)
        ]
        let profile = try #require(Stat.StateModel.dailyProfiles(from: readings, calendar: calendar)[dayStart])

        #expect(profile.segments.map(\.count) == [2, 1])
    }

    @Test("Readings are grouped by calendar day") func days() {
        let readings: [(date: Date, value: Double)] = [
            (dayStart.addingTimeInterval(100), 100),
            (dayStart.addingTimeInterval(86400 + 100), 100)
        ]
        #expect(Stat.StateModel.dailyProfiles(from: readings, calendar: calendar).count == 2)
    }

    @Test("Weeks start on the calendar's first weekday and cover the range") func weeks() {
        let start = dayStart
        let end = dayStart.addingTimeInterval(13 * 86400)
        let weeks = DailyGlucoseProfilesPDFChart.weeks(from: start, to: end, calendar: calendar)

        #expect(weeks.allSatisfy { $0.count == 7 })
        #expect(weeks.allSatisfy { calendar.component(.weekday, from: $0[0]) == 2 })
        #expect(weeks.first!.contains(start))
        #expect(weeks.last!.contains(end))
    }

    @Test("Chart values are clamped to the y-domain") func clamping() {
        #expect(DailyGlucoseProfilesPDFChart.clamped(20) == 40)
        #expect(DailyGlucoseProfilesPDFChart.clamped(120) == 120)
        #expect(DailyGlucoseProfilesPDFChart.clamped(500) == 400)
    }
}
