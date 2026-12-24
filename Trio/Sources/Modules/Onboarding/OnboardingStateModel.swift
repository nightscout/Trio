import Combine
import DanaKit
import Foundation
import LoopKit
import MedtrumKit
import MinimedKit
import Observation
import OmnipodKit
import SwiftUI

/// Model that holds the data collected during onboarding.
extension Onboarding {
    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var fileStorage: FileStorage!
        @ObservationIgnored @Injected() var deviceManager: DeviceDataManager!
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var keychain: Keychain!
        @ObservationIgnored @Injected() var nightscoutManager: NightscoutManager!
        @ObservationIgnored @Injected() var notificationsManager: UserNotificationsManager!
        @ObservationIgnored @Injected() var bluetoothManager: BluetoothStateManager!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var therapyProfileManager: TherapyProfileManager!

        private let settingsProvider = PickerSettingsProvider.shared

        // MARK: - Determine Initial Build State

        /// Determines whether the app is in a fresh install state for Trio (new vs. returning/updating user).
        ///
        /// This check is based on the assumption that a truly clean install will only contain
        /// the `logs/` directory and the `preferences.json` file in the app's Documents directory.
        ///
        /// If this condition is met, the onboarding flow skips the `.returningUser` step and treats
        /// the user as new. If more files or directories are found, it is assumed the user is returning.
        ///
        /// Note: This check is not directly connected to a completed migration. However, if a migration
        /// has been triggered (whether successful or not), additional files such as treatment JSONs
        /// will exist, which naturally causes this check to return `false`.
        var isFreshTrioInstall: Bool {
            let fileManager = FileManager.default
            guard let documentsURL = fileManager.urls(for: .documentDirectory, in: .userDomainMask).first else {
                return false
            }

            let expectedLogsFolder = "logs"
            let expectedPreferencesFile = OpenAPS.Settings.preferences

            do {
                let contents = try fileManager.contentsOfDirectory(atPath: documentsURL.path)

                // Expect exactly 2 entries: "logs" and the preferences file
                guard contents.count == 2 else {
                    debug(.settings, "Existing install")
                    return false
                }

                // Ensure they match exactly
                let expectedSet = Set([expectedLogsFolder, expectedPreferencesFile])
                let actualSet = Set(contents)

                let isFreshInstall = expectedSet == actualSet
                debug(.settings, isFreshInstall ? "Fresh install" : "Existing install")

                return isFreshInstall

            } catch {
                warning(.settings, "Reading documents directory to detect a fresh install failed", error: error)
                return false
            }
        }

        // MARK: - Nightscout Setup

        var nightscoutSetupOption: NightscoutSetupOption = .noSelection
        var nightscoutImportOption: NightscoutImportOption = .noSelection
        var nightscoutUrl = ""
        var nightscoutSecret = ""
        var nightscoutResponseMessage = ""
        var isValidNightscoutURL: Bool = false
        var isConnectingToNS: Bool = false
        var isConnectedToNS: Bool = false
        var nightscoutImportError: NightscoutImportError?
        var nightscoutImportStatus: ImportStatus = .none
        /// The profiles of the imported Nightscout profile document, stored when onboarding completes.
        @ObservationIgnored var importedTherapyProfiles: NightscoutProfileImport?
        var skippedImportedProfiles: [NightscoutProfileImport.Skipped] = []
        /// Moves on from the import step once the skipped profiles are acknowledged.
        @ObservationIgnored var continueAfterImport: (() -> Void)?
        var isUploadEnabled: Bool = true
        var uploadGlucose: Bool = true
        var uploadCGMSensorStates: Bool = true

        // MARK: - Units and Pump Omboarding Option

        var units: GlucoseUnits = .mgdL
        private var selectedPumpOption: PumpCatalogEntry?
        var pumpOptionForOnboardingUnits: PumpCatalogEntry {
            get {
                // let user edit selection and return user-selection, if present
                if let selected = selectedPumpOption {
                    return selected
                }

                // Users upgrading from a pre-onboarding Trio already have a pump manager, so preselect it.
                // Matching on pluginIdentifier also picks up the legacy Omnipod identifiers, which the old
                // downcast cascade could not.
                let defaultOption = apsManager?.pumpManager
                    .map { DeviceCatalog.onboardingPump(forPersistedIdentifier: $0.pluginIdentifier) }
                    ?? DeviceCatalog.defaultOnboardingPump

                // cache it so picker can stay in sync
                selectedPumpOption = defaultOption

                return defaultOption
            }
            set {
                selectedPumpOption = newValue
            }
        }

        // MARK: - Time Values (shared)

        let sharedTimeValues = stride(from: 0.0, to: 1.days.timeInterval, by: 30.minutes.timeInterval).map { $0 }.sorted()

        // MARK: - Carb Ratio

        var carbRatioItems: [CarbRatioEditor.Item] = []
        var initialCarbRatioItems: [CarbRatioEditor.Item] = []
        var carbRatioTimeValues: [TimeInterval] { sharedTimeValues }
        var carbRatioRateValues: [Decimal] { TherapyProfileLimits.carbRatio.values }

