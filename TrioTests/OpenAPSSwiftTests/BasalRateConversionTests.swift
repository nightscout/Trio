import Foundation
import Testing
@testable import Trio

/// The temp in force (`APSManager.fetchCurrentTempBasal`) and the last temp in pump history
/// (`PumpEventStored.toPumpHistoryEvents`) must reach oref as the same `Decimal`, or its
/// currenttemp/lastTemp check cancels the temp once it is ten minutes old.
@Suite("Basal Rate Conversion Tests") struct BasalRateConversionTests {
    /// What `PumpHistoryStorage` keeps of a pump manager's rate.
    private func stored(_ unitsPerHour: Double) -> NSDecimalNumber {
        Decimal(unitsPerHour) as NSDecimalNumber
    }

    @Test("every rate to the milliunit reaches oref the same from the pump status and from history")
    func everyMilliunitRateAgrees() {
        let disagreeing = (0 ... 35000).filter { milliunits in
            let unitsPerHour = Double(milliunits) / 1000
            let current = Decimal(basalRate: unitsPerHour)
            return current != Decimal(milliunits) / 1000
                || Decimal(basalRate: stored(unitsPerHour).decimalValue) != current
                // what the old read-back through `doubleValue` made of it
                || Decimal(basalRate: Decimal(algorithmValue: stored(unitsPerHour).doubleValue)) != current
        }
        #expect(disagreeing.isEmpty, "milliunit rates that disagree: \(disagreeing.prefix(20))")
    }

    @Test("both binary-error forms of 0.57 U/hr normalise to 0.57") func binaryErrorDigits() {
        let rate = Decimal(57) / 100
        #expect(Decimal(basalRate: Decimal(string: "0.56999999999999998976")!) == rate)
        #expect(Decimal(basalRate: Decimal(string: "0.5700000000000001")!) == rate)
    }

    @Test("the conversions this replaced really did disagree") func lossyConversionRegression() {
        // pins why `Decimal(basalRate:)` exists, so nobody reverts either side to its old conversion
        let disagreeing = (10 ... 1500).filter { hundredths in
            let unitsPerHour = Double(hundredths) / 100
            return Decimal(unitsPerHour) != Decimal(algorithmValue: stored(unitsPerHour).doubleValue)
        }
        #expect(!disagreeing.isEmpty)
    }

    @Test("a temp read back from history is not cancelled as a mismatch") func noCancelOnConversionError() {
        let now = Date()
        let started = now.addingTimeInterval(-15 * 60)
        let currentTemp = TempBasal(duration: 15, rate: Decimal(basalRate: 0.57), temp: .absolute, timestamp: now)
        let lastTemp = IobResult.LastTemp(
            // with the binary error the old read-back through `doubleValue` added
            rate: Decimal(basalRate: Decimal(algorithmValue: stored(0.57).doubleValue)),
            timestamp: started,
            started_at: started,
            date: UInt64(started.timeIntervalSince1970 * 1000),
            duration: 30
        )

        #expect(
            DeterminationGenerator.checkCurrentTempBasalRateSafety(
                currentTemp: currentTemp,
                lastTempTarget: lastTemp,
                currentTime: now
            ) == nil
        )
    }
}
