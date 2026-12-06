import SwiftUI

/// The "Glucose Bobble" contact image style: same ring, trend arrow and glucose number as the
/// HUD's `CurrentGlucoseView` bobble, reusing its `GlucoseTrendTriangle` shape. Rendered by `ContactPicture`
/// via `ImageRenderer` at `Layout.nativeSize` and scaled up from there. The watch complication draws it with
/// `.insideRing`.
struct GlucoseBobbleContactView: View {
    let glucoseText: String
    let minutesAgoText: String?
    let deltaText: String?
    let glucoseColor: Color
    let rotationDegrees: Double
    /// The contact image keeps the arrow outside the ring; the watch complication seats it in a gap in a ring that
    /// fills the slot.
    var trendArrowPlacement: TrendArrowPlacement = .outsideRing
    /// `.insideRing`: arrows drawn, 2 for a double and 3 for a triple trend.
    var trendArrowCount: Int = 1
    /// `.insideRing`: no arrow and a closed ring, for a stale reading or an unknown trend.
    var showsTrendArrow: Bool = true
    /// `.insideRing`: fill inside the ring, as the HUD bobble's `CircleShape` has.
    var ringFill: Color? = nil

    enum TrendArrowPlacement {
        case outsideRing
        case insideRing
    }

    enum Layout {
        static let nativeSize: CGFloat = 256
        static let ringDiameter: CGFloat = 184
        static let ringLineWidth: CGFloat = 9
        // Bounded by nativeSize: ringOuterRadius + triangleSize must stay under nativeSize / 2
        // (128) or the tip gets clipped by ImageRenderer, which snapshots exactly nativeSize.
        // 30 is close to that ceiling — it's as close to the HUD bobble's proportions as this
        // canvas allows without also resizing the ring.
        static let triangleSize: CGFloat = 30

        // Circle().stroke centers the stroke on the path, so the ring's outer edge sits
        // ringLineWidth / 2 past ringDiameter / 2. Offset the triangle from there, not the bare
        // radius, or it overlaps the ring.
        static var ringOuterRadius: CGFloat { ringDiameter / 2 + ringLineWidth / 2 }
        static var triangleOffset: CGFloat { ringOuterRadius + triangleSize / 2 }
        static let textWidth: CGFloat = ringDiameter * 0.74

        // Inside-ring geometry (.insideRing, the watch complication): the ring fills the canvas, keeping the
        // contact ring's width-to-diameter proportion, and the arrow keeps the HUD bobble's proportions
        // (a 35-point triangle on a 130-point ring).
        static let insideRingDiameter: CGFloat = 243
        static let insideRingLineWidth: CGFloat = 12
        static var insideRingOuterRadius: CGFloat { insideRingDiameter / 2 + insideRingLineWidth / 2 }
        static let insideArrowGapDegrees: Double = 30
        static let hudTriangleSize: CGFloat = 35
        static var insideArrowScale: CGFloat { insideRingDiameter / 130 }
    }

