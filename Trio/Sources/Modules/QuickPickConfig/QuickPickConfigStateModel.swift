import SwiftUI

extension QuickPickConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Published var enableQuickPickTreatments: Bool = false
        @Published var enableQuickPickAfrezza: Bool = false
        @Published var units: GlucoseUnits = .mgdL

        override func subscribe() {
            subscribeSetting(\.enableQuickPickTreatments, on: $enableQuickPickTreatments) { enableQuickPickTreatments = $0 }
            subscribeSetting(\.enableQuickPickAfrezza, on: $enableQuickPickAfrezza) { enableQuickPickAfrezza = $0 }
            units = settingsManager.settings.units
        }
    }
}

extension QuickPickConfig.StateModel: SettingsObserver {
    func settingsDidChange(_ settings: TrioSettings) {
        units = settings.units
    }
}
