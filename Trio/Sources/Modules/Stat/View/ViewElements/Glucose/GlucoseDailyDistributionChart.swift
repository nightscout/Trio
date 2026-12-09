import Charts
import SwiftUI

struct GlucoseDailyDistributionChart: View {
    let glucose: [GlucoseStored]
    let highLimit: Decimal
    let units: GlucoseUnits
    let timeInRangeType: TimeInRangeType
    let selectedInterval: Stat.StateModel.StatsTimeInterval
    let eA1cDisplayUnit: EstimatedA1cDisplayUnit

    @Binding var isDaySelected: Bool

    // Scrolling and selection states
    @State private var scrollPosition = Date()
    @State private var selectedDate: Date?
    @State private var updateTimer = Stat.UpdateTimer()
    @State private var visibleGlucose: [GlucoseStored] = []
    // Set together with the stats, so the label never runs ahead of the numbers while scrolling
    @State private var window: Range<Date> = .now ..< .now

    // State model for accessing the shared data
    let state: Stat.StateModel

    private var selectedBucket: Range<Date>? {
        selectedDate.map { selectedInterval.bucket(containing: $0) }
    }

    private func calculateVisibleGlucose() {
        let window = selectedInterval.window(at: scrollPosition)
        self.window = window
        visibleGlucose = glucose.filter { reading in
            guard let date = reading.date else { return false }
            return window.contains(date)
        }
    }

    // Compute selected day glucose readings
    private var selectedDateGlucose: [GlucoseStored] {
        guard let selectedBucket else { return [] }
        return glucose.filter { reading in
            guard let date = reading.date else { return false }
            return selectedBucket.contains(date)
        }
    }

    // Active glucose data - either selected day or visible range
    private var activeGlucoseData: [GlucoseStored] {
        selectedDate != nil ? selectedDateGlucose : visibleGlucose
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            chartView
                .frame(height: 200)

            // Date label with transition
            Text(selectedInterval.label(for: selectedBucket ?? window))
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, 8)
                .animation(.easeInOut, value: selectedDate)

            // Single sector chart with data switching
            GlucoseSectorChart(
                highLimit: highLimit,
                units: units,
                glucose: activeGlucoseData,
                timeInRangeType: timeInRangeType,
                showChart: false
            )
            .animation(.easeInOut, value: selectedDate)

            Divider().padding(.vertical, 4)

            // Single metrics view with data switching
            GlucoseMetricsView(
                units: units,
                eA1cDisplayUnit: eA1cDisplayUnit,
                glucose: activeGlucoseData
            )
            .animation(.easeInOut, value: selectedDate)
        }
        .onChange(of: scrollPosition) {
            updateTimer.scheduleUpdate {
                calculateVisibleGlucose()
            }
        }
        .onChange(of: selectedInterval, initial: true) {
            selectedDate = nil
            isDaySelected = false
            scrollPosition = selectedInterval.latestWindow().lowerBound
            calculateVisibleGlucose()
        }
    }

    /// The main chart visualization showing glucose distribution by day
    private var chartView: some View {
        Chart {
            ForEach(state.dailyGlucoseDistributionStats) { day in
                barMark(x: day, y: day.veryLowPct, rangeName: "veryLow")
                barMark(x: day, y: day.lowPct, rangeName: "low")
                barMark(x: day, y: day.inSmallRangePct, rangeName: "inSmallRange")
                barMark(x: day, y: day.inRangePct - day.inSmallRangePct, rangeName: "inRange")
                barMark(x: day, y: day.highPct, rangeName: "high")
                barMark(x: day, y: day.veryHighPct, rangeName: "veryHigh")
            }
        }
        .chartForegroundStyleScale([
            legend("veryLow"): Color.dynamicRed,
            legend("low"): Color.dynamicOrange,
            legend("inSmallRange"): Color.dynamicGreen,
            legend("inRange"): Color.dynamicTeal,
            legend("high"): Color.dynamicBlue,
            legend("veryHigh"): Color.dynamicPurple
        ])
        .chartXSelection(value: $selectedDate.animation(.easeInOut))
        .onChange(of: selectedDate) { _, newValue in
            withAnimation(.easeInOut) {
                isDaySelected = newValue != nil
            }
        }
        .chartYScale(domain: 0 ... 100)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [4, 25, 50, 75, 100]) { value in
                if let percentage = value.as(Double.self) {
                    AxisValueLabel {
                        Text((percentage / 100).formatted(.wholePercent))
                            .font(.footnote)
                    }
                    AxisGridLine()
                }
            }
        }
        .statsScrolling(
            selectedInterval,
            position: $scrollPosition.animation(.easeInOut),
            from: state.dailyGlucoseDistributionStats.first?.date
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Daily glucose distribution chart"))
    }

    /// Formats a short string with the glucose values of the requested range.
    private func legend(_ rangeName: String) -> String {
        StatChartUtils.glucoseDistributionRangeLabel(
            rangeName,
            highLimit: highLimit,
            units: units,
            timeInRangeType: timeInRangeType
        )
    }

    /// Creates a bar mark for the requested date and range
    private func barMark(x: GlucoseDailyDistributionStats, y: Double, rangeName: String) -> some ChartContent {
        BarMark(
            x: .value("Date", x.date, unit: .day),
            y: .value("Percentage", y)
        )
        .foregroundStyle(by: .value("Range", legend(rangeName)))
        .opacity(StatChartUtils.opacity(for: x.date, selected: selectedBucket))
    }
}
