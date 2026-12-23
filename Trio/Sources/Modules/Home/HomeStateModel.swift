import AccuChekKit
import Combine
import CoreData
import EversenseKit
import Foundation
import G6SensorKit
import G7SensorKit
import LibreLoop
import LibreTransmitter
import LoopKit
import LoopKitUI
import Observation
import SwiftDate
import SwiftUI
import SyaiKit

extension Home {
    @Observable final class StateModel: BaseStateModel<Provider> {
        @ObservationIgnored @Injected() var broadcaster: Broadcaster!
        @ObservationIgnored @Injected() var apsManager: APSManager!
        @ObservationIgnored @Injected() var pluginCGMManager: PluginManager!
        @ObservationIgnored @Injected() var fetchGlucoseManager: FetchGlucoseManager!
        @ObservationIgnored @Injected() var nightscoutManager: NightscoutManager!
        @ObservationIgnored @Injected() var tidepoolManager: TidepoolManager!
        @ObservationIgnored @Injected() var determinationStorage: DeterminationStorage!
        @ObservationIgnored @Injected() var glucoseStorage: GlucoseStorage!
        @ObservationIgnored @Injected() var carbsStorage: CarbsStorage!
        @ObservationIgnored @Injected() var tempTargetStorage: TempTargetsStorage!
        @ObservationIgnored @Injected() var overrideStorage: OverrideStorage!
        @ObservationIgnored @Injected() var bluetoothManager: BluetoothStateManager!
        @ObservationIgnored @Injected() var therapyProfileManager: TherapyProfileManager!
        @ObservationIgnored @Injected() var iobService: IOBService!
        @ObservationIgnored @Injected() var mealTimeReminderService: MealTimeReminderService!
        @ObservationIgnored @Injected() var fileStorage: FileStorage!
        @ObservationIgnored @Injected() var unlockmanager: UnlockManager!

        var cgmStateModel: CGMSettings.StateModel {
            CGMSettings.StateModel.shared
        }

        @MainActor var pendingMealTimeReminder: PendingMealTimeReminder? {
            guard resolver != nil else { return nil }
            return mealTimeReminderService.pendingReminder
        }

        @MainActor func cancelMealTimeReminder() {
            guard resolver != nil else { return }
            mealTimeReminderService.cancelPendingReminders()
        }

        private let timer = DispatchTimer(timeInterval: 30)
        private(set) var filteredHours = 24
        var startMarker = Date(timeIntervalSinceNow: -MainChartHelper.Config.chartHistorySeconds)
        /// Span of history the chart arrays are fetched over; grows once to
        /// `maxChartHistorySeconds` when the user pans near the domain start.
        var endMarker = Date(timeIntervalSinceNow: TimeInterval(hours: 3))
        var manualGlucose: [BloodGlucose] = []
        var recentGlucose: BloodGlucose?
        var maxBasal: Decimal = 2
        var basalProfile: [BasalProfileEntry] = []
        var bgTargets = BGTargets(from: OpenAPS.defaults(for: OpenAPS.Settings.bgTargets))
            ?? BGTargets(units: .mgdL, userPreferredUnits: .mgdL, targets: [])
        var targetProfiles: [TargetProfile] = []
        var timerDate = Date()
        var alarmsSnoozeUntil: Date = UserDefaults.standard
            .object(forKey: "UserNotificationsManager.snoozeUntilDate") as? Date ?? .distantPast
        var dosingMode: DosingMode = .open
        var isLooping = false
        var statusTitle = ""
        var lastLoopDate: Date = .distantPast
        var battery: Battery?
        var reservoir: Decimal?
        var pumpName = ""
        var pumpExpiresAtDate: Date?
        var pumpActivatedAtDate: Date?
        var highTTraisesSens: Bool = false
        var lowTTlowersSens: Bool = false
        var isExerciseModeActive: Bool = false
        var settingHalfBasalTarget: Decimal = 160
        var percentage: Int = 100
        var shouldDisplayPumpSetupSheet = false
        var showPumpSetupUnavailable = false
        var shouldDisplayCGMSetupSheet = false
        var errorMessage: String?
        var errorDate: Date?
        var bolusProgress: Decimal?
        var eventualBG: Int?
        var units: GlucoseUnits = .mgdL
        var pumpDisplayState: PumpDisplayState?
        var alarm: GlucoseAlarm?
        var manualTempBasal = false
        /// Nil while Default is the only profile.
        var activeTherapyProfileName: String?
        var isSmoothingEnabled = false
        var maxIOB: Decimal = 0.0
        var currentIOB: Decimal = 0.0
        var iobProjection: [ProjectionPoint] = []
        var cobProjection: [ProjectionPoint] = []
        var autosensMax: Decimal = 1.2
        var lowGlucose: Decimal = 70
        var highGlucose: Decimal = 180
        var currentGlucoseTarget: Decimal = 100
        var glucoseColorScheme: GlucoseColorScheme = .staticColor
        var eA1cDisplayUnit: EstimatedA1cDisplayUnit = .percent
        var displayXgridLines: Bool = false
        var displayYgridLines: Bool = false
        var thresholdLines: Bool = false
        var bolusDisplayThreshold: BolusDisplayThreshold = .allUnits
        var hours: Int16 = 6
        var totalBolus: Decimal = 0
        var isLoopStatusPresented: Bool = false
        var isLegendPresented: Bool = false
        var roundedTotalBolus: String = ""
        var selectedTab: Int = 0
        var waitForSuggestion: Bool = false
        var glucoseFromPersistence: [GlucoseStored] = []
        var latestTwoGlucoseValues: [GlucoseStored] = []
        var carbsFromPersistence: [CarbEntryStored] = []
        var fpusFromPersistence: [CarbEntryStored] = []
        var determinationsFromPersistence: [OrefDetermination] = []
        var enactedAndNonEnactedDeterminations: [OrefDetermination] = []
        var fetchedTDDs: [TDD] = []
        var homeStatsPanelRange: HomeStatsPanelRange = .today
        /// Stats panel figures for ranges longer than the chart's glucose window, tagged with
        /// the range they were computed for; see `refreshExtendedStatsPanel(force:)`.
        var extendedStatsPanel: (range: HomeStatsPanelRange, stats: HomeStatsPanelStats)?
        var insulinFromPersistence: [PumpEventStored] = []
        var tempBasals: [PumpEventStored] = []
        var suspendAndResumeEvents: [PumpEventStored] = []
        var batteryFromPersistence: [OpenAPS_Battery] = []
        var bolusStatus: BolusStatus = .noBolus
        var lastPumpBolus: PumpEventStored?
        var overrides: [OverrideStored] = []
        var overrideRunStored: [OverrideRunStored] = []
        var tempTargetStored: [TempTargetStored] = []
        var tempTargetRunStored: [TempTargetRunStored] = []
        var isOverrideCancelled: Bool = false
        var preprocessedData: [(id: UUID, forecast: Forecast, forecastValue: ForecastValue)] = []
        var pumpStatusHighlightMessage: String?
        var pumpStatusBadgeImage: UIImage?
        var pumpStatusBadgeColor: Color?
        var tidepoolLoginRequired = false
        var cgmAvailable: Bool = false
        var cgmDisplayState: CgmDisplayState?
        var cgmProgressHighlight: DeviceLifecycleProgress?
        var cgmSensorExpiresAt: Date?
        var cgmWarmupEndsAt: Date?
        var listOfCGM: [CGMModel] = []
        var cgmCurrent = cgmDefaultModel
        var pumpInitialSettings = PumpConfig.PumpInitialSettings.default
        var shouldRunDeleteOnSettingsChange = true

