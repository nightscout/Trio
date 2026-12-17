import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// Pins the moved exponential smoother to the output of upstream's `applyExponentialSmoothingAndStore`,
/// from which the expected values were taken.
@Suite("Exponential smoother") struct ExponentialSmootherTests {
    private func run(_ values: [Int], _ minutes: [Double]) -> [Decimal?] {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        return ExponentialSmoother.smooth(values: values, dates: minutes.map { base.addingTimeInterval($0 * 60) })
    }

    @Test("A contiguous series matches upstream") func contiguousSeriesMatchesUpstream() {
        let out = run([100, 104, 111, 109, 118, 125, 121, 130, 138, 135], (0 ..< 10).map { Double($0 * 5) })
        #expect(out == [nil, 104, 110, 112, 116, 121, 123, 127, 133, 136])
    }

    @Test("A short window after a gap is raw, older rows untouched") func shortWindowAfterGap() {
        let out = run([100, 105, 110, 115, 120, 200, 205, 210], [0, 5, 10, 15, 20, 35, 40, 45])
        #expect(out == [nil, nil, nil, nil, nil, 200, 205, 210])
    }

    @Test("A 38 ends the window and raw is floored at 39") func xDrip38EndsTheWindow() {
        let out = run([60, 52, 45, 41, 38, 37, 40], (0 ..< 7).map { Double($0 * 5) })
        #expect(out == [nil, nil, nil, nil, nil, 39, 40])
    }
}
