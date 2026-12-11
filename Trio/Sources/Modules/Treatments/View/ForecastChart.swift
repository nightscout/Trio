import Charts
import CoreData
import Foundation
import SwiftUI

struct ForecastChart: View {
    var state: Treatments.StateModel
    @Environment(\.colorScheme) var colorScheme

    @State private var startMarker = Date(timeIntervalSinceNow: -4 * 60 * 60)

    /// The scrubbed instant, snapped to the 5-minute glucose cadence; nil while no finger is
    /// on the chart.
    @State var selection: Date? = nil

    // The readout that replaces the pills while the chart is scrubbed, as on Home: each half
    // remembers the last selection that resolved it, so a missing reading or determination
    // doesn't blink the row (see `updateReadout`).
    @State private var readoutDate: Date?
    @State private var readoutDeterminationDate: Date?
    @State private var isReadoutVisible = false

    /// True from the moment a press has been held long enough until the finger lifts.
    /// A `GestureState`, so a cancelled touch resets it too.
    @GestureState private var isInspecting = false
    @State private var scrubHaptic = UISelectionFeedbackGenerator()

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
        return ChartSelectionLookup.glucose(at: selection, in: state.glucoseFromPersistence)
    }

    var body: some View {
        VStack(spacing: 8) {
            chartHeader
            forecastChart
        }
        .task(id: selection) { await updateReadout() }
        .onChange(of: isInspecting) { _, inspecting in
            if inspecting {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                scrubHaptic.prepare()
            } else {
                selection = nil
            }
        }
    }

    /// The pills, and while the chart is scrubbed Home's readout for the selected point in
    /// their place. Both stay mounted and cross-fade on opacity, as Home's meal slot does.
    private var chartHeader: some View {
        forecastChartLabels
            .opacity(isReadoutVisible ? 0 : 1)
            .accessibilityHidden(isReadoutVisible)
            // an overlay, so a readout wider than the card (large text) can't stretch the chart with it
            .overlay {
                // Renders from the last resolved selection, which is not cleared on decay, so the
                // row keeps its values while it fades out.
                if let readoutDate,
                   let readoutGlucose = ChartSelectionLookup.glucose(at: readoutDate, in: state.glucoseFromPersistence)
                {
                    ChartSelectionRow(
                        selectedGlucose: readoutGlucose,
                        determination: readoutDeterminationDate.flatMap {
                            ChartSelectionLookup.determination(at: $0, in: state.chartDeterminations)
                        },
                        units: state.units,
                        highGlucose: state.highGlucose,
                        lowGlucose: state.lowGlucose,
                        currentGlucoseTarget: state.currentBGTarget,
                        glucoseColorScheme: state.glucoseColorScheme,
                        isSmoothingEnabled: state.isSmoothingEnabled,
                        isInTreatments: true
                    )
                    .opacity(isReadoutVisible ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(!isReadoutVisible)
                }
            }
            .animation(ChartSelectionLookup.readoutFade, value: isReadoutVisible)
    }

    /// Home's `updateChartReadout`, against this screen's data. Run as `.task(id: selection)`,
    /// so the next scrub step cancels a pending decay and crossing a hole never reaches it.
    @MainActor private func updateReadout() async {
        if let selection {
            var resolvedAnything = false

            if ChartSelectionLookup.glucose(at: selection, in: state.glucoseFromPersistence) != nil {
                readoutDate = selection
                resolvedAnything = true
            }

            if ChartSelectionLookup.determination(at: selection, in: state.chartDeterminations) != nil {
                readoutDeterminationDate = selection
                resolvedAnything = true
            } else if let held = readoutDeterminationDate,
                      abs(held.timeIntervalSince(selection)) > ChartSelectionLookup.determinationHold
            {
                // a hop to a different part of the chart, not a hole: don't carry the values over
                readoutDeterminationDate = nil
            }

            if resolvedAnything {
                isReadoutVisible = true
                return
            }
        }

        guard isReadoutVisible else { return }
        try? await Task.sleep(for: .seconds(ChartSelectionLookup.decay))
        guard !Task.isCancelled else { return }
        isReadoutVisible = false
    }

    /// Press and hold to inspect, then drag to scrub, as on Home. The hold is what leaves a
    /// plain swipe to the list: a finger that moves first fails the press and scrolls.
    private func inspectGesture(proxy: ChartProxy, geometry: GeometryProxy) -> some Gesture {
        LongPressGesture(minimumDuration: 0.3)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($isInspecting) { value, inspecting, _ in
                if case .second(true, _) = value { inspecting = true }
            }
            .onChanged { value in
                guard case let .second(true, drag?) = value else { return }
                updateSelection(atX: drag.location.x, proxy: proxy, geometry: geometry)
            }
    }

    /// Snaps to the 5-minute cadence, as Home does: against the ±150 s lookup window a snapped
    /// selection lands on exactly one reading, so jitter only writes when crossing to another.
    private func updateSelection(atX x: CGFloat, proxy: ChartProxy, geometry: GeometryProxy) {
        guard let plotFrame = proxy.plotFrame else { return }
        let plotX = min(max(x - geometry[plotFrame].minX, 0), geometry[plotFrame].width)
        guard let raw = proxy.value(atX: plotX, as: Date.self) else { return }
        let quantum: TimeInterval = 300
        let snapped = Date(timeIntervalSince1970: (raw.timeIntervalSince1970 / quantum).rounded() * quantum)
        guard selection != snapped else { return }
        let isFirstStep = selection == nil
        selection = snapped
        // a light tick whenever the scrub lands on a reading; the press itself already had one
        if !isFirstStep, ChartSelectionLookup.glucose(at: snapped, in: state.glucoseFromPersistence) != nil {
            scrubHaptic.selectionChanged()
            scrubHaptic.prepare()
        }
    }

    /// One type size smaller until the three pills fit side by side; with large text they would wrap.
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
        }
    }

    @ViewBuilder private func eventualGlucoseBadge(for eventualBG: Int, font: Font) -> some View {
        // one Text with a single space: an HStack put its default spacing between value and unit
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
                // values in the display unit, like the glucose points: in mmol/L the raw mg/dL
                // value put the selection dots off the top of the chart
                let selectedValue = state.units == .mgdL
                    ? Decimal(selectedGlucose.glucose)
                    : Decimal(selectedGlucose.glucose).asMmolL

                RuleMark(x: .value("Selection", selectedGlucose.date ?? Date.now, unit: .second))
                    .foregroundStyle(Color.tabBar)
                    .lineStyle(.init(lineWidth: 2))

                PointMark(
                    x: .value("Time", selectedGlucose.date ?? Date.now, unit: .second),
                    y: .value("Value", selectedValue)
                )
                .zIndex(-1)
                .symbolSize(CGSize(width: 15, height: 15))
                // the readout's tint, so the dot and the row above agree
                .foregroundStyle(
                    selectionMarkColor(
                        for: selectedGlucose,
                        highGlucose: state.highGlucose,
                        lowGlucose: state.lowGlucose,
                        currentGlucoseTarget: state.currentBGTarget,
                        glucoseColorScheme: state.glucoseColorScheme
                    ).opacity(0.8)
                )

                PointMark(
                    x: .value("Time", selectedGlucose.date ?? Date.now, unit: .second),
                    y: .value("Value", selectedValue)
                )
                .zIndex(-1)
                .symbolSize(CGSize(width: 6, height: 6))
                .foregroundStyle(Color.primary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle()
                    .fill(.clear)
                    .contentShape(Rectangle())
                    .gesture(inspectGesture(proxy: proxy, geometry: geometry))
            }
        }
        .chartXAxis { forecastChartXAxis }
        .chartXScale(domain: startMarker ... endMarker)
        .chartYAxis { forecastChartYAxis }
        .chartYScale(domain: state.units == .mgdL ? 0 ... maxGlucoseMgDl : 0.asMmolL ... maxGlucoseMgDl.asMmolL)
        // no legend under the chart; hidden rather than left out, or the style scale below would add one automatically
        .chartLegend(.hidden)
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
        let eventual: Int? = state.simulatedDetermination?.eventualBG
            ?? state.determination.first?.eventualBG.map { Int(truncating: $0) }
        if let eventual {
            parts.append(String(localized: "forecast eventually", comment: "Accessibility") + " \(format(eventual)) \(unitLabel)")
        }
        return parts.joined(separator: ", ")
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
        // Draw AreaMark for the forecast bounds
        ForEach(0 ..< max(state.minForecast.count, state.maxForecast.count), id: \.self) { index in
            if index < state.minForecast.count, index < state.maxForecast.count {
                let yMinMaxDelta = Decimal(state.minForecast[index] - state.maxForecast[index])
                let xValue = timeForIndex(Int32(index))

                // if distance between respective min and max is 0, provide a default range
                if yMinMaxDelta == 0 {
                    let yMinValue = state.units == .mgdL ? Decimal(state.minForecast[index] - 1) :
                        Decimal(state.minForecast[index] - 1)
                        .asMmolL
                    let yMaxValue = state.units == .mgdL ? Decimal(state.minForecast[index] + 1) :
                        Decimal(state.minForecast[index] + 1)
                        .asMmolL

                    AreaMark(
                        x: .value("Time", xValue <= endMarker ? xValue : endMarker),
                        yStart: .value("Min Value", state.units == .mgdL ? yMinValue : yMinValue.asMmolL),
                        yEnd: .value("Max Value", state.units == .mgdL ? yMaxValue : yMaxValue.asMmolL)
                    )
                    .foregroundStyle(Color.blue.opacity(0.5))
                    .interpolationMethod(.catmullRom)

                } else {
                    let yMinValue = Decimal(state.minForecast[index]) <= 300 ? Decimal(state.minForecast[index]) : Decimal(300)
                    let yMaxValue = Decimal(state.maxForecast[index]) <= 300 ? Decimal(state.maxForecast[index]) : Decimal(300)

                    AreaMark(
                        x: .value("Time", timeForIndex(Int32(index)) <= endMarker ? timeForIndex(Int32(index)) : endMarker),
                        yStart: .value("Min Value", state.units == .mgdL ? yMinValue : yMinValue.asMmolL),
                        yEnd: .value("Max Value", state.units == .mgdL ? yMaxValue : yMaxValue.asMmolL)
                    )
                    .foregroundStyle(Color.blue.opacity(0.5))
                    .interpolationMethod(.catmullRom)
                }
            }
        }
    }

    private func drawForecastLines() -> some ChartContent {
        let predictions = state.predictionsForChart

        // Prepare the prediction data with only the first 36 values, i.e. 3 hours in the future
        let predictionData = [
            ("iob", predictions?.iob?.prefix(36)),
            ("zt", predictions?.zt?.prefix(36)),
            ("cob", predictions?.cob?.prefix(36)),
            ("uam", predictions?.uam?.prefix(36))
        ]

        return ForEach(predictionData, id: \.0) { name, values in
            if let values = values {
                ForEach(values.indices, id: \.self) { index in
                    LineMark(
                        x: .value("Time", timeForIndex(Int32(index))),
                        y: .value("Value", state.units == .mgdL ? Decimal(values[index]) : Decimal(values[index]).asMmolL)
                    )
                    .foregroundStyle(by: .value("Prediction Type", name))
                }
            }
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
            // clear tick keeps the labels' distance from the plot without drawing a square in front of them,
            // as in the Home chart
            AxisTick(length: 3, stroke: .init(lineWidth: 3)).foregroundStyle(Color.clear)
            AxisValueLabel().font(.caption).foregroundStyle(Color.secondary)
        }
    }
}
