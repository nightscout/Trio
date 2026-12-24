import Combine
import CoreData
import Foundation
import LocalAuthentication
import LoopKit
import Observation
import SwiftUI
import Swinject

extension Treatments {
    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var unlockmanager: UnlockManager!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var pumpHistoryStorage: PumpHistoryStorage!
        @ObservationIgnored @Injected() var settings: SettingsManager!
        @ObservationIgnored @Injected() var nsManager: NightscoutManager!
        @ObservationIgnored @Injected() var carbsStorage: CarbsStorage!
        @ObservationIgnored @Injected() var glucoseStorage: GlucoseStorage!
        @ObservationIgnored @Injected() var determinationStorage: DeterminationStorage!
        @ObservationIgnored @Injected() var bolusCalculationManager: BolusCalculationManager!
        @ObservationIgnored @Injected() var mealTimeReminderService: MealTimeReminderService!

        var lowGlucose: Decimal = 70
        var highGlucose: Decimal = 180
        var glucoseColorScheme: GlucoseColorScheme = .staticColor

        var predictions: Predictions?
        var amount: Decimal = 0
        var insulinRecommended: Decimal = 0
        var insulinRequired: Decimal = 0
        var units: GlucoseUnits = .mgdL
        var threshold: Decimal = 0
        var maxBolus: Decimal = 0
        var maxExternal: Decimal { maxBolus * 3 }
        var maxIOB: Decimal = 0
        var maxCOB: Decimal = 0
        var errorString: Decimal = 0
        var evBG: Decimal = 0
        var isf: Decimal = 0
        var error: Bool = false
        var minGuardBG: Decimal = 0
        var minDelta: Decimal = 0
        var expectedDelta: Decimal = 0
        var minPredBG: Decimal = 0
        var lastLoopDate: Date?
        var isAwaitingDeterminationResult: Bool = false
        var carbRatio: Decimal = 0

        var addButtonPressed: Bool = false

        var target: Decimal = 0
        var cob: Int16 = 0
        var iob: Decimal = 0

        var currentBG: Decimal = 0
        var fifteenMinInsulin: Decimal = 0
        var deltaBG: Decimal = 0
        var targetDifferenceInsulin: Decimal = 0
        var targetDifference: Decimal = 0
        var wholeCob: Decimal = 0
        var wholeCobInsulin: Decimal = 0
        var iobInsulinReduction: Decimal = 0
        var wholeCalc: Decimal = 0
        var factoredInsulin: Decimal = 0
        var insulinCalculated: Decimal = 0
        var dosingMode: DosingMode = .open

        /// What oref says is still needed on top of scheduled basal, discounted by the user's
        /// Recommended Bolus Percentage and capped at Max Bolus. Never `smbToDeliver`, which oref
        /// pairs with a compensating low temp that is not enacted here.
        var algorithmSuggestedBolus: Decimal {
            guard insulinRequired > 0 else { return 0 }
            return min(insulinRequired * fraction, maxBolus)
        }

        var fraction: Decimal = 0
        var basal: Decimal = 0
        var fattyMeals: Bool = false
        var fattyMealFactor: Decimal = 0
        var useFattyMealCorrectionFactor: Bool = false
        var displayPresets: Bool = true
        var confirmBolus: Bool = false

        var currentBasal: Decimal = 0
        var currentCarbRatio: Decimal = 0
        var currentBGTarget: Decimal = 0
        var currentISF: Decimal = 0

        var sweetMeals: Bool = false
        var sweetMealFactor: Decimal = 0
        var mealTimeReminderEnabled: Bool = false
        var useSuperBolus: Bool = false
        var superBolusInsulin: Decimal = 0

        var mealTimeReminderMinutes: Decimal = 0

        /// Preset lead times offered as quick buttons next to the picker; configured in the
        /// bolus calculator settings.
        var mealTimeReminderPresets: [Decimal] = [15, 30]

        var meal: [CarbsEntry]?
        var carbs: Decimal = 0
        var fat: Decimal = 0
        var protein: Decimal = 0
        var note: String = ""

        var date = Date()
        let defaultDate = Date()

        var carbsRequired: Decimal?
        var useFPUconversion: Bool = false
        var dish: String = ""
        var selection: MealPresetStored?
        var summation: [String] = []
        var maxCarbs: Decimal = 0
        var maxFat: Decimal = 0
        var maxProtein: Decimal = 0

        var id_: String = ""
        var summary: String = ""

        var externalInsulin: Bool = false {
            didSet { resetAmountIfAfrezzaEntryChanged(wasAfrezza: oldValue && externalInsulinType == .afrezza) }
        }

        static let externalInsulinTypes: [InsulinType] = DeviceCatalog.defaultAllowedInsulinTypes + [.afrezza]
        private static let lastExternalInsulinTypeKey = "Treatments.lastExternalInsulinTypeIdentifier"
        var externalInsulinType: InsulinType? {
            didSet { resetAmountIfAfrezzaEntryChanged(wasAfrezza: externalInsulin && oldValue == .afrezza) }
        }