        // MARK: - Basal Profile

        var basalRatePickerSetting: PickerSetting {
            // Deliberately reads the stored value, not the getter: before the user picks anything this stays nil
            // and falls back to the default pump's bounds, which is the pre-catalog behaviour.
            let capability = (selectedPumpOption ?? DeviceCatalog.defaultOnboardingPump).basalCapability
            return PickerSetting(
                value: 0.1,
                step: capability.step,
                min: capability.minimum,
                max: capability.maximum,
                type: .insulinUnitPerHour
            )
        }

        var basalProfileItems: [BasalProfileEditor.Item] = []
        var initialBasalProfileItems: [BasalProfileEditor.Item] = []
        var basalProfileTimeValues: [TimeInterval] { sharedTimeValues }
        var basalProfileRateValues: [Decimal] { settingsProvider.generatePickerValues(from: basalRatePickerSetting, units: units)
        }

        // MARK: - Insulin Sensitivity Factor (ISF)

        var sensitivityPickerSetting = TherapyProfileLimits.sensitivity.glucosePickerSetting(value: 200)
        var isfItems: [ISFEditor.Item] = []
        var initialISFItems: [ISFEditor.Item] = []
        var isfTimeValues: [TimeInterval] { sharedTimeValues }
        var isfRateValues: [Decimal] { settingsProvider.generatePickerValues(from: sensitivityPickerSetting, units: units) }

        // MARK: - Glucose Targets

        let letTargetPickerSetting = TherapyProfileLimits.target.glucosePickerSetting(value: 110)
        var targetItems: [TargetsEditor.Item] = []
        var initialTargetItems: [TargetsEditor.Item] = []
        var targetTimeValues: [TimeInterval] { sharedTimeValues }
        var targetRateValues: [Decimal] { settingsProvider.generatePickerValues(from: letTargetPickerSetting, units: units) }

        // MARK: - Delivery Limit Defaults

        var maxBolus: Decimal = 10
        var maxBasal: Decimal = 2
        var maxIOB: Decimal = 0
        var maxCOB: Decimal = 120
        var minimumSafetyThreshold: Decimal = 60

        // MARK: - Algorithm Settings Defaults

        // Autosens Settings
        var autosensMin: Decimal = 0.7
        var autosensMax: Decimal = 1.2
        var rewindResetsAutosens: Bool = true

        var filteredAutosensSettingsSubsteps: [AutosensSettingsSubstep] {
            if pumpOptionForOnboardingUnits.reportsRewindEvents {
                return AutosensSettingsSubstep.allCases
            } else {
                return [AutosensSettingsSubstep.autosensMin, AutosensSettingsSubstep.autosensMax]
            }
        }

        // SMB Settings
        var enableSMBAlways: Bool = false
        var enableSMBWithCOB: Bool = false
        var enableSMBWithTempTarget: Bool = false
        var enableSMBAfterCarbs: Bool = false
        var enableSMBWithHighGlucoseTarget: Bool = false
        var highGlucoseTarget: Decimal = 110
        var allowSMBWithHighTempTarget: Bool = false
        var enableUAM: Bool = false
        var maxSMBMinutes: Decimal = 30
        var maxUAMMinutes: Decimal = 30
        var maxDeltaGlucoseThreshold: Decimal = 0.2

        // Target Behavior
        var highTempTargetRaisesSensitivity: Bool = false
        var lowTempTargetLowersSensitivity: Bool = false
        var sensitivityRaisesTarget: Bool = false
        var resistanceLowersTarget: Bool = false
        var halfBasalTarget: Decimal = 160

        // MARK: - Permission Requests

        var hasNotificationsGranted = false
        var shouldDisplayCustomNotificationAlert: Bool = false

        var shouldDisplayBluetoothRequestAlert: Bool = false
        var hasBluetoothGranted = false

        // MARK: - Saving

        var isSavingOnboardingData = false
        /// Why the therapy settings were not stored when onboarding was to complete.
        var saveErrorMessage: String?

        // MARK: - Subscribe

        override func subscribe() {
            // Keychain items are not removed, even after uninstalling the app. Attempt to read them initially.
            nightscoutUrl = keychain.getValue(String.self, forKey: NightscoutConfig.Config.urlKey) ?? ""
            nightscoutSecret = keychain.getValue(String.self, forKey: NightscoutConfig.Config.secretKey) ?? ""
            isConnectedToNS = false
            isConnectingToNS = false
            isValidNightscoutURL = false

            if !isFreshTrioInstall {
                // Attempt to fetch existing units, therapy settings and delivery limits from file
                units = settingsManager.settings.units
                fetchExistingTherapySettingsFromFile()
                fetchExistingDeliveryLimtisFromFile()
                fetchLegacyTherapySettingsIfBlocked()
            }
        }

