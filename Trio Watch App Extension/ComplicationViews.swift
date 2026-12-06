import SwiftUI

enum ComplicationKind: String, CaseIterable, Identifiable {
    case glucose
    case gauge
    case iob
    case chart
    case loop
    case glucoseBobble

    var id: String { rawValue }

    var widgetKind: String {
        switch self {
        case .glucose: return "TrioGlucoseComplication"
        case .gauge: return "TrioGaugeComplication"
        case .iob: return "TrioIobComplication"
        case .chart: return "TrioChartComplication"
        case .loop: return "TrioLoopComplication"
        case .glucoseBobble: return "TrioGlucoseBobbleComplication"
        }
    }

    var displayName: String {
        switch self {
        case .glucose: return String(localized: "Trio Glucose", comment: "Name of the glucose watch complication")
        case .gauge: return String(localized: "Trio Gauge", comment: "Name of the glucose ring watch complication")
        case .iob: return String(localized: "Trio IOB", comment: "Name of the insulin on board watch complication")
        case .chart: return String(localized: "Trio Chart", comment: "Name of the glucose chart watch complication")
        case .loop: return String(localized: "Trio Loop", comment: "Name of the loop status watch complication")
        case .glucoseBobble: return String(
                localized: "Trio Glucose Bobble",
                comment: "Name of the glucose bobble watch complication"
            )
        }
    }

    var summary: String {
        switch self {
        case .glucose:
            return String(
                localized: "Glucose and trend. Small Line sits under the glucose on circular slots, Corner Label on corners.",
                comment: "Description of the glucose watch complication"
            )
        case .gauge:
            return String(
                localized: "Glucose inside a ring that fills from low to high. Rectangular slots add Small Line, IOB and COB.",
                comment: "Description of the glucose ring watch complication"
            )
        case .iob:
            return String(
                localized: "Insulin on board first, with COB and glucose alongside. Fixed layout; only Mark Stale After applies.",
                comment: "Description of the insulin on board watch complication"
            )
        case .chart:
            return String(
                localized: "Glucose, the Small Line and IOB next to the last three hours of readings. Rectangular slots only.",
                comment: "Description of the glucose chart watch complication"
            )
        case .loop:
            return String(
                localized: "Shows if Trio is looping. Green: looped in the last 5 minutes. Yellow: up to 10 minutes ago. Red: longer ago. Below is the time of the last loop.",
                comment: "Description of the loop status watch complication"
            )
        case .glucoseBobble:
            return String(
                localized: "Glucose inside a ring, with the trend arrow on the ring and the reading's age and delta below. Circular slots only. The delta shows when Small Line is Delta.",
                comment: "Description of the glucose bobble watch complication"
            )
        }
    }

    var slots: [ComplicationSlot] {
        switch self {
        case .chart: return [.rectangular]
        case .glucoseBobble: return [.circular]
        case .gauge: return [.corner, .circular, .rectangular]
        case .glucose,
             .iob,
             .loop: return [.corner, .circular, .rectangular, .inline]
        }
    }
}

enum ComplicationSlot {
    case corner
    case circular
    case rectangular
    case inline
}

struct ComplicationRendering {
    var referenceDate: Date
    var isPlaceholder = false
    var fullColor = true
}

struct ComplicationModel {
    static let neutralRing = Gradient(colors: [.white, .white])
    static let staleText = Color(white: 0.65)
    static let loopGreen = Color(complicationHex: "#6FCF97") ?? .green
    static let loopYellow = Color(complicationHex: "#FFC145") ?? .yellow
    static let loopRed = Color(complicationHex: "#EB5757") ?? .red

    let kind: ComplicationKind
    let displayedState: ComplicationState
    let isStale: Bool
    let isLoopStale: Bool
    let isLoopUnknown: Bool
    let isPlaceholder: Bool
    let referenceDate: Date
    let fullColor: Bool

