import Charts
import SwiftUI

struct DailyGlucoseProfilesPDFChart: View {
    let weeks: [[Date]]
    let profiles: [Date: Stat.StateModel.DailyGlucoseProfile]
    let periodStart: Date
    let periodEnd: Date
    let units: GlucoseUnits
    let timeInRangeType: TimeInRangeType

    static let weeksPerPage = 6

    private static let yDomainMgdL: ClosedRange<Double> = 40 ... 400
    private var cellHeight: CGFloat { weeks.count <= 3 ? 92 : 62 }

    static func weeks(from start: Date, to end: Date, calendar: Calendar = .current) -> [[Date]] {
        let firstDay = calendar.startOfDay(for: start)
        let lastDay = calendar.startOfDay(for: end)
        guard let weekStart = calendar.dateInterval(of: .weekOfYear, for: firstDay)?.start else { return [] }

        var weeks: [[Date]] = []
        var current = weekStart
        while current <= lastDay, weeks.count < 20 {
            let week = (0 ..< 7).compactMap { calendar.date(byAdding: .day, value: $0, to: current) }
            weeks.append(week)
            guard let next = calendar.date(byAdding: .day, value: 7, to: current) else { break }
            current = next
        }
        return weeks
    }

    private var low: Double { Double(timeInRangeType.bottomThreshold) }
    private var high: Double { Double(timeInRangeType.topThreshold) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            weekdayHeader

            ForEach(weeks.indices, id: \.self) { row in
                HStack(spacing: 4) {
                    ForEach(weeks[row], id: \.self) { day in
                        cell(for: day)
                    }
                }
            }

            legend
                .padding(.top, 4)
        }
    }

    private var weekdayHeader: some View {
        HStack(spacing: 4) {
            ForEach(weeks.first ?? [], id: \.self) { day in
                Text(day, format: .dateTime.weekday(.abbreviated))
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func isInRange(_ day: Date) -> Bool {
        let calendar = Calendar.current
        return day >= calendar.startOfDay(for: periodStart) && day <= calendar.startOfDay(for: periodEnd)
    }

    @ViewBuilder private func cell(for day: Date) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(day, format: .dateTime.day())
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(isInRange(day) ? Color.black : Color.clear)

            if isInRange(day) {
                trace(profiles[day])
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: cellHeight)
        .overlay(
            RoundedRectangle(cornerRadius: 2)
                .stroke(isInRange(day) ? Color.gray.opacity(0.4) : Color.clear, lineWidth: 0.5)
        )
    }

    private func trace(_ profile: Stat.StateModel.DailyGlucoseProfile?) -> some View {
        let segments = profile?.segments ?? []
        let domain = Self.yDomainMgdL.lowerBound.asUnit(units) ... Self.yDomainMgdL.upperBound.asUnit(units)

        return Chart {
            RectangleMark(
                xStart: .value("Start", 0),
                xEnd: .value("End", 24 * 3600),
                yStart: .value("Low", low.asUnit(units)),
                yEnd: .value("High", high.asUnit(units))
            )
            .foregroundStyle(Color.green.opacity(0.12))

            ForEach(segments.indices, id: \.self) { index in
                ForEach(segments[index]) { point in
                    AreaMark(
                        x: .value("Time", point.secondsOfDay),
                        yStart: .value("High", high.asUnit(units)),
                        yEnd: .value("Above", max(point.value, high).asUnit(units)),
                        series: .value("Above", "above-\(index)")
                    )
                    .foregroundStyle(Color.orange.opacity(0.45))

                    AreaMark(
                        x: .value("Time", point.secondsOfDay),
                        yStart: .value("Below", min(point.value, low).asUnit(units)),
                        yEnd: .value("Low", low.asUnit(units)),
                        series: .value("Below", "below-\(index)")
                    )
                    .foregroundStyle(Color.red.opacity(0.8))

                    LineMark(
                        x: .value("Time", point.secondsOfDay),
                        y: .value(
                            "Glucose",
                            min(max(point.value, Self.yDomainMgdL.lowerBound), Self.yDomainMgdL.upperBound)
                                .asUnit(units)
                        ),
                        series: .value("Trace", "trace-\(index)")
                    )
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 0.8))
                }
            }
        }
        .chartXScale(domain: 0 ... 24 * 3600)
        .chartYScale(domain: domain)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .padding(.horizontal, 2)
        .padding(.bottom, 2)
    }

    private var legend: some View {
        HStack(spacing: 12) {
            legendItem(
                Color.green.opacity(0.3),
                "\(timeInRangeType.bottomThreshold.formatted(for: units))–\(timeInRangeType.topThreshold.formatted(withUnits: units))"
            )
            legendItem(Color.orange.opacity(0.6), String(localized: "Above range"))
            legendItem(Color.red.opacity(0.8), String(localized: "Below range"))
            Spacer()
            Text("00–24 h · \(40.formatted(for: units))–\(400.formatted(withUnits: units))")
                .foregroundStyle(Color.secondary)
        }
        .font(.caption2)
    }

    private func legendItem(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1)
                .fill(color)
                .frame(width: 10, height: 8)
            Text(title)
        }
    }
}