        /// While the legacy import blocks the profiles, onboarding starts from what the settings files and Core Data
        /// hold, and its save is the user's confirmation of the values.
        private func fetchLegacyTherapySettingsIfBlocked() {
            guard therapyProfileManager.isBlockedByLegacyImport else { return }
            Task { @MainActor in
                let recoverable = await therapyProfileManager.recoverableLiveSettings()
                provider.legacyTherapySettings = TrioTherapyProfile(
                    name: therapyProfileManager.activeProfileName,
                    basal: recoverable.basal?.entries ?? [],
                    carbRatio: recoverable.carbRatio?.entries ?? [],
                    sensitivity: recoverable.sensitivity?.entries ?? [],
                    target: recoverable.target?.entries ?? []
                )
                fetchExistingTherapySettingsFromFile()
            }
        }

        // MARK: - Helpers

        /// Finds the index of the closest `Decimal` value in the given array.
        /// - Parameters:
        ///   - value: The value to match.
        ///   - array: The array to search in.
        /// - Returns: Closest index in array.
        func closestIndex(for value: Decimal, in array: [Decimal]) -> Int {
            array.enumerated().min(by: {
                abs($0.element - value) < abs($1.element - value)
            })?.offset ?? 0
        }

        /// Finds the index of the closest `TimeInterval` value in the given array.
        /// - Parameters:
        ///   - value: The time value to match.
        ///   - array: The array to search in.
        /// - Returns: Closest index in array.
        func closestIndex(for value: TimeInterval, in array: [TimeInterval]) -> Int {
            array.enumerated().min(by: {
                abs($0.element - value) < abs($1.element - value)
            })?.offset ?? 0
        }

        /// A date formatter for time strings used in saved settings.
        private var timeFormatter: DateFormatter {
            let formatter = DateFormatter()
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "HH:mm:ss"
            return formatter
        }

        /// Remaps therapy items affected by a glucose unit change (mg/dL vs mmol/L).
        ///
        /// This function updates glucose target and insulin sensitivity (ISF) items to use the closest valid index
        /// from the newly available rate arrays, preserving the original value intent.
        ///
        /// Call this after the user changes the unit selection.
        ///
        /// See also: `UnitSelectionStepView` `.onChange()` handlers.
        func remapTherapyItemsForChangedUnits() {
            // Targets
            targetItems = targetItems.map { item in
                let newLowIndex = closestIndex(for: targetRateValues[item.lowIndex], in: targetRateValues)
                let newTimeIndex = closestIndex(for: targetTimeValues[item.timeIndex], in: targetTimeValues)
                return TargetsEditor.Item(lowIndex: newLowIndex, highIndex: newLowIndex, timeIndex: newTimeIndex)
            }

            // ISF
            isfItems = isfItems.map { item in
                let newRateIndex = closestIndex(for: isfRateValues[item.rateIndex], in: isfRateValues)
                let newTimeIndex = closestIndex(for: isfTimeValues[item.timeIndex], in: isfTimeValues)
                return ISFEditor.Item(rateIndex: newRateIndex, timeIndex: newTimeIndex)
            }
        }

        /// Remaps therapy items affected by a pump model change.
        ///
        /// Updates basal profile items to use the closest valid index from
        /// the updated basal rate and time arrays, preserving the user's settings
        /// as closely as possible when switching between pump models.
        ///
        /// If an imported item's `rateIndex` or `timeIndex` exceeds the bounds of the
        /// current pump's allowed values, it is clamped to the last valid index to avoid
        /// crashes and preserve data integrity. A debug message is logged if clamping occurs.
        ///
        /// Call this after the user selects a new pump model.
        ///
        /// See also: `UnitSelectionStepView` `.onChange()` handlers.
        func remapTherapyItemsForChangedPumpModel() {
            let maxValidRateIndex = max(basalProfileRateValues.count - 1, 0)
            let maxValidTimeIndex = max(basalProfileTimeValues.count - 1, 0)

            basalProfileItems = basalProfileItems.map { item in
                let safeRateIndex = min(item.rateIndex, maxValidRateIndex)
                let safeTimeIndex = min(item.timeIndex, maxValidTimeIndex)

                let originalRate = basalProfileRateValues[safeRateIndex]
                let originalTime = basalProfileTimeValues[safeTimeIndex]

                let newRateIndex = closestIndex(for: originalRate, in: basalProfileRateValues)
                let newTimeIndex = closestIndex(for: originalTime, in: basalProfileTimeValues)

                if safeRateIndex != item.rateIndex {
                    warning(.settings, "Basal rate index \(item.rateIndex) out of range, clamped to \(safeRateIndex)")
                }

                return BasalProfileEditor.Item(rateIndex: newRateIndex, timeIndex: newTimeIndex)
            }
        }

        // MARK: - Fetch existing therapy settings from file