    init(kind: ComplicationKind, state: ComplicationState, rendering: ComplicationRendering) {
        self.kind = kind
        referenceDate = rendering.referenceDate
        isPlaceholder = rendering.isPlaceholder
        fullColor = rendering.fullColor
        isStale = !isPlaceholder && state.isStale(at: referenceDate)
        isLoopStale = !isPlaceholder && state.isLoopStale(at: referenceDate)
        isLoopUnknown = !isPlaceholder && state.loopDate == nil
        var shown = state
        shown.lastLoopTime = state.loopAgeText(at: referenceDate)
        if isLoopStale {
            shown.iob = ComplicationState.missingValue
            shown.cob = ComplicationState.missingValue
        }
        displayedState = shown
    }

    var glucoseColor: Color {
        if isStale { return Self.staleText }
        return fullColor ? displayedState.glucoseColor : .primary
    }

    var glucoseTextColor: Color {
        if isStale { return Self.staleText }
        return fullColor && !displayedState.isMonochrome ? displayedState.glucoseColor : .primary
    }

    var valueColor: Color { isStale || isLoopStale || isLoopUnknown ? Self.staleText : .primary }

    var loopLineColor: Color { isLoopStale || isLoopUnknown ? Self.staleText : .primary }

    var statusLine: String {
        if isStale { return ageText }
        if isLoopStale { return "loop \(displayedState.lastLoopTime)" }
        return "COB \(displayedState.cob)"
    }

    var dimColor: Color { isStale ? Self.staleText : .primary }

    var trendArrow: String { isStale ? "" : displayedState.trendArrow }

    var glucoseText: String {
        isStale ? ComplicationState.missingValue : displayedState.glucose
    }

    var glucoseWithArrow: String {
        trendArrow.isEmpty ? glucoseText : "\(glucoseText)\(trendArrow)"
    }

    var glucoseWithArrowText: Text {
        Text(glucoseText).foregroundStyle(glucoseTextColor) + Text(trendArrow).foregroundStyle(.primary)
    }

    var cornerMainText: String {
        switch kind {
        case .iob: return displayedState.iob
        case .gauge: return glucoseText
        case .chart,
             .glucose,
             .glucoseBobble: return glucoseWithArrow
        case .loop: return loopTimeText
        }
    }

    var loopFreshness: ComplicationState.LoopFreshness {
        displayedState.loopFreshness(at: referenceDate)
    }

    var loopColor: Color {
        switch loopFreshness {
        case .fresh: return Self.loopGreen
        case .late: return Self.loopYellow
        case .overdue: return Self.loopRed
        case .unknown: return Self.staleText
        }
    }

    /// The slash tells red from green without color.
    var loopSymbol: String { loopFreshness == .overdue ? "iphone.slash" : "iphone" }

    var loopTimeText: String {
        guard let time = displayedState.loopTime(at: referenceDate) else { return ComplicationState.missingValue }
        return time.formatted(.timeOfDay.hour(.defaultDigits(amPM: .omitted)))
    }

    var ageText: String {
        if isPlaceholder { return "\(ComplicationState.missingValue) min" }
        return "\(displayedState.minutesAgo(at: referenceDate)) min"
    }

    var iobText: String { displayedState.iob == ComplicationState.missingValue ? displayedState.iob : "\(displayedState.iob) U" }
    var cobText: String { displayedState.cob == ComplicationState.missingValue ? displayedState.cob : "\(displayedState.cob) g" }

    var secondaryText: String {
        isStale ? ageText : displayedState.plainText(for: displayedState.secondaryValue)
    }

    var secondaryTextBesideArrow: String {
        isStale ? ageText : displayedState.plainText(for: displayedState.secondaryValue, withArrow: trendArrow.isEmpty)
    }

    var cornerText: String {
        isStale ? ageText : displayedState.labelledText(for: displayedState.cornerValue, withArrow: trendArrow.isEmpty)
    }

    var gaugeValue: Double {
        displayedState.gaugeValue ?? (displayedState.gaugeRange.lowerBound + displayedState.gaugeRange.upperBound) / 2
    }

    var gaugeGradient: Gradient {
        if isStale || !fullColor || displayedState.gaugeValue == nil {
            return Gradient(colors: [Self.staleText, Self.staleText])
        }
        let stops = (displayedState.ringStops ?? []).compactMap { stop in
            Color(complicationHex: stop.colorHex).map { Gradient.Stop(color: $0, location: stop.location) }
        }
        guard !stops.isEmpty else { return Self.neutralRing }
        return Gradient(stops: stops)
    }