        /// Newest CGM reading. `glucoseFromPersistence` is ascending, so the last entry is the newest.
        var lastGlucoseDate: Date? { glucoseFromPersistence.last?.date }

        /// Last time the pump reported status; the battery row is restamped on every status update.
        var lastPumpCommsDate: Date? { batteryFromPersistence.first?.date }

        /// A device has stopped reporting: the pump raised a status highlight, or readings have dried up.
        var hasDeviceIssue: Bool {
            if pumpStatusHighlightMessage != nil { return true }
            return timerDate.timeIntervalSince(lastGlucoseDate ?? .distantPast) > MultiUsePanelState.cgmStaleAfter
        }

        /// What the pump is delivering right now.
        var activeBasalDelivery: ScheduledBasalInference.Delivery? {
            // no pump, no delivery to report
            guard !pumpName.isEmpty else { return nil }

            // the tick only drives re-evaluation; the real clock decides
            let now = max(timerDate, Date())

            return ScheduledBasalInference.delivery(
                events: tempBasals.map { event in
                    let start = event.timestamp ?? .distantPast
                    // stored duration is whole minutes, rounded
                    let end = event.tempBasal?.endDate
                        ?? start.addingTimeInterval(Double(event.tempBasal?.duration ?? 0) * 60)
                    return ScheduledBasalInference.BasalEvent(
                        start: start,
                        end: end,
                        rate: event.tempBasal?.rate?.decimalValue ?? 0,
                        isScheduled: event.tempBasal?.isScheduledBasal ?? false
                    )
                },
                suspensions: suspendAndResumeEvents.compactMap { event in
                    event.timestamp.map { ($0, event.type == EventType.pumpSuspend.rawValue) }
                },
                profile: basalProfile,
                now: now
            )
        }

        var showCarbsRequiredBadge: Bool = true
        var enableQuickPickTreatments: Bool = false
        var quickPickBolusSuggestions: [Decimal] = []
        var quickPickCarbSuggestions: [Decimal] = []
        private(set) var setupPumpEntry: PumpCatalogEntry?
        var minForecast: [Int] = []
        var maxForecast: [Int] = []
        var minCount: Int = 12 // count of Forecasts drawn in 5 min distances, i.e. 12 means a min of 1 hour
        var forecastDisplayType: ForecastDisplayType = .cone

        var minYAxisValue: Decimal = 39
        var maxYAxisValue: Decimal = 200

        var minValueCobChart: Decimal = 0
        var maxValueCobChart: Decimal = 20

        var minValueIobChart: Decimal = 0
        var maxValueIobChart: Decimal = 5

        let viewContext = CoreDataStack.shared.persistentContainer.viewContext

        // MARK: - NSFetchedResultsControllers

        //
        // Each Core Data backed array on this state model is driven by an NSFetchedResultsController
        // bound to the viewContext. The controllers keep their `fetchedObjects` continuously in sync
        // with the viewContext (which in turn is fed by the persistent history merge in CoreDataStack)
        // and notify us via their delegate's `onContentChange` closure. This replaces the previous
        // hand-rolled `changedObjectsOnManagedObjectContextDidSavePublisher` + re-fetch approach.