        /// Afrezza cartridges are 4, 8 and 12 U, so any total is a multiple of 4
        static let afrezzaDoseStep: Decimal = 4
        /// The dose-dependent curve was measured up to this dose
        static let afrezzaMaxModelledDose: Decimal = 48
        var isAfrezzaEntry: Bool { externalInsulin && externalInsulinType == .afrezza }
        /// What the algorithm counts for the entry; the external cap applies to this
        var countedExternalAmount: Decimal { Self.countedInsulin(amount: amount, insulinType: externalInsulinType) }
        var shouldWarnAboutLargeAfrezzaDose: Bool { isAfrezzaEntry && amount > Self.afrezzaMaxModelledDose }
        var shouldBlockExternalInsulinWithoutType: Bool { externalInsulin && amount > 0 && externalInsulinType == nil }
        var showInfo: Bool = false
        var glucoseFromPersistence: [GlucoseStored] = []
        /// Most recent reading. This model fetches glucose sorted `ascending: false`, so the
        /// latest is `.first` — use this accessor instead of `.first`/`.last` at call sites,
        /// since Home.StateModel sorts the opposite way under the same property name.
        var latestGlucose: GlucoseStored? { glucoseFromPersistence.first }
        var determination: [OrefDetermination] = []
        var preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)] = []
        var predictionsForChart: Predictions?
        var simulatedDetermination: Determination?

        var minForecast: [Int] = []
        var maxForecast: [Int] = []
        @MainActor var minCount: Int = 12 // count of Forecasts drawn in 5 min distances, i.e. 12 means a min of 1 hour
        var forecastDisplayType: ForecastDisplayType = .cone
        var isSmoothingEnabled: Bool = false
        var stops: [Gradient.Stop] = []

        let now = Date.now

        let viewContext = CoreDataStack.shared.persistentContainer.viewContext

        var isActive: Bool = false

        var showDeterminationFailureAlert = false
        var determinationFailureMessage = ""

        // MARK: - NSFetchedResultsControllers

        //
        // Glucose, the latest determination and the last pump bolus are driven by
        // NSFetchedResultsControllers bound to the viewContext. They keep their `fetchedObjects`
        // continuously in sync and notify us through their delegate's `onContentChange` closure.

        @ObservationIgnored let glucoseControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var glucoseController: NSFetchedResultsController<GlucoseStored> = {
            let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: false)]
            request.predicate = NSPredicate.glucose
            request.fetchBatchSize = 50
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = glucoseControllerDelegate
            return controller
        }()

        @ObservationIgnored let determinationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var determinationController: NSFetchedResultsController<OrefDetermination> = {
            let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
            request.predicate = NSPredicate.predicateFor30MinAgoForDetermination
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = determinationControllerDelegate
            return controller
        }()

        @ObservationIgnored let lastBolusControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var lastBolusController: NSFetchedResultsController<PumpEventStored> = {
            let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: false)]
            request.predicate = NSPredicate.lastPumpBolus
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = lastBolusControllerDelegate
            return controller
        }()

        private var subscriptions = Set<AnyCancellable>()

        typealias PumpEvent = PumpEventStored.EventType

        var bolusProgress: Decimal?
        var bolusStatus: BolusStatus = .noBolus
        var lastPumpBolus: PumpEventStored?

        func unsubscribe() {
            subscriptions.forEach { $0.cancel() }
            subscriptions.removeAll()
        }

        override func subscribe() {
            guard isActive else {
                return
            }

            setupBolusStateConcurrently()
            subscribeToBolusProgress()
            externalInsulinType = Self.defaultExternalInsulinType(
                remembered: UserDefaults.standard.string(forKey: Self.lastExternalInsulinTypeKey),
                pump: apsManager.pumpManager?.status.insulinType
            )
        }

        static func defaultExternalInsulinType(remembered: String?, pump: InsulinType?) -> InsulinType? {
            if let remembered, let type = InsulinType(identifier: remembered), externalInsulinTypes.contains(type) {
                return type
            }
            return pump.flatMap { externalInsulinTypes.contains($0) ? $0 : nil }
        }

        static func countedInsulin(amount: Decimal, insulinType: InsulinType?) -> Decimal {
            insulinType == .afrezza ? amount * IobCalculation.Afrezza.potency : amount
        }

        static func isValidAfrezzaDose(_ amount: Decimal) -> Bool {
            amount >= afrezzaDoseStep && amount / afrezzaDoseStep == (amount / afrezzaDoseStep).rounded(scale: 0)
        }

        /// Entering Afrezza starts at one cartridge and leaving it clears the amount, so a value
        /// typed or recommended for the other kind of insulin is never carried across.
        static func amount(afterAfrezzaEntryChangedFrom wasAfrezza: Bool, to isAfrezza: Bool, current: Decimal) -> Decimal {
            switch (wasAfrezza, isAfrezza) {
            case (false, true): return afrezzaDoseStep
            case (true, false): return 0
            default: return current
            }
        }

        private func resetAmountIfAfrezzaEntryChanged(wasAfrezza: Bool) {
            amount = Self.amount(afterAfrezzaEntryChangedFrom: wasAfrezza, to: isAfrezzaEntry, current: amount)
        }

        /// "2 U", or "2 U Humalog" when the insulin name is included
        static func externalDoseString(amount: Decimal, insulinType: InsulinType?, shouldIncludeInsulinName: Bool) -> String {
            let dose = amount.formatted(.insulin)
            guard shouldIncludeInsulinName, let insulinType else { return String(localized: "\(dose) U") }
            return String(localized: "\(dose) U \(insulinType.brandName)")
        }

        private var hasCleanedUp = false

        /// In-flight work started by this instance; cancelled in `cleanupTreatmentState()`.
        @ObservationIgnored private var setupTask: Task<Void, Never>?
        @ObservationIgnored private var determinationUpdateTask: Task<Void, Never>?

        func cleanupTreatmentState() {
            guard !hasCleanedUp else { return }
            hasCleanedUp = true

            unsubscribe()
            lifetime = Lifetime()

            // Stop the FRC → recompute pipelines; a dismissed instance must not keep
            // re-running the bolus calculator on every viewContext merge.
            glucoseControllerDelegate.onContentChange = nil
            determinationControllerDelegate.onContentChange = nil
            lastBolusControllerDelegate.onContentChange = nil

            // Cancel in-flight work — the setup task awaits a full oref simulation.
            setupTask?.cancel()
            determinationUpdateTask?.cancel()

            broadcaster?.unregister(DeterminationObserver.self, observer: self)
            broadcaster?.unregister(BolusFailureObserver.self, observer: self)

            // Leave any scheduled alarm alone: this runs on dismissal, when a just-set
            // meal-time reminder starts counting down.
            mealTimeReminderMinutes = 0
        }

        private func setupBolusStateConcurrently() {
            setupTask = Task {
                // Load settings and observers first so the determination controller's initial
                // population (which runs calculateInsulin) sees correct values.
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            await self.getAllSettingsValues()
                        }
                        group.addTask {
                            await self.setupSettings()
                        }
                        group.addTask {
                            self.registerObservers()
                        }

                        // Wait for all tasks to complete
                        try await group.waitForAll()
                    }
                } catch let error as NSError {
                    warning(.bolus, "Setting up bolus screen failed", error: error)
                }

                // viewContext-bound FRCs: guard and wiring share one main-actor slice.
                await MainActor.run {
                    guard !Task.isCancelled, !self.hasCleanedUp else { return }
                    self.setupGlucoseController()
                    self.setupDeterminationController()
                    self.setupLastBolusController()
                }
            }
        }

        /// Mirrors `apsManager.bolusProgress` (a `CurrentValueSubject<Decimal?, Never>`) directly into the
        /// state model so the View can read both the progress fraction (0.0–1.0) and a derived in-progress
        /// flag. Stored in `lifetime` to match the Home module's pattern (HomeStateModel.registerObservers).
        private func subscribeToBolusProgress() {
            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)

            provider.deviceManager.bolusTrigger
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusStatus, on: self)
                .store(in: &lifetime)
        }

        func cancelBolus() {
            Task {
                await apsManager.cancelBolus(nil)
                try? await apsManager.determineBasalSync()
                // The reminder was scheduled for the full requested amount; an interrupted bolus
                // doesn't deliver that, and the carbs are already logged regardless, so just drop it.
                await mealTimeReminderService.cancelPendingReminders()
            }
        }

        // MARK: - Basal

        private enum SettingType {
            case basal
            case carbRatio
            case bgTarget
            case isf
        }

        func getAllSettingsValues() async {
            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    await self.getCurrentSettingValue(for: .basal)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .carbRatio)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .bgTarget)
                }
                group.addTask {
                    await self.getCurrentSettingValue(for: .isf)
                }
                group.addTask {
                    let getMaxBolus = await self.provider.getPumpSettings().maxBolus
                    await MainActor.run {
                        self.maxBolus = getMaxBolus
                    }
                }
                group.addTask {
                    let getPreferences = await self.provider.getPreferences()
                    await MainActor.run {
                        self.maxIOB = getPreferences.maxIOB
                        self.maxCOB = getPreferences.maxCOB
                    }
                }
            }
        }

        private func registerObservers() {
            broadcaster.register(DeterminationObserver.self, observer: self)
            broadcaster.register(BolusFailureObserver.self, observer: self)
        }

        @MainActor private func setupSettings() async {
            units = settingsManager.settings.units
            fraction = settings.settings.overrideFactor
            dosingMode = settings.settings.dosingMode
            fattyMeals = settings.settings.fattyMeals
            fattyMealFactor = settings.settings.fattyMealFactor
            sweetMeals = settings.settings.sweetMeals
            sweetMealFactor = settings.settings.sweetMealFactor
            mealTimeReminderEnabled = settings.settings.mealTimeReminderEnabled
            mealTimeReminderMinutes = 0

            mealTimeReminderPresets = TrioSettings.normalizedMealTimeReminderPresets(settings.settings.mealTimeReminderPresets)
            displayPresets = settings.settings.displayPresets
            confirmBolus = settings.settings.confirmBolus
            forecastDisplayType = settings.settings.forecastDisplayType
            lowGlucose = settingsManager.settings.low
            highGlucose = settingsManager.settings.high
            maxCarbs = settings.settings.maxCarbs
            maxFat = settings.settings.maxFat
            maxProtein = settings.settings.maxProtein
            useFPUconversion = settingsManager.settings.useFPUconversion
            isSmoothingEnabled = settingsManager.settings.smoothGlucose
            glucoseColorScheme = settingsManager.settings.glucoseColorScheme
        }

        private func getCurrentSettingValue(for type: SettingType) async {
            let now = Date()
            let calendar = Calendar.current
            let entries: [(start: String, value: Decimal)]

            switch type {
            case .basal:
                let basalEntries = await provider.getBasalProfile()
                entries = basalEntries.map { ($0.start, $0.rate) }
            case .carbRatio:
                let carbRatios = await provider.getCarbRatios()
                entries = carbRatios.schedule.map { ($0.start, $0.ratio) }
            case .bgTarget:
                let bgTargets = await provider.getBGTargets()
                entries = bgTargets.targets.map { ($0.start, $0.low) }
            case .isf:
                let isfValues = await provider.getISFValues()
                entries = isfValues.sensitivities.map { ($0.start, $0.sensitivity) }
            }

            for (index, entry) in entries.enumerated() {
                guard let entryTime = TherapySettingsUtil.parseTime(entry.start) else {
                    warning(.bolus, "Skipped therapy setting entry with invalid start time \(entry.start)")
                    continue
                }

                let entryComponents = calendar.dateComponents([.hour, .minute, .second], from: entryTime)
                let entryStartTime = calendar.date(
                    bySettingHour: entryComponents.hour!,
                    minute: entryComponents.minute!,
                    second: entryComponents.second ?? 0, // Set seconds to 0 if not provided
                    of: now
                )!

                let entryEndTime: Date
                if index < entries.count - 1 {
                    if let nextEntryTime = TherapySettingsUtil.parseTime(entries[index + 1].start) {
                        let nextEntryComponents = calendar.dateComponents([.hour, .minute, .second], from: nextEntryTime)
                        entryEndTime = calendar.date(
                            bySettingHour: nextEntryComponents.hour!,
                            minute: nextEntryComponents.minute!,
                            second: nextEntryComponents.second ?? 0,
                            of: now
                        )!
                    } else {
                        entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                    }
                } else {
                    entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
                }

                if now >= entryStartTime, now < entryEndTime {
                    await MainActor.run {
                        switch type {
                        case .basal:
                            currentBasal = entry.value
                        case .carbRatio:
                            currentCarbRatio = entry.value
                        case .bgTarget:
                            currentBGTarget = entry.value
                        case .isf:
                            currentISF = entry.value
                        }
                    }
                    return
                }
            }
        }

        // MARK: CALCULATIONS FOR THE BOLUS CALCULATOR

        /// Calculate insulin recommendation
        func calculateInsulin() async -> Decimal {
            // Safely get minPredBG on main thread
            let localMinPredBG = await MainActor.run {
                minPredBG
            }

            // Use the cob value of the simulation if we have a simulated determination
            var simulatedCOB: Int16?
            if let simulatedCobValue = simulatedDetermination?.cob {
                // Convert Decimal to Int16 and cap at maxCOB
                let cobInt16 = Int16(truncating: NSDecimalNumber(decimal: simulatedCobValue))
                let maxCobInt16 = Int16(truncating: NSDecimalNumber(decimal: maxCOB))
                simulatedCOB = min(maxCobInt16, cobInt16)
            }

            // Check if this is a backdated entry by comparing with the default date using a tolerance
            let isBackdated = abs(date.timeIntervalSince(defaultDate)) > 1.0

            let result = await bolusCalculationManager.handleBolusCalculation(
                carbs: carbs,
                useFattyMealCorrection: useFattyMealCorrectionFactor,
                useSuperBolus: useSuperBolus,
                lastLoopDate: apsManager.lastLoopDate,
                minPredBG: localMinPredBG,
                simulatedCOB: simulatedCOB,
                isBackdated: isBackdated
            )

            // A superseded run must not overwrite the breakdown a newer run published.
            guard !Task.isCancelled else { return apsManager.roundBolus(amount: result.insulinCalculated) }

            // Update state properties with calculation results on main thread
            await MainActor.run {
                targetDifference = result.targetDifference
                targetDifferenceInsulin = result.targetDifferenceInsulin
                wholeCob = result.wholeCob
                wholeCobInsulin = result.wholeCobInsulin
                iobInsulinReduction = result.iobInsulinReduction
                superBolusInsulin = result.superBolusInsulin
                wholeCalc = result.wholeCalc
                factoredInsulin = result.factoredInsulin
                fifteenMinInsulin = result.fifteenMinutesInsulin
            }

            return apsManager.roundBolus(amount: result.insulinCalculated)
        }

        // MARK: - Button tasks

        func invokeTreatmentsTask() {
            Task {
                await MainActor.run {
                    self.addButtonPressed = true
                }
                let isInsulinGiven = amount > 0
                let isCarbsPresent = carbs > 0
                let isFatPresent = fat > 0
                let isProteinPresent = protein > 0
                let reminderArmed = mealTimeReminderMinutes > 0

                let leadTime = TimeInterval(Double(mealTimeReminderMinutes) * 60)

                if isCarbsPresent || isFatPresent || isProteinPresent {
                    await saveMeal(reminderArmed: reminderArmed)
                }

                if isInsulinGiven {
                    let delivered = await handleInsulin(isExternal: externalInsulin)

                    // Only once the bolus command was accepted does anything get scheduled: an
                    // alarm after a failed bolus would tell the user to eat uncovered carbs.
                    if delivered, reminderArmed {
                        await mealTimeReminderService.scheduleEatReminder(
                            after: leadTime,
                            carbs: carbs,
                            bolusAmount: amount
                        )
                    }
                } else {
                    // No insulin: with the reminder set this is a standalone timer over the
                    // entered meal (or no meal at all), so start it right away.
                    if reminderArmed {
                        await mealTimeReminderService.scheduleEatReminder(
                            after: leadTime,
                            carbs: carbs,
                            bolusAmount: 0
                        )
                    }
                    hideModal()
                    return
                }

                // If glucose data is stale end the custom loading animation by hiding the modal
                // Get date on Main thread
                let date = await MainActor.run {
                    glucoseFromPersistence.first?.date
                }

                guard glucoseStorage.isGlucoseDataFresh(date) else {
                    await MainActor.run {
                        isAwaitingDeterminationResult = false
                        showDeterminationFailureAlert = true
                        determinationFailureMessage = "Glucose data is stale"
                    }
                    return hideModal()
                }
            }
        }

        // MARK: - Insulin

        /// - Returns: `true` if the insulin was delivered (pump) or logged (external).
        private func handleInsulin(isExternal: Bool) async -> Bool {
            if !isExternal {
                return await addPumpInsulin()
            } else {
                return await addExternalInsulin()
            }
        }

        /// Returns a user-facing localized error message for a given authentication error.
        ///
        /// This function inspects the provided `Error` to determine whether it is an `LAError`,
        /// and maps its error code to a human-readable, localized string describing the reason
        /// for the failure. If the error is not an `LAError`, a generic fallback message is returned.
        ///
        /// - Parameter error: The `Error` returned from an authentication attempt (e.g., via `LAContext.evaluatePolicy`).
        /// - Returns: A localized `String` describing the cause of the authentication failure.
        private func parseAuthenticationError(from error: Error) -> String {
            guard let laError = error as? LAError else {
                return String(
                    localized: "An unknown authentication error occurred. Please try again."
                )
            }

            switch laError.code {
            case .authenticationFailed:
                return String(
                    localized: "Authentication failed. Please try again."
                )

            case .userCancel:
                return String(
                    localized: "Authentication was canceled by you."
                )

            case .userFallback:
                return String(
                    localized: "You tapped the fallback option, but no fallback method is configured."
                )

            case .systemCancel:
                return String(
                    localized: "Authentication was canceled by the system. Try again."
                )

            case .appCancel:
                return String(
                    localized: "Authentication was canceled by the app."
                )

            case .invalidContext:
                return String(
                    localized: "Authentication context is invalid. Please try again."
                )

            case .notInteractive:
                return String(
                    localized: "Authentication UI cannot be displayed. Try restarting the app."
                )

            case .passcodeNotSet:
                return String(
                    localized: "Authentication requires a device passcode. Please set one in iOS Settings > Face ID & Passcode."
                )

            case .biometryNotAvailable:
                return String(
                    localized: "Biometric authentication is not available on this device."
                )

            case .biometryNotEnrolled:
                return String(
                    localized: "No biometric identities are enrolled. Please set up Face ID or Touch ID."
                )

            case .biometryLockout,
                 .touchIDLockout:
                return String(
                    localized: "Biometric authentication is locked due to multiple failed attempts. Please unlock your device using your passcode."
                )

            case .biometryDisconnected,
                 .biometryNotPaired:
                return String(
                    localized: "Biometric accessory is missing or not connected. Please reconnect it and try again."
                )

            default:
                return String(
                    localized: "An unknown biometric authentication error occurred. Please try again."
                )
            }
        }

        /// - Returns: `true` if the pump reported the bolus as enacted.
        @discardableResult func addPumpInsulin() async -> Bool {
            guard amount > 0 else {
                showModal(for: nil)
                return false
            }

            let maxAmount = Double(min(amount, maxBolus))

            do {
                let authenticated = try await unlockmanager.unlock()
                if authenticated {
                    // show loading animation
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    info(.bolus, "Bolus of \(maxAmount) U requested")

                    var enacted = false
                    await apsManager.enactBolus(amount: maxAmount, isSMB: false) { success, _ in
                        enacted = success
                    }
                    return enacted
                }
            } catch {
                warning(.bolus, "Authentication for bolus failed", error: error)

                await MainActor.run {
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = parseAuthenticationError(from: error)
                }
            }
            return false
        }

        // MARK: - EXTERNAL INSULIN

        /// - Returns: `true` once the external dose has been logged.
        @discardableResult func addExternalInsulin() async -> Bool {
            guard amount > 0 else {
                showModal(for: nil)
                return false
            }
            guard let insulinType = externalInsulinType else {
                warning(.bolus, "External insulin not logged: no insulin type selected")
                showModal(for: nil)
                return false
            }

            // An Afrezza dose is never reduced to a total that is not a cartridge multiple
            guard insulinType != .afrezza || (Self.isValidAfrezzaDose(amount) && countedExternalAmount <= maxExternal) else {
                showModal(for: nil)
                return false
            }

            await MainActor.run {
                if insulinType != .afrezza { self.amount = min(self.amount, self.maxExternal) }
            }

            var logged = false
            do {
                let authenticated = try await unlockmanager.unlock()
                if authenticated {
                    // show loading animation
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    // store external dose to pump history
                    await pumpHistoryStorage.storeExternalInsulinEvent(amount: amount, timestamp: date, insulinType: insulinType)
                    UserDefaults.standard.set(insulinType.identifier, forKey: Self.lastExternalInsulinTypeKey)
                    info(.bolus, "External insulin of \(amount) U \(insulinType.brandName) logged")
                    logged = true
                    // perform determine basal sync
                    try await apsManager.determineBasalSync()
                }
            } catch {
                warning(.bolus, "Authentication for external insulin failed", error: error)
                await MainActor.run {
                    self.isAwaitingDeterminationResult = false
                    self.showDeterminationFailureAlert = true
                    self.determinationFailureMessage = parseAuthenticationError(from: error)
                }
            }
            return logged
        }

        // MARK: - Carbs

        /// The meal note with the meal-time reminder lead time prefixed onto it.
        ///
        /// The alarm is local and leaves no trace, so the note is what makes the timing visible
        /// later in the history and in Nightscout. `reminderArmed` reflects the entered lead time
        /// (the meal is saved before the bolus outcome is known), not whether the alarm actually
        /// ended up scheduled — a failed bolus still leaves this prefix on the note even though no
        /// alarm fires for it.
        func noteWithMealTimeReminder(reminderArmed: Bool) -> String {
            guard reminderArmed, mealTimeReminderMinutes > 0 else { return note }
            let prefix = String(localized: "Meal-time reminder: \(Int(mealTimeReminderMinutes)) min")
            return note.isEmpty ? prefix : "\(prefix). \(note)"
        }

        func saveMeal(reminderArmed: Bool) async {
            do {
                guard carbs > 0 || fat > 0 || protein > 0 else { return }

                await MainActor.run {
                    self.carbs = min(self.carbs, self.maxCarbs)
                    self.fat = min(self.fat, self.maxFat)
                    self.protein = min(self.protein, self.maxProtein)
                    self.id_ = UUID().uuidString
                }

                let carbsToStore = [CarbsEntry(
                    id: id_,
                    createdAt: now,
                    actualDate: date,
                    carbs: carbs,
                    fat: fat,
                    protein: protein,
                    note: noteWithMealTimeReminder(reminderArmed: reminderArmed),
                    enteredBy: CarbsEntry.local,
                    isFPU: false,
                    fpuID: fat > 0 || protein > 0 ? UUID().uuidString : nil
                )]
                try await carbsStorage.storeCarbs(carbsToStore, areFetchedFromRemote: false)
                info(.treatments, "Meal saved: carbs \(carbs) g, fat \(fat) g, protein \(protein) g")

                // only perform determine basal sync if the user doesn't use the pump bolus, otherwise the enact bolus func in the APSManger does a sync
                if amount <= 0 {
                    await MainActor.run {
                        self.isAwaitingDeterminationResult = true
                    }
                    try await apsManager.determineBasalSync()
                }
            } catch {
                warning(.treatments, "Saving meal failed", error: error)
            }
        }

        // MARK: - Presets

        func deletePreset() {
            if selection != nil {
                viewContext.delete(selection!)

                do {
                    guard viewContext.hasChanges else { return }
                    try viewContext.save()
                } catch {
                    warning(.treatments, "Deleting meal preset failed", error: error)
                }
                carbs = 0
                fat = 0
                protein = 0
            }
            selection = nil
        }

        func removePresetFromNewMeal() {
            let a = summation.firstIndex(where: { $0 == selection?.dish! })
            if a != nil, summation[a ?? 0] != "" {
                summation.remove(at: a!)
            }
        }

        func addPresetToNewMeal() {
            if let selection = selection, let dish = selection.dish {
                summation.append(dish)
            }
        }

        func addNewPresetToWaitersNotepad(_ dish: String) {
            summation.append(dish)
        }

        func addToSummation() {
            summation.append(selection?.dish ?? "")
        }
    }
}