    static func bobbleAge(from reading: Date, at reference: Date) -> String {
        let minutes = max(0, Int(reference.timeIntervalSince(reading) / 60))
        if minutes < 1 { return String(localized: "NOW", comment: "Glucose Bobble reading age under one minute") }
        if minutes < 60 { return String(localized: "\(minutes)m", comment: "Glucose Bobble reading age in minutes") }
        if minutes < 24 * 60 { return String(localized: "\(minutes / 60)h", comment: "Glucose Bobble reading age in hours") }
        return String(localized: "\(minutes / (24 * 60))d", comment: "Glucose Bobble reading age in days")
    }

    var bobbleAgeText: String? {
        guard !isPlaceholder, displayedState.showsBobbleAge else { return nil }
        return Self.bobbleAge(from: displayedState.date, at: referenceDate)
    }

    var bobbleDeltaText: String? {
        let delta = displayedState.delta
        guard displayedState.secondaryValue == .delta, !isStale, !isPlaceholder,
              delta != ComplicationState.missingValue, !delta.isEmpty
        else { return nil }
        return delta
    }

    static func lighterSameHueColor(hex: String) -> Color? {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt64(digits, radix: 16) else { return nil }
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        let highest = max(red, green, blue)
        let chroma = highest - min(red, green, blue)
        var hue = 0.0
        if chroma > 0 {
            if highest == red {
                hue = (green - blue) / chroma
            } else if highest == green {
                hue = (blue - red) / chroma + 2
            } else {
                hue = (red - green) / chroma + 4
            }
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
        }
        return Color(hue: hue, saturation: chroma > 0 ? 0.45 : 0, brightness: 1)
    }

    var bobbleValueColor: Color {
        if isStale || isPlaceholder { return Self.staleText }
        if !fullColor || displayedState.isMonochrome { return .white }
        return Self.lighterSameHueColor(hex: displayedState.glucoseColorHex) ?? .white
    }

    var bobbleTintColor: Color? {
        guard displayedState.bobbleBackgroundStyle == .glucoseTint, fullColor, !isStale, !isPlaceholder else { return nil }
        return Color(complicationHex: displayedState.glucoseColorHex)?.opacity(0.3)
    }

    var showsAccessoryBackground: Bool {
        switch kind {
        case .gauge: return false
        case .glucoseBobble:
            switch displayedState.bobbleBackgroundStyle {
            case .system: return true
            case .hidden: return false
            case .glucoseTint: return bobbleTintColor == nil
            }
        case .chart,
             .glucose,
             .iob,
             .loop: return true
        }
    }

    var bobbleRingColor: Color? {
        guard displayedState.bobbleRingStyle == .loopStatus else { return nil }
        return isPlaceholder ? Self.staleText : loopColor
    }

    var bobbleTrendRotation: Double? {
        guard !isStale, !isPlaceholder else { return nil }
        switch displayedState.trend {
        case "DoubleUp",
             "SingleUp",
             "TripleUp": return -90
        case "FortyFiveUp": return -45
        case "Flat": return 0
        case "FortyFiveDown": return 45
        case "DoubleDown",
             "SingleDown",
             "TripleDown": return 90
        default: return nil
        }
    }

    var bobbleShowsDoubleArrow: Bool {
        guard bobbleTrendRotation != nil else { return false }
        return ["DoubleUp", "DoubleDown", "TripleUp", "TripleDown"].contains(displayedState.trend)
    }

