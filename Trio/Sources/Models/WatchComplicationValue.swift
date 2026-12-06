import Foundation
import SwiftUI

enum WatchComplicationValue: String, CaseIterable, Identifiable, Codable, Hashable {
    case nothing
    case iob
    case cob
    case delta
    case loopAge

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .nothing: return String(localized: "Nothing", comment: "Complication slot shows nothing")
        case .iob: return String(localized: "IOB", comment: "")
        case .cob: return String(localized: "COB", comment: "")
        case .delta: return String(localized: "Delta", comment: "")
        case .loopAge: return String(localized: "Loop Age", comment: "Minutes since the last loop")
        }
    }
}

enum WatchComplicationColorMode: String, CaseIterable, Identifiable, Codable, Hashable {
    case color
    case monochrome

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .color: return String(localized: "Color", comment: "")
        case .monochrome: return String(localized: "Monochrome", comment: "")
        }
    }
}

enum WatchComplicationBobbleBackground: String, CaseIterable, Identifiable, Codable, Hashable {
    case glucoseTint
    case system
    case hidden

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .glucoseTint: return String(localized: "Glucose Tint", comment: "")
        case .system: return String(localized: "System", comment: "")
        case .hidden: return String(localized: "None", comment: "")
        }
    }
}

enum WatchComplicationBobbleRing: String, CaseIterable, Identifiable, Codable, Hashable {
    case trendGradient
    case loopStatus

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .trendGradient: return String(localized: "Trend Gradient", comment: "")
        case .loopStatus: return String(localized: "Loop Status", comment: "")
        }
    }
}

enum WatchComplicationDefaults {
    static let cornerValue: WatchComplicationValue = .iob
    static let colorMode: WatchComplicationColorMode = .color
    static let bobbleShowsAge = true
    static let bobbleBackground: WatchComplicationBobbleBackground = .glucoseTint
    static let bobbleRing: WatchComplicationBobbleRing = .trendGradient
    static let secondaryValue: WatchComplicationValue = .delta
    static let staleMinutes = 15
    static let staleMinutesRange = 10 ... 30
    static let staleMinutesStep = 5
    static let mgdlPerMmol = 18.0182
    static let gaugeRangeMgdl = 45.0 ... 290.0
    static let gaugeRangeMmol = (gaugeRangeMgdl.lowerBound / mgdlPerMmol) ... (gaugeRangeMgdl.upperBound / mgdlPerMmol)

    static func clampedStaleMinutes(_ minutes: Int) -> Int {
        min(max(minutes, staleMinutesRange.lowerBound), staleMinutesRange.upperBound)
    }
}

struct ComplicationRingStop: Codable, Hashable, Sendable {
    var location: Double
    var colorHex: String

    private static let locationKey = "location"
    private static let colorKey = "color"

    init(location: Double, colorHex: String) {
        self.location = location
        self.colorHex = colorHex
    }

    init?(payload: [String: Any]) {
        guard let location = (payload[Self.locationKey] as? NSNumber)?.doubleValue, location.isFinite,
              let colorHex = payload[Self.colorKey] as? String, Color(complicationHex: colorHex) != nil
        else { return nil }
        self.init(location: min(max(location, 0), 1), colorHex: colorHex)
    }

    var payload: [String: Any] {
        [Self.locationKey: location, Self.colorKey: colorHex]
    }
}
