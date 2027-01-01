import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// The behaviours AndroidAPS's `UnscentedKalmanFilterPluginTest.kt` asserts, same inputs and thresholds.
@Suite("UKF golden vectors") struct UkfGoldenVectorTests {
    private func filter() -> UnscentedKalmanFilter { UnscentedKalmanFilter() }

    /// Newest-first at `stepMin`-minute spacing.
    private func series(_ values: [Double], stepMin: Int64 = 5) -> [InMemoryGlucoseValue] {
        let base: Int64 = 1_700_000_000_000
        return values.enumerated().map { i, v in
            InMemoryGlucoseValue(timestamp: base - Int64(i) * stepMin * 60000, value: v)
        }
    }

    @Test("Empty input returns an empty list") func emptyInput() {
        #expect(filter().smooth([]).isEmpty)
    }

    @Test("A single value is copied, floored at 39") func singleValue() {
        #expect(filter().smooth(series([100]))[0].smoothed == 100.0)
        #expect(filter().smooth(series([20]))[0].smoothed == 39.0)
    }

    @Test("Error code 38 values collapse to the 39 floor") func errorCode38() {
        #expect(filter().smooth(series([38, 38, 38])).map(\.smoothed) == [39.0, 39.0, 39.0])
    }

    @Test("A clean series smooths every point to a sane value") func cleanSeries() throws {
        let out = filter().smooth(series([101, 99, 100, 102, 98, 100, 101, 99, 100, 100]))
        #expect(out.count == 10)
        for v in out {
            let s = try #require(v.smoothed)
            #expect(s >= 39.0)
            #expect(abs(s - 100.0) <= 30.0)
        }
    }

    @Test("A rising series gives a rising smoothed trend") func risingSeries() throws {
        let out = filter().smooth(series([150, 140, 130, 120, 110, 100, 90, 80]))
        #expect(try #require(out.first?.smoothed) > (try #require(out.last?.smoothed)))
    }

    @Test("An isolated spike is dampened") func spikeDampened() throws {
        let spike = filter().smooth(series([100, 100, 100, 300, 100, 100, 100, 100]))[3]
        #expect(spike.value == 300.0)
        #expect(try #require(spike.smoothed) < 200.0)
    }

    @Test("Data across a major gap is split and both clusters are smoothed") func majorGapSplit() {
        let base: Int64 = 1_700_000_000_000
        let clusterA = [100.0, 101.0, 99.0].enumerated().map { i, v in
            InMemoryGlucoseValue(timestamp: base - Int64(i) * 5 * 60000, value: v)
        }
        let gapBase = base - Int64(3 * 5 + 120) * 60000
        let clusterB = [120.0, 119.0, 121.0].enumerated().map { i, v in
            InMemoryGlucoseValue(timestamp: gapBase - Int64(i) * 5 * 60000, value: v)
        }
        #expect(filter().smooth(clusterA + clusterB).filter { $0.smoothed != nil }.count >= 4)
    }

    @Test("Smoothing is deterministic across fresh instances") func deterministic() throws {
        let a = filter().smooth(series([120, 118, 122, 119, 121, 120, 118]))
        let b = filter().smooth(series([120, 118, 122, 119, 121, 120, 118]))
        for i in a.indices { #expect(abs(try #require(b[i].smoothed) - (try #require(a[i].smoothed))) <= 1E-9) }
    }

    @Test("Points isolated by a gap get floored raw, never nil") func orphanPointsFilled() {
        let base: Int64 = 1_700_000_000_000
        let step: Int64 = 5 * 60000
        let readings = [
            InMemoryGlucoseValue(timestamp: base, value: 105),
            InMemoryGlucoseValue(timestamp: base - step, value: 103),
            InMemoryGlucoseValue(timestamp: base - step - 90 * 60000, value: 120),
            InMemoryGlucoseValue(timestamp: base - step - 95 * 60000, value: 119),
            InMemoryGlucoseValue(timestamp: base - step - 100 * 60000, value: 121)
        ]
        let out = filter().smooth(readings)
        #expect(out.allSatisfy { $0.smoothed != nil })
        #expect(out[0].smoothed == 105.0)
        #expect(out[1].smoothed == 103.0)
    }
}