        /// Loads existing therapy settings from the provider and maps them into UI editor items.
        ///
        /// This function processes therapy-related configurations (glucose targets, basal rates,
        /// carb ratios, and insulin sensitivity factors) stored in file-backed models from the provider.
        /// It calculates the closest matching indices for time and rate values to map them to corresponding
        /// `Editor.Item` models for use in the UI.
        ///
        /// - Populates:
        ///   - `targetItems` and `initialTargetItems` with glucose target entries.
        ///   - `basalProfileItems` and `initialBasalProfileItems` with basal rate entries.
        ///   - `carbRatioItems` and `initialCarbRatioItems` with carbohydrate ratio entries.
        ///   - `isfItems` and `initialISFItems` with insulin sensitivity factor entries.
        func fetchExistingTherapySettingsFromFile() {
            targetItems = provider.glucoseTargetsOnFile.targets.map { value in
                let timeIndex = closestIndex(for: TimeInterval(Double(value.offset * 60)), in: targetTimeValues)
                let lowIndex = closestIndex(for: value.low, in: targetRateValues)
                let highIndex = closestIndex(for: value.high, in: targetRateValues)
                return TargetsEditor.Item(lowIndex: lowIndex, highIndex: highIndex, timeIndex: timeIndex)
            }
            initialTargetItems = targetItems
                .map { TargetsEditor.Item(lowIndex: $0.lowIndex, highIndex: $0.highIndex, timeIndex: $0.timeIndex) }

            basalProfileItems = provider.basalProfileOnFile.map { value in
                let timeIndex = closestIndex(for: TimeInterval(Double(value.minutes * 60)), in: basalProfileTimeValues)
                let rateIndex = closestIndex(for: value.rate, in: basalProfileRateValues)
                return BasalProfileEditor.Item(rateIndex: rateIndex, timeIndex: timeIndex)
            }
            initialBasalProfileItems = basalProfileItems
                .map { BasalProfileEditor.Item(rateIndex: $0.rateIndex, timeIndex: $0.timeIndex) }

            carbRatioItems = provider.carbRatiosOnFile.schedule.map { value in
                let timeIndex = closestIndex(for: TimeInterval(Double(value.offset * 60)), in: carbRatioTimeValues)
                let rateIndex = closestIndex(for: value.ratio, in: carbRatioRateValues)
                return CarbRatioEditor.Item(rateIndex: rateIndex, timeIndex: timeIndex)
            }

            initialCarbRatioItems = carbRatioItems.map { CarbRatioEditor.Item(rateIndex: $0.rateIndex, timeIndex: $0.timeIndex) }

            isfItems = provider.isfOnFile.sensitivities.map { value in
                let timeIndex = closestIndex(for: TimeInterval(Double(value.offset * 60)), in: isfTimeValues)
                let rateIndex = closestIndex(for: value.sensitivity, in: isfRateValues)

                return ISFEditor.Item(rateIndex: rateIndex, timeIndex: timeIndex)
            }

            initialISFItems = isfItems.map { ISFEditor.Item(rateIndex: $0.rateIndex, timeIndex: $0.timeIndex) }
        }

        /// Total insulin a basal schedule delivers over 24 hours.
        /// - Parameter segments: `(start minute of day, rate in U/hr)`, in any order.
        static func totalDailyBasal(segments: [(startMinutes: Int, rate: Decimal)]) -> Decimal {
            let sorted = segments.sorted { $0.startMinutes < $1.startMinutes }
            guard !sorted.isEmpty else { return 0 }

            return sorted.enumerated().reduce(Decimal(0)) { total, element in
                let (index, segment) = element
                let end = index + 1 < sorted.count ? sorted[index + 1].startMinutes : 24 * 60
                let minutes = end - segment.startMinutes
                guard minutes > 0 else { return total }
                return total + segment.rate * Decimal(minutes) / 60
            }
        }

        /// Starting Max IOB for a new user: a third of their total daily basal, snapped to the picker's step.
        static func suggestedMaxIOB(totalDailyBasal: Decimal, setting: PickerSetting) -> Decimal {
            let suggestion = totalDailyBasal / 3
            guard setting.step > 0 else { return suggestion.clamp(to: setting) }
            let steps = rounded(suggestion / setting.step, scale: 0, roundingMode: .plain)
            return (steps * setting.step).clamp(to: setting)
        }

        /// Seeds Max IOB from the entered basal schedule when the user first reaches delivery limits.
        /// Runs there, not in `subscribe()`: a fresh install has no basal profile yet at that point.
        func seedMaxIOBIfUnset() {
            guard maxIOB <= 0 else { return }
            maxIOB = Self.suggestedMaxIOB(
                totalDailyBasal: totalDailyBasal(),
                setting: settingsProvider.settings.maxIOB
            )
        }

        /// Total insulin the entered basal profile delivers over 24 hours.
        func totalDailyBasal() -> Decimal {
            let segments = basalProfileItems.compactMap { item -> (startMinutes: Int, rate: Decimal)? in
                guard item.timeIndex >= 0, item.timeIndex < basalProfileTimeValues.count,
                      item.rateIndex >= 0, item.rateIndex < basalProfileRateValues.count
                else { return nil }
                return (Int(basalProfileTimeValues[item.timeIndex] / 60), basalProfileRateValues[item.rateIndex])
            }
            return Self.totalDailyBasal(segments: segments)
        }

