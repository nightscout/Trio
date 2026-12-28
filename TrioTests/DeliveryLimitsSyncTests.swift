import Foundation
import LoopKit
import Testing

@testable import Trio

/// Pins the `PumpSettings` → `DeliveryLimits` mapping that
/// `BaseDeviceDataManager.pumpManager.didSet` performs inline before calling
/// `pumpManager.syncDeliveryLimits`. Keep this builder identical to the inline
/// expression in `DeviceDataManager.swift` so a regression that re-introduces
/// the default-collapse bug breaks here too.
@Suite("Delivery Limits Sync Tests") struct DeliveryLimitsSyncTests {
    private let basalUnit = LoopUnit.internationalUnitsPerHour
    private let bolusUnit = LoopUnit.internationalUnit

    private func makeSettings(maxBasal: Decimal, maxBolus: Decimal) -> PumpSettings {
        PumpSettings(insulinActionCurve: 6, maxBolus: maxBolus, maxBasal: maxBasal)
    }

    private func deliveryLimits(from settings: PumpSettings) -> DeliveryLimits {
        DeliveryLimits(
            maximumBasalRate: LoopQuantity(unit: .internationalUnitsPerHour, doubleValue: Double(settings.maxBasal)),
            maximumBolus: LoopQuantity(unit: .internationalUnit, doubleValue: Double(settings.maxBolus))
        )
    }

    @Test("maxBasal maps to maximumBasalRate in U/hr") func testMaxBasalMapping() {
        let settings = makeSettings(maxBasal: 5.0, maxBolus: 10.0)

        let limits = deliveryLimits(from: settings)

        #expect(limits.maximumBasalRate?.doubleValue(for: basalUnit) == 5.0)
    }

    @Test("maxBolus maps to maximumBolus in U") func testMaxBolusMapping() {
        let settings = makeSettings(maxBasal: 5.0, maxBolus: 10.0)

        let limits = deliveryLimits(from: settings)

        #expect(limits.maximumBolus?.doubleValue(for: bolusUnit) == 10.0)
    }

    /// The derived limit must be the user's configured value, not the `PumpInitialSettings` default.
    @Test("User-configured limit is preserved, not collapsed to the 2 U/hr default") func testDoesNotFallBackToDefault() {
        let configuredMaxBasal: Decimal = 3.0
        let defaultMaxBasal = PumpConfig.PumpInitialSettings.default.maxBasalRateUnitsPerHour

        let settings = makeSettings(maxBasal: configuredMaxBasal, maxBolus: 10.0)
        let limits = deliveryLimits(from: settings)

        #expect(limits.maximumBasalRate?.doubleValue(for: basalUnit) == Double(configuredMaxBasal))
        #expect(limits.maximumBasalRate?.doubleValue(for: basalUnit) != defaultMaxBasal)
    }

    /// The derived limit must be the user's configured value, not the `PumpInitialSettings` default.
    @Test("User-configured bolus limit is preserved, not collapsed to the default") func testBolusDoesNotFallBackToDefault() {
        let configuredMaxBolus: Decimal = 25.0
        let defaultMaxBolus = PumpConfig.PumpInitialSettings.default.maxBolusUnits

        let settings = makeSettings(maxBasal: 3.0, maxBolus: configuredMaxBolus)
        let limits = deliveryLimits(from: settings)

        #expect(limits.maximumBolus?.doubleValue(for: bolusUnit) == Double(configuredMaxBolus))
        #expect(limits.maximumBolus?.doubleValue(for: bolusUnit) != defaultMaxBolus)
    }

    // MARK: - Limits that the pump reports back

    private func pumpLimits(maxBasal: Double?, maxBolus: Double?) -> DeliveryLimits {
        DeliveryLimits(
            maximumBasalRate: maxBasal.map { LoopQuantity(unit: basalUnit, doubleValue: $0) },
            maximumBolus: maxBolus.map { LoopQuantity(unit: bolusUnit, doubleValue: $0) }
        )
    }

    /// Dana pumps report their own limits, because those can only be changed on the pump
    @Test("Higher limits of the pump do not raise the user's limits") func testHigherPumpLimits() {
        let settings = makeSettings(maxBasal: 2.3, maxBolus: 5.1)
            .limited(by: pumpLimits(maxBasal: 12, maxBolus: 20))

        #expect(settings.maxBasal == 2.3)
        #expect(settings.maxBolus == 5.1)
        #expect(settings.insulinActionCurve == 6)
    }

    @Test("Lower limits of the pump are used, each on its own") func testLowerPumpLimits() {
        let lowerBasal = makeSettings(maxBasal: 5, maxBolus: 10).limited(by: pumpLimits(maxBasal: 3, maxBolus: 20))
        #expect(lowerBasal.maxBasal == 3)
        #expect(lowerBasal.maxBolus == 10)

        let lowerBolus = makeSettings(maxBasal: 5, maxBolus: 10).limited(by: pumpLimits(maxBasal: 12, maxBolus: 8))
        #expect(lowerBolus.maxBasal == 5)
        #expect(lowerBolus.maxBolus == 8)
    }

    @Test("Equal or missing limits of the pump change nothing") func testEqualOrMissingPumpLimits() {
        for limits in [pumpLimits(maxBasal: 2.3, maxBolus: 5.1), pumpLimits(maxBasal: nil, maxBolus: nil)] {
            let settings = makeSettings(maxBasal: 2.3, maxBolus: 5.1).limited(by: limits)
            #expect(settings.maxBasal == 2.3)
            #expect(settings.maxBolus == 5.1)
        }
    }
}
