import Foundation

extension Decimal {
    /// Converts a `Double` to a `Decimal` using JSON style conversion
    init(algorithmValue value: Double) {
        self = Decimal(string: value.description) ?? Decimal(value)
    }

    /// The nearest `Double`, via the decimal string — the inverse of `init(algorithmValue:)`.
    /// `Double(truncating:)` can land a hair below the value (0.07 becomes 0.06999999999999999),
    /// which a pump's floor-to-supported-rate lookup then drops a whole increment. The locale is
    /// pinned so a comma-decimal locale cannot break the parse.
    var nearestDouble: Double {
        var value = self
        return Double(NSDecimalString(&value, Locale(identifier: "en_US_POSIX")))
            ?? Double(truncating: self as NSNumber)
    }

    /// A basal rate in U/hr, to the milliunit. Every route a rate takes into the algorithm leaves
    /// binary error, and oref cancels the temp in force when its rate differs at all from the last
    /// temp in pump history: a pump's 0.57 reached it as `Decimal(0.57)`, 0.56999999999999998976,
    /// and back from storage through `doubleValue` as 0.5700000000000001.
    init(basalRate value: Decimal) {
        self = value.rounded(scale: 3)
    }

    init(basalRate value: Double) {
        self.init(basalRate: Decimal(value))
    }
}

extension Collection where Element == Decimal {
    /// Returns the arithmetic mean, or zero if empty.
    var mean: Decimal {
        guard !isEmpty else { return .zero }
        return reduce(.zero, +) / Decimal(count)
    }
}
