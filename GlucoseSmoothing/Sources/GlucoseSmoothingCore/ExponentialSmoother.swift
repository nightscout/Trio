import Foundation

/// Trio's double-exponential smoother (ported from AAPS `ExponentialSmoothingPlugin`), unchanged in
/// arithmetic; moved here from `FetchGlucoseManager` so it can be compared with the UKF in tests.
public enum ExponentialSmoother {
    /// `values` and `dates` are oldest-first and aligned. Returns one entry per input: the smoothed
    /// value (rounded, floored at 39), raw floored at 39 when the recent window is too short, or nil
    /// for readings older than the recent window, which keep whatever was stored before.
    public static func smooth(values: [Int], dates: [Date?]) -> [Decimal?] {
        let minimumWindowSize = 4
        let maximumAllowedGapMinutes = 12
        let xDripErrorGlucose = 38
        let minimumSmoothedGlucose: Decimal = 39
        let firstOrderWeight: Decimal = 0.4
        let firstOrderAlpha: Decimal = 0.5
        let secondOrderAlpha: Decimal = 0.4
        let secondOrderBeta: Decimal = 1.0

        var result = [Decimal?](repeating: nil, count: values.count)
        guard !values.isEmpty, values.count == dates.count else { return result }

        // Walk adjacent pairs newest to oldest to find the valid recent window.
        var validWindowCount = max(values.count - 1, 0)
        let indices = Array(values.indices)
        for (recentOffset, pair) in zip(indices.dropFirst().reversed(), indices.dropLast().reversed()).enumerated() {
            let (newer, older) = pair
            guard let newerDate = dates[newer], let olderDate = dates[older] else { continue }
            let gapMinutesRounded = Int((newerDate.timeIntervalSince(olderDate) / 60.0).rounded())
            if gapMinutesRounded >= maximumAllowedGapMinutes {
                validWindowCount = recentOffset + 1 // include the more recent reading
                break
            }
            // 38 mg/dL may be an xDrip error state.
            if values[newer] == xDripErrorGlucose {
                validWindowCount = recentOffset // exclude this 38 value
                break
            }
        }

        let windowStart = values.count - validWindowCount

        // Too few contiguous recent readings: raw for the recent window only.
        guard validWindowCount >= minimumWindowSize else {
            for i in windowStart ..< values.count {
                result[i] = max(Decimal(values[i]), minimumSmoothedGlucose)
            }
            return result
        }

        let window = Array(values[windowStart...])

        var firstOrderSmoothed: [Decimal] = []
        var firstOrderCurrent = Decimal(window[0])
        firstOrderSmoothed.append(firstOrderCurrent)
        for raw in window.dropFirst() {
            firstOrderCurrent = firstOrderCurrent + firstOrderAlpha * (Decimal(raw) - firstOrderCurrent)
            firstOrderSmoothed.append(firstOrderCurrent)
        }

        guard window.count >= 2 else { return result }
        var secondOrderSmoothed: [Decimal] = []
        var previousSecondOrderSmoothed = Decimal(window[0])
        var previousSecondOrderDelta = Decimal(window[1] - window[0])
        secondOrderSmoothed.append(previousSecondOrderSmoothed)
        for raw in window.dropFirst() {
            let nextSmoothed = secondOrderAlpha * Decimal(raw)
                + (1 - secondOrderAlpha) * (previousSecondOrderSmoothed + previousSecondOrderDelta)
            let nextDelta = secondOrderBeta * (nextSmoothed - previousSecondOrderSmoothed)
                + (1 - secondOrderBeta) * previousSecondOrderDelta
            previousSecondOrderSmoothed = nextSmoothed
            previousSecondOrderDelta = nextDelta
            secondOrderSmoothed.append(nextSmoothed)
        }

        for (offset, pair) in zip(firstOrderSmoothed, secondOrderSmoothed).enumerated() {
            let blended = firstOrderWeight * pair.0 + (1 - firstOrderWeight) * pair.1
            var value = blended
            var rounded = Decimal()
            NSDecimalRound(&rounded, &value, 0, .plain) // nearest integer, ties away from zero
            result[windowStart + offset] = max(rounded, minimumSmoothedGlucose)
        }
        return result
    }
}
