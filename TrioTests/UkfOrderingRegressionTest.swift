import CoreData
import Foundation
import Testing

@testable import Trio

/// `fetchGlucose` returns readings oldest-first and the UKF needs newest-first. Given oldest-first
/// readings the bucketing merges them into one point and the stored values stop matching the
/// newest-first oracle in (b). Fails if `applySmoothingAndStore` stops reversing.
@Suite("UKF ordering regression", .serialized) struct UkfOrderingRegressionTest {
    @Test(
        "applySmoothingAndStore feeds the UKF core newest-first (guards the oldest-first order bug)"
    ) func adaptiveSmoothingReceivesNewestFirst(
    ) async throws {
        let stack = try await CoreDataStack.createForTests()
        let ctx = stack.newTaskContext()

        // A deliberately noisy series so a working UKF visibly departs from raw. Built OLDEST-first
        // (index 0 = oldest), 5-min spacing — exactly the order fetchGlucose hands the smoothers.
        let sgvs: [Int16] = [100, 132, 94, 136, 90, 140, 92, 138, 96, 134, 98, 130, 101, 128, 103]
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        let (storedOldestFirst, oracleOldestFirst, raws): ([Double], [Double], [Double]) =
            try await ctx.perform {
                var readings: [GlucoseStored] = []
                for (i, v) in sgvs.enumerated() {
                    let g = GlucoseStored(context: ctx)
                    g.date = base.addingTimeInterval(Double(i) * 300) // increasing dates → oldest-first
                    g.glucose = v
                    g.smoothedGlucose = nil
                    g.isManual = false
                    g.id = UUID()
                    readings.append(g)
                }
                try ctx.save()
                let n = readings.count

                // Production method — receives oldest-first, must reverse internally. Reset the
                // persistent smoother first so this single call is a clean start, matching the fresh
                // oracle below.
                BaseFetchGlucoseManager.resetSharedSmoother()
                BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: readings)
                let stored = readings.map { $0.smoothedGlucose?.doubleValue ?? -1 } // oldest-first

                // Independent oracle: feed the UKF newest-first directly, then map back to oldest-first
                // with the same round-to-integer + 39 floor the production method applies.
                let newestFirst = readings.reversed().map {
                    InMemoryGlucoseValue(
                        timestamp: Int64(($0.date ?? .distantPast).timeIntervalSince1970 * 1000),
                        value: Double($0.glucose)
                    )
                }
                let out = UnscentedKalmanFilter().smooth(newestFirst) // newest-first
                var oracle = [Double](repeating: -1, count: n)
                for k in out.indices {
                    guard let smoothed = out[k].smoothed else { continue }
                    let v = max(Decimal(smoothed).rounded(toPlaces: 0), 39)
                    oracle[n - 1 - k] = (v as NSDecimalNumber).doubleValue // out[k] ↔ readings[n-1-k]
                }
                return (stored, oracle, readings.map { Double($0.glucose) })
            }

        // (a) Smoothing actually happened: a working UKF departs from this noisy raw series.
        let departures = zip(storedOldestFirst, raws).filter { abs($0 - $1) > 2.0 }.count
        #expect(
            departures >= sgvs.count / 2,
            "UKF barely departed from raw (\(departures)/\(sgvs.count)), so it is not smoothing"
        )

        // (b) Stored values match the newest-first UKF oracle (± rounding).
        for (i, (s, o)) in zip(storedOldestFirst, oracleOldestFirst).enumerated() {
            #expect(abs(s - o) <= 1.0, "reading \(i): stored \(s) but newest-first UKF gives \(o) — ordering mismatch")
        }
    }
}
