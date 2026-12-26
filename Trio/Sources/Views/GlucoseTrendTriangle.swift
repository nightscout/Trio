import SwiftUI

/// Trend-arrow shape of Trio's glucose bobble, shared by the home-screen HUD (`CurrentGlucoseView`), the Glucose Bobble
/// contact image and the watch complication. Named apart from the watch app's own `Triangle`.
struct GlucoseTrendTriangle: Shape {
    /// Rotation of the arrow for a trend, or nil when the trend has no arrow. Takes the raw value of
    /// `BloodGlucose.Direction`, which the complication extension does not compile.
    static func rotationDegrees(forTrend trend: String?) -> Double? {
        switch trend {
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

    func path(in rect: CGRect) -> Path {
        var path = Path()

        path.move(to: CGPoint(x: rect.midX, y: rect.minY + 15))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))

        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY), control: CGPoint(x: rect.midX, y: rect.midY + 10))

        path.closeSubpath()

        return path
    }
}