        /// Loads delivery limit settings (Units, Max IOB, Max COB, Max Bolus, Max Basal) from the provider.
        ///
        /// Retrieves pump-related safety and delivery limits from both the provider's
        /// file-backed pump settings and app-specific preferences. These values are used
        /// to pre-fill the delivery limits editor in the onboarding or settings UI.
        ///
        /// - Populates:
        ///   - `maxBolus` and `maxBasal` from file-based pump settings.
        ///   - `maxIOB`, `maxCOB`, and `minimumSafetyThreshold` from app preferences.
        ///   - `units` from app settings.
        func fetchExistingDeliveryLimtisFromFile() {
            let pumpSettingsFromFile = provider.pumpSettingsFromFile
            let providedSettings = settingsProvider.settings

            if let pumpSettingsFromFile = pumpSettingsFromFile {
                maxBolus = pumpSettingsFromFile.maxBolus.clamp(to: providedSettings.maxBolus)
                maxBasal = pumpSettingsFromFile.maxBasal.clamp(to: providedSettings.maxBasal)
            }

            let preferences = settingsManager.preferences
            maxIOB = preferences.maxIOB.clamp(to: providedSettings.maxIOB)
            maxCOB = preferences.maxCOB.clamp(to: providedSettings.maxCOB)
            minimumSafetyThreshold = preferences.threshold_setting
        }

        // MARK: - Get Therapy Items

        /// Converts ISF editor items to a list of `TherapySettingItem`.
        /// - Returns: Sorted list of therapy setting items based on ISF.
        func getISFTherapyItems() -> [TherapySettingItem] {
            getTherapyItems(from: isfItems, rateValues: isfRateValues, timeValues: isfTimeValues)
        }

        /// Converts basal profile editor items to a list of `TherapySettingItem`.
        /// - Returns: Sorted list of therapy setting items based on basal rates.
        func getBasalTherapyItems() -> [TherapySettingItem] {
            getTherapyItems(
                from: basalProfileItems,
                rateValues: basalProfileRateValues,
                timeValues: basalProfileTimeValues
            )
        }

        /// Converts carb ratio editor items to a list of `TherapySettingItem`.
        /// - Returns: Sorted list of therapy setting items based on carb ratios.
        func getCarbRatioTherapyItems() -> [TherapySettingItem] {
            getTherapyItems(from: carbRatioItems, rateValues: carbRatioRateValues, timeValues: carbRatioTimeValues)
        }

        /// Converts glucose target editor items to a list of `TherapySettingItem`.
        /// - Returns: Sorted list of therapy setting items based on glucose targets.
        func getTargetTherapyItems() -> [TherapySettingItem] {
            targetItems.map {
                TherapySettingItem(
                    time: targetTimeValues[$0.timeIndex],
                    value: targetRateValues[$0.lowIndex]
                )
            }.sorted { $0.time < $1.time }
        }

        /// Generic helper to convert any type of editor item into therapy setting items.
        /// - Parameters:
        ///   - items: An array of items conforming to `TherapyItemConvertible`.
        ///   - rateValues: The rate values to be used.
        ///   - timeValues: The time values to be used.
        /// - Returns: A sorted array of `TherapySettingItem`.
        private func getTherapyItems<T: TherapyItemConvertible>(
            from items: [T],
            rateValues: [Decimal],
            timeValues: [TimeInterval]
        ) -> [TherapySettingItem] {
            items.map {
                TherapySettingItem(
                    time: timeValues[$0.timeIndex],
                    value: rateValues[$0.rateIndex]
                )
            }.sorted { $0.time < $1.time }
        }

        // MARK: - Unified Update Methods

        /// Updates the ISF editor items based on the provided therapy setting items.
        /// - Parameter therapyItems: The list of therapy items to update from.
        func updateISF(from therapyItems: [TherapySettingItem]) {
            isfItems = therapyItems.map {
                ISFEditor.Item(
                    rateIndex: closestIndex(for: $0.value, in: isfRateValues),
                    timeIndex: closestIndex(for: $0.time, in: isfTimeValues)
                )
            }.sorted { $0.timeIndex < $1.timeIndex }
        }

        /// Updates the basal rate editor items based on the provided therapy setting items.
        /// - Parameter therapyItems: The list of therapy items to update from.
        func updateBasal(from therapyItems: [TherapySettingItem]) {
            basalProfileItems = therapyItems.map {
                BasalProfileEditor.Item(
                    rateIndex: closestIndex(for: $0.value, in: basalProfileRateValues),
                    timeIndex: closestIndex(for: $0.time, in: basalProfileTimeValues)
                )
            }.sorted { $0.timeIndex < $1.timeIndex }
        }

        /// Updates the carb ratio editor items based on the provided therapy setting items.
        /// - Parameter therapyItems: The list of therapy items to update from.
        func updateCarbRatio(from therapyItems: [TherapySettingItem]) {
            carbRatioItems = therapyItems.map {
                CarbRatioEditor.Item(
                    rateIndex: closestIndex(for: $0.value, in: carbRatioRateValues),
                    timeIndex: closestIndex(for: $0.time, in: carbRatioTimeValues)
                )
            }.sorted { $0.timeIndex < $1.timeIndex }
        }

