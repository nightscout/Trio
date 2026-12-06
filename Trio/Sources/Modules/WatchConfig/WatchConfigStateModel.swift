import Combine
import ConnectIQ
import LoopKit
import SwiftUI

extension WatchConfig {
    final class StateModel: BaseStateModel<Provider> {
        @Injected() private var garmin: GarminManager!
        @Injected() private var fetchGlucoseManager: FetchGlucoseManager!

        @Published var units: GlucoseUnits = .mgdL
        @Published var devices: [IQDevice] = []
        @Published var confirmBolusFaster = false
        @Published var showForecastWatch = false
        @Published var useCriticalAlertsWatch = false
        /// The CGM can pass its configuration to the watch, which then reads it itself.
        @Published var cgmSharesWithWatch = false
        @Published var cgmName = ""
        @Published var watchReadsSensor = false
        @Published var complicationCornerValue: WatchComplicationValue = WatchComplicationDefaults.cornerValue
        @Published var complicationSecondaryValue: WatchComplicationValue = WatchComplicationDefaults.secondaryValue
        @Published var complicationStaleMinutes: Int = WatchComplicationDefaults.staleMinutes
        @Published var complicationColorMode: WatchComplicationColorMode = WatchComplicationDefaults.colorMode
        @Published var complicationBobbleShowsAge: Bool = WatchComplicationDefaults.bobbleShowsAge
        @Published var complicationBobbleBackground: WatchComplicationBobbleBackground = WatchComplicationDefaults
            .bobbleBackground
        @Published var complicationBobbleRing: WatchComplicationBobbleRing = WatchComplicationDefaults.bobbleRing
        @Published var complicationRingStops: [ComplicationRingStop] = []

        /// Garmin watch settings containing all watch-related configuration
        @Published var garminSettings = GarminWatchSettings()

        private(set) var preferences = Preferences()

        override func subscribe() {
            preferences = provider.preferences
            units = settingsManager.settings.units

            // Subscribe to the entire garminSettings struct from TrioSettings
            subscribeSetting(\.garminSettings, on: $garminSettings) { garminSettings = $0 }
            subscribeSetting(\.confirmBolusFaster, on: $confirmBolusFaster) { confirmBolusFaster = $0 }
            subscribeSetting(\.showForecastWatch, on: $showForecastWatch) { showForecastWatch = $0 }
            subscribeSetting(\.useCriticalAlertsWatch, on: $useCriticalAlertsWatch) { useCriticalAlertsWatch = $0 }
            subscribeSetting(\.watchComplicationCornerValue, on: $complicationCornerValue) { complicationCornerValue = $0 }
            subscribeSetting(\.watchComplicationSecondaryValue, on: $complicationSecondaryValue) {
                complicationSecondaryValue = $0
            }
            subscribeSetting(\.watchComplicationStaleMinutes, on: $complicationStaleMinutes) { complicationStaleMinutes = $0 }
            subscribeSetting(\.watchComplicationColorMode, on: $complicationColorMode) { complicationColorMode = $0 }
            subscribeSetting(\.watchComplicationBobbleShowsAge, on: $complicationBobbleShowsAge) {
                complicationBobbleShowsAge = $0
            }
            subscribeSetting(\.watchComplicationBobbleBackground, on: $complicationBobbleBackground) {
                complicationBobbleBackground = $0
            }
            subscribeSetting(\.watchComplicationBobbleRing, on: $complicationBobbleRing) { complicationBobbleRing = $0 }
            complicationRingStops = Self.previewRingStops(for: settingsManager.settings)

            devices = garmin.devices
            refreshWatchSensor()
        }

        /// The CGM manager's own Read on Apple Watch is the source; this only shows it.
        func refreshWatchSensor() {
            let cgm = fetchGlucoseManager.cgmManager
            cgmSharesWithWatch = cgm is DeviceConfigurationSharing
            cgmName = cgm?.localizedTitle ?? ""
            watchReadsSensor = (cgm as? DeviceConfigurationSharing)?.isConfigurationSharingEnabled ?? false
        }

        static func previewRingStops(for settings: TrioSettings) -> [ComplicationRingStop] {
            let isDynamic = settings.glucoseColorScheme == .dynamicColor
            return Trio.complicationRingStops(
                highGlucoseColorValue: isDynamic ? Decimal(220) : settings.high,
                lowGlucoseColorValue: isDynamic ? Decimal(55) : settings.low,
                targetGlucose: Decimal(100),
                glucoseColorScheme: settings.glucoseColorScheme
            )
        }

        /// Prompts the user to select Garmin devices and updates the device list
        func selectGarminDevices() {
            garmin.selectDevices()
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.devices, on: self)
                .store(in: &lifetime)
        }

        /// Updates the Garmin manager with the current device list
        func deleteGarminDevice() {
            garmin.updateDeviceList(devices)
        }

        /// Handles watchface selection changes by automatically disabling data transmission
        /// to allow the user to switch watchfaces on their Garmin device without data conflicts
        func handleWatchfaceChange() {
            garminSettings.isWatchfaceDataEnabled = false
        }

        /// Resumes data transmission after user confirms they have switched watchface on their device
        func resumeDataTransmission() {
            garminSettings.isWatchfaceDataEnabled = true
        }
    }
}

extension WatchConfig.StateModel: SettingsObserver {
    func settingsDidChange(_ settings: TrioSettings) {
        units = settings.units
        complicationRingStops = Self.previewRingStops(for: settings)
    }
}
