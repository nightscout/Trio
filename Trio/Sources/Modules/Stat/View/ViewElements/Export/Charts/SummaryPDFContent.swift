import Charts
import SwiftUI

struct SummaryPDFContent: View {
    let data: Stat.StateModel.SummaryExportData
    let units: GlucoseUnits
    let eA1cDisplayUnit: EstimatedA1cDisplayUnit
    let timeInRangeType: TimeInRangeType
    let highLimit: Decimal

    private let labelWidth: CGFloat = 58
    private let axisWidth: CGFloat = 30
    private let day: Double = 24 * 3600

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                card(String(localized: "Glucose")) { glucoseMetrics }
                card(String(localized: "Time in Ranges")) { rangeBars }
                card(String(localized: "Insulin & Looping")) { insulinMetrics }
            }
            .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                Text("Daily Pattern")
                    .font(.system(size: 9, weight: .semibold))
                strip(String(localized: "Glucose (\(units.rawValue))")) { agpChart }
                    .frame(height: 145)
                strip(String(localized: "Scheduled basal (U/h)")) { basalChart }
                    .frame(height: 38)
                strip(String(localized: "Bolus (U/day)")) { bolusChart }
                    .frame(height: 50)
                settingsRow(String(localized: "ISF (\(data.insulinSensitivities.unit.displayName))"), data.insulinSensitivities)
                settingsRow(String(localized: "Carb ratio (\(data.carbRatios.unit.displayName))"), data.carbRatios)
                settingsRow(String(localized: "Target (\(data.glucoseTargets.unit.displayName))"), data.glucoseTargets)
            }

            footnote
        }
    }

    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
            Divider()
            content()
        }
        .font(.system(size: 8))
        .padding(7)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.08)))
    }

    private func metricRow(_ title: String, _ value: String, goal: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
            if let goal {
                Text(goal)
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 4)
            Text(value)
                .fontWeight(.semibold)
                .monospacedDigit()
        }
    }

    private var glucoseMetrics: some View {
        let stats = GlucoseMetricsView(units: units, eA1cDisplayUnit: eA1cDisplayUnit, glucose: data.glucose)
            .calculateGlucoseStatistics()
        let fractionDigits = units == .mgdL ? 0 : 1
        func glucoseText(_ value: Double) -> String {
            value.formatted(.number.precision(.fractionLength(fractionDigits))) + " " + units.rawValue
        }
        let gmi = eA1cDisplayUnit == .mmolMol
            ? stats.gmiMmolMol.formatted(.number.precision(.fractionLength(0))) + " mmol/mol"
            : (stats.gmiPercentage / 100).formatted(.percent.precision(.fractionLength(1)))

        return VStack(alignment: .leading, spacing: 3) {
            metricRow(String(localized: "Median"), glucoseText(stats.median))
            metricRow(String(localized: "Mean"), glucoseText(stats.average))
            metricRow(String(localized: "GMI"), gmi)
            metricRow(String(localized: "SD"), glucoseText(stats.sd))
            metricRow(String(localized: "CV"), (stats.cv / 100).formatted(.percent.precision(.fractionLength(1))), goal: "≤36%")
            metricRow(String(localized: "Readings"), data.glucose.count.formatted())
        }
    }

    private var rangeBars: some View {
        let rows: [(String, Double, Color)] = [
            ("> \(250.formatted(for: units))", data.ranges.veryHighPct / 100, Color.orange),
            ("\(181.formatted(for: units))–\(250.formatted(for: units))", data.ranges.highPct / 100, Color.yellow),
            ("\(70.formatted(for: units))–\(180.formatted(for: units))", data.ranges.inRangePct / 100, Color.green),
            ("\(54.formatted(for: units))–\(69.formatted(for: units))", data.ranges.lowPct / 100, Color.red.opacity(0.7)),
            ("< \(54.formatted(for: units))", data.ranges.veryLowPct / 100, Color.red)
        ]

        return VStack(alignment: .leading, spacing: 3) {
            ForEach(rows.indices, id: \.self) { index in
                rangeBar(rows[index].0, rows[index].1, rows[index].2)
            }
            Divider()
            rangeBar(
                "\(timeInRangeType.bottomThreshold.formatted(for: units))–\(timeInRangeType.topThreshold.formatted(for: units))",
                data.ranges.inSmallRangePct / 100,
                Color.green.opacity(0.6)
            )
        }
    }

    private func rangeBar(_ title: String, _ share: Double, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .frame(width: 40, alignment: .leading)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.gray.opacity(0.15))
                    Rectangle().fill(color).frame(width: max(0, geometry.size.width * share))
                }
            }
            .frame(height: 7)
            Text(share.formatted(.percent.precision(.fractionLength(0))))
                .fontWeight(.semibold)
                .monospacedDigit()
                .frame(width: 24, alignment: .trailing)
        }
    }

    private var insulinMetrics: some View {
        let bolusPerDay = data.averageTDDBolus ?? (data.manualBolusPerDay + data.smbPerDay + data.externalBolusPerDay)
        let basalPerDay = data.averageTDD.map { max($0 - bolusPerDay, 0) }

        return VStack(alignment: .leading, spacing: 3) {
            metricRow(String(localized: "Avg TDD"), data.averageTDD.map(unitsText) ?? "–")
            metricRow(
                String(localized: "Basal"),
                basalPerDay.map { "\(unitsText($0)) (\(share($0, of: data.averageTDD)))" } ?? "–"
            )
            metricRow(String(localized: "Bolus"), "\(unitsText(bolusPerDay)) (\(share(bolusPerDay, of: data.averageTDD)))")
            metricRow(String(localized: "of which SMB"), unitsText(data.smbPerDay))
            metricRow(
                String(localized: "Manual boluses"),
                data.manualBolusCountPerDay.formatted(.number.precision(.fractionLength(1))) + "/day"
            )
            metricRow(String(localized: "Loop active"), data.loopActive.map(percentText) ?? "–")
            metricRow(String(localized: "CGM active"), data.cgmActive.map(percentText) ?? "–")
        }
    }

    private func unitsText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " U"
    }

    private func percentText(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func share(_ value: Double, of total: Double?) -> String {
        guard let total, total > 0 else { return "–" }
        return percentText(min(value / total, 1))
    }

    private func strip(_ title: String, @ViewBuilder chart: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(title)
                .font(.system(size: 7))
                .multilineTextAlignment(.trailing)
                .frame(width: labelWidth, alignment: .trailing)
            chart()
        }
    }

    private func axisLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 7))
            .frame(width: axisWidth - 4, alignment: .leading)
    }

    private func hourAxis(showsLabels: Bool) -> some AxisContent {
        AxisMarks(values: Array(stride(from: 0.0, through: day, by: 3 * 3600))) { value in
            AxisGridLine()
            if showsLabels, let seconds = value.as(Double.self) {
                AxisValueLabel {
                    Text(Calendar.current.startOfDay(for: Date()).addingTimeInterval(seconds), format: .dateTime.hour())
                        .font(.system(size: 7))
                }
            }
        }
    }

    private var agpChart: some View {
        let stats = data.hourlyStats.filter { $0.median > 0 }
        let low = Double(timeInRangeType.bottomThreshold).asUnit(units)
        let top = Double(timeInRangeType.topThreshold).asUnit(units)
        let maxValue = max(stats.map(\.percentile90).max() ?? 250, 250)

        return Chart {
            RectangleMark(
                xStart: .value("Start", 0),
                xEnd: .value("End", day),
                yStart: .value("Low", low),
                yEnd: .value("High", top)
            )
            .foregroundStyle(Color.green.opacity(0.12))

            ForEach(stats, id: \.hour) { stat in
                AreaMark(
                    x: .value("Hour", Double(stat.hour) * 3600 + 1800),
                    yStart: .value("P10", stat.percentile10.asUnit(units)),
                    yEnd: .value("P90", stat.percentile90.asUnit(units)),
                    series: .value("Band", "10-90")
                )
                .foregroundStyle(Color.blue.opacity(0.18))
                .interpolationMethod(.catmullRom)
            }
            ForEach(stats, id: \.hour) { stat in
                AreaMark(
                    x: .value("Hour", Double(stat.hour) * 3600 + 1800),
                    yStart: .value("P25", stat.percentile25.asUnit(units)),
                    yEnd: .value("P75", stat.percentile75.asUnit(units)),
                    series: .value("Band", "25-75")
                )
                .foregroundStyle(Color.blue.opacity(0.35))
                .interpolationMethod(.catmullRom)
            }
            ForEach(stats, id: \.hour) { stat in
                LineMark(x: .value("Hour", Double(stat.hour) * 3600 + 1800), y: .value("Median", stat.median.asUnit(units)))
                    .foregroundStyle(Color.blue)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                    .interpolationMethod(.catmullRom)
            }

            RuleMark(y: .value("Low", low))
                .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                .foregroundStyle(Color.red)
            RuleMark(y: .value("High", Double(highLimit).asUnit(units)))
                .lineStyle(StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                .foregroundStyle(Color.orange)
        }
        .chartXScale(domain: 0 ... day)
        .chartYScale(domain: Double(40).asUnit(units) ... maxValue.asUnit(units))
        .chartXAxis { hourAxis(showsLabels: true) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let glucose = value.as(Double.self) {
                        axisLabel(glucose.formatted(.number.precision(.fractionLength(units == .mgdL ? 0 : 1))))
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                legendSwatch(Color.blue, String(localized: "Median"))
                legendSwatch(Color.blue.opacity(0.35), "25–75%")
                legendSwatch(Color.blue.opacity(0.18), "10–90%")
            }
            .font(.system(size: 7))
            .padding(4)
        }
    }

    private func legendSwatch(_ color: Color, _ title: String) -> some View {
        HStack(spacing: 3) {
            Rectangle().fill(color).frame(width: 8, height: 6)
            Text(title)
        }
    }

    private func stepPoints(_ schedule: Stat.StateModel.TherapyScheduleExportData) -> [(x: Double, y: Double)] {
        let values = schedule.entries.map { (x: $0.start, y: Double(truncating: $0.value as NSNumber)) }
        guard let last = values.last else { return [] }
        return values + [(x: day, y: last.y)]
    }

    private var basalChart: some View {
        let points = stepPoints(data.basal)
        let maxRate = max(points.map(\.y).max() ?? 1, 0.1)

        return Chart {
            ForEach(points.indices, id: \.self) { index in
                LineMark(x: .value("Time", points[index].x), y: .value("Rate", points[index].y))
                    .interpolationMethod(.stepEnd)
                    .foregroundStyle(Color.purple)
                    .lineStyle(StrokeStyle(lineWidth: 1.2))
            }
        }
        .chartXScale(domain: 0 ... day)
        .chartYScale(domain: 0 ... maxRate * 1.15)
        .chartXAxis { hourAxis(showsLabels: false) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, maxRate]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let rate = value.as(Double.self) {
                        axisLabel(rate.formatted(.number.precision(.fractionLength(0 ... 2))))
                    }
                }
            }
        }
    }

    private func bolusBar(_ hour: Int, from: Double, to: Double, color: Color) -> some ChartContent {
        let hourStart = Double(hour) * 3600
        let barStart: Double = hourStart + 400
        let barEnd: Double = hourStart + 3200
        return RectangleMark(
            xStart: .value("Start", barStart),
            xEnd: .value("End", barEnd),
            yStart: .value("From", from),
            yEnd: .value("To", to)
        )
        .foregroundStyle(color)
    }

    private var bolusChart: some View {
        let maxBolus = max(data.bolusByHour.map { $0.manual + $0.smb }.max() ?? 1, 0.1)

        return Chart {
            ForEach(data.bolusByHour) { hour in
                bolusBar(hour.hour, from: 0, to: hour.manual, color: Color.blue)
                bolusBar(hour.hour, from: hour.manual, to: hour.manual + hour.smb, color: Color.blue.opacity(0.4))
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 8) {
                legendSwatch(Color.blue, String(localized: "Manual"))
                legendSwatch(Color.blue.opacity(0.4), String(localized: "SMB"))
            }
            .font(.system(size: 7))
            .padding(.leading, 4)
        }
        .chartXScale(domain: 0 ... day)
        .chartYScale(domain: 0 ... maxBolus * 1.3)
        .chartXAxis { hourAxis(showsLabels: true) }
        .chartYAxis {
            AxisMarks(position: .trailing, values: [0, maxBolus]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let units = value.as(Double.self) {
                        axisLabel(units.formatted(.number.precision(.fractionLength(0 ... 1))))
                    }
                }
            }
        }
    }

    private func settingsRow(_ title: String, _ schedule: Stat.StateModel.TherapyScheduleExportData) -> some View {
        let entries = schedule.entries
        let maxFractionDigits = schedule.unit == .mgdL || schedule.unit == .mgdLPerUnit ? 0 : 1

        return strip(title) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    ForEach(entries.indices, id: \.self) { index in
                        let start = entries[index].start
                        let end = index + 1 < entries.count ? entries[index + 1].start : day
                        let x = width * start / day
                        let segmentWidth = width * (end - start) / day
                        Text(entries[index].value.formatted(.number.precision(.fractionLength(0 ... maxFractionDigits))))
                            .font(.system(size: 7))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .padding(.horizontal, 2)
                            .frame(width: max(segmentWidth - 1, 1), height: 12)
                            .background(Capsule().fill(Color.gray.opacity(0.22)))
                            .offset(x: x)
                    }
                }
            }
            .frame(height: 12)
            .padding(.trailing, axisWidth)
        }
    }

    private var footnote: some View {
        Text(
            "Time in ranges uses the international consensus thresholds, independent of your target settings; the last row is your tight range. Basal is the average TDD minus boluses. Therapy settings are the current schedules, not the ones in use during the whole period."
        )
        .font(.system(size: 7))
        .foregroundStyle(Color.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
