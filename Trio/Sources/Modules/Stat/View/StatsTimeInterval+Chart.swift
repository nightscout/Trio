import Charts
import SwiftUI

/// A window is the half-open span of whole calendar days a chart shows, `start ..< end`.
/// Calendar arithmetic keeps it right on daylight-saving days, which last 23 or 25 hours, and every bound
/// goes through `startOfDay` because where daylight saving starts at midnight, the day starts at 01:00.
extension Stat.StateModel.StatsTimeInterval {
    var days: Int {
        switch self {
        case .day: return 1
        case .week: return 7
        case .twoWeeks: return 14
        case .month: return 30
        case .total: return 90
        }
    }

    /// The span of one bar.
    var unit: Calendar.Component { self == .day ? .hour : .day }

    /// Rounds `scrollPosition` to the nearest start of a day.
    func window(at scrollPosition: Date, calendar: Calendar = .current) -> Range<Date> {
        let start = calendar.startOfDay(for: scrollPosition.addingTimeInterval(12 * 60 * 60))
        return start ..< calendar.startOfDay(for: calendar.date(byAdding: .day, value: days, to: start)!)
    }

    /// The window that ends with today.
    func latestWindow(now: Date = .now, calendar: Calendar = .current) -> Range<Date> {
        let end = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!)
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: -days, to: end)!) ..< end
    }

    /// From the first day with data to the end of today, at least one window long.
    /// Never earlier than 90 days back: stats keep 90 days of data, so the day before is only partly stored.
    func scrollDomain(from earliest: Date?, now: Date = .now, calendar: Calendar = .current) -> ClosedRange<Date> {
        let latest = latestWindow(now: now, calendar: calendar)
        let oldest = Self.total.latestWindow(now: now, calendar: calendar).lowerBound
        let first = earliest.map { max(calendar.startOfDay(for: $0), oldest) } ?? latest.lowerBound
        return min(first, latest.lowerBound) ... latest.upperBound
    }

    func bucket(containing date: Date, calendar: Calendar = .current) -> Range<Date> {
        let bucket = calendar.dateInterval(of: unit, for: date)!
        return bucket.start ..< bucket.end
    }

    /// "Tue, Nov 10" for a day or less, "Nov 4 – 10" for several days.
    func label(for range: Range<Date>, calendar: Calendar = .current) -> String {
        let lastDay = calendar.startOfDay(for: calendar.date(byAdding: .day, value: -1, to: range.upperBound)!)
        if lastDay <= range.lowerBound {
            return range.lowerBound.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
        return (range.lowerBound ..< lastDay).formatted(.interval.month(.abbreviated).day())
    }

    @AxisContentBuilder var axisMarks: some AxisContent {
        let calendar = Calendar.current
        let end = latestWindow(calendar: calendar).upperBound

        AxisMarks(preset: .aligned, values: .stride(by: unit)) { value in
            if let date = value.as(Date.self) {
                let showsLabel = date < end && showsAxisLabel(at: date, calendar: calendar)

                AxisValueLabel(centered: true) {
                    if showsLabel {
                        Text(date, format: axisLabelFormat).font(.footnote)
                    }
                }
                if showsLabel {
                    AxisGridLine()
                }
            }
        }
    }

    func showsAxisLabel(at date: Date, calendar: Calendar) -> Bool {
        switch self {
        case .day: return calendar.component(.hour, from: date) % 6 == 0
        case .week: return true
        case .twoWeeks: return calendar.component(.day, from: date) % 2 == 0
        case .month: return calendar.component(.weekday, from: date) == calendar.firstWeekday
        case .total: return calendar.component(.day, from: date) == 1
        }
    }

    var axisLabelFormat: Date.FormatStyle {
        switch self {
        case .day: return .dateTime.hour()
        case .week: return .dateTime.weekday(.abbreviated)
        case .twoWeeks: return .dateTime.day()
        case .month: return .dateTime.day()
        case .total: return .dateTime.month(.abbreviated)
        }
    }
}

extension View {
    /// A drag settles on the nearest midnight; a swipe moves one window.
    func statsScrolling(
        _ interval: Stat.StateModel.StatsTimeInterval,
        position: Binding<Date>,
        from earliest: Date?
    ) -> some View {
        let window = interval.window(at: position.wrappedValue)
        return chartScrollableAxes(.horizontal)
            .chartScrollPosition(x: position)
            .chartScrollTargetBehavior(.valueAligned(matching: DateComponents(hour: 0), majorAlignment: .page))
            .chartXVisibleDomain(length: window.upperBound.timeIntervalSince(window.lowerBound))
            .chartXScale(domain: interval.scrollDomain(from: earliest))
            .chartXAxis { interval.axisMarks }
    }
}
