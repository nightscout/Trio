import Foundation
@testable import GlucoseSmoothingCore
import Testing

/// Learned state saved and restored across restarts, as AndroidAPS keeps it in preferences.
@Suite("UKF persistence") struct UkfPersistenceTests {
    private func series(_ values: [Double], stepMin: Int64 = 5) -> [InMemoryGlucoseValue] {
        let base: Int64 = 1_700_000_000_000
        return values.enumerated().map { i, v in
            InMemoryGlucoseValue(timestamp: base - Int64(i) * stepMin * 60000, value: v)
        }
    }

    @Test("Persisted state round-trips") func persistedStateRoundTrips() {
        let f = UnscentedKalmanFilter()
        let saved = UnscentedKalmanFilter.PersistedState(
            learnedR: 42.5,
            lastProcessedTimestamp: 1_700_000_000_000,
            sensorSessionId: 7
        )
        f.restore(saved)
        #expect(f.persistedState == saved)
    }

    @Test("Restore rejects a learned R outside 16 to 225 and keeps timestamp and session") func restoreRejectsOutOfBounds() {
        let hi = UnscentedKalmanFilter()
        hi.restore(.init(learnedR: 10000, lastProcessedTimestamp: 1, sensorSessionId: 1))
        #expect(hi.persistedState.learnedR == 25.0)

        let lo = UnscentedKalmanFilter()
        lo.restore(.init(learnedR: 0.0, lastProcessedTimestamp: 1, sensorSessionId: 1))
        #expect(lo.persistedState.learnedR == 25.0)

        let ok = UnscentedKalmanFilter()
        ok.restore(.init(learnedR: 120.0, lastProcessedTimestamp: 1, sensorSessionId: 1))
        #expect(ok.persistedState.learnedR == 120.0)
        #expect(hi.persistedState.lastProcessedTimestamp == 1)
        #expect(hi.persistedState.sensorSessionId == 1)
    }

    @Test("Smoothing a long noisy run moves learned R and the processed timestamp") func smoothingUpdatesState() {
        let vals: [Double] = (0 ..< 60).map { i in
            let wave: Double = 30.0 * sin(Double(i) * 0.7)
            let jitter: Double = i % 2 == 0 ? 8.0 : -8.0
            return 110.0 + wave + jitter
        }
        let f = UnscentedKalmanFilter()
        _ = f.smooth(series(vals))
        #expect(f.persistedState.learnedR != 25.0)
        #expect(f.persistedState.lastProcessedTimestamp == 1_700_000_000_000)
    }

    @Test("A restored learned R changes the estimate") func restoredLearnedRAffectsSmoothing() throws {
        // Recent timestamp so it is not reset as stale; under 12 points so R does not re-adapt
        let base: Int64 = 1_700_000_000_000
        let vals = [100.0, 140.0, 100.0, 138.0, 102.0]
        let restored = UnscentedKalmanFilter()
        restored.restore(.init(learnedR: 225.0, lastProcessedTimestamp: base - 5 * 60000, sensorSessionId: 3))
        let restoredOut = try #require(restored.smooth(series(vals))[0].smoothed)
        let freshOut = try #require(UnscentedKalmanFilter().smooth(series(vals))[0].smoothed)
        #expect(restoredOut != freshOut)
    }
}
