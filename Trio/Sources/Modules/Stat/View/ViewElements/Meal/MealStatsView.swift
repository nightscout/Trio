import Charts
import SwiftUI

/// A view that displays a bar chart for meal statistics.
///
/// This view presents macronutrient intake (carbohydrates, fats, and proteins) over time,
/// allowing users to adjust the time interval and scroll through historical data.
struct MealStatsView: View {
    /// The selected time interval for displaying statistics.
    @Binding var selectedInterval: Stat.StateModel.StatsTimeInterval
    /// The list of meal statistics data.
    let mealStats: [MealStats]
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

    private var selectedMeal: MealStats? {
        selectedBucket.flatMap { bucket in mealStats.first { bucket.contains($0.date) } }
    }

    /// A view displaying the statistics summary including macronutrient averages.
    private var statsView: some View {
        let averages = state.getCachedMealAverages(for: window)

        return HStack {
            Grid(alignment: .leading) {
                GridRow {
                    Text("Carbs:")
                    Text(averages.carbs.formatted(.number.precision(.fractionLength(1))))
                        + Text("\u{00A0}") + Text("g")
                }
                if state.useFPUconversion {
                    GridRow {
                        Text("Fat:")
                        Text(averages.fat.formatted(.number.precision(.fractionLength(1))))
                            + Text("\u{00A0}") + Text("g")
                    }
                    GridRow {
                        Text("Protein:")
                        Text(averages.protein.formatted(.number.precision(.fractionLength(1))))
                            + Text("\u{00A0}") + Text("g")
                    }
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
                Text("Macro Nutrients (g)")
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

    /// A view displaying the bar chart for meal statistics.
    private var chartsView: some View {
        Chart {
            let unit = selectedInterval.unit
            ForEach(mealStats) { stat in
                let opacity = StatChartUtils.opacity(for: stat.date, selected: selectedBucket)
                // Carbs Bar (bottom)
                BarMark(
                    x: .value("Date", stat.date, unit: unit),
                    y: .value("Amount", stat.carbs)
                )
                .foregroundStyle(by: .value("Type", "Carbs"))
                .position(by: .value("Type", "Macros"))
                .opacity(opacity)
                if state.useFPUconversion {
                    // Fat Bar (middle)
                    BarMark(
                        x: .value("Date", stat.date, unit: unit),
                        y: .value("Amount", stat.fat)
                    )
                    .foregroundStyle(by: .value("Type", "Fat"))
                    .position(by: .value("Type", "Macros"))
                    .opacity(opacity)
                    // Protein Bar (top)
                    BarMark(
                        x: .value("Date", stat.date, unit: unit),
                        y: .value("Amount", stat.protein)
                    )
                    .foregroundStyle(by: .value("Type", "Protein"))
                    .position(by: .value("Type", "Macros"))
                    .opacity(opacity)
                }
            }

            // Selection popover outside of the ForEach loop!
            if let selectedDate, let selectedMeal {
                RuleMark(
                    x: .value("Selected Date", selectedDate)
                )
                .foregroundStyle(Color.orange.opacity(0.5))
                .annotation(
                    position: .top,
                    spacing: 0,
                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                ) {
                    MealSelectionPopover(
                        selectedDate: selectedDate,
                        selectedMeal: selectedMeal,
                        selectedInterval: selectedInterval,
                        isFpuEnabled: state.useFPUconversion,
                        window: window,
                        chartWidth: chartWidth
                    )
                }
            }
        }
        .chartForegroundStyleScale([
            "Carbs": Color.orange,
            "Fat": Color.purple,
            "Protein": Color.blue
        ])
        .chartLegend(position: .bottom, alignment: .leading, spacing: 12) {
            let legendItems: [(String, Color)] = state.useFPUconversion ? [
                (String(localized: "Carbs"), Color.orange),
                (String(localized: "Fat"), Color.purple),
                (String(localized: "Protein"), Color.blue)
            ] : [(String(localized: "Carbs"), Color.orange)]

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
        .statsScrolling(selectedInterval, position: $scrollPosition, from: mealStats.first?.date)
        .chartXSelection(value: $selectedDate.animation(.easeInOut))
        .frame(height: 250)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Meal macronutrients bar chart"))
    }
}

/// A view that displays detailed meal information in a popover
///
/// This view shows a formatted display of meal macronutrients including:
/// - Date of the meal
/// - Carbohydrates in grams
/// - Fat in grams
/// - Protein in grams
private struct MealSelectionPopover: View {
    // The date when the meal was logged
    let selectedDate: Date
    // The meal statistics to display
    let selectedMeal: MealStats
    // The selected duration in the time picker
    let selectedInterval: Stat.StateModel.StatsTimeInterval
    // Setting controlling whether to display fat and protein
    let isFpuEnabled: Bool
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

            // Grid layout for macronutrient values
            Grid(alignment: .leading) {
                // Carbohydrates row
                GridRow {
                    Text("Carbs:")
                    Text(selectedMeal.carbs.formatted(.number.precision(.fractionLength(1))))
                        .gridColumnAlignment(.trailing)
                    Text("g").foregroundStyle(Color.secondary)
                }
                if isFpuEnabled {
                    // Fat row
                    GridRow {
                        Text("Fat:")
                        Text(selectedMeal.fat.formatted(.number.precision(.fractionLength(1))))
                            .gridColumnAlignment(.trailing)
                        Text("g").foregroundStyle(Color.secondary)
                    }
                    // Protein row
                    GridRow {
                        Text("Protein:")
                        Text(selectedMeal.protein.formatted(.number.precision(.fractionLength(1))))
                            .gridColumnAlignment(.trailing)
                        Text("g").foregroundStyle(Color.secondary)
                    }
                }
            }
            .font(.headline.bold())
        }
        .padding(20)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(colorScheme == .dark ? Color.bgDarkBlue.opacity(0.9) : Color.white.opacity(0.95))
                .shadow(color: Color.secondary, radius: 2)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(Color.orange, lineWidth: 2)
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