        /// Updates the glucose target editor items based on the provided therapy setting items.
        /// - Parameter therapyItems: The list of therapy items to update from.
        func updateTargets(from therapyItems: [TherapySettingItem]) {
            targetItems = therapyItems.map {
                let rateIndex = closestIndex(for: $0.value, in: targetRateValues)
                let timeIndex = closestIndex(for: $0.time, in: targetTimeValues)

                return TargetsEditor.Item(
                    lowIndex: rateIndex,
                    highIndex: rateIndex,
                    timeIndex: timeIndex
                )
            }.sorted { $0.timeIndex < $1.timeIndex }
        }

        // MARK: - Add Initials

        /// Adds a default ISF editor item at 00:00 with a standard sensitivity value.
        func addInitialISF() {
            addInitialItem(
                defaultValue: 200,
                rateValues: isfRateValues,
                assign: { isfItems = $0 },
                makeItem: ISFEditor.Item.init
            )
        }

        /// Adds a default basal rate editor item at 00:00 with a typical rate value.
        func addInitialBasalRate() {
            addInitialItem(
                defaultValue: 0.1,
                rateValues: basalProfileRateValues,
                assign: { basalProfileItems = $0 },
                makeItem: BasalProfileEditor.Item.init
            )
        }

        /// Adds a default carb ratio editor item at 00:00 with a standard ratio.
        func addInitialCarbRatio() {
            addInitialItem(
                defaultValue: 30,
                rateValues: carbRatioRateValues,
                assign: { carbRatioItems = $0 },
                makeItem: CarbRatioEditor.Item.init
            )
        }

        /// Adds a default glucose target item at 00:00 with a typical target value.
        func addInitialTarget() {
            let timeIndex = 0
            let rateIndex = closestIndex(for: 110, in: targetRateValues)
            targetItems = [TargetsEditor.Item(lowIndex: rateIndex, highIndex: rateIndex, timeIndex: timeIndex)]
        }

        /// Adds an initial therapy setting item for a given editor item type.
        /// - Parameters:
        ///   - defaultValue: The expected default value to use.
        ///   - rateValues: The array of rate values for the item.
        ///   - assign: A closure that assigns the newly created array to the correct property.
        private func addInitialItem<ItemType>(
            defaultValue: Decimal,
            rateValues: [Decimal],
            assign: ([ItemType]) -> Void,
            makeItem: (Int, Int) -> ItemType
        ) {
            let timeIndex = 0
            let rateIndex = closestIndex(for: defaultValue, in: rateValues)
            assign([makeItem(rateIndex, timeIndex)])
        }

        // MARK: - Validate

        /// Removes duplicate entries from `carbRatioItems`, ensures sorting by time index,
        /// and forces the first entry to start at 00:00 (timeIndex 0).
        func validateCarbRatios() {
            carbRatioItems = validated(items: carbRatioItems, timeIndexKeyPath: \.timeIndex)
        }

        /// Removes duplicate entries from `basalProfileItems`, ensures sorting by time index,
        /// and forces the first entry to start at 00:00 (timeIndex 0).
        func validateBasal() {
            basalProfileItems = validated(items: basalProfileItems, timeIndexKeyPath: \.timeIndex)
        }

        /// Removes duplicate entries from `isfItems`, ensures sorting by time index,
        /// and forces the first entry to start at 00:00 (timeIndex 0).
        func validateISF() {
            isfItems = validated(items: isfItems, timeIndexKeyPath: \.timeIndex)
        }

        /// Removes duplicate entries from `targetItems`, ensures sorting by time index,
        /// and forces the first entry to start at 00:00 (timeIndex 0).
        func validateTarget() {
            targetItems = validated(items: targetItems, timeIndexKeyPath: \.timeIndex)
        }

        /// Removes duplicates, sorts by time, and ensures the first entry starts at 00:00.
        /// - Parameters:
        ///   - items: The list of items to validate.
        ///   - timeIndexKeyPath: A writable key path to the timeIndex property.
        /// - Returns: A validated and sorted list of items with the first entry at 00:00.
        private func validated<T: Hashable>(items: [T], timeIndexKeyPath: WritableKeyPath<T, Int>) -> [T] {
            var result = Array(Set(items)).sorted { $0[keyPath: timeIndexKeyPath] < $1[keyPath: timeIndexKeyPath] }
            if !result.isEmpty, result[0][keyPath: timeIndexKeyPath] != 0 {
                result[0][keyPath: timeIndexKeyPath] = 0
            }
            return result
        }

        // MARK: - Save