    /// Spoken trend for VoiceOver, present exactly when the Bobble draws its arrow.
    var bobbleTrendDescription: String? {
        guard bobbleTrendRotation != nil else { return nil }
        switch displayedState.trend {
        case "DoubleUp",
             "TripleUp": return String(localized: "rising quickly", comment: "Accessibility: glucose trend")
        case "SingleUp": return String(localized: "rising", comment: "Accessibility: glucose trend")
        case "FortyFiveUp": return String(localized: "rising slowly", comment: "Accessibility: glucose trend")
        case "Flat": return String(localized: "steady", comment: "Accessibility: glucose trend")
        case "FortyFiveDown": return String(localized: "falling slowly", comment: "Accessibility: glucose trend")
        case "SingleDown": return String(localized: "falling", comment: "Accessibility: glucose trend")
        case "DoubleDown",
             "TripleDown": return String(localized: "falling quickly", comment: "Accessibility: glucose trend")
        default: return nil
        }
    }
}

private struct GlucoseRingGauge: View {
    let model: ComplicationModel
    let fontSize: CGFloat

    var body: some View {
        Gauge(value: model.gaugeValue, in: model.displayedState.gaugeRange) {
            Text("BG")
        } currentValueLabel: {
            Text(model.glucoseText)
                .font(.system(size: fontSize, weight: .bold))
                .minimumScaleFactor(0.5)
                .foregroundStyle(model.glucoseTextColor)
        }
        .gaugeStyle(.accessoryCircular)
        .tint(model.gaugeGradient)
    }
}

private struct LabelledValue: View {
    let model: ComplicationModel
    let label: String
    let value: String
    let size: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(model.dimColor)
            Text(value)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(model.valueColor)
        }
    }
}

struct ComplicationCircularContent: View {
    let model: ComplicationModel

    var body: some View {
        Group {
            switch model.kind {
            case .chart,
                 .glucose:
                glucose
            case .gauge:
                GlucoseRingGauge(model: model, fontSize: 16)
            case .iob:
                iob
            case .loop:
                loop
            case .glucoseBobble:
                ComplicationBobbleContent(model: model)
            }
        }
        .fontDesign(.rounded)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var loop: some View {
        VStack(spacing: 0) {
            Text("Loop")
                .font(.system(size: 9, weight: .semibold))
            Image(systemName: model.loopSymbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(model.loopColor)
            Text(model.loopTimeText)
                .font(.system(size: 11, weight: .semibold))
        }
        .padding(.horizontal, 2)
    }

    private var glucose: some View {
        VStack(spacing: -2) {
            Text(model.glucoseText)
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(model.glucoseTextColor)
            Text(model.secondaryText)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.dimColor)
        }
        .padding(.horizontal, 2)
    }

    private var iob: some View {
        VStack(spacing: -1) {
            Text("IOB")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(model.dimColor)
            Text(model.displayedState.iob)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(model.valueColor)
            Text(model.statusLine)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(model.dimColor)
        }
        .padding(.horizontal, 2)
    }
}

private struct BobbleWedge: Shape {
    static let depth: CGFloat = 32
    static let halfWidth: CGFloat = 32

    let tipRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let tipX = cx + tipRadius
        var path = Path()
        path.move(to: CGPoint(x: tipX, y: cy))
        path.addLine(to: CGPoint(x: tipX - Self.depth, y: cy - Self.halfWidth))
        path.addQuadCurve(
            to: CGPoint(x: tipX - Self.depth, y: cy + Self.halfWidth),
            control: CGPoint(x: tipX - Self.depth + Self.depth / 3, y: cy)
        )
        path.closeSubpath()
        return path
    }
}

struct ComplicationBobbleContent: View {
    let model: ComplicationModel

