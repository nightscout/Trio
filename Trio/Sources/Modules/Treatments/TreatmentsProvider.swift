extension Treatments {
    final class Provider: BaseProvider, TreatmentsProvider {
        func getPumpSettings() async -> PumpSettings {
            await storage.retrieveAsync(OpenAPS.Settings.settings, as: PumpSettings.self)
                ?? PumpSettings(from: OpenAPS.defaults(for: OpenAPS.Settings.settings))
                ?? PumpSettings(insulinActionCurve: 10, maxBolus: 10, maxBasal: 2)
        }

        func getTherapySettings() throws -> TrioTherapyProfile {
            try therapyProfileStorage.requireLiveSettings()
        }

        func getPreferences() async -> Preferences {
            await storage.retrieveAsync(OpenAPS.Settings.preferences, as: Preferences.self)
                ?? Preferences(from: OpenAPS.defaults(for: OpenAPS.Settings.preferences))
                ?? Preferences(maxIOB: 0, maxCOB: 120)
        }
    }
}