        /// The carb ratio items as a schedule; sets them as initial values.
        private func carbRatiosToSave() -> CarbRatios {
            let schedule = carbRatioItems.map { item in
                let time = timeFormatter.string(from: Date(timeIntervalSince1970: carbRatioTimeValues[item.timeIndex]))
                let offset = Int(carbRatioTimeValues[item.timeIndex] / 60)
                let value = carbRatioRateValues[item.rateIndex]
                return CarbRatioEntry(start: time, offset: offset, ratio: value)
            }
            initialCarbRatioItems = carbRatioItems
            return CarbRatios(units: .grams, schedule: schedule)
        }

        /// The basal profile items as a schedule; sets them as initial values.
        private func basalProfileToSave() -> [BasalProfileEntry] {
            let profile = basalProfileItems.map { item in
                let time = timeFormatter.string(from: Date(timeIntervalSince1970: basalProfileTimeValues[item.timeIndex]))
                let offset = Int(basalProfileTimeValues[item.timeIndex] / 60)
                let rate = basalProfileRateValues[item.rateIndex]
                return BasalProfileEntry(start: time, minutes: offset, rate: rate)
            }
            initialBasalProfileItems = basalProfileItems
            return profile
        }

        /// The insulin sensitivity (ISF) items as a schedule; sets them as initial values.
        private func isfValuesToSave() -> InsulinSensitivities {
            let sensitivities = isfItems.map { item in
                let time = timeFormatter.string(from: Date(timeIntervalSince1970: isfTimeValues[item.timeIndex]))
                let offset = Int(isfTimeValues[item.timeIndex] / 60)
                let value = isfRateValues[item.rateIndex]
                return InsulinSensitivityEntry(sensitivity: value, offset: offset, start: time)
            }
            initialISFItems = isfItems
            return InsulinSensitivities(units: .mgdL, userPreferredUnits: .mgdL, sensitivities: sensitivities)
        }