extension Treatments.StateModel: DeterminationObserver, BolusFailureObserver {
    func determinationDidUpdate(_: Determination) {
        guard isActive else { return }

        DispatchQueue.main.async {
            self.isAwaitingDeterminationResult = false
            if self.addButtonPressed {
                self.hideModal()
            }
        }
    }

    func bolusDidFail() {
        DispatchQueue.main.async {
            // A dismissed instance may still observe until dealloc — don't hide an unrelated modal.
            guard self.isActive else { return }
            self.isAwaitingDeterminationResult = false
            if self.addButtonPressed {
                self.hideModal()
            }
        }
    }
}

// MARK: - Setup Glucose, Determinations and Last Bolus

extension Treatments.StateModel {
    // MARK: - Glucose Controller

    @MainActor func setupGlucoseController() {
        glucoseControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateGlucoseFromController()
            }
        }

        do {
            try glucoseController.performFetch()
            updateGlucoseFromController()
        } catch {
            warning(.bolus, "Fetching glucose for bolus screen failed", error: error)
        }
    }

    @MainActor private func updateGlucoseFromController() {
        guard let objects = glucoseController.fetchedObjects else { return }

        // Store all objects for the forecast graph
        glucoseFromPersistence = objects

        // Always use the most recent reading for current glucose
        let lastGlucose = objects.first?.glucose ?? 0

        // Filter for readings less than 20 minutes old
        let twentyMinutesAgo = Date().addingTimeInterval(-20 * 60)
        let recentObjects = objects.filter {
            guard let date = $0.date else { return false }
            return date > twentyMinutesAgo
        }

        // Calculate delta using newest and oldest readings within 20-minute window
        let delta: Decimal
        if let newestInWindow = recentObjects.first?.glucose, let oldestInWindow = recentObjects.last?.glucose {
            // Newest is at index 0, oldest is at the last index
            delta = Decimal(newestInWindow) - Decimal(oldestInWindow)
        } else {
            // Not enough data points in the window
            delta = 0
        }

        currentBG = Decimal(lastGlucose)
        deltaBG = delta
    }

    // MARK: - Determination Controller

    @MainActor func setupDeterminationController() {
        determinationControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateDeterminationFromController()
                self.scheduleInsulinAndForecastUpdate()
            }
        }

        do {
            try determinationController.performFetch()
            updateDeterminationFromController()
            scheduleInsulinAndForecastUpdate()
        } catch {
            warning(.bolus, "Fetching determination for bolus screen failed", error: error)
        }
    }

    /// Recomputes bolus recommendation and forecast; each new determination cancels the
    /// previous in-flight run so a superseded run cannot publish stale results.
    @MainActor private func scheduleInsulinAndForecastUpdate() {
        determinationUpdateTask?.cancel()
        determinationUpdateTask = Task { @MainActor in
            let insulinCalculated = await self.calculateInsulin()
            guard !Task.isCancelled else { return }
            self.insulinCalculated = insulinCalculated
            let forecastData = self.mapForecastsFromController()
            await self.updateForecasts(with: forecastData)
        }
    }

    @MainActor private func updateDeterminationFromController() {
        guard let objects = determinationController.fetchedObjects,
              let mostRecentDetermination = objects.first else { return }

        determination = objects

        // setup vars for bolus calculation
        insulinRequired = (mostRecentDetermination.insulinReq ?? 0) as Decimal
        evBG = (mostRecentDetermination.eventualBG ?? 0) as Decimal
        minPredBG = (mostRecentDetermination.minPredBGFromReason ?? 0) as Decimal
        lastLoopDate = apsManager.lastLoopDate as Date?
        target = (mostRecentDetermination.currentTarget ?? currentBGTarget as NSDecimalNumber) as Decimal
        isf = (mostRecentDetermination.insulinSensitivity ?? currentISF as NSDecimalNumber) as Decimal
        cob = mostRecentDetermination.cob as Int16
        iob = (mostRecentDetermination.iob ?? 0) as Decimal
        basal = (mostRecentDetermination.tempBasal ?? 0) as Decimal
        carbRatio = (mostRecentDetermination.carbRatio ?? currentCarbRatio as NSDecimalNumber) as Decimal
    }

    @MainActor private func mapForecastsFromController() -> Determination? {
        guard let determinationObject = determinationController.fetchedObjects?.first else {
            return nil
        }

        let forecastsSet = determinationObject.forecasts ?? []
        let predictions = Predictions(
            iob: forecastsSet.extractValues(for: "iob"),
            zt: forecastsSet.extractValues(for: "zt"),
            cob: forecastsSet.extractValues(for: "cob"),
            uam: forecastsSet.extractValues(for: "uam")
        )

        return Determination(
            id: UUID(),
            reason: "",
            units: 0,
            insulinReq: 0,
            sensitivityRatio: 0,
            rate: 0,
            duration: 0,
            iob: 0,
            cob: 0,
            predictions: predictions.isEmpty ? nil : predictions,
            carbsReq: 0,
            temp: nil,
            reservoir: 0,
            carbRatio: 0,
            received: false
        )
    }
}

