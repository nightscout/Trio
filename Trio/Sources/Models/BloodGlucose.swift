import Foundation

public struct BloodGlucose: JSON, Identifiable, Hashable, Codable {
    public enum Direction: String, JSON {
        case tripleUp = "TripleUp"
        case doubleUp = "DoubleUp"
        case singleUp = "SingleUp"
        case fortyFiveUp = "FortyFiveUp"
        case flat = "Flat"
        case fortyFiveDown = "FortyFiveDown"
        case singleDown = "SingleDown"
        case doubleDown = "DoubleDown"
        case tripleDown = "TripleDown"
        case none = "NONE"
        case notComputable = "NOT COMPUTABLE"
        case rateOutOfRange = "RATE OUT OF RANGE"

        init?(from string: String) {
            switch string {
            case "\u{2191}\u{2191}\u{2191}",
                 "TripleUp":
                self = .tripleUp
            case "\u{2191}\u{2191}",
                 "DoubleUp":
                self = .doubleUp
            case "\u{2191}",
                 "SingleUp":
                self = .singleUp
            case "\u{2197}",
                 "FortyFiveUp":
                self = .fortyFiveUp
            case "\u{2192}",
                 "Flat":
                self = .flat
            case "\u{2198}",
                 "FortyFiveDown":
                self = .fortyFiveDown
            case "\u{2193}",
                 "SingleDown":
                self = .singleDown
            case "\u{2193}\u{2193}",
                 "DoubleDown":
                self = .doubleDown
            case "\u{2193}\u{2193}\u{2193}",
                 "TripleDown":
                self = .tripleDown
            case "\u{2194}",
                 "NONE":
                self = .none
            case "NOT COMPUTABLE":
                self = .notComputable
            case "RATE OUT OF RANGE":
                self = .rateOutOfRange
            default:
                return nil
            }
        }
    }

    enum CodingKeys: String, CodingKey {
        case legacyId = "_id"
        case id
        case sgv
        case mbg
        case direction
        case date
        case dateString
        case unfiltered
        case filtered
        case noise
        case glucose
        case type
        case activationDate
        case sessionStartDate
        case transmitterID
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        let legacyId = try container.decodeIfPresent(String.self, forKey: .legacyId)
        let explicitId = try container.decodeIfPresent(String.self, forKey: .id)

        self.legacyId = legacyId
        id = explicitId ?? legacyId ?? UUID().uuidString

        sgv = try? container.decodeIfPresent(Int.self, forKey: .sgv)
        if sgv == nil {
            // The nightscout API might return a double instead of an int, or the key might be missing
            if let doubleValue = try? container.decodeIfPresent(Double.self, forKey: .sgv) {
                sgv = Int(doubleValue)
            }
            // If both attempts fail, sgv remains nil
        }
        mbg = try? container.decodeIfPresent(Int.self, forKey: .mbg)
        if mbg == nil {
            // The nightscout API might return a double instead of an int, or the key might be missing
            if let doubleValue = try? container.decodeIfPresent(Double.self, forKey: .mbg) {
                mbg = Int(doubleValue)
            }
            // If both attempts fail, sgv remains nil
        }

        direction = try container.decodeIfPresent(Direction.self, forKey: .direction)
        dateString = try container.decode(Date.self, forKey: .dateString)

        do {
            date = try container.decode(Decimal.self, forKey: .date)
        } catch {
            date = Decimal(dateString.timeIntervalSince1970 * 1000).rounded()
        }

        unfiltered = try container.decodeIfPresent(Decimal.self, forKey: .unfiltered)
        filtered = try container.decodeIfPresent(Decimal.self, forKey: .filtered)
        noise = try container.decodeIfPresent(Int.self, forKey: .noise)
        glucose = try container.decodeIfPresent(Int.self, forKey: .glucose)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        activationDate = try container.decodeIfPresent(Date.self, forKey: .activationDate)
        sessionStartDate = try container.decodeIfPresent(Date.self, forKey: .sessionStartDate)
        transmitterID = try container.decodeIfPresent(String.self, forKey: .transmitterID)
    }

    public init(
        id: String = UUID().uuidString,
        legacyId: String? = nil,
        sgv: Int? = nil,
        mbg: Int? = nil,
        direction: Direction? = nil,
        date: Decimal,
        dateString: Date,
        unfiltered: Decimal? = nil,
        filtered: Decimal? = nil,
        noise: Int? = nil,
        glucose: Int? = nil,
        type: String? = nil,
        activationDate: Date? = nil,
        sessionStartDate: Date? = nil,
        transmitterID: String? = nil
    ) {
        self.id = id
        self.legacyId = legacyId
        self.sgv = sgv
        self.mbg = mbg
        self.direction = direction
        self.date = date
        self.dateString = dateString
        self.unfiltered = unfiltered
        self.filtered = filtered
        self.noise = noise
        self.glucose = glucose
        self.type = type
        self.activationDate = activationDate
        self.sessionStartDate = sessionStartDate
        self.transmitterID = transmitterID
    }

    let legacyId: String?
    public var id: String
    public var sgv: Int?
    public var mbg: Int?
    public var direction: Direction?
    public let date: Decimal
    public let dateString: Date
    public let unfiltered: Decimal?
    public let filtered: Decimal?
    public let noise: Int?
    public var glucose: Int?
    public var type: String? = nil
    public var activationDate: Date? = nil
    public var sessionStartDate: Date? = nil
    public var transmitterID: String? = nil
    public var isStateValid: Bool { sgv ?? 0 >= 39 && noise ?? 1 != 4 }

