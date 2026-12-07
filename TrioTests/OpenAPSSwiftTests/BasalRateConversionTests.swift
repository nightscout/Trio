import Foundation
import Testing
@testable import Trio

/// The temp in force (`APSManager.fetchCurrentTempBasal`) and the last temp in pump history
/// (`PumpEventStored.toPumpHistoryEvents`) reach oref by different conversions from the pump's
/// `Double`, so as `Decimal`s they can differ in binary error alone. JS compared them as numbers
/// parsed from the same value, so they matched; the algorithm now rounds both, and the rate it
/// emits, through `TempBasalFunctions.roundRate`, or its currenttemp/lastTemp check cancels the
/// temp once it is ten minutes old.
@Suite("Basal Rate Conversion Tests") struct BasalRateConversionTests {
    /// What `PumpHistoryStorage` keeps of a pump manager's rate.
    private func stored(_ unitsPerHour: Double) -> NSDecimalNumber {
        Decimal(unitsPerHour) as NSDecimalNumber
    }

    /// The temp in force, as `fetchCurrentTempBasal` builds it from the pump status.
    private func current(_ unitsPerHour: Double) -> Decimal {
        Decimal(unitsPerHour)
    }

    /// The last temp in history, as `toTempBasalPumpHistoryEvent` reads it back.
    private func fromHistory(_ unitsPerHour: Double) -> Decimal {
        Decimal(algorithmValue: stored(unitsPerHour).doubleValue)
    }

    @Test("every rate to the milliunit rounds the same from the pump status and from history")
    func everyMilliunitRateAgrees() {
        let disagreeing = (0 ... 35000).filter { milliunits in
            let unitsPerHour = Double(milliunits) / 1000
            let exact = Decimal(milliunits) / 1000
            return TempBasalFunctions.roundRate(current(unitsPerHour)) != exact
                || TempBasalFunctions.roundRate(fromHistory(unitsPerHour)) != exact
                || TempBasalFunctions.roundRate(stored(unitsPerHour).decimalValue) != exact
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
            return current(unitsPerHour) != fromHistory(unitsPerHour)
        }
        #expect(!disagreeing.isEmpty)
    }

    @Test("a temp whose two conversions differ in binary error is not cancelled as a mismatch")
    func noCancelOnConversionError() {
        let now = Date()
        let started = now.addingTimeInterval(-15 * 60)
        let currentTemp = TempBasal(duration: 15, rate: current(0.57), temp: .absolute, timestamp: now)
        let lastTemp = IobResult.LastTemp(
            rate: fromHistory(0.57),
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
        let currentTemp = TempBasal(duration: 15, rate: current(0.57), temp: .absolute, timestamp: now)
        let lastTemp = IobResult.LastTemp(
            rate: fromHistory(0.571),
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