extension Treatments.StateModel {
    @MainActor func updateForecasts(with forecastData: Determination? = nil) async {
        guard isActive else { return }

        if let forecastData = forecastData {
            simulatedDetermination = forecastData
            debug(.bolus, "Forecast taken from latest determination, min predicted BG \(minPredBG) mg/dL")
        } else {
            let simulated = await Task { [self] in
                await apsManager.simulateDetermineBasal(
                    simulatedCarbsAmount: carbs,
                    simulatedBolusAmount: amount,
                    simulatedCarbsDate: date,
                    simulatedInsulinType: isAfrezzaEntry ? InsulinType.afrezza.identifier : nil
                )
            }.value

            // Stale minPredBG/cob from a superseded run would feed the next bolus calculation.
            guard !Task.isCancelled else { return }
            simulatedDetermination = simulated

            // Update evBG and minPredBG from simulated determination
            if let simDetermination = simulated {
                evBG = Decimal(simDetermination.eventualBG ?? 0)
                minPredBG = simDetermination.minPredBGFromReason ?? 0
                debug(.bolus, "Forecast simulated, min predicted BG \(minPredBG) mg/dL")
            }
        }

        predictionsForChart = simulatedDetermination?.predictions

        let nonEmptyArrays = [
            predictionsForChart?.iob,
            predictionsForChart?.zt,
            predictionsForChart?.cob,
            predictionsForChart?.uam
        ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }

        guard !nonEmptyArrays.isEmpty else {
            minForecast = []
            maxForecast = []
            return
        }

        minCount = max(12, nonEmptyArrays.map(\.count).min() ?? 0)
        guard minCount > 0 else { return }

        async let minForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.min() ?? 0
            }
        }.value

        async let maxForecastResult = Task {
            await (0 ..< self.minCount).map { index in
                nonEmptyArrays.compactMap { $0.indices.contains(index) ? $0[index] : nil }.max() ?? 0
            }
        }.value

        let minResult = await minForecastResult
        let maxResult = await maxForecastResult

        guard !Task.isCancelled else { return }

        minForecast = minResult
        maxForecast = maxResult
    }
}