        @ObservationIgnored let glucoseControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var glucoseController: NSFetchedResultsController<GlucoseStored> = {
            let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: true)]
            request.predicate = NSPredicate.glucose(since: chartHistoryStartDate)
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

        @ObservationIgnored let carbsControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var carbsController: NSFetchedResultsController<CarbEntryStored> = {
            let request = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \CarbEntryStored.date, ascending: false)]
            request.predicate = NSPredicate.carbsForChart(since: chartHistoryStartDate)
            request.fetchBatchSize = 5
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = carbsControllerDelegate
            return controller
        }()

        @ObservationIgnored let fpuControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var fpuController: NSFetchedResultsController<CarbEntryStored> = {
            let request = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \CarbEntryStored.date, ascending: false)]
            request.predicate = NSPredicate.fpusForChart(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = fpuControllerDelegate
            return controller
        }()

        @ObservationIgnored let enactedDeterminationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var enactedDeterminationController: NSFetchedResultsController<OrefDetermination> =
            {
                let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
                request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
                request.predicate = NSPredicate.enactedDetermination
                request.fetchLimit = 1
                let controller = NSFetchedResultsController(
                    fetchRequest: request,
                    managedObjectContext: viewContext,
                    sectionNameKeyPath: nil,
                    cacheName: nil
                )
                controller.delegate = enactedDeterminationControllerDelegate
                return controller
            }()

        @ObservationIgnored let determinationControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var determinationController: NSFetchedResultsController<OrefDetermination> = {
            let request = NSFetchRequest<OrefDetermination>(entityName: "OrefDetermination")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OrefDetermination.deliverAt, ascending: false)]
            request.predicate = NSPredicate.determinationsForCobIobCharts(since: chartHistoryStartDate)
            request.fetchBatchSize = 50
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = determinationControllerDelegate
            return controller
        }()

        @ObservationIgnored let insulinControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var insulinController: NSFetchedResultsController<PumpEventStored> = {
            let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: true)]
            request.predicate = NSPredicate.pumpHistory(since: chartHistoryStartDate)
            request.fetchBatchSize = 30
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = insulinControllerDelegate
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

        @ObservationIgnored let overrideControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var overrideController: NSFetchedResultsController<OverrideStored> = {
            let request = NSFetchRequest<OverrideStored>(entityName: "OverrideStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideStored.date, ascending: false)]
            request.predicate = NSPredicate.lastActiveOverride
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = overrideControllerDelegate
            return controller
        }()

        @ObservationIgnored let overrideRunControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var overrideRunController: NSFetchedResultsController<OverrideRunStored> = {
            let request = NSFetchRequest<OverrideRunStored>(entityName: "OverrideRunStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideRunStored.startDate, ascending: false)]
            request.predicate = NSPredicate.predicateForStartDate(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = overrideRunControllerDelegate
            return controller
        }()

        @ObservationIgnored let tempTargetControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tempTargetController: NSFetchedResultsController<TempTargetStored> = {
            let request = NSFetchRequest<TempTargetStored>(entityName: "TempTargetStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetStored.date, ascending: false)]
            request.predicate = NSPredicate.tempTargetsForMainChart(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tempTargetControllerDelegate
            return controller
        }()

        @ObservationIgnored let tempTargetRunControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tempTargetRunController: NSFetchedResultsController<TempTargetRunStored> = {
            let request = NSFetchRequest<TempTargetRunStored>(entityName: "TempTargetRunStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetRunStored.startDate, ascending: false)]
            request.predicate = NSPredicate.predicateForStartDate(since: chartHistoryStartDate)
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tempTargetRunControllerDelegate
            return controller
        }()

        @ObservationIgnored let batteryControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var batteryController: NSFetchedResultsController<OpenAPS_Battery> = {
            let request = NSFetchRequest<OpenAPS_Battery>(entityName: "OpenAPS_Battery")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \OpenAPS_Battery.date, ascending: false)]
            request.predicate = NSPredicate.predicateFor30MinAgo
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = batteryControllerDelegate
            return controller
        }()

        @ObservationIgnored let tddControllerDelegate = FetchedResultsControllerDelegate()
        @ObservationIgnored private(set) lazy var tddController: NSFetchedResultsController<TDDStored> = {
            let request = NSFetchRequest<TDDStored>(entityName: "TDDStored")
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TDDStored.date, ascending: false)]
            request.predicate = NSPredicate.predicateForOneDayAgo
            request.fetchLimit = 1
            let controller = NSFetchedResultsController(
                fetchRequest: request,
                managedObjectContext: viewContext,
                sectionNameKeyPath: nil,
                cacheName: nil
            )
            controller.delegate = tddControllerDelegate
            return controller
        }()

        // MARK: - Fetch window re-anchoring

        //
        // Window predicates freeze their anchor at build time, so the unbounded controllers
        // are re-anchored to "now" on foreground. fetchLimit-1 and override controllers keep
        // the launch anchor on purpose; temp targets must re-anchor ("date >= now" disjunct).

        /// Called on `willEnterForegroundNotification`; idempotent at launch.
        @MainActor func reanchorFetchWindows() {
            reanchor(glucoseController, with: NSPredicate.glucose(since: chartHistoryStartDate)) {
                self.updateGlucoseFromController()
                // Re-sync the chart domain even if no new reading arrived while backgrounded.
                self.updateStartEndMarkers()
            }
            reanchor(carbsController, with: NSPredicate.carbsForChart(since: chartHistoryStartDate)) {
                self.updateCarbsFromController() }
            reanchor(fpuController, with: NSPredicate.fpusForChart(since: chartHistoryStartDate)) {
                self.updateFPUsFromController() }
            reanchor(determinationController, with: NSPredicate.determinationsForCobIobCharts(since: chartHistoryStartDate)) {
                self.updateDeterminationsFromController()
            }
            reanchor(insulinController, with: NSPredicate.pumpHistory(since: chartHistoryStartDate)) {
                self.updateInsulinFromController() }
            reanchor(overrideRunController, with: NSPredicate.predicateForStartDate(since: chartHistoryStartDate)) {
                self.updateOverrideRunsFromController()
            }
            reanchor(tempTargetController, with: NSPredicate.tempTargetsForMainChart(since: chartHistoryStartDate)) {
                self.updateTempTargetsFromController()
            }
            reanchor(tempTargetRunController, with: NSPredicate.predicateForStartDate(since: chartHistoryStartDate)) {
                self.updateTempTargetRunsFromController()
            }
            reanchor(batteryController, with: NSPredicate.predicateFor30MinAgo) { self.updateBatteryFromController() }
        }

        @MainActor private func reanchor<T: NSFetchRequestResult>(
            _ controller: NSFetchedResultsController<T>,
            with predicate: NSPredicate,
            republish: () -> Void
        ) {
            controller.fetchRequest.predicate = predicate
            do {
                try controller.performFetch()
                republish()
            } catch {
                warning(.ui, "Moving home fetch window for \(T.self) failed", error: error)
            }
        }

        private var subscriptions = Set<AnyCancellable>()

        /// Debounces the forecast recompute — the most expensive `onContentChange` callback,
        /// which a manual re-determine fires twice in quick succession.
        @ObservationIgnored var forecastUpdateTask: Task<Void, Never>?

        /// In-flight fetch for `extendedStatsPanel`; a newer refresh cancels it so results land in order.
        @ObservationIgnored var extendedStatsPanelTask: Task<Void, Never>?
        @ObservationIgnored var extendedStatsPanelRefreshedAt: Date?

        typealias PumpEvent = PumpEventStored.EventType

        override init() {
            super.init()
        }

        override func subscribe() {
            registerSubscribers()

            // Parallelize Setup functions
            setupHomeViewConcurrently()
        }

        private func setupHomeViewConcurrently() {
            Task {
                // We need to initialize settings and observers first
                await self.setupSettings()
                await self.setupPumpSettings()
                await self.setupCGMSettings()
                self.registerObservers()
                // After registering, so a change made meanwhile is not missed. This task is not on
                // the main actor, and SwiftUI reads the name on the main thread.
                await self.updateActiveTherapyProfileName()

                // Set up the NSFetchedResultsControllers. These are bound to the viewContext,
                // so `performFetch` and the initial population must run on the main actor.
                await self.setupGlucoseController()
                await self.setupCarbsController()
                await self.setupFPUController()
                await self.setupEnactedDeterminationController()
                await self.setupDeterminationController()
                await self.setupInsulinController()
                await self.setupLastBolusController()
                await self.setupOverrideController()
                await self.setupOverrideRunController()
                await self.setupTempTargetController()
                await self.setupTempTargetRunController()
                await self.setupBatteryController()
                await self.setupTDDController()

                // The rest can be initialized concurrently
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await self.setupBasalProfile()
                    }
                    group.addTask {
                        await self.setupGlucoseTargets()
                    }
                    group.addTask {
                        self.setupReservoir()
                    }
                    group.addTask {
                        self.iobService.updateIOB()
                    }
                }
            }
        }

        private func registerSubscribers() {
            iobService.iobPublisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.currentIOB = self.iobService.currentIOB ?? 0
                    self.iobProjection = self.iobService.iobProjection.compactMap { entry in
                        entry.time.map { ProjectionPoint(date: $0, value: NSDecimalNumber(decimal: entry.iob).doubleValue) }
                    }
                }
                .store(in: &subscriptions)

            // core-data-fixes drives Core Data updates via NSFetchedResultsController delegates,
            // so dev's glucose/carbs updatePublisher sinks and the coreDataPublisher-based
            // registerHandlers() are obsolete here. Only the bolus-status subscription (a genuinely
            // new feature, consumed by HomeRootView) is carried over, wired in our subscriber style.
            provider.deviceManager.bolusTrigger
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusStatus, on: self)
                .store(in: &subscriptions)
        }

        /// Main actor because SwiftUI reads `activeTherapyProfileName` while drawing the chart.
        @MainActor func updateActiveTherapyProfileName() {
            activeTherapyProfileName = therapyProfileManager.profiles().count > 1 ? therapyProfileManager.activeProfileName : nil
        }

        private func registerObservers() {
            broadcaster.register(TherapyProfilesObserver.self, observer: self)
            broadcaster.register(DeterminationObserver.self, observer: self)
            broadcaster.register(SettingsObserver.self, observer: self)
            broadcaster.register(PreferencesObserver.self, observer: self)
            broadcaster.register(PumpSettingsObserver.self, observer: self)
            broadcaster.register(BasalProfileObserver.self, observer: self)
            broadcaster.register(BGTargetsObserver.self, observer: self)
            broadcaster.register(PumpReservoirObserver.self, observer: self)
            broadcaster.register(PumpDeactivatedObserver.self, observer: self)
            broadcaster.register(SnoozeObserver.self, observer: self)

            timer.eventHandler = { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.timerDate = Date()
                    // pump status is not observable; a status-only change writes no event
                    if self.manualTempBasal != self.apsManager.isManualTempBasal {
                        self.manualTempBasal = self.apsManager.isManualTempBasal
                    }
                    // The publisher only re-emits on state changes; re-pull
                    // so the arc + countdowns + status text advance during
                    // warmup / stabilizing / expiry. Simulator has no
                    // CGMManager, so fall back to reading its synthetic
                    // lifecycle / highlight so the bobble sees the same
                    // data shape a real CGM would deliver. Other non-manager
                    // sources publish their own state through `GlucoseSource`.
                    let manager = self.fetchGlucoseManager.cgmManager
                    let source = self.fetchGlucoseManager.glucoseSource
                    // Recalculate bridge countdowns and freshness without another glucose fetch.
                    (source as? AppGroupSource)?.refreshCGMStatus(at: self.timerDate)
                    let progress: DeviceLifecycleProgress?
                    let displayState: CgmDisplayState?
                    if let manager {
                        progress = manager.cgmLifecycleProgress
                        displayState = manager.cgmStatusHighlight.map {
                            CgmDisplayState(
                                localizedMessage: $0.localizedMessage,
                                imageName: $0.imageName,
                                status: CgmDisplayStatus.from($0.state)
                            )
                        }
                    } else if let sim = source as? GlucoseSimulatorSource {
                        progress = sim.cgmLifecycleProgress
                        displayState = sim.cgmStatusHighlight.map {
                            CgmDisplayState(
                                localizedMessage: $0.localizedMessage,
                                imageName: $0.imageName,
                                status: CgmDisplayStatus.from($0.state)
                            )
                        }
                    } else {
                        progress = source?.cgmProgressHighlight.value
                        displayState = source?.cgmDisplayState.value
                    }
                    self.cgmProgressHighlight = progress
                    self.cgmDisplayState = displayState
                    self.cgmSensorExpiresAt = Self.resolveSensorExpiresAt(
                        manager: manager,
                        glucoseSource: source
                    )
                    self.cgmWarmupEndsAt = Self.resolveWarmupEndsAt(manager: manager, glucoseSource: source)
                }
            }
            timer.resume()

            Foundation.NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
                .sink { [weak self] _ in
                    Task { @MainActor in
                        (self?.fetchGlucoseManager.glucoseSource as? AppGroupSource)?.refreshCGMStatus()
                        self?.reanchorFetchWindows()
                    }
                }
                .store(in: &lifetime)

            fetchGlucoseManager.cgmDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.cgmDisplayState = state }
                .store(in: &lifetime)
            fetchGlucoseManager.cgmProgressHighlight
                .receive(on: DispatchQueue.main)
                .sink { [weak self] progress in
                    guard let self else { return }
                    self.cgmProgressHighlight = progress
                    self.cgmSensorExpiresAt = Self.resolveSensorExpiresAt(
                        manager: self.fetchGlucoseManager.cgmManager,
                        glucoseSource: self.fetchGlucoseManager.glucoseSource
                    )
                    self.cgmWarmupEndsAt = Self.resolveWarmupEndsAt(
                        manager: self.fetchGlucoseManager.cgmManager,
                        glucoseSource: self.fetchGlucoseManager.glucoseSource
                    )
                }
                .store(in: &lifetime)

            apsManager.isLooping
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.isLooping, on: self)
                .store(in: &lifetime)

            apsManager.lastLoopDateSubject
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.lastLoopDate, on: self)
                .store(in: &lifetime)

            tidepoolManager.tidepoolLoginRequired
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.tidepoolLoginRequired, on: self)
                .store(in: &lifetime)

            apsManager.pumpName
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpName, on: self)
                .store(in: &lifetime)

            apsManager.pumpExpiresAtDate
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpExpiresAtDate, on: self)
                .store(in: &lifetime)

            apsManager.pumpActivatedAtDate
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.pumpActivatedAtDate, on: self)
                .store(in: &lifetime)

            apsManager.lastError
                .receive(on: DispatchQueue.main)
                .map { [weak self] error in
                    self?.errorDate = error == nil ? nil : Date()
                    return error?.localizedDescription
                }
                .weakAssign(to: \.errorMessage, on: self)
                .store(in: &lifetime)

            apsManager.bolusProgress
                .receive(on: DispatchQueue.main)
                .weakAssign(to: \.bolusProgress, on: self)
                .store(in: &lifetime)

            apsManager.pumpDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in
                    guard let self = self else { return }
                    self.pumpDisplayState = state
                    if state == nil {
                        self.reservoir = nil
                        self.battery = nil
                        self.pumpName = ""
                        self.pumpExpiresAtDate = nil
                        self.shouldDisplayPumpSetupSheet = false
                    } else {
                        self.setupReservoir()
                        self.displayPumpStatusHighlightMessage()
                        self.displayPumpStatusBadge()
                        self.setupBatteryArray()
                    }
                }
                .store(in: &lifetime)
        }

        private enum SettingType {
            case basal
            case carbRatio
            case bgTarget
            case isf
        }

        @MainActor private func setupSettings() async {
            units = settingsManager.settings.units
            dosingMode = settingsManager.settings.dosingMode
            lastLoopDate = apsManager.lastLoopDate
            alarm = provider.glucoseStorage.alarm
            manualTempBasal = apsManager.isManualTempBasal
            isSmoothingEnabled = settingsManager.settings.smoothGlucose
            glucoseColorScheme = settingsManager.settings.glucoseColorScheme
            autosensMax = settingsManager.preferences.autosensMax
            lowGlucose = settingsManager.settings.low
            highGlucose = settingsManager.settings.high
            eA1cDisplayUnit = settingsManager.settings.eA1cDisplayUnit
            displayXgridLines = settingsManager.settings.xGridLines
            displayYgridLines = settingsManager.settings.yGridLines
            bolusDisplayThreshold = settingsManager.settings.bolusDisplayThreshold
            thresholdLines = settingsManager.settings.rulerMarks
            showCarbsRequiredBadge = settingsManager.settings.showCarbsRequiredBadge
            enableQuickPickTreatments = settingsManager.settings.enableQuickPickTreatments
            forecastDisplayType = settingsManager.settings.forecastDisplayType
            isExerciseModeActive = settingsManager.preferences.exerciseMode
            highTTraisesSens = settingsManager.preferences.highTemptargetRaisesSensitivity
            lowTTlowersSens = settingsManager.preferences.lowTemptargetLowersSensitivity
            settingHalfBasalTarget = settingsManager.preferences.halfBasalExerciseTarget
            maxIOB = settingsManager.preferences.maxIOB
            homeStatsPanelRange = settingsManager.settings.homeStatsPanelRange
        }

        @MainActor private func setupCGMSettings() async {
            cgmAvailable = fetchGlucoseManager.cgmGlucoseSourceType != CGMType.none

            listOfCGM = DeviceCatalog.cgmModels

            switch settingsManager.settings.cgm {
            case .plugin:
                if let cgmPluginInfo = listOfCGM.first(where: { $0.id == settingsManager.settings.cgmPluginIdentifier }) {
                    cgmCurrent = CGMModel(
                        id: settingsManager.settings.cgmPluginIdentifier,
                        type: .plugin,
                        displayName: cgmPluginInfo.displayName,
                        subtitle: cgmPluginInfo.subtitle
                    )
                } else {
                    // no more type of plugin available - fallback to default
                    cgmCurrent = cgmDefaultModel
                }
            default:
                cgmCurrent = CGMModel(
                    id: settingsManager.settings.cgm.id,
                    type: settingsManager.settings.cgm,
                    displayName: settingsManager.settings.cgm.displayName,
                    subtitle: settingsManager.settings.cgm.subtitle
                )
            }
        }

        /// Reads the basal schedule as the setup opens, so the pump is set up with the rates in use. When they cannot
        /// be read, the setup does not open: the pump would be set up with other rates.
        func addPump(_ entry: PumpCatalogEntry) {
            do {
                pumpInitialSettings.basalSchedule = try provider.basalScheduleForPumpSetup()
            } catch {
                warning(.pump, "Pump setup not opened: the therapy settings could not be read", error: error)
                showPumpSetupUnavailable = true
                return
            }
            setupPumpEntry = entry
            shouldDisplayPumpSetupSheet = true
        }

        func addCGM(cgm: CGMModel) {
            cgmCurrent = cgm
            switch cgmCurrent.type {
            case .plugin:
                shouldDisplayCGMSetupSheet = true
            default:
                shouldDisplayCGMSetupSheet = true
                settingsManager.settings.cgm = cgmCurrent.type
                settingsManager.settings.cgmPluginIdentifier = ""
                fetchGlucoseManager.updateGlucoseSource(cgmGlucoseSourceType: cgmCurrent.type, cgmGlucosePluginId: cgmCurrent.id)
                broadcaster.notify(GlucoseObserver.self, on: .main) {
                    $0.glucoseDidUpdate([])
                }
            }
        }

        func deleteCGM() {
            fetchGlucoseManager.performOnCGMManagerQueue {
                // Call plugin functionality on the manager queue (or at least attempt to)
                Task {
                    await self.fetchGlucoseManager?.deleteGlucoseSource()

                    // UI updates go back to Main
                    await MainActor.run {
                        self.shouldDisplayCGMSetupSheet = false
                        self.broadcaster.notify(GlucoseObserver.self, on: .main) {
                            $0.glucoseDidUpdate([])
                        }
                    }
                }
            }
        }

        /// Display the eventual status message provided by the manager of the pump
        /// Only display if state is warning or critical message else return nil
        func displayPumpStatusHighlightMessage(_ didDeactivate: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let statusHighlight = self.provider.deviceManager.pumpManager?.pumpStatusHighlight,
                   statusHighlight.state == .warning || statusHighlight.state == .critical, !didDeactivate
                {
                    pumpStatusHighlightMessage = (statusHighlight.state == .warning ? "⚠️\n" : "‼️\n") + statusHighlight
                        .localizedMessage
                } else {
                    pumpStatusHighlightMessage = nil
                }
            }
        }

        func displayPumpStatusBadge(_ didDeactivate: Bool = false) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if let statusBadge = self.provider.deviceManager.pumpManager?.pumpStatusBadge,
                   let image = statusBadge.image, !didDeactivate
                {
                    pumpStatusBadgeImage = image
                    pumpStatusBadgeColor = statusBadge.state == .critical ? .critical : .warning

                } else {
                    pumpStatusBadgeImage = nil
                    pumpStatusBadgeColor = nil
                }
            }
        }

        func runLoop() {
            provider.heartbeatNow()
        }

        func showProgressView() {
            glucoseStorage
                .isGlucoseDataFresh(glucoseFromPersistence.first?.date) ? (waitForSuggestion = true) : (waitForSuggestion = false)
        }

        func cancelBolus() {
            Task {
                await apsManager.cancelBolus(nil)

                // perform determine basal sync, otherwise you have could end up with too much iob when opening the calculator again
                try await apsManager.determineBasalSync()
            }
        }

        private func setupPumpSettings() async {
            let settings = await provider.pumpSettings()
            await MainActor.run {
                self.maxBasal = settings.maxBasal
                self.pumpInitialSettings.maxBasalRateUnitsPerHour = Double(settings.maxBasal)
                self.pumpInitialSettings.maxBolusUnits = Double(settings.maxBolus)
            }
        }

        private func setupBasalProfile() async {
            let basalProfile = await provider.getBasalProfile()
            await MainActor.run {
                self.basalProfile = basalProfile

                if let schedule = BasalRateSchedule(
                    dailyItems: basalProfile
                        .map {
                            RepeatingScheduleValue(
                                startTime: TimeInterval($0.minutes * 60),
                                value: Double($0.rate).roundedDouble(toPlaces: 3)
                            ) }
                ) {
                    self.pumpInitialSettings.basalSchedule = schedule
                }
            }
        }

        func setupGlucoseTargets() async {
            let bgTargets = await provider.getBGTargets()
            let targetProfiles = processFetchedTargets(bgTargets, startMarker: startMarker)
            let currentTarget = bgTargets.currentTarget()
            await MainActor.run {
                self.bgTargets = bgTargets
                self.targetProfiles = targetProfiles
                if let currentTarget { self.currentGlucoseTarget = currentTarget }
            }
        }

        private func setupReservoir() {
            Task {
                let reservoir = await provider.pumpReservoir()
                await MainActor.run {
                    self.reservoir = reservoir
                }
            }
        }

        /// Sensor expiration for the home label. Prefers manager-reported
        /// dates; reverse-derives from `lifecycle.percentComplete` when not.
        /// `activatedAt` must be session start, not transmitter activation.
        private static func resolveSensorExpiresAt(
            manager: CGMManagerUI?,
            glucoseSource: GlucoseSource?
        ) -> Date? {
            if let sim = glucoseSource as? GlucoseSimulatorSource {
                return sim.simulatedSensorExpiresAt
            }
            if let source = glucoseSource as? AppGroupSource {
                return source.xDrip4iOSCGMState.value?.lifecycleEnd
            }

            switch manager {
            case let g7 as G7CGMManager:
                // Once a G7 enters grace period, `sensorExpiresAt` is in the past
                // and would collapse the bobble countdown to "<1m" while the arc
                // (driven by lifecycle.percentComplete against `sensorEndsAt`) is
                // still mid-progress. Fall back to `sensorEndsAt` so bobble and
                // arc agree, and the user sees grace-period time remaining.
                if let exp = g7.sensorExpiresAt, exp > Date.now {
                    return exp
                }
                return g7.sensorEndsAt ?? g7.sensorExpiresAt

            case let g6 as G6SensorKit.G6CGMManager:
                return g6.state.sensorExpirationDate

            case let libreTransmitter as LibreTransmitterManagerV3:
                return libreTransmitter.sensorInfoObservable.expiresAt

            case let libreLoop as LibreLoopCGMManager:
                if case let .active(remaining, _) = libreLoop.sensorLifecycle, remaining > 0 {
                    return Date().addingTimeInterval(remaining)
                }
                // Warmup / initializing / expired: no meaningful expiry yet.
                return nil

            case let eversense as EversenseCGMManager:
                return eversense.state.expiresAt

            case let accuChek as AccuChekCgmManager:
                return accuChek.state.cgmEndTime

            case let syai as SyaiCGMManager:
                return syai.sensorExpirationDate

            default:
                return nil
            }
        }

        /// Wall-clock end of the sensor's warmup window; `nil` when not warming up.
        /// Note: Libre 2 & Eversense do not emit/have warming up periods
        private static func resolveWarmupEndsAt(manager: CGMManagerUI?, glucoseSource: GlucoseSource?) -> Date? {
            if let source = glucoseSource as? AppGroupSource {
                let information = source.xDrip4iOSCGMState.value
                return information?.presentation(at: Date())?.isWarmingUp == true ? information?.sensor?.warmupEndsAt : nil
            }
            switch manager {
            case let g7 as G7CGMManager:
                guard let ends = g7.sensorFinishesWarmupAt, ends > Date.now else {
                    return nil
                }

                return ends

            case let g6 as G6SensorKit.G6CGMManager:
                guard let ends = g6.state.warmupEndDate, ends > Date.now else {
                    return nil
                }

                return ends

            case let libreLoop as LibreLoopCGMManager:
                if case let .warmup(_, remaining) = libreLoop.sensorLifecycle, remaining > 0 {
                    return Date.now.addingTimeInterval(remaining)
                }
                return nil

            case let accuChek as AccuChekCgmManager:
                if accuChek.state.calibrationPhase != .done, let warmupCompleted = accuChek.state.cgmWarmupCompleted {
                    return warmupCompleted
                }
                return nil

            case let syai as SyaiCGMManager:
                return syai.sensorWarmupEndDate

            default:
                return nil
            }
        }
    }
}