    // TODO: remove this custom Equatable/Hashable. Keying identity on `dateString` is a footgun:
    // two distinct readings at the same instant collide, and the same reading at different date
    // precision compares unequal. `id` (the sync identifier) is the natural key. It's currently
    // safe to leave — nothing live compares `BloodGlucose` via ==/hash (only the unused
    // `History.Glucose` reaches it) — but it should be removed in its own change.
    public static func == (lhs: BloodGlucose, rhs: BloodGlucose) -> Bool {
        lhs.dateString == rhs.dateString
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(dateString)
    }
}

public enum GlucoseUnits: String, JSON, Equatable, CaseIterable, Identifiable {
    case mgdL = "mg/dL"
    case mmolL = "mmol/L"

    static let exchangeRate: Decimal = 0.0555

    public var id: String { rawValue }
}

/// File-local copy of `rounded(_:scale:roundingMode:)` from Helpers/Rounding.swift. Inside the
/// numeric extensions below an unqualified `rounded` resolves to the instance methods, and
/// qualifying the call with the module name would tie this file to the app module.
private func roundGlucose(_ value: Decimal, scale: Int, roundingMode: NSDecimalNumber.RoundingMode) -> Decimal {
    var result = Decimal()
    var toRound = value
    NSDecimalRound(&result, &toRound, scale, roundingMode)
    return result
}

extension Int {
    var asMmolL: Decimal {
        roundGlucose(Decimal(self) * GlucoseUnits.exchangeRate, scale: 1, roundingMode: .plain)
    }

    func formatted(for units: GlucoseUnits) -> String {
        Decimal(self).formatted(for: units)
    }

    func formatted(withUnits units: GlucoseUnits) -> String {
        formatted(for: units) + " \(units.rawValue)"
    }
}

extension Decimal {
    func asUnit(_ unit: GlucoseUnits) -> Decimal {
        unit == .mgdL ? self : asMmolL
    }

    var asMmolL: Decimal {
        roundGlucose(self * GlucoseUnits.exchangeRate, scale: 1, roundingMode: .plain)
    }

    var asMgdL: Decimal {
        roundGlucose(self / GlucoseUnits.exchangeRate, scale: 0, roundingMode: .plain)
    }

    func formatted(for units: GlucoseUnits, locale: Locale = .autoupdatingCurrent) -> String {
        converted(to: units).formatted(Self.glucoseStyle(for: units).locale(locale))
    }

    func formattedDelta(for units: GlucoseUnits, locale: Locale = .autoupdatingCurrent) -> String {
        converted(to: units).formatted(Self.glucoseStyle(for: units).locale(locale).sign(strategy: .always(includingZero: true)))
    }

    func formattedISF(for units: GlucoseUnits, locale: Locale = .autoupdatingCurrent) -> String {
        converted(to: units).formatted(Self.glucoseStyle(for: units, mgdLFractionLength: 0 ... 1).locale(locale))
    }

    func formatted(withUnits units: GlucoseUnits) -> String {
        formatted(for: units) + " \(units.rawValue)"
    }

    private func converted(to units: GlucoseUnits) -> Decimal {
        units == .mgdL ? self : self * GlucoseUnits.exchangeRate
    }

    private static func glucoseStyle(
        for units: GlucoseUnits,
        mgdLFractionLength: ClosedRange<Int> = 0 ... 0
    ) -> Decimal.FormatStyle {
        .number
            .precision(.fractionLength(units == .mgdL ? mgdLFractionLength : 1 ... 1))
            .grouping(.never)
            .rounded(rule: .toNearestOrAwayFromZero)
    }
}

extension Double {
    func asUnit(_ units: GlucoseUnits) -> Double {
        units == .mgdL ? self : Double(truncating: asMmolL as NSNumber)
    }

    var asMmolL: Decimal {
        roundGlucose(Decimal(self) * GlucoseUnits.exchangeRate, scale: 1, roundingMode: .plain)
    }

    var asMgdL: Decimal {
        roundGlucose(Decimal(self) / GlucoseUnits.exchangeRate, scale: 0, roundingMode: .plain)
    }

    func formatted(for units: GlucoseUnits) -> String {
        Decimal(self).formatted(for: units)
    }

    func formatted(withUnits units: GlucoseUnits) -> String {
        formatted(for: units) + " \(units.rawValue)"
    }
}

/// Spells out compact unit abbreviations for VoiceOver so screen readers don't voice
/// "mg/dL" as letters or "U" as "you". Compound units (e.g. "mg/dL/U", "g/U", "U/hr")
/// are split on "/" and joined with "per", so each token only needs a single mapping.
enum UnitSpelling {
    private static let tokens: [String: String] = [
        "mg": String(localized: "milligrams", comment: "Accessibility: spoken unit"),
        "dL": String(localized: "deciliter", comment: "Accessibility: spoken unit"),
        "mmol": String(localized: "millimoles", comment: "Accessibility: spoken unit"),
        "L": String(localized: "liter", comment: "Accessibility: spoken unit"),
        "U": String(localized: "units", comment: "Accessibility: spoken unit"),
        "g": String(localized: "grams", comment: "Accessibility: spoken unit"),
        "hr": String(localized: "hour", comment: "Accessibility: spoken unit"),
        "min": String(localized: "minutes", comment: "Accessibility: spoken unit")
    ]

    /// Returns a spoken form of a unit string, e.g. "mg/dL/U" -> "milligrams per deciliter per units".
    /// Unknown tokens pass through unchanged.
    static func spoken(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "" }
        let separator = " " + String(localized: "per", comment: "Accessibility: unit separator, as in grams per unit") + " "
        return trimmed
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { tokens[String($0)] ?? String($0) }
            .joined(separator: separator)
    }
}

extension GlucoseUnits {
    /// Spoken glucose unit for VoiceOver ("milligrams per deciliter" / "millimoles per liter").
    var spokenValue: String { UnitSpelling.spoken(rawValue) }
}