    private var triangleColor: Color {
        Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902)
    }

    private var angularGradient: AngularGradient {
        AngularGradient(colors: [
            Color(red: 0.7215686275, green: 0.3411764706, blue: 1),
            Color(red: 0.6235294118, green: 0.4235294118, blue: 0.9803921569),
            Color(red: 0.4862745098, green: 0.5450980392, blue: 0.9529411765),
            Color(red: 0.3411764706, green: 0.6666666667, blue: 0.9254901961),
            Color(red: 0.262745098, green: 0.7333333333, blue: 0.9137254902),
            Color(red: 0.7215686275, green: 0.3411764706, blue: 1)
        ], center: .center, startAngle: .degrees(270), endAngle: .degrees(-90))
    }

    var body: some View {
        switch trendArrowPlacement {
        case .outsideRing: outsideRingBody
        case .insideRing: insideRingBody
        }
    }

    private var outsideRingBody: some View {
        ZStack {
            // Must be a ZStack, not a Group: a modifier on a Group applies to each child
            // separately, so rotationEffect would spin the triangle around its own offset
            // instead of orbiting it around the ring.
            ZStack {
                Circle()
                    .stroke(angularGradient, lineWidth: Layout.ringLineWidth)
                    .frame(width: Layout.ringDiameter, height: Layout.ringDiameter)

                GlucoseTrendTriangle()
                    .fill(triangleColor)
                    .frame(width: Layout.triangleSize, height: Layout.triangleSize)
                    .rotationEffect(.degrees(90))
                    .offset(x: Layout.triangleOffset)
            }
            .rotationEffect(.degrees(rotationDegrees))

            VStack(spacing: 4) {
                Text(glucoseText)
                    .font(.system(size: 66, weight: .bold, design: .rounded))
                    .foregroundStyle(glucoseColor)
                    .minimumScaleFactor(0.4)
                    .lineLimit(1)

                if minutesAgoText != nil || deltaText != nil {
                    HStack(spacing: 8) {
                        if let minutesAgoText {
                            Text(minutesAgoText)
                        }
                        if let deltaText {
                            Text(deltaText)
                        }
                    }
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                }
            }
            .frame(width: Layout.textWidth)
        }
        .frame(width: Layout.nativeSize, height: Layout.nativeSize)
    }

    private var insideRingBody: some View {
        let halfGap = showsTrendArrow ? Layout.insideArrowGapDegrees / 2 / 360 : 0
        return ZStack {
            if let ringFill {
                Circle()
                    .fill(ringFill)
                    .frame(width: Layout.insideRingDiameter, height: Layout.insideRingDiameter)
            }

            // A ZStack, as in outsideRingBody, so the arrows orbit with the ring's gap.
            ZStack {
                Circle()
                    .trim(from: halfGap, to: 1 - halfGap)
                    .stroke(angularGradient, style: StrokeStyle(lineWidth: Layout.insideRingLineWidth, lineCap: .round))
                    .frame(width: Layout.insideRingDiameter, height: Layout.insideRingDiameter)

                if showsTrendArrow {
                    ForEach(0 ..< max(1, min(trendArrowCount, 3)), id: \.self) { index in
                        insideRingArrow(index: index)
                    }
                }
            }
            .rotationEffect(.degrees(rotationDegrees))

            VStack(spacing: -20) {
                Text(glucoseText)
                    .font(.system(size: 104, weight: .bold, design: .rounded))
                    .foregroundStyle(glucoseColor)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)

                if let insideRingSecondLine {
                    Text(insideRingSecondLine)
                        .font(.system(size: 54, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .frame(maxWidth: 140)
                }
            }
            .frame(width: 170)
        }
        .frame(width: Layout.nativeSize, height: Layout.nativeSize)
    }

    private var insideRingSecondLine: String? {
        let parts = [minutesAgoText, deltaText].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The HUD's 35-point triangle scaled to this ring, tip on the ring's outer edge; each further arrow of a double
    /// or triple trend sits half an arrow further in, outlined so the arrows stay apart.
    private func insideRingArrow(index: Int) -> some View {
        let scale = Layout.insideArrowScale
        // Rotated 90°, GlucoseTrendTriangle's tip sits 2.5 points right of its frame's centre and its base 17.5 left.
        let tipFromCentre = 2.5 * scale
        let step = (Layout.hudTriangleSize - 15) / 2 * scale
        let centreOffset = Layout.insideRingOuterRadius - tipFromCentre - CGFloat(index) * step
        return GlucoseTrendTriangle()
            .fill(triangleColor)
            .overlay {
                GlucoseTrendTriangle()
                    .stroke(ringFill ?? .black, lineWidth: 2)
            }
            .frame(width: Layout.hudTriangleSize, height: Layout.hudTriangleSize)
            .rotationEffect(.degrees(90))
            .scaleEffect(scale)
            .offset(x: centreOffset)
    }
}