extension Home.StateModel:
    DeterminationObserver,
    SettingsObserver,
    PreferencesObserver,
    PumpSettingsObserver,
    BasalProfileObserver,
    BGTargetsObserver,
    PumpReservoirObserver,
    PumpDeactivatedObserver,
    SnoozeObserver,
    TherapyProfilesObserver
{
    @MainActor func snoozeDidChange(_ untilDate: Date) {
        alarmsSnoozeUntil = untilDate
    }

    func determinationDidUpdate(_: Determination) {
        waitForSuggestion = false
    }

    func settingsDidChange(_ settings: TrioSettings) {
        dosingMode = settings.dosingMode
        units = settingsManager.settings.units
        manualTempBasal = apsManager.isManualTempBasal
        isSmoothingEnabled = settingsManager.settings.smoothGlucose
        lowGlucose = settingsManager.settings.low
        highGlucose = settingsManager.settings.high
        Task {
            await setupGlucoseTargets()
        }
        eA1cDisplayUnit = settingsManager.settings.eA1cDisplayUnit
        glucoseColorScheme = settingsManager.settings.glucoseColorScheme
        displayXgridLines = settingsManager.settings.xGridLines
        displayYgridLines = settingsManager.settings.yGridLines
        thresholdLines = settingsManager.settings.rulerMarks
        bolusDisplayThreshold = settingsManager.settings.bolusDisplayThreshold
        showCarbsRequiredBadge = settingsManager.settings.showCarbsRequiredBadge
        enableQuickPickTreatments = settingsManager.settings.enableQuickPickTreatments
        forecastDisplayType = settingsManager.settings.forecastDisplayType
        homeStatsPanelRange = settingsManager.settings.homeStatsPanelRange
        // range, face or time-in-range type may have changed
        Task { @MainActor in
            refreshExtendedStatsPanel(force: true)
        }
        cgmAvailable = (fetchGlucoseManager.cgmGlucoseSourceType != CGMType.none)
        displayPumpStatusHighlightMessage()
        displayPumpStatusBadge()
        setupBatteryArray()
        Task {
            await setupCGMSettings()
        }
        if settingsManager.settings.cgm == .none, shouldRunDeleteOnSettingsChange {
            shouldRunDeleteOnSettingsChange = false
            cgmCurrent = cgmDefaultModel
            DispatchQueue.main.async {
                self.broadcaster.notify(GlucoseObserver.self, on: .main) {
                    $0.glucoseDidUpdate([])
                }
            }
        } else {
            shouldRunDeleteOnSettingsChange = true
        }
    }

    func preferencesDidChange(_: Preferences) {
        autosensMax = settingsManager.preferences.autosensMax
        settingHalfBasalTarget = settingsManager.preferences.halfBasalExerciseTarget
        highTTraisesSens = settingsManager.preferences.highTemptargetRaisesSensitivity
        isExerciseModeActive = settingsManager.preferences.exerciseMode
        lowTTlowersSens = settingsManager.preferences.lowTemptargetLowersSensitivity
        maxIOB = settingsManager.preferences.maxIOB
    }

    func pumpSettingsDidChange(_: PumpSettings) {
        Task {
            await setupPumpSettings()
            setupBatteryArray()
        }
    }

    func therapyProfilesDidChange() {
        // TherapyProfileManager notifies on the main queue.
        MainActor.assumeIsolated {
            updateActiveTherapyProfileName()
        }
    }

    func basalProfileDidChange(_: [BasalProfileEntry]) {
        Task {
            await setupBasalProfile()
        }
    }

    func bgTargetsDidChange(_: BGTargets) {
        Task {
            await setupGlucoseTargets()
        }
    }

    func pumpReservoirDidChange(_: Decimal?) {
        setupReservoir()
        displayPumpStatusHighlightMessage()
        displayPumpStatusBadge()
    }

    func pumpDeactivatedDidChange() {
        displayPumpStatusHighlightMessage(true)
        displayPumpStatusBadge(true)
        batteryFromPersistence = []
    }
}

extension Home.StateModel: PumpManagerOnboardingDelegate {
    func pumpManagerOnboarding(didCreatePumpManager pumpManager: PumpManagerUI) {
        provider.apsManager.pumpManager = pumpManager
        if let insulinType = pumpManager.status.insulinType {
            settingsManager.updateInsulinCurve(insulinType)
        }
    }

    func pumpManagerOnboarding(didOnboardPumpManager _: PumpManagerUI) {
        // nothing to do
    }

    func pumpManagerOnboarding(didPauseOnboarding _: PumpManagerUI) {
        // nothing to do
    }
}
