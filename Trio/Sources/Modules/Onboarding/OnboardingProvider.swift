import Combine

extension Onboarding {
    final class Provider: BaseProvider, MainProvider {
        /// What the legacy import holds while it blocks the profiles; the stored settings cannot be read then. A schedule
        /// that could not be recovered is empty.
        var legacyTherapySettings: TrioTherapyProfile?

        /// Nil until therapy settings are first stored, on a fresh install.
        private var storedTherapySettings: TrioTherapyProfile? {
            legacyTherapySettings ?? therapyProfileStorage.storedLiveSettings
        }

        var glucoseTargetsOnFile: BGTargets {
            storedTherapySettings?.bgTargets ?? BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [])
        }

        var basalProfileOnFile: [BasalProfileEntry] {
            storedTherapySettings?.basalProfileEntries ?? []
        }

        var carbRatiosOnFile: CarbRatios {
            storedTherapySettings?.carbRatios ?? CarbRatios(units: .grams, schedule: [])
        }

        var isfOnFile: InsulinSensitivities {
            if let stored = storedTherapySettings, !stored.sensitivity.isEmpty { return stored.insulinSensitivities }
            return TrioTherapyProfile.bundledDefaults.insulinSensitivities
        }

        var pumpSettingsFromFile: PumpSettings? {
            storage.retrieve(OpenAPS.Settings.settings, as: PumpSettings.self)
                ?? PumpSettings(from: OpenAPS.defaults(for: OpenAPS.Settings.settings))
        }
    }
}
