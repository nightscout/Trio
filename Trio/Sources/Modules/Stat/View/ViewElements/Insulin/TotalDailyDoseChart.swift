import Charts
import SwiftUI

/// A view that displays a bar chart for Total Daily Dose (TDD) statistics.
///
/// This view presents insulin usage over time, with the ability to adjust the time interval
/// and scroll through historical data.
struct TotalDailyDoseChart: View {
    /// The selected time interval for displaying statistics.
    @Binding var selectedInterval: Stat.StateModel.StatsTimeInterval
    /// The list of TDD statistics data.
    let tddStats: [TDDStats]
    /// The state model containing cached statistics data.
    let state: Stat.StateModel

    /// The current scroll position in the chart.
    @State private var scrollPosition = Date()
    /// The currently selected date in the chart.
    @State private var selectedDate: Date?
    /// The actual chart plot's width in pixel
    @State private var chartWidth: CGFloat = 0

    private var window: Range<Date> {
        selectedInterval.window(at: scrollPosition)
    }

    private var selectedBucket: Range<Date>? {
        selectedDate.map { selectedInterval.bucket(containing: $0) }
    }

    private var selectedTDD: TDDStats? {
        selectedBucket.flatMap { bucket in tddStats.first { bucket.contains($0.date) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            statsView.padding(.bottom)

            VStack(alignment: .trailing) {
                Text("Total Daily Dose (U)")
                    .foregroundStyle(.secondary)
                    .font(.footnote)
                    .padding(.bottom, 4)

                chartsView
                    .background(
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { chartWidth = geo.size.width }
                                .onChange(of: geo.size.width) { _, newValue in chartWidth = newValue }
                        }
                    )
            }
        }
        .onChange(of: selectedInterval, initial: true) {
            scrollPosition = selectedInterval.latestWindow().lowerBound
        }
    }

    /// A view displaying the statistics summary including average TDD.
    private var statsView: some View {
        let window = window
        let average = state.getCachedTDDAverages(for: window)

        return HStack {
            if selectedInterval == .day {
                let total = tddStats.filter { window.contains($0.date) }.reduce(0) { $0 + $1.amount }

                Grid(alignment: .leading) {
                    GridRow {
                        Text("Average:")
                        Text(average.formatted(.number.precision(.fractionLength(1))))
                            + Text("\u{00A0}") + Text("U")
                    }
                    GridRow {
                        Text("Total:")
                        Text(total.formatted(.number.precision(.fractionLength(1))))
                            + Text("\u{00A0}") + Text("U")
                    }
                }
                .font(.headline)
            } else {
                Group {
                    Text("Average:")
                    Text(average.formatted(.number.precision(.fractionLength(1))))
                        + Text("\u{00A0}") + Text("U")
                }
                .font(.headline)
            }
            Spacer()

            Text(selectedInterval.label(for: window))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    /// A view displaying the bar chart for TDD statistics.
    private var chartsView: some View {
        Chart {
            let unit = selectedInterval.unit
            ForEach(tddStats) { stat in
                let opacity = StatChartUtils.opacity(for: stat.date, selected: selectedBucket)
                BarMark(
                    x: .value("Date", stat.date, unit: unit),
                    y: .value("Amount", stat.amount)
                )
                .foregroundStyle(Color.insulin)
                .opacity(opacity)
            }

            // Selection popover outside of the ForEach loop!
            if let selectedDate, let selectedTDD {
                RuleMark(
                    x: .value("Selected Date", selectedDate)
                )
                .foregroundStyle(Color.insulin.opacity(0.5))
                .annotation(
                    position: .top,
                    spacing: 0,
                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                ) {
                    TDDSelectionPopover(
                        selectedDate: selectedDate,
                        tdd: selectedTDD,
                        selectedInterval: selectedInterval,
                        window: window,
                        chartWidth: chartWidth
                    )
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing) { value in
                if let amount = value.as(Double.self) {
                    AxisValueLabel {
                        Text(amount.formatted(.number.precision(.fractionLength(0))))
                            .font(.footnote)
                    }
                    AxisGridLine()
                }
            }
        }
        .statsScrolling(selectedInterval, position: $scrollPosition, from: tddStats.first?.date)
        .chartXSelection(value: $selectedDate.animation(.easeInOut))
        .frame(height: 250)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Total daily dose bar chart"))
    }
}

/// A popover view displaying TDD (Total Daily Dose) for a given time period.
/// Shows the insulin amount in units (U) for an hourly or daily interval, depending on `selectedInterval`.
///
/// - Parameters:
///   - date: The reference date for determining the displayed time range.
///   - tdd: The TDDStats containing insulin usage data.
///   - selectedInterval: The selected time interval (hourly or daily).
private struct TDDSelectionPopover: View {
    let selectedDate: Date
    let tdd: TDDStats
    let selectedInterval: Stat.StateModel.StatsTimeInterval
    let window: Range<Date>
    let chartWidth: CGFloat

    @State private var popoverSize: CGSize = .zero

    @Environment(\.colorScheme) var colorScheme

    private var timeText: String {
        if selectedInterval == .day {
            return selectedDate.formatted(.dateTime.month().day().weekday()) + "\n" + selectedDate.formattedHourRange()
        } else {
            return selectedDate.formatted(.dateTime.month().day().weekday())
        }
    }

    private func xOffset() -> CGFloat {
        // If the selected date is outside the visible window, hide the popover
        guard window.contains(selectedDate) else { return 0 }

        let domainDuration = window.upperBound.timeIntervalSince(window.lowerBound)
        guard domainDuration > 0, chartWidth > 0 else { return 0 }

        let popoverWidth = popoverSize.width
        let padding: CGFloat = 10 // Padding from screen edges

        // Convert dates to pixel'd x-position
        let dateFraction = selectedDate.timeIntervalSince(window.lowerBound) / domainDuration
        let x_selected = dateFraction * chartWidth

        // Calculate popover edges
        let x_left = x_selected - (popoverWidth / 2)
        let x_right = x_selected + (popoverWidth / 2)

        var offset: CGFloat = 0

        // Ensure the popover stays within screen bounds
        if x_left < padding {
            // Popover would extend past left edge, shift it right
            offset = padding - x_left
        } else if x_right > chartWidth - padding {
            // Popover would extend past right edge, shift it left
            offset = (chartWidth - padding) - x_right
        }

        return offset
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(timeText)
                .font(.subheadline)
                .bold()
                .foregroundStyle(Color.secondary)

            Divider()

            HStack {
                Text(tdd.amount.formatted(.number.precision(.fractionLength(1))))
                Text("U").foregroundStyle(Color.secondary)
            }
            .font(.headline)
        }
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark ? Color.bgDarkBlue.opacity(0.9) : Color.white.opacity(0.95))
                .shadow(color: Color.secondary, radius: 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.blue, lineWidth: 2)
                )
        }
        .frame(minWidth: 100, maxWidth: .infinity) // Ensures proper width
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { popoverSize = geo.size }
                    .onChange(of: geo.size) { _, newValue in popoverSize = newValue }
            }
        )
        // Apply calculated xOffset to keep within bounds
        .offset(x: xOffset(), y: 0)
        // Hide popover if selected date is outside the visible window
        .opacity(window.contains(selectedDate) ? 1 : 0)
    }
}
