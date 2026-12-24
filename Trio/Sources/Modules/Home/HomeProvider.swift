import Foundation
import LoopKit
import LoopKitUI
import SwiftDate

extension Home {
    final class Provider: BaseProvider, HomeProvider {
        @Injected() var apsManager: APSManager!
        @Injected() var glucoseStorage: GlucoseStorage!
        @Injected() var tempTargetsStorage: TempTargetsStorage!

        func pumpTimeZone() -> TimeZone? {
            apsManager.pumpManager?.status.timeZone
        }

        func heartbeatNow() {
            // User-initiated force-loop: bypass dwell suppression so transient
            // errors surface immediately rather than waiting for count/dwell.
            apsManager.markNextLoopUserInitiated()
            apsManager.heartbeat(date: Date())
        }

        func pumpSettings() async -> PumpSettings {
            await storage.retrieveAsync(OpenAPS.Settings.settings, as: PumpSettings.self)
                ?? PumpSettings(from: OpenAPS.defaults(for: OpenAPS.Settings.settings))
                ?? PumpSettings(insulinActionCurve: 10, maxBolus: 10, maxBasal: 2)
        }

        func pumpReservoir() async -> Decimal? {
            apsManager.pumpManager?.currentReservoir
        }

        func getBasalProfile() async -> [BasalProfileEntry] {
            therapyProfileStorage.liveSettings.basalProfileEntries
        }

        func basalScheduleForPumpSetup() throws -> BasalRateSchedule {
            try therapyProfileStorage.requireBasalRateSchedule()
        }

        func getBGTargets() async -> BGTargets {
            therapyProfileStorage.liveSettings.bgTargets
        }
    }
}