private extension Predictions {
    var isEmpty: Bool {
        iob == nil && zt == nil && cob == nil && uam == nil
    }
}

// MARK: - Last Pump Bolus

extension Treatments.StateModel {
    /// Mirrors `HomeStateModel`'s last-bolus controller so the in-progress visualizer can show the
    /// running pump-bolus's amount as the denominator (not the user's pending entry).
    /// Filters out external boluses via `NSPredicate.lastPumpBolus`.
    @MainActor func setupLastBolusController() {
        lastBolusControllerDelegate.onContentChange = { [weak self] in
            Task { @MainActor in
                guard let self, self.isActive else { return }
                self.updateLastBolusFromController()
            }
        }

        do {
            try lastBolusController.performFetch()
            updateLastBolusFromController()
        } catch {
            warning(.bolus, "Fetching last bolus for bolus screen failed", error: error)
        }
    }

    @MainActor private func updateLastBolusFromController() {
        lastPumpBolus = lastBolusController.fetchedObjects?.first
    }
}

private extension Set where Element == Forecast {
    /// Extracts the sorted forecast values for a given prediction type (iob/zt/cob/uam).
    func extractValues(for type: String) -> [Int]? {
        let values = first { $0.type == type }?
            .forecastValuesArray
            .map { Int($0.value) }
        return (values?.isEmpty ?? true) ? nil : values
    }
}