        /// The glucose target items as a schedule; sets them as initial values.
        private func targetsToSave() -> BGTargets {
            let targets = targetItems.map { item in
                let time = timeFormatter.string(from: Date(timeIntervalSince1970: targetTimeValues[item.timeIndex]))
                let offset = Int(targetTimeValues[item.timeIndex] / 60)
                let value = targetRateValues[item.lowIndex]
                return BGTargetEntry(low: value, high: value, start: time, offset: offset)
            }
            initialTargetItems = targetItems
            return BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: targets)
        }

        /// Persists all onboarding data by applying settings and storing the therapy values as the active profile's.
        /// The other settings (units, Max IOB, Max Bolus, Max Basal, ...) are applied first, so a loop that runs right
        /// after the therapy settings are stored already uses the new limits.
        /// If the therapy settings cannot be stored, the other settings are put back as they were.
        /// Returns false if the therapy settings were not stored or a save is already running.
        @MainActor func saveOnboardingData() async -> Bool {
            guard !isSavingOnboardingData else { return false }
            isSavingOnboardingData = true
            defer { isSavingOnboardingData = false }

            let therapySettings = TrioTherapyProfile(
                name: therapyProfileManager.activeProfileName,
                basalProfile: basalProfileToSave(),
                carbRatios: carbRatiosToSave(),
                insulinSensitivities: isfValuesToSave(),
                bgTargets: targetsToSave()
            )

            // Keep the current values to restore them if storing the therapy settings fails
            let previousSettings = settingsManager.settings
            let previousPreferences = settingsManager.preferences
            let settingsFiles = [OpenAPS.Trio.settings, OpenAPS.Settings.preferences, OpenAPS.Settings.settings]
            let previousFiles = settingsFiles.map { (name: $0, contents: fileStorage.retrieveRaw($0)) }

            applyToSettings()
            applyToPreferences()
            applyToPumpSettings()

            do {
                try await therapyProfileManager.storeLiveSettings(therapySettings)
            } catch let storeError {
                error(.settings, "Storing the therapy settings from onboarding failed", error: storeError)
                settingsManager.settings = previousSettings
                settingsManager.preferences = previousPreferences
                for file in previousFiles {
                    if let contents = file.contents {
                        fileStorage.save(contents, as: file.name)
                    } else if fileStorage.exists(file.name) {
                        fileStorage.remove(file.name)
                    }
                }
                saveErrorMessage = (storeError as? LocalizedError)?.errorDescription
                    ?? String(localized: "The therapy settings could not be saved.")
                return false
            }
            await saveImportedTherapyProfiles()
            return true
        }

        /// Stores the profiles imported from Nightscout. The active one holds the therapy settings stored before.
        private func saveImportedTherapyProfiles() async {
            guard nightscoutImportOption == .useImport, let imported = importedTherapyProfiles else { return }
            do {
                try await therapyProfileManager.replaceProfiles(
                    imported.profiles,
                    activeProfileName: imported.activeProfileName,
                    scheduledSwitches: imported.scheduledSwitches
                )
            } catch {
                warning(.settings, "Storing the therapy profiles imported from Nightscout failed", error: error)
            }
        }

        /// Applies the selected glucose units to the app's settings.
        func applyToSettings() {
            var settingsCopy = settingsManager.settings
            settingsCopy.units = units

            if nightscoutSetupOption == .setupNightscout {
                settingsCopy.isUploadEnabled = isUploadEnabled
                settingsCopy.uploadGlucose = uploadGlucose
                settingsCopy.uploadCGMSensorStates = uploadCGMSensorStates
            }

            // ensure existing values cannot exceed new guardrails
            if !isFreshTrioInstall {
                let providedSettings = settingsProvider.settings

                settingsCopy.carbsRequiredThreshold = settingsCopy.carbsRequiredThreshold
                    .clamp(to: providedSettings.carbsRequiredThreshold)
                settingsCopy.individualAdjustmentFactor = settingsCopy.individualAdjustmentFactor
                    .clamp(to: providedSettings.individualAdjustmentFactor)
                settingsCopy.minuteInterval = settingsCopy.minuteInterval.clamp(to: providedSettings.minuteInterval)
                settingsCopy.delay = settingsCopy.delay.clamp(to: providedSettings.delay)
                settingsCopy.high = settingsCopy.high.clamp(to: providedSettings.high)
                settingsCopy.low = settingsCopy.low.clamp(to: providedSettings.low)
                settingsCopy.maxCarbs = settingsCopy.maxCarbs.clamp(to: providedSettings.maxCarbs)
                settingsCopy.maxFat = settingsCopy.maxFat.clamp(to: providedSettings.maxFat)
                settingsCopy.maxProtein = settingsCopy.maxProtein.clamp(to: providedSettings.maxProtein)
                settingsCopy.overrideFactor = settingsCopy.overrideFactor.clamp(to: providedSettings.overrideFactor)
                settingsCopy.fattyMealFactor = settingsCopy.fattyMealFactor.clamp(to: providedSettings.fattyMealFactor)
                settingsCopy.sweetMealFactor = settingsCopy.sweetMealFactor.clamp(to: providedSettings.sweetMealFactor)
            }

            settingsManager.settings = settingsCopy
        }

        /// Applies the selected delivery preferences to the app's settings.
        func applyToPreferences() {
            var preferences = Preferences()

            // delivery limits (those that are preference-bound, not pump-settings-bound
            preferences.maxIOB = maxIOB
            preferences.maxCOB = maxCOB
            preferences.threshold_setting = minimumSafetyThreshold

            // autosens
            preferences.autosensMin = autosensMin
            preferences.autosensMax = autosensMax
            preferences.rewindResetsAutosens = rewindResetsAutosens

            // smb settings
            preferences.enableSMBAlways = enableSMBAlways
            preferences.enableSMBWithCOB = enableSMBWithCOB
            preferences.enableSMBWithTemptarget = enableSMBWithTempTarget
            preferences.enableSMBAfterCarbs = enableSMBAfterCarbs
            preferences.enableSMB_high_bg = enableSMBWithHighGlucoseTarget
            preferences.enableSMB_high_bg_target = highGlucoseTarget
            preferences.allowSMBWithHighTemptarget = allowSMBWithHighTempTarget
            preferences.enableUAM = enableUAM
            preferences.maxSMBBasalMinutes = maxSMBMinutes
            preferences.maxUAMSMBBasalMinutes = maxUAMMinutes
            preferences.maxDeltaBGthreshold = maxDeltaGlucoseThreshold

            // target behavior
            preferences.highTemptargetRaisesSensitivity = highTempTargetRaisesSensitivity
            preferences.lowTemptargetLowersSensitivity = lowTempTargetLowersSensitivity
            preferences.sensitivityRaisesTarget = sensitivityRaisesTarget
            preferences.resistanceLowersTarget = resistanceLowersTarget
            preferences.halfBasalExerciseTarget = halfBasalTarget

            // default suspendZeroesIOB to true
            if !preferences.suspendZerosIOB {
                preferences.suspendZerosIOB = true
            }

            // ensure correct bolusIncrement is set, if user is onboarding with paired pump
            if let pumpManager = apsManager?.pumpManager {
                let bolusIncrement = Decimal(
                    pumpManager.supportedBolusVolumes.first ??
                        Double(
                            settingsManager.preferences
                                .bolusIncrement
                        )
                )
                preferences.bolusIncrement = bolusIncrement > 0 ? bolusIncrement : 0.1
            }

            settingsManager.preferences = preferences
        }

        /// Saves pump delivery limits to persistent storage and broadcasts changes.
        func applyToPumpSettings() {
            let defaultDIA = settingsProvider.settings.dia.value
            let pumpSettings = PumpSettings(insulinActionCurve: defaultDIA, maxBolus: maxBolus, maxBasal: maxBasal)
            fileStorage.save(pumpSettings, as: OpenAPS.Settings.settings)
        }
    }
}

// MARK: - Protocol (optional) to unify type mapping

protocol TherapyItemConvertible {
    var rateIndex: Int { get }
    var timeIndex: Int { get }
}

extension ISFEditor.Item: TherapyItemConvertible {}
extension CarbRatioEditor.Item: TherapyItemConvertible {}
extension BasalProfileEditor.Item: TherapyItemConvertible {}