    private static let canvas: CGFloat = 256
    private static let ringDiameter: CGFloat = 243
    private static let ringWidth: CGFloat = 9
    private static let gapDegrees = 30.0
    private static let ringGradient = AngularGradient(
        colors: [
            Color(red: 0.7215686275, green: 0.3411764706, blue: 1),
            Color(red: 0.6235294118, green: 0.4235294118, blue: 0.9803921569),
            Color(red: 0.4862745098, green: 0.5450980392, blue: 0.9529411765),
            Color(red: 0.3411764706, green: 0.6666666667, blue: 0.9254901961),
            Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902),
            Color(red: 0.7215686275, green: 0.3411764706, blue: 1)
        ],
        center: .center,
        startAngle: .degrees(270),
        endAngle: .degrees(-90)
    )

    private var tipRadius: CGFloat { (Self.ringDiameter + Self.ringWidth) / 2 }

    private var ringStyle: AnyShapeStyle {
        model.bobbleRingColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Self.ringGradient)
    }

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            canvas
                .frame(width: Self.canvas, height: Self.canvas)
                .scaleEffect(side / Self.canvas)
                .frame(width: side, height: side)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var canvas: some View {
        ZStack {
            if let tint = model.bobbleTintColor {
                Circle().fill(tint)
            }
            ringAndArrow
            Text(model.glucoseText)
                .font(.system(size: 104, weight: .medium, design: .default))
                .foregroundStyle(model.bobbleValueColor)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .frame(width: 196)
                .alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] }
                .offset(y: 5)
            if model.bobbleAgeText != nil || model.bobbleDeltaText != nil {
                HStack(spacing: 5) {
                    if let age = model.bobbleAgeText { Text(age) }
                    if let delta = model.bobbleDeltaText { Text(delta) }
                }
                .font(.system(size: 54, weight: .medium, design: .default))
                .foregroundStyle(.white)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .frame(width: 172)
                .alignmentGuide(VerticalAlignment.center) { $0[.firstTextBaseline] }
                .offset(y: 59)
            }
        }
    }

    private var ringAndArrow: some View {
        let rotation = model.bobbleTrendRotation
        let gap = Self.gapDegrees / 2 / 360
        return ZStack {
            Circle()
                .trim(from: rotation == nil ? 0 : gap, to: rotation == nil ? 1 : 1 - gap)
                .stroke(ringStyle, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                .frame(width: Self.ringDiameter, height: Self.ringDiameter)
            if rotation != nil {
                wedge(tipRadius: tipRadius)
                if model.bobbleShowsDoubleArrow {
                    wedge(tipRadius: tipRadius - BobbleWedge.depth / 2)
                }
            }
        }
        .rotationEffect(.degrees(rotation ?? 0))
    }

    private func wedge(tipRadius: CGFloat) -> some View {
        BobbleWedge(tipRadius: tipRadius)
            .fill(Color.white)
            .overlay(BobbleWedge(tipRadius: tipRadius).stroke(Color.black, lineWidth: 1.5))
            .frame(width: Self.canvas, height: Self.canvas)
    }

    private var accessibilityText: String {
        if model.isPlaceholder {
            return String(localized: "No glucose data", comment: "Accessibility label of a complication without a reading")
        }
        return [model.glucoseText, model.bobbleTrendDescription, model.bobbleDeltaText, model.bobbleAgeText]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

struct ComplicationCornerMain: View {
    let model: ComplicationModel

    var body: some View {
        Group {
            switch model.kind {
            case .loop:
                Image(systemName: model.loopSymbol)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .foregroundStyle(model.loopColor)
                    .padding(4)
            case .iob:
                Text(model.cornerMainText).foregroundStyle(model.valueColor)
            case .gauge:
                Text(model.cornerMainText).foregroundStyle(model.glucoseTextColor)
            case .chart,
                 .glucose,
                 .glucoseBobble:
                model.glucoseWithArrowText
            }
        }
        .font(.system(size: 20, weight: .bold, design: .rounded))
        .minimumScaleFactor(0.6)
        .lineLimit(1)
    }
}

struct ComplicationCornerLabel: View {
    let model: ComplicationModel

    var body: some View {
        switch model.kind {
        case .gauge:
            Gauge(value: model.gaugeValue, in: model.displayedState.gaugeRange) {
                Text("BG")
            } currentValueLabel: {
                Text(model.glucoseText)
            } minimumValueLabel: {
                Text(model.displayedState.gaugeRange.lowerBound, format: .number.precision(.fractionLength(0)))
            } maximumValueLabel: {
                Text(model.displayedState.gaugeRange.upperBound, format: .number.precision(.fractionLength(0)))
            }
            .tint(model.gaugeGradient)
        case .iob:
            Text(
                model.isStale || model.isLoopStale
                    ? model.statusLine
                    : "COB \(model.cobText) · \(model.glucoseText)"
            )
        case .chart,
             .glucose,
             .glucoseBobble:
            Text(model.cornerText)
        case .loop:
            Text("Loop \(model.loopTimeText)")
        }
    }
}

struct ComplicationRectangularContent: View {
    let model: ComplicationModel

    var body: some View {
        Group {
            switch model.kind {
            case .glucose,
                 .glucoseBobble:
                glucose
            case .gauge:
                gauge
            case .iob:
                iob
            case .chart:
                chart
            case .loop:
                loop
            }
        }
        .fontDesign(.rounded)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var glucoseLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(model.glucoseText)
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(model.glucoseTextColor)
            if !model.isStale {
                Text(model.displayedState.trendArrow)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(model.displayedState.delta)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(model.dimColor)
            }
        }
    }

    private var ageLine: some View {
        Text("\(model.ageText) ago · loop \(model.displayedState.lastLoopTime)")
            .font(.system(size: 11))
            .foregroundStyle(model.dimColor)
    }

    private var glucose: some View {
        VStack(alignment: .leading, spacing: 1) {
            glucoseLine
            Text("IOB \(model.iobText) · COB \(model.cobText)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.valueColor)
            ageLine
        }
    }

    private var gauge: some View {
        HStack(spacing: 8) {
            GlucoseRingGauge(model: model, fontSize: 14)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text(model.secondaryText)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.valueColor)
                Text("IOB \(model.iobText)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.valueColor)
                Text("COB \(model.cobText)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.dimColor)
            }
            Spacer(minLength: 0)
        }
    }

    private var iob: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                LabelledValue(model: model, label: "IOB", value: model.iobText, size: 22)
                LabelledValue(model: model, label: "COB", value: model.cobText, size: 22)
            }
            HStack(spacing: 4) {
                model.glucoseWithArrowText
                    .font(.system(size: 14, weight: .bold))
                Text(
                    model.isStale
                        ? "\(model.ageText) ago"
                        : "\(model.displayedState.delta) · loop \(model.displayedState.lastLoopTime)"
                )
                .font(.system(size: 11))
                .foregroundStyle(model.loopLineColor)
            }
        }
    }

    private var loop: some View {
        HStack(spacing: 8) {
            Image(systemName: model.loopSymbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(model.loopColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Last loop")
                    .font(.system(size: 13, weight: .semibold))
                Text(model.loopTimeText)
                    .font(.system(size: 22, weight: .bold))
            }
            Spacer(minLength: 0)
        }
    }

    private var chart: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                model.glucoseWithArrowText
                    .font(.system(size: 20, weight: .bold))
                Text(model.secondaryTextBesideArrow)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.dimColor)
                Text(
                    model.displayedState.secondaryValue == .iob
                        ? "COB \(model.displayedState.cob)"
                        : "IOB \(model.displayedState.iob)"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(model.valueColor)
            }
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: true, vertical: false)
            ComplicationSparkline(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ComplicationInlineContent: View {
    let model: ComplicationModel

    var body: some View {
        if model.kind == .loop {
            Text(Image(systemName: model.loopSymbol)) + Text(" \(model.loopTimeText)")
        } else {
            Text(text)
        }
    }

    private var text: String {
        switch model.kind {
        case .iob:
            return model.isStale
                ? "IOB \(model.iobText) · \(model.ageText) ago"
                : "IOB \(model.iobText) · COB \(model.cobText) · \(model.glucoseWithArrow)"
        case .chart,
             .gauge,
             .glucose,
             .glucoseBobble,
             .loop:
            return model.isStale
                ? "\(model.glucoseText) · \(model.ageText) ago"
                : "\(model.glucoseWithArrow) \(model.displayedState.delta) · IOB \(model.displayedState.iob)"
        }
    }
}

private struct ComplicationChartScale {
    private static let inset: CGFloat = 3

    let size: CGSize
    let timeRange: ClosedRange<TimeInterval>
    let valueRange: ClosedRange<Double>

    func horizontalPosition(of timestamp: TimeInterval) -> CGFloat {
        let elapsed = (timestamp - timeRange.lowerBound) / (timeRange.upperBound - timeRange.lowerBound)
        return Self.inset + CGFloat(elapsed) * (size.width - Self.inset * 2)
    }

    func verticalPosition(of glucose: Double) -> CGFloat {
        let fraction = (glucose - valueRange.lowerBound) / (valueRange.upperBound - valueRange.lowerBound)
        return Self.inset + CGFloat(1 - fraction) * (size.height - Self.inset * 2)
    }

    func position(of point: ComplicationPoint) -> CGPoint {
        CGPoint(x: horizontalPosition(of: point.timestamp), y: verticalPosition(of: point.glucose))
    }
}

struct ComplicationSparkline: View {
    let model: ComplicationModel

    private var history: [ComplicationPoint] { model.displayedState.history }
    private var band: ClosedRange<Double> { model.displayedState.inRangeBand }

    private var valueRange: ClosedRange<Double> {
        let values = history.map(\.glucose)
        let lowest = min(values.min() ?? band.lowerBound, band.lowerBound)
        let highest = max(values.max() ?? band.upperBound, band.upperBound)
        return lowest ... max(highest, lowest + model.displayedState.chartMinimumSpan)
    }

    private var timeRange: ClosedRange<TimeInterval> {
        let end = model.displayedState.date.timeIntervalSince1970
        return (end - ComplicationState.chartWindow) ... end
    }

    var body: some View {
        GeometryReader { geometry in
            if history.count >= 2 {
                chart(scale: ComplicationChartScale(size: geometry.size, timeRange: timeRange, valueRange: valueRange))
            } else {
                Text("no data")
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(ComplicationModel.staleText)
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
        }
    }

    @ViewBuilder private func chart(scale: ComplicationChartScale) -> some View {
        inRangeBand(scale: scale)
        Path { $0.addLines(history.map(scale.position(of:))) }
            .stroke(model.glucoseColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        if let latest = history.last {
            Circle()
                .fill(model.glucoseColor)
                .frame(width: 4, height: 4)
                .position(scale.position(of: latest))
        }
    }

    private func inRangeBand(scale: ComplicationChartScale) -> some View {
        let top = scale.verticalPosition(of: band.upperBound)
        let bottom = scale.verticalPosition(of: band.lowerBound)
        return Rectangle()
            .fill(Color.primary.opacity(model.fullColor ? 0.12 : 0.2))
            .frame(width: scale.size.width, height: max(1, bottom - top))
            .position(x: scale.size.width / 2, y: (top + bottom) / 2)
    }
}

struct ComplicationPreview: View {
    let kind: ComplicationKind
    let slot: ComplicationSlot
    let state: ComplicationState

    private static let watchBackground = Color(white: 0.12)

    private var model: ComplicationModel {
        ComplicationModel(kind: kind, state: state, rendering: ComplicationRendering(referenceDate: state.date))
    }

    var body: some View {
        Group {
            switch slot {
            case .circular:
                circular
            case .rectangular:
                rectangular
            case .corner:
                corner
            case .inline:
                EmptyView()
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var circular: some View {
        ZStack {
            Circle().fill(Self.watchBackground)
            ComplicationCircularContent(model: model)
                .padding(4)
        }
        .frame(width: 66, height: 66)
    }

    private var rectangular: some View {
        ComplicationRectangularContent(model: model)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(width: 172, height: 66)
            .background(RoundedRectangle(cornerRadius: 12).fill(Self.watchBackground))
    }

    private var corner: some View {
        VStack(spacing: 2) {
            ComplicationCornerMain(model: model)
            cornerLabel
        }
        .padding(6)
        .frame(width: 80, height: 66)
        .background(RoundedRectangle(cornerRadius: 12).fill(Self.watchBackground))
    }

    @ViewBuilder private var cornerLabel: some View {
        if kind == .gauge {
            Gauge(value: model.gaugeValue, in: state.gaugeRange) { EmptyView() }
                .gaugeStyle(.accessoryLinear)
                .tint(model.gaugeGradient)
                .frame(width: 56)
        } else {
            ComplicationCornerLabel(model: model)
                .font(.system(size: 9, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
    }
}
