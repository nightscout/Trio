import Foundation
import Testing
@testable import Trio

/// Pump rates are stored and read without binary error, and the algorithm rounds any that still carry it.
@Suite("Basal Rate Conversion Tests") struct BasalRateConversionTests {
    // The lossy conversions older builds used; rows they stored still hold their results.

    /// What `PumpHistoryStorage` kept of a pump manager's rate.
    private func legacyStored(_ unitsPerHour: Double) -> NSDecimalNumber {
        Decimal(unitsPerHour) as NSDecimalNumber
    }

    /// The temp in force, as `fetchCurrentTempBasal` built it from the pump status.
    private func legacyCurrent(_ unitsPerHour: Double) -> Decimal {
        Decimal(unitsPerHour)
    }

    /// The last temp in history, as `toTempBasalPumpHistoryEvent` read it back.
    private func legacyFromHistory(_ unitsPerHour: Double) -> Decimal {
        Decimal(algorithmValue: legacyStored(unitsPerHour).doubleValue)
    }

    @Test("every rate to the milliunit is stored and read back exactly") func everyMilliunitRateRoundTrips() {
        let disagreeing = (0 ... 35000).filter { milliunits in
            let stored = Decimal(algorithmValue: Double(milliunits) / 1000) as NSDecimalNumber
            return stored.decimalValue != Decimal(milliunits) / 1000
        }
        #expect(disagreeing.isEmpty, "milliunit rates that do not round-trip: \(disagreeing.prefix(20))")
    }

    @Test("the lossy conversion really did leave binary error") func legacyStorageWasLossy() {
        // pins why storage uses `Decimal(algorithmValue:)`, so it isn't reverted to `Decimal(_:)`
        let disagreeing = (0 ... 35000).filter { milliunits in
            legacyStored(Double(milliunits) / 1000).decimalValue != Decimal(milliunits) / 1000
        }
        #expect(!disagreeing.isEmpty)
    }

    @Test("every rate to the milliunit rounds the same from the pump status and from history")
    func everyMilliunitRateAgrees() {
        let disagreeing = (0 ... 35000).filter { milliunits in
            let unitsPerHour = Double(milliunits) / 1000
            let exact = Decimal(milliunits) / 1000
            return TempBasalFunctions.roundRate(legacyCurrent(unitsPerHour)) != exact
                || TempBasalFunctions.roundRate(legacyFromHistory(unitsPerHour)) != exact
                || TempBasalFunctions.roundRate(legacyStored(unitsPerHour).decimalValue) != exact
        }
        #expect(disagreeing.isEmpty, "milliunit rates that disagree: \(disagreeing.prefix(20))")
    }

    @Test("both binary-error forms of 0.57 U/hr round to 0.57") func binaryErrorDigits() {
        let rate = Decimal(57) / 100
        #expect(TempBasalFunctions.roundRate(Decimal(string: "0.56999999999999998976")!) == rate)
        #expect(TempBasalFunctions.roundRate(Decimal(string: "0.5700000000000001")!) == rate)
    }

    @Test("rounding leaves every rate a supported pump can deliver unchanged") func deliverableRatesUnchanged() {
        var rates: [Decimal] = (0 ... 35000).map { Decimal($0) / 1000 }
        rates.append(contentsOf: PumpRateTables.dana)
        rates.append(contentsOf: PumpRateTables.omnipodEros)
        rates.append(contentsOf: PumpRateTables.flat)
        rates.append(contentsOf: PumpRateTables.minimedPre23)
        rates.append(contentsOf: PumpRateTables.minimedGen23)
        let changed = rates.filter { TempBasalFunctions.roundRate($0) != $0 }
        #expect(changed.isEmpty, "rates changed by rounding: \(changed.prefix(20))")
    }

    @Test("the two conversions really do disagree before rounding") func lossyConversionRegression() {
        // pins why the algorithm rounds both sides, so the rounding isn't dropped as a no-op
        let disagreeing = (10 ... 1500).filter { hundredths in
            let unitsPerHour = Double(hundredths) / 100
            return legacyCurrent(unitsPerHour) != legacyFromHistory(unitsPerHour)
        }
        #expect(!disagreeing.isEmpty)
    }

    @Test("a temp whose two conversions differ in binary error is not cancelled as a mismatch")
    func noCancelOnConversionError() {
        let now = Date()
        let started = now.addingTimeInterval(-15 * 60)
        let currentTemp = TempBasal(duration: 15, rate: legacyCurrent(0.57), temp: .absolute, timestamp: now)
        let lastTemp = IobResult.LastTemp(
            rate: legacyFromHistory(0.57),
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

    @Test("a real mismatch is still cancelled") func realMismatchStillCancels() {
        let now = Date()
        let started = now.addingTimeInterval(-15 * 60)
        let currentTemp = TempBasal(duration: 15, rate: legacyCurrent(0.57), temp: .absolute, timestamp: now)
        let lastTemp = IobResult.LastTemp(
            rate: legacyFromHistory(0.571),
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
            ) == "Warning: currenttemp rate 0.57 != lastTemp rate 0.571 from pumphistory; canceling temp"
        )
    }
}
