import Charts
import CoreData
import Foundation
import SwiftUI

struct ForecastChart: View {
    var state: Treatments.StateModel
    @Environment(\.colorScheme) var colorScheme

    @State private var startMarker = Date(timeIntervalSinceNow: -4 * 60 * 60)

    @State var selection: Date? = nil

    private var endMarker: Date {
        state
            .forecastDisplayType == .lines ? Date(timeIntervalSinceNow: TimeInterval(hours: 3)) :
            Date(timeIntervalSinceNow: TimeInterval(
                Int(1.5) * 5 * state
                    .minCount * 60
            )) // min is 1.5h -> (1.5*1h = 1.5*(5*12*60))
    }

    private var selectedGlucose: GlucoseStored? {
        guard let selection = selection else { return nil }
        let range = selection.addingTimeInterval(-150) ... selection.addingTimeInterval(150)
        return state.glucoseFromPersistence.first { $0.date.map(range.contains) ?? false }
    }

    var body: some View {
        VStack(spacing: 8) {
            forecastChartLabels
            forecastChart
        }
    }

    private var forecastChartLabels: some View {
        ViewThatFits(in: .horizontal) {
            forecastChartPills(font: .subheadline)
            forecastChartPills(font: .footnote)
            forecastChartPills(font: .subheadline).dynamicTypeSize(.large)
            forecastChartPills(font: .caption).dynamicTypeSize(.large)
            forecastChartPills(font: .caption2).dynamicTypeSize(.small)
        }
    }

    private func forecastChartPills(font: Font) -> some View {
        let cobText = (Formatter.decimalFormatterWithTwoFractionDigits.string(
            from: NSNumber(value: state.cob)
        ) ?? "0") + String(localized: " g", comment: "gram of carbs")

        return HStack {
            HStack {
                Image(systemName: "syringe.fill")
                Text(state.iob.formattedIOB() + String(localized: " U", comment: "Insulin unit"))
            }
            .font(font)
            .foregroundStyle(.blue)
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.blue.opacity(0.2))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Insulin on board"))
            .accessibilityValue(Text(state.iob.formattedIOB() + " " + UnitSpelling.spoken("U")))

            Spacer()

            HStack {
                Image(systemName: "fork.knife")
                Text(cobText)
            }
            .font(font)
            .foregroundStyle(.orange)
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.orange.opacity(0.2))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Carbs on board"))
            .accessibilityValue(Text(cobText))

            Spacer()

