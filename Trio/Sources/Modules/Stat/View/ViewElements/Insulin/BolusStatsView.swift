import Charts
import SwiftUI

/// A view that displays a bar chart for bolus insulin statistics.
///
/// This view presents different types of bolus insulin (manual, SMB, and external) over time,
/// allowing users to adjust the time interval and scroll through historical data.
struct BolusStatsView: View {
    /// The selected time interval for displaying statistics.
    @Binding var selectedInterval: Stat.StateModel.StatsTimeInterval
    /// The list of bolus statistics data.
    let bolusStats: [BolusStats]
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

    private var selectedBolus: BolusStats? {
        selectedBucket.flatMap { bucket in bolusStats.first { bucket.contains($0.date) } }
    }

    /// A view displaying the statistics summary including bolus insulin averages.
    private var statsView: some View {
        let averages = state.getCachedBolusAverages(for: window)
        return HStack {
            Grid(alignment: .leading) {
                GridRow {
                    if selectedInterval != .day {
                        Text("ø") + Text("\u{00A0}") + Text("Manual:")
                    } else {
                        Text("Manual:")
                    }
                    Text(averages.manual.formatted(.number.precision(.fractionLength(1))))
                        + Text("\u{00A0}") + Text("U")
                }
                GridRow {
                    if selectedInterval != .day {
                        Text("ø") + Text("\u{00A0}") + Text("SMB:")
                    } else {
                        Text("SMB:")
                    }
                    Text(averages.smb.formatted(.number.precision(.fractionLength(1))))
                        + Text("\u{00A0}") + Text("U")
                }
                GridRow {
                    if selectedInterval != .day {
                        Text("ø") + Text("\u{00A0}") + Text("External:")
                    } else {
                        Text("External:")
                    }
                    Text(averages.external.formatted(.number.precision(.fractionLength(1))))
                        + Text("\u{00A0}") + Text("U")
                }
                Divider()
                GridRow {
                    if selectedInterval != .day {
                        Text("ø") + Text("\u{00A0}") + Text("Total:")
                    } else {
                        Text("Total:")
                    }
                    Text(
                        (averages.manual + averages.smb + averages.external).formatted(.number.precision(.fractionLength(1)))
                    )
                        + Text("\u{00A0}") + Text("U")
                }
            }
            .font(.headline)
            .accessibilityElement(children: .combine)

            Spacer()

            Text(selectedInterval.label(for: window))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            statsView.padding(.bottom)

            VStack(alignment: .trailing) {
                Text("Bolus Insulin (U)")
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

    /// A view displaying the bar chart for bolus insulin statistics.
    private var chartsView: some View {
        Chart {
            let unit = selectedInterval.unit
            ForEach(bolusStats) { stat in
                let opacity = StatChartUtils.opacity(for: stat.date, selected: selectedBucket)
                // Total Bolus Bar
                BarMark(
                    x: .value("Date", stat.date, unit: unit),
                    y: .value("Amount", stat.manualBolus)
                )
                .foregroundStyle(by: .value("Type", "Manual"))
                .position(by: .value("Type", "Boluses"))
                .opacity(opacity)

                // Carb Bolus Bar
                BarMark(
                    x: .value("Date", stat.date, unit: unit),
                    y: .value("Amount", stat.smb)
                )
                .foregroundStyle(by: .value("Type", "SMB"))
                .position(by: .value("Type", "Boluses"))
                .opacity(opacity)
                // Correction Bolus Bar
                BarMark(
                    x: .value("Date", stat.date, unit: unit),
                    y: .value("Amount", stat.external)
                )
                .foregroundStyle(by: .value("Type", "External"))
                .position(by: .value("Type", "Boluses"))
                .opacity(opacity)
            }

            // Selection popover outside of the ForEach loop!
            if let selectedDate, let selectedBolus {
                RuleMark(
                    x: .value("Selected Date", selectedDate)
                )
                .foregroundStyle(Color.insulin.opacity(0.5))
                .annotation(
                    position: .overlay,
                    alignment: .top,
                    spacing: 0,
                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                ) { _ in
                    BolusSelectionPopover(
                        selectedDate: selectedDate,
                        bolus: selectedBolus,
                        selectedInterval: selectedInterval,
                        window: window,
                        chartWidth: chartWidth
                    )
                }
            }
        }
        .chartForegroundStyleScale([
            "SMB": Color.blue,
            "Manual": Color.teal,
            "External": Color.purple
        ])
        .chartLegend(position: .bottom, alignment: .leading, spacing: 12) {
            let legendItems: [(String, Color)] = [
                (String(localized: "SMB"), Color.blue),
                (String(localized: "Manual"), Color.teal),
                (String(localized: "External"), Color.purple)
            ]

            let columns = [GridItem(.adaptive(minimum: 65), spacing: 4)]

            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(legendItems, id: \.0) { item in
                    StatChartUtils.legendItem(label: item.0, color: item.1)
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
        .statsScrolling(selectedInterval, position: $scrollPosition, from: bolusStats.first?.date)
        .chartXSelection(value: $selectedDate.animation(.easeInOut))
        .frame(height: 280)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Bolus insulin bar chart"))
    }
}

private struct BolusSelectionPopover: View {
    let selectedDate: Date
    let bolus: BolusStats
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

            Grid(alignment: .leading) {
                Divider()
                GridRow {
                    Text("Manual:")
                    Text(bolus.manualBolus.formatted(.number.precision(.fractionLength(1))))
                        .gridColumnAlignment(.trailing).bold()
                    Text("U").foregroundStyle(Color.secondary)
                }
                GridRow {
                    Text("SMB:")
                    Text(bolus.smb.formatted(.number.precision(.fractionLength(1))))
                        .gridColumnAlignment(.trailing).bold()
                    Text("U").foregroundStyle(Color.secondary)
                }
                GridRow {
                    Text("External:")
                    Text(bolus.external.formatted(.number.precision(.fractionLength(1))))
                        .gridColumnAlignment(.trailing).bold()
                    Text("U").foregroundStyle(Color.secondary)
                }
                Divider()
                GridRow {
                    Text("Total:")
                    Text(
                        (bolus.manualBolus + bolus.smb + bolus.external).formatted(.number.precision(.fractionLength(1)))
                    ).bold()
                    Text("U").foregroundStyle(Color.secondary)
                }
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
        .frame(minWidth: 180, maxWidth: .infinity) // Ensures proper width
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
