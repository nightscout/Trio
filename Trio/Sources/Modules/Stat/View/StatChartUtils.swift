import Charts
import Foundation
import SwiftUI

struct StatChartUtils {
    /// A helper function to create a `VStack` for each statistic.
    ///
    /// - Parameters:
    ///   - title: The title of the statistic.
    ///   - value: The formatted value to display.
    /// - Returns: A `VStack` with the title and value.
    static func statView(title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
            Text(value)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(value))
    }

    /// Computes the median value of an array of integers.
    ///
    /// - Parameter array: An array of integers.
    /// - Returns: The median value as a `Double`. Returns `0` if the array is empty.
    static func medianCalculation(array: [Int]) -> Double {
        guard !array.isEmpty else { return 0 }
        let sorted = array.sorted()
        let length = array.count

        if length % 2 == 0 {
            return Double((sorted[length / 2 - 1] + sorted[length / 2]) / 2)
        }
        return Double(sorted[length / 2])
    }

    /// Computes the median value of an array of doubles.
    ///
    /// - Parameter array: An array of `Double` values.
    /// - Returns: The median value. Returns `0` if the array is empty.
    static func medianCalculationDouble(array: [Double]) -> Double {
        guard !array.isEmpty else { return 0 }
        let sorted = array.sorted()
        let length = array.count

        if length % 2 == 0 {
            return (sorted[length / 2 - 1] + sorted[length / 2]) / 2
        }
        return sorted[length / 2]
    }

    /// Label for a glucose distribution range bucket, e.g. "70-180 mg/dL".
    static func glucoseDistributionRangeLabel(
        _ rangeName: String,
        highLimit: Decimal,
        units: GlucoseUnits,
        timeInRangeType: TimeInRangeType
    ) -> String {
        switch rangeName {
        case "veryLow":
            return "<\(Decimal(54).formatted(for: units))"
        case "low":
            return "\(Decimal(54).formatted(for: units))-\(Decimal(timeInRangeType.bottomThreshold - 1).formatted(for: units))"
        case "inSmallRange":
            return "\(Decimal(timeInRangeType.bottomThreshold).formatted(for: units))-\(Decimal(timeInRangeType.topThreshold).formatted(for: units))"
        case "inRange":
            return "\(Decimal(timeInRangeType.topThreshold + 1).formatted(for: units))-\(highLimit.formatted(for: units))"
        case "high":
            return "\((highLimit + 1).formatted(for: units))-\(Decimal(250).formatted(for: units))"
        case "veryHigh":
            return ">\(Decimal(250).formatted(for: units))"
        default:
            return "error"
        }
    }

    /// Y-axis domain for glucose percentile charts, based on the highest value in the stats.
    static func glucosePercentileYScaleDomain(
        for dailyStats: [GlucoseDailyPercentileStats],
        highLimit: Decimal,
        units: GlucoseUnits
    ) -> ClosedRange<Double> {
        let padding = units == .mgdL ? 20.0 : 1.0
        let bottomLimit = 40.0.asUnit(units)
        let topLimit = 400.0.asUnit(units)

        let allValues = dailyStats.filter { $0.minimum > 0 }.map { $0.maximum.asUnit(units) }
        guard let maxValue = allValues.max() else {
            return bottomLimit ... topLimit
        }

        return bottomLimit ... max(Double(highLimit.asUnit(units)), maxValue + padding)
    }

    /// Creates a legend item view for use in a chart legend.
    ///
    /// - Parameters:
    ///   - label: The text label for the legend item.
    ///   - color: The color associated with the legend item.
    /// - Returns: A SwiftUI view displaying a colored symbol and a label.
    @ViewBuilder static func legendItem(label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "circle.fill").foregroundStyle(color)
                .accessibilityHidden(true)
            Text(label).foregroundStyle(Color.secondary)
        }.font(.caption)
    }

    /// Axis label for the PDF stat bar charts, with the same rules as the on-screen `axisMarks`.
    @AxisMarkBuilder static func axisMarkContent(
        for date: Date,
        selectedInterval: Stat.StateModel.StatsTimeInterval,
        font: Font
    ) -> some AxisMark {
        if selectedInterval.showsAxisLabel(at: date, calendar: .current) {
            AxisValueLabel(format: selectedInterval.axisLabelFormat, centered: true)
                .font(font)
            AxisGridLine()
        }
    }

    /// Dims every bar outside the selected one, and none while nothing is selected.
    static func opacity(for date: Date, selected: Range<Date>?) -> Double {
        selected.map { $0.contains(date) ? 1 : 0.3 } ?? 1
    }
}