            HStack {
                Image(systemName: "arrow.right.circle")

                if let simulatedDetermination = state.simulatedDetermination, let eventualBG = simulatedDetermination.eventualBG {
                    eventualGlucoseBadge(for: eventualBG, font: font)
                } else if let lastDetermination = state.determination.first, let eventualBG = lastDetermination.eventualBG {
                    eventualGlucoseBadge(for: Int(truncating: eventualBG), font: font)
                } else {
                    (Text("---") + Text(" \(state.units.rawValue)").foregroundColor(.secondary))
                        .font(font)
                        .foregroundStyle(.primary)
                }
            }
            .font(font)
            .foregroundStyle(.primary)
            .padding(8)
            .background {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.primary.opacity(0.2))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Eventual glucose"))
            .accessibilityValue(Text(
                eventualBG.map { $0.formatted(for: state.units) + " " + state.units.spokenValue }
                    ?? String(localized: "Unavailable")
            ))
        }
    }

    @ViewBuilder private func eventualGlucoseBadge(for eventualBG: Int, font: Font) -> some View {
        // one Text: an HStack would add its default spacing between value and unit
        (Text(eventualBG.formatted(for: state.units)) + Text(" \(state.units.rawValue)").foregroundColor(.secondary))
            .font(font)
            .foregroundStyle(.primary)
    }

    private var maxGlucoseMgDl: Decimal {
        let maxGlucose = state.glucoseFromPersistence.map({ Decimal($0.glucose) }).max() ?? 300
        return maxGlucose > 300 ? 400 : 300
    }

    private var forecastChart: some View {
        Chart {
            drawGlucose()
            drawCurrentTimeMarker()

            if state.forecastDisplayType == .lines {
                drawForecastLines()
            } else {
                drawForecastsCone()
            }

            if let selectedGlucose {
                // in the display unit, or in mmol/L the dots land above the chart
                let selectedValue = state.units == .mgdL
                    ? Decimal(selectedGlucose.glucose)
                    : Decimal(selectedGlucose.glucose).asMmolL

                RuleMark(x: .value("Selection", selectedGlucose.date ?? Date.now, unit: .minute))
                    .foregroundStyle(Color.tabBar)
                    .lineStyle(.init(lineWidth: 2))
                    .annotation(
                        position: .top,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                    ) {
                        selectionPopover
                    }

                PointMark(
                    x: .value("Time", selectedGlucose.date ?? Date.now, unit: .minute),
                    y: .value("Value", selectedValue)
                )
                .zIndex(-1)
                .symbolSize(CGSize(width: 15, height: 15))
                .foregroundStyle(
                    Decimal(selectedGlucose.glucose) > state.highGlucose ? Color.staticHigh
                        .opacity(0.8) :
                        (
                            Decimal(selectedGlucose.glucose) < state.lowGlucose ? Color.staticLow.opacity(0.8)
                                : Color.staticInRange.opacity(0.8)
                        )
                )

                PointMark(
                    x: .value("Time", selectedGlucose.date ?? Date.now, unit: .minute),
                    y: .value("Value", selectedValue)
                )
                .zIndex(-1)
                .symbolSize(CGSize(width: 6, height: 6))
                .foregroundStyle(Color.primary)
            }
        }
        .chartXSelection(value: $selection)
        .chartXAxis { forecastChartXAxis }
        .chartXScale(domain: startMarker ... endMarker)
        .chartYAxis { forecastChartYAxis }
        .chartYScale(domain: state.units == .mgdL ? 0 ... maxGlucoseMgDl : 0.asMmolL ... maxGlucoseMgDl.asMmolL)
        .chartLegend {
            if state.forecastDisplayType == ForecastDisplayType.lines {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        Image(systemName: "circle.fill").foregroundStyle(Color.insulin)
                        Text(String(localized: "IOB")).foregroundStyle(Color.secondary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "circle.fill").foregroundStyle(Color.uam)
                        Text(String(localized: "UAM")).foregroundStyle(Color.secondary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "circle.fill").foregroundStyle(Color.zt)
                        Text(String(localized: "ZT")).foregroundStyle(Color.secondary)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "circle.fill").foregroundStyle(Color.orange)
                        Text(String(localized: "COB")).foregroundStyle(Color.secondary)
                    }
                }.font(.caption2)
            }
        }
        .chartForegroundStyleScale([
            "iob": Color.insulin,
            "uam": Color.uam,
            "zt": Color.zt,
            "cob": Color.orange
        ])
        // Custom chart VoiceOver cannot explore; give it a spoken summary.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(forecastChartAccessibilityLabel))
    }

    private var eventualBG: Int? {
        state.simulatedDetermination?.eventualBG ?? state.determination.first?.eventualBG.map { Int(truncating: $0) }
    }

    /// Spoken summary: latest glucose and the forecast eventual glucose.
    private var forecastChartAccessibilityLabel: String {
        let unitLabel = state.units == .mgdL ? String(localized: "mg/dL") : String(localized: "mmol/L")
        func format(_ value: Int) -> String {
            value.formatted(for: state.units)
        }
        var parts = [String(localized: "Glucose and forecast chart", comment: "Accessibility: chart summary")]
        if let latest = state.latestGlucose {
            parts.append(String(localized: "latest", comment: "Accessibility") + " \(format(Int(latest.glucose))) \(unitLabel)")
        }
        if let eventualBG {
            parts
                .append(
                    String(localized: "forecast eventually", comment: "Accessibility") +
                        " \(format(eventualBG)) \(unitLabel)"
                )
        }
        return parts.joined(separator: ", ")
    }

    @ViewBuilder var selectionPopover: some View {
        if let sgv = selectedGlucose?.glucose {
            VStack(alignment: .leading) {
                HStack {
                    Image(systemName: "clock")
                    Text(selectedGlucose?.date?.formatted(.timeOfDay) ?? "")
                        .font(.footnote).bold()
                }.font(.footnote).padding(.bottom, 5)

                // TODO: workaround for now: set low value to 55, to have dynamic color shades between 55 and user-set low (approx. 70); same for high glucose
                let hardCodedLow = Decimal(55)
                let hardCodedHigh = Decimal(220)
                let isDynamicColorScheme = state.glucoseColorScheme == .dynamicColor

                let glucoseColor = Trio.getDynamicGlucoseColor(
                    glucoseValue: Decimal(sgv),
                    highGlucoseColorValue: isDynamicColorScheme ? hardCodedHigh : state.highGlucose,
                    lowGlucoseColorValue: isDynamicColorScheme ? hardCodedLow : state.lowGlucose,
                    targetGlucose: state.currentBGTarget,
                    glucoseColorScheme: state.glucoseColorScheme
                )
                HStack {
                    Text("CGM: ") + Text(Decimal(sgv).formatted(for: state.units))
                        .bold()
                        + Text(" " + state.units.rawValue)
                }.foregroundStyle(
                    Color(glucoseColor)
                ).font(.footnote)

                if state.isSmoothingEnabled, let smoothedGlucose = selectedGlucose?.smoothedGlucose {
                    HStack {
                        Image(systemName: "sparkles")
                        Text(smoothedGlucose.decimalValue.formatted(withUnits: state.units))
                    }.font(.footnote)
                }
            }
            .padding(7)
            .background {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.chart.opacity(0.85))
                    .shadow(color: Color.secondary, radius: 2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(Color.secondary, lineWidth: 2)
                    )
            }
        }
    }

    private func drawGlucose() -> some ChartContent {
        // Readings older than the x-axis window would otherwise draw past the plot's left edge, over the card.
        ForEach(state.glucoseFromPersistence.filter { ($0.date ?? .distantPast) >= startMarker }) { item in
            let glucoseToDisplay = state.units == .mgdL ? Decimal(item.glucose) : Decimal(item.glucose).asMmolL
            let targetGlucose = (state.determination.first?.currentTarget ?? state.currentBGTarget as NSDecimalNumber) as Decimal

            // TODO: workaround for now: set low value to 55, to have dynamic color shades between 55 and user-set low (approx. 70); same for high glucose
            let hardCodedLow = Decimal(55)
            let hardCodedHigh = Decimal(220)
            let isDynamicColorScheme = state.glucoseColorScheme == .dynamicColor

            let pointMarkColor: Color = Trio.getDynamicGlucoseColor(
                glucoseValue: Decimal(item.glucose),
                highGlucoseColorValue: isDynamicColorScheme ? hardCodedHigh : state.highGlucose,
                lowGlucoseColorValue: isDynamicColorScheme ? hardCodedLow : state.lowGlucose,
                targetGlucose: targetGlucose,
                glucoseColorScheme: state.glucoseColorScheme
            )

            PointMark(
                x: .value("Time", item.date ?? Date(), unit: .second),
                y: .value("Value", glucoseToDisplay)
            )
            .foregroundStyle(pointMarkColor)
            .symbol {
                if item.isManual {
                    Image(systemName: "drop.fill")
                        .font(.caption2)
                        .symbolRenderingMode(.monochrome)
                        .bold()
                        .foregroundStyle(.red)
                } else {
                    Image(systemName: "circle.fill")
                        .font(.system(size: 4))
                        .bold()
                        .foregroundStyle(pointMarkColor)
                }
            }

            if state.isSmoothingEnabled, let smoothedGlucose = item.smoothedGlucose, smoothedGlucose != 0 {
                let smoothedGlucoseForDisplay: Decimal = state.units == .mgdL
                    ? smoothedGlucose.decimalValue
                    : smoothedGlucose.decimalValue.asMmolL
                LineMark(
                    x: .value("Time", item.date ?? Date(), unit: .second),
                    y: .value("Value", smoothedGlucoseForDisplay),
                    series: .value("Type", "Smoothed")
                )
                .foregroundStyle(Color.secondary)
            }
        }
    }

    private func timeForIndex(_ index: Int32) -> Date {
        let currentTime = Date()
        let timeInterval = TimeInterval(index * 300)
        return currentTime.addingTimeInterval(timeInterval)
    }

    private func drawForecastsCone() -> some ChartContent {
        let top = NSDecimalNumber(decimal: maxGlucoseMgDl).intValue
        // Charts runs the closure after this returns, when state may already hold shorter forecasts
        let minForecast = state.minForecast
        let maxForecast = state.maxForecast
        let count = min(minForecast.count, maxForecast.count)

        return ForEach(0 ..< count, id: \.self) { index in
            // capped at the chart's top, so the cone can't reach over the pills
            let lower = min(minForecast[index], top)
            let upper = min(maxForecast[index], top)
            // a band of 2 mg/dL where min and max agree, so the cone stays visible
            let yMin = Decimal(lower == upper ? lower - 1 : lower)
            let yMax = Decimal(lower == upper ? min(upper + 1, top) : upper)
            let xValue = timeForIndex(Int32(index))

            AreaMark(
                x: .value("Time", xValue <= endMarker ? xValue : endMarker),
                yStart: .value("Min Value", state.units == .mgdL ? yMin : yMin.asMmolL),
                yEnd: .value("Max Value", state.units == .mgdL ? yMax : yMax.asMmolL)
            )
            .foregroundStyle(Color.blue.opacity(0.5))
            // monotone rather than catmullRom: no overshoot past the capped top
            .interpolationMethod(.monotone)
        }
    }

    private struct ForecastPoint: Identifiable {
        let id: String
        let type: String
        let series: String
        let date: Date
        let value: Decimal
    }

    /// The first 3 hours of each forecast, cut at the chart's top: a line that leaves the chart ends
    /// exactly at the edge and, if it comes back, starts again there as a new series.
    private var forecastPoints: [ForecastPoint] {
        let predictions = state.predictionsForChart
        let top = NSDecimalNumber(decimal: maxGlucoseMgDl).doubleValue
        let now = Date()
        let forecasts = [
            ("iob", predictions?.iob),
            ("zt", predictions?.zt),
            ("cob", predictions?.cob),
            ("uam", predictions?.uam)
        ]

        return forecasts.flatMap { forecast -> [ForecastPoint] in
            let (type, forecastValues) = forecast
            let values = (forecastValues ?? []).prefix(36).map { Double($0) }
            var runs: [[(step: Double, value: Double)]] = []
            var run: [(step: Double, value: Double)] = []

            for (index, value) in values.enumerated() {
                let previous = index > 0 ? values[index - 1] : nil
                if value <= top {
                    if let previous, previous > top, value < top {
                        run.append((Double(index - 1) + (previous - top) / (previous - value), top))
                    }
                    run.append((Double(index), value))
                } else if let previous, previous <= top {
                    if previous < top {
                        run.append((Double(index - 1) + (top - previous) / (value - previous), top))
                    }
                    runs.append(run)
                    run = []
                }
            }
            if !run.isEmpty { runs.append(run) }

            return runs.enumerated().flatMap { runIndex, points in
                points.enumerated().map { pointIndex, point in
                    let mgdl = Decimal(point.value)
                    return ForecastPoint(
                        id: "\(type)-\(runIndex)-\(pointIndex)",
                        type: type,
                        series: "\(type)-\(runIndex)",
                        date: now.addingTimeInterval(point.step * 300),
                        value: state.units == .mgdL ? mgdl : mgdl.asMmolL
                    )
                }
            }
        }
    }

    private func drawForecastLines() -> some ChartContent {
        ForEach(forecastPoints) { point in
            LineMark(
                x: .value("Time", point.date),
                y: .value("Value", point.value),
                series: .value("Series", point.series)
            )
            .foregroundStyle(by: .value("Prediction Type", point.type))
        }
    }

    private func drawCurrentTimeMarker() -> some ChartContent {
        RuleMark(
            x: .value(
                "",
                Date(timeIntervalSince1970: TimeInterval(NSDate().timeIntervalSince1970)),
                unit: .second
            )
        ).lineStyle(.init(lineWidth: 2, dash: [3])).foregroundStyle(Color(.systemGray2))
    }

    private var forecastChartXAxis: some AxisContent {
        AxisMarks(values: .stride(by: .hour, count: 2)) { _ in
            AxisGridLine(stroke: .init(lineWidth: 0.5, dash: [2, 3]))
            AxisValueLabel(format: .dateTime.hour(.defaultDigits(amPM: .narrow)), anchor: .top)
                .font(.caption)
                .foregroundStyle(Color.secondary)
        }
    }

    private var forecastChartYAxis: some AxisContent {
        AxisMarks(position: .trailing) { _ in
            AxisGridLine(stroke: .init(lineWidth: 0.5, dash: [2, 3]))
            // clear tick keeps the labels' distance without drawing a square
            AxisTick(length: 3, stroke: .init(lineWidth: 3)).foregroundStyle(Color.clear)
            AxisValueLabel().font(.caption).foregroundStyle(Color.secondary)
        }
    }
}
