import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import SwiftUI

extension PumpConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Published var setupPump = false
        @Published var showPumpSetupUnavailable = false
        private(set) var setupPumpEntry: PumpCatalogEntry?
        @Published var pumpState: PumpDisplayState?
        private(set) var initialSettings: PumpInitialSettings = .default
        @Injected() var bluetoothManager: BluetoothStateManager!
        @Injected() var logExport: LogExport!

        override func subscribe() {
            provider.pumpDisplayState
                .receive(on: DispatchQueue.main)
                .assign(to: \.pumpState, on: self)
                .store(in: &lifetime)
        }

        /// Reads the basal schedule as the setup opens, so the pump is set up with the rates in use. When they cannot
        /// be read, the setup does not open: the pump would be set up with other rates.
        func addPump(_ entry: PumpCatalogEntry) {
            do {
                let pumpSettings = provider.pumpSettings()
                initialSettings = PumpInitialSettings(
                    maxBolusUnits: Double(pumpSettings.maxBolus),
                    maxBasalRateUnitsPerHour: Double(pumpSettings.maxBasal),
                    basalSchedule: try provider.basalScheduleForPumpSetup()
                )
            } catch {
                warning(.pump, "Pump setup not opened: the therapy settings could not be read", error: error)
                showPumpSetupUnavailable = true
                return
            }
            setupPumpEntry = entry
            setupPump = true
        }
    }
}

extension PumpConfig.StateModel: CompletionDelegate {
    func completionNotifyingDidComplete(_: CompletionNotifying) {
        setupPump = false
    }
}

extension PumpConfig.StateModel: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        provider.setPumpManager(pumpManager)
        if let insulinType = pumpManager.status.insulinType {
            settingsManager.updateInsulinCurve(insulinType)
        }
    }

    func pumpManagerOnboarding(didOnboardPumpManager _: PumpManagerUI) {
        // nothing to do
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {
        // TODO:
    }
}
