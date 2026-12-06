import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import SwiftDate
import Swinject
import UIKit

protocol FetchGlucoseManager: SourceInfoProvider {
    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String, newManager: CGMManagerUI?)
    func deleteGlucoseSource() async
    func removeCalibrations()
    func newGlucoseFromCgmManager(newGlucose: [BloodGlucose])
    /// Readings the watch read itself (Read on Apple Watch) that this phone's CGM missed.
    func newGlucoseFromWatch(_ readings: [BloodGlucose])
    /// When the phone's own CGM last delivered a reading, stored or not (the watch's copy may have come first).
    var newestOwnCGMReading: Date? { get }
    /// Notes to Nightscout a sensor state without reliable glucose, once per
    /// state; see `CGMSensorStateLog`. Call on every reading.
    func reportCGMSensorObservation(_ observation: CGMSensorObservation)
    func startCGMSensorSession(startedAt: Date)
    var glucoseSource: GlucoseSource? { get }
    var cgmManager: CGMManagerUI? { get }
    var cgmGlucoseSourceType: CGMType { get set }
    var cgmGlucosePluginId: String { get }
    var settingsManager: SettingsManager! { get }
    var shouldSyncToRemoteService: Bool { get }
    var cgmDisplayState: CurrentValueSubject<CgmDisplayState?, Never> { get }
    var xDrip4iOSCGMState: CurrentValueSubject<XDrip4iOSCGMState?, Never> { get }
    var cgmProgressHighlight: CurrentValueSubject<DeviceLifecycleProgress?, Never> { get }
    /// Routes CGMManager-issued alerts (sensor failure, signal loss, expiry,
    /// etc.) into the unified `TrioAlertManager` pipeline. Read by
    /// `PluginSource.issueAlert` / `retractAlert`.
    var trioAlertManager: TrioAlertManager! { get }
}

extension FetchGlucoseManager {
    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String) {
        updateGlucoseSource(cgmGlucoseSourceType: cgmGlucoseSourceType, cgmGlucosePluginId: cgmGlucosePluginId, newManager: nil)
    }
}

final class BaseFetchGlucoseManager: FetchGlucoseManager, Injectable {
    private let processQueue = DispatchQueue(label: "BaseGlucoseManager.processQueue")

    @Injected() var broadcaster: Broadcaster!
    @Injected() var glucoseStorage: GlucoseStorage!
    @Injected() var nightscoutManager: NightscoutManager!
    @Injected() var settingsManager: SettingsManager!
    @Injected() var healthKitManager: HealthKitManager!
    @Injected() var deviceDataManager: DeviceDataManager!
    @Injected() var pluginCGMManager: PluginManager!
    @Injected() var calibrationService: CalibrationService!
    @Injected() var trioAlertManager: TrioAlertManager!
    @Injected() private var deviceLogStore: DeviceLogStore!

    /// Guarded by `sensorStateLock`.
    @Persisted(key: "cgmSensorStateLog") private var sensorStateLog = CGMSensorStateLog()
    private let sensorStateLock = NSRecursiveLock()

    private var lifetime = Lifetime()
    private let timer = DispatchTimer(timeInterval: 1.minutes.timeInterval)
    var cgmGlucoseSourceType: CGMType = .none
    var cgmGlucosePluginId: String = ""
    var cgmManager: CGMManagerUI? {
        didSet {
            rawCGMManager = cgmManager?.rawValue
            UserDefaults.standard.clearLegacyCGMManagerRawValue()
        }
    }

    @PersistedProperty(key: "CGMManagerState") var rawCGMManager: CGMManager.RawValue?

    private lazy var simulatorSource = GlucoseSimulatorSource()

    /// Enforce mutual exclusion on calls to glucoseStoreAndHeartDecision
    private let glucoseStoreAndHeartLock = DispatchSemaphore(value: 1)

    var shouldSyncToRemoteService: Bool {
        guard let cgmManager = cgmManager else {
            return true
        }
        return cgmManager.shouldSyncToRemoteService
    }

    var shouldSmoothGlucose: Bool = false

    init(resolver: Resolver) {
        injectServices(resolver)
        // init at the start of the app
        cgmGlucoseSourceType = settingsManager.settings.cgm
        cgmGlucosePluginId = settingsManager.settings.cgmPluginIdentifier
        // load cgmManager
        updateGlucoseSource(
            cgmGlucoseSourceType: settingsManager.settings.cgm,
            cgmGlucosePluginId: settingsManager.settings.cgmPluginIdentifier
        )
        shouldSmoothGlucose = settingsManager.settings.smoothGlucose
        subscribe()
    }

    /// The function used to start the timer sync - Function of the variable defined in config
    private func subscribe() {
        timer.publisher
            .receive(on: processQueue)
            .flatMap { [self] _ -> AnyPublisher<[BloodGlucose], Never> in
                if let glucoseSource = self.glucoseSource {
                    return glucoseSource.fetch(self.timer).eraseToAnyPublisher()
                } else {
                    return Empty(completeImmediately: false).eraseToAnyPublisher()
                }
            }
            .sink { glucose in
                debug(.cgm, "Glucose source returned \(glucose.count) readings")
                self.noteOwnCGMReadings(glucose)
                Publishers.CombineLatest(
                    Just(glucose),
                    Just(self.glucoseStorage.syncDate())
                )
                .eraseToAnyPublisher()
                .sink { newGlucose, syncDate in
                    self.glucoseStoreAndHeartLock.wait()
                    Task {
                        do {
                            try await self.glucoseStoreAndHeartDecision(
                                syncDate: syncDate,
                                glucose: newGlucose
                            )
                        } catch {
                            warning(.cgm, "Storing glucose failed", error: error)
                        }
                        self.glucoseStoreAndHeartLock.signal()
                    }
                }
                .store(in: &self.lifetime)
            }
            .store(in: &lifetime)
        timer.fire()
        timer.resume()

        broadcaster.register(SettingsObserver.self, observer: self)
    }

    /// Store new glucose readings from the CGM manager
    ///
    /// This function enables plugin CGM managers to send new glucose readings directly
    /// to the FetchGlucoseManager, bypassing the Combine pipeline. By bypassing the
    /// Combine pipeline CGM managers can send backfill glucose readings, which come
    /// right after a new glucose reading, typically.
    func newGlucoseFromCgmManager(newGlucose: [BloodGlucose]) {
        noteOwnCGMReadings(newGlucose)
        glucoseStoreAndHeartLock.wait()
        let syncDate = glucoseStorage.syncDate()
        Task {
            do {
                try await glucoseStoreAndHeartDecision(
                    syncDate: syncDate,
                    glucose: newGlucose
                )
            } catch {
                warning(.cgm, "Storing glucose from the CGM failed", error: error)
            }
            glucoseStoreAndHeartLock.signal()
        }
    }

    private let ownCGMReadingLock = NSLock()
    private var _newestOwnCGMReading: Date?
    var newestOwnCGMReading: Date? {
        ownCGMReadingLock.lock()
        defer { ownCGMReadingLock.unlock() }
        return _newestOwnCGMReading
    }

    /// The watch sends its readings only while the phone's own CGM gives none (`WatchReadingsToPhone`); a phone copy
    /// that lost the race to the watch's still shows the phone reads the sensor itself. Only a reading that arrives
    /// while current counts: a tester with the Dexcom app, 6 December, after re-adding the CGM, got each reading only
    /// with the next (a backfill 5 min late); counted, those told the watch the phone read the sensor, and Trio's
    /// readings stayed 5 min late until the iPhone restarted.
    private static let ownReadingCurrentWithin: TimeInterval = 2.5 * 60
    private func noteOwnCGMReadings(_ glucose: [BloodGlucose]) {
        let now = Date()
        guard let newest = glucose
            .filter({ $0.sgv != nil && now.timeIntervalSince($0.dateString) <= Self.ownReadingCurrentWithin })
            .map(\.dateString).max()
        else { return }
        ownCGMReadingLock.lock()
        defer { ownCGMReadingLock.unlock() }
        if newest > (_newestOwnCGMReading ?? .distantPast) { _newestOwnCGMReading = newest }
    }

    /// A reading from the watch at most this old when it arrives counts as the CGM's newest: it is stored as one and
    /// starts a loop. The watch shows its own reading as current for as long (`WatchState.ownReadingFreshFor`).
    static let watchReadingFreshFor: TimeInterval = 5 * 60 + 30

    /// Readings the watch read itself that this phone's CGM missed (the phone out of the sensor's reach, or the Dexcom
    /// app it listens to without them). They go the CGM's way, with one difference: a reading older than
    /// `watchReadingFreshFor` when it gets here, which WatchConnectivity may deliver minutes or hours late, only fills
    /// the history, as a sensor's backfill does, and starts no loop. Readings the phone already holds are left out by
    /// the same 3.5 min checks as a CGM's, and so is a phone copy that arrives after the watch's.
    func newGlucoseFromWatch(_ readings: [BloodGlucose]) {
        glucoseStoreAndHeartLock.wait()
        let syncDate = glucoseStorage.syncDate()
        let now = Date()
        let calibrated = overcalibrate(entries: readings.filter { $0.sgv != nil })
        let (fresh, late) = Self.splitWatchReadings(calibrated, syncDate: syncDate, now: now)
        Task {
            if late.isNotEmpty {
                info(.cgm, "Backfilling \(late.count) reading(s) from the watch; too late for a loop")
                do {
                    try await glucoseStorage.backfillGlucose(late)
                } catch {
                    warning(.cgm, "Backfilling glucose from the watch failed", error: error)
                }
            }
            if fresh.isNotEmpty {
                info(.cgm, "\(fresh.count) current reading(s) from the watch, stored as the CGM's")
                do {
                    // already calibrated above; the store takes the entries as they are
                    try await glucoseStoreAndHeartDecision(syncDate: syncDate, glucose: fresh, calibrate: false)
                } catch {
                    warning(.cgm, "Storing glucose from the watch failed", error: error)
                }
            }
            glucoseStoreAndHeartLock.signal()
        }
    }

    /// `fresh`: newer than the CGM's newest stored reading and current when it arrives, stored as the CGM's and
    /// looped on; `late`: the rest, only filling the history.
    static func splitWatchReadings(
        _ readings: [BloodGlucose],
        syncDate: Date,
        now: Date
    ) -> (fresh: [BloodGlucose], late: [BloodGlucose]) {
        let isFresh = { (reading: BloodGlucose) in
            reading.dateString > syncDate && now.timeIntervalSince(reading.dateString) <= watchReadingFreshFor
        }
        return (readings.filter(isFresh), readings.filter { !isFresh($0) })
    }

    let cgmDisplayState = CurrentValueSubject<CgmDisplayState?, Never>(nil)
    let xDrip4iOSCGMState = CurrentValueSubject<XDrip4iOSCGMState?, Never>(nil)
    let cgmProgressHighlight = CurrentValueSubject<DeviceLifecycleProgress?, Never>(nil)
    private var cgmStatusSubscriptions = Set<AnyCancellable>()

    var glucoseSource: GlucoseSource? {
        didSet {
            // Drop prior subscriptions so source swaps don't dupe emissions.
            cgmStatusSubscriptions.removeAll()
            let appGroupSource = glucoseSource as? AppGroupSource
            // Clear bridge metadata immediately when switching away from the app group.
            xDrip4iOSCGMState.value = appGroupSource?.xDrip4iOSCGMState.value
            appGroupSource?.xDrip4iOSCGMState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.xDrip4iOSCGMState.value = state }
                .store(in: &cgmStatusSubscriptions)
            cgmDisplayState.value = glucoseSource?.cgmDisplayState.value
            cgmProgressHighlight.value = glucoseSource?.cgmProgressHighlight.value
            guard let glucoseSource else { return }
            glucoseSource.cgmDisplayState
                .receive(on: DispatchQueue.main)
                .sink { [weak self] state in self?.cgmDisplayState.value = state }
                .store(in: &cgmStatusSubscriptions)
            glucoseSource.cgmProgressHighlight
                .receive(on: DispatchQueue.main)
                .sink { [weak self] progress in self?.cgmProgressHighlight.value = progress }
                .store(in: &cgmStatusSubscriptions)
        }
    }

    func removeCalibrations() {
        calibrationService.removeAllCalibrations()
    }

    func reportCGMSensorObservation(_ observation: CGMSensorObservation) {
        let settings = settingsManager.settings
        guard settings.isUploadEnabled, settings.uploadCGMSensorStates else { return }
        let pending = sensorStateLock.perform { sensorStateLog.observe(observation) }
        guard let pending else { return }

        Task {
            let note = "CGM: " + pending
            if await nightscoutManager.uploadNoteTreatment(note: note) {
                debug(.nightscout, "CGM sensor state uploaded: \(note)")
            } else {
                self.sensorStateLock.perform { self.sensorStateLog.uploadFailed(pending) }
                warning(.nightscout, "CGM sensor state upload failed, will retry: \(note)")
            }
        }
    }

    func startCGMSensorSession(startedAt: Date) {
        sensorStateLock.perform { sensorStateLog.startSensor(startedAt: startedAt) }
    }

    @MainActor func deleteGlucoseSource() async {
        cgmManager = nil
        glucoseSource = nil
        settingsManager.settings.cgm = cgmDefaultModel.type
        settingsManager.settings.cgmPluginIdentifier = cgmDefaultModel.id
        updateGlucoseSource(
            cgmGlucoseSourceType: cgmDefaultModel.type,
            cgmGlucosePluginId: cgmDefaultModel.id
        )
    }

    func saveConfigManager() {
        guard let cgmM = cgmManager else {
            return
        }
        // save the config in rawCGMManager
        rawCGMManager = cgmM.rawValue

        // sync with upload glucose
        settingsManager.settings.uploadGlucose = cgmM.shouldSyncToRemoteService
    }

    private func updateManagerUnits(_ manager: CGMManagerUI?) {
        let units = settingsManager.settings.units
        let managerName = cgmManager.map { "\(type(of: $0))" } ?? "nil"
        let loopkitUnits: LoopUnit = units == .mgdL ? .milligramsPerDeciliter : .millimolesPerLiter
        debug(.cgm, "\(managerName) units set to \(loopkitUnits.unitString)")
        manager?.unitDidChange(to: loopkitUnits)
    }

    func updateGlucoseSource(cgmGlucoseSourceType: CGMType, cgmGlucosePluginId: String, newManager: CGMManagerUI?) {
        // if changed, remove all calibrations
        if self.cgmGlucoseSourceType != cgmGlucoseSourceType || self.cgmGlucosePluginId != cgmGlucosePluginId {
            info(
                .cgm,
                "Glucose source changed to \(cgmGlucoseSourceType.rawValue)\(cgmGlucosePluginId.isEmpty ? "" : ", \(cgmGlucosePluginId)")"
            )
            removeCalibrations()
            cgmManager = nil
            glucoseSource = nil
        }

        self.cgmGlucoseSourceType = cgmGlucoseSourceType
        self.cgmGlucosePluginId = cgmGlucosePluginId

        // if not plugin, manager is not changed and stay with the "old" value if the user come back to previous cgmtype
        // if plugin, if the same pluginID, no change required because the manager is available
        // if plugin, if not the same pluginID, need to reset the cgmManager
        // if plugin and newManager provides, update cgmManager
        if let manager = newManager {
            cgmManager = manager
            removeCalibrations()
        } else if self.cgmGlucoseSourceType == .plugin, cgmManager == nil, let rawCGMManager = rawCGMManager {
            cgmManager = cgmManagerFromRawValue(rawCGMManager)
            updateManagerUnits(cgmManager)

        } else {
            saveConfigManager()
        }

        if glucoseSource == nil {
            switch self.cgmGlucoseSourceType {
            case .none:
                glucoseSource = nil
            case .xdrip:
                glucoseSource = AppGroupSource(from: "xDrip", cgmType: .xdrip)
            case .nightscout:
                glucoseSource = nightscoutManager
            case .simulator:
                glucoseSource = simulatorSource
            case .plugin:
                glucoseSource = PluginSource(
                    glucoseStorage: glucoseStorage,
                    glucoseManager: self,
                    deviceLogStore: deviceLogStore
                )
            }
        }

        // Only an active plugin CGM with its own BLE connection can wake the app; otherwise the pump must heartbeat
        let cgmProvidesHeartbeat = cgmGlucoseSourceType == .plugin && (cgmManager?.providesBLEHeartbeat ?? false)
        deviceDataManager.updateCGMHeartbeatCapability(providesBLEHeartbeat: cgmProvidesHeartbeat)
    }

    /// Upload cgmManager from raw value
    func cgmManagerFromRawValue(_ rawValue: [String: Any]) -> CGMManagerUI? {
        guard let rawState = rawValue["state"] as? CGMManager.RawStateValue,
              let Manager = pluginCGMManager.getCGMManagerTypeByIdentifier(cgmGlucosePluginId)
        else {
            return nil
        }
        return Manager.init(rawState: rawState)
    }

    private func glucoseStoreAndHeartDecision(syncDate: Date, glucose: [BloodGlucose], calibrate: Bool = true) async throws {
        // calibration add if required only for sensor
        let sensorGlucose = glucose.filter { $0.sgv != nil }
        let newGlucose = calibrate ? overcalibrate(entries: sensorGlucose) : sensorGlucose

        var filteredByDate: [BloodGlucose] = []
        var filtered: [BloodGlucose] = []

        // Start background task
        var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
        backgroundTaskID = startBackgroundTask(withName: "Glucose Store and Heartbeat Decision")

        // Check if sensor emitted calibrations
        let calibrations = glucose.filter { $0.mbg != nil }
        if calibrations.isNotEmpty {
            debug(.cgm, "Storing \(calibrations.count) calibrations")
            try await glucoseStorage.storeGlucose(calibrations)
        }

        guard newGlucose.isNotEmpty else {
            endBackgroundTaskSafely(&backgroundTaskID, taskName: "Glucose Store and Heartbeat Decision")
            return
        }

        let backfillGlucose = newGlucose.filter { $0.dateString <= syncDate }
        if backfillGlucose.isNotEmpty {
            debug(.cgm, "Backfilling \(backfillGlucose.count) glucose readings")
            do {
                try await glucoseStorage.backfillGlucose(backfillGlucose)
            } catch {
                warning(.cgm, "Backfilling glucose failed", error: error)
            }
        }

        filteredByDate = newGlucose.filter { $0.dateString > syncDate }
        filtered = glucoseStorage.filterTooFrequentGlucose(filteredByDate, at: syncDate)
        if filtered.count < filteredByDate.count {
            debug(
                .cgm,
                "Skipped \(filteredByDate.count - filtered.count) glucose readings too close to last CGM reading at \(syncDate)"
            )
        }

        guard filtered.isNotEmpty else {
            endBackgroundTaskSafely(&backgroundTaskID, taskName: "Glucose Store and Heartbeat Decision")
            return
        }
        debug(.cgm, "Storing \(filtered.count) new glucose readings")

        try await glucoseStorage.storeGlucose(filtered)

        if settingsManager.settings.smoothGlucose {
            let smoothingContext = CoreDataStack.shared.newTaskContext()
            smoothingContext.name = "exponentialSmoothingGlucose"
            await exponentialSmoothingGlucose(context: smoothingContext)
        }

        // Push the fresh reading schedule so the pump can align its BLE heartbeat
        deviceDataManager.updatePumpBLEHeartbeat(
            lastCGMReadingDate: filtered.map(\.dateString).max(),
            expectedCGMReadingInterval: cgmManager?.expectedGlucoseSampleInterval
        )

        deviceDataManager.heartbeat(date: Date())

        TelemetryClient.shared.checkAndSendIfOverdueInBackground()

        endBackgroundTaskSafely(&backgroundTaskID, taskName: "Glucose Store and Heartbeat Decision")
    }

    func sourceInfo() -> [String: Any]? {
        glucoseSource?.sourceInfo()
    }

    private func overcalibrate(entries: [BloodGlucose]) -> [BloodGlucose] {
        // overcalibrate
        var overcalibration: ((Int) -> (Double))?

        if let cal = calibrationService {
            overcalibration = cal.calibrate
        }

        if let overcalibration = overcalibration {
            return entries.map { entry in
                var entry = entry
                guard entry.glucose != nil else { return entry }
                entry.glucose = Int(overcalibration(entry.glucose!))
                entry.sgv = Int(overcalibration(entry.sgv!))
                return entry
            }
        } else {
            return entries
        }
    }
}

extension FetchGlucoseManager {
    /// Dispatches given `functionToInvoke` to the CGM manager's queue (if any).
    func performOnCGMManagerQueue(_ functionToInvoke: @escaping () -> Void) {
        // If a CGM manager exists and it defines a delegate queue, use it
        if let cgmManager = self.cgmManager,
           let managerQueue = cgmManager.delegateQueue
        {
            managerQueue.async {
                functionToInvoke()
            }
        } else {
            // If there's no cgmManager or no queue, just run the block immediately
            // This possibly executes `functionToInvoke` on main thread
            functionToInvoke()
        }
    }
}

extension CGMManager {
    typealias RawValue = [String: Any]

    var rawValue: [String: Any] {
        [
            "managerIdentifier": pluginIdentifier,
            "state": rawState
        ]
    }
}

extension BaseFetchGlucoseManager: SettingsObserver {
    /// Smooth glucose data when smoothing is turned on.
    func settingsDidChange(_: TrioSettings) {
        let smoothingWasEnabled = shouldSmoothGlucose
        let smoothingIsEnabled = settingsManager.settings.smoothGlucose
        shouldSmoothGlucose = smoothingIsEnabled

        guard smoothingIsEnabled, !smoothingWasEnabled else { return }

        processQueue.async { [weak self] in
            guard let self else { return }

            self.glucoseStoreAndHeartLock.wait()
            Task {
                let context = CoreDataStack.shared.newTaskContext()
                context.name = "exponentialSmoothingGlucose"
                await self.exponentialSmoothingGlucose(context: context)
                self.glucoseStoreAndHeartLock.signal()
            }
        }
    }
}

extension BaseFetchGlucoseManager {
    func fetchGlucose(context: NSManagedObjectContext) async throws -> [NSManagedObjectID] {
        // Compound predicate: time window + non-manual + valid date
        let timePredicate = NSPredicate.predicateForOneDayAgoInMinutes
        let manualPredicate = NSPredicate.cgmGlucose
        let datePredicate = NSPredicate(format: "date != nil")

        let compoundPredicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            timePredicate,
            manualPredicate,
            datePredicate
        ])

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            // Predicate must cover at least the full glucose horizon used by downstream algorithm consumers.
            // If autosens / oref / smoothing logic ever starts looking back further (e.g. 36h),
            // this fetch window must be expanded accordingly.
            // Fetch descending (newest first) so the limit always keeps the most recent 350 readings.
            // Reversed before return so callers receive oldest-first (chronological) order.
            predicate: compoundPredicate,
            key: "date",
            ascending: false,
            fetchLimit: 350
        )

        guard let glucoseArray = results as? [GlucoseStored] else {
            throw CoreDataError.fetchError(function: #function, file: #file)
        }

        return Array(glucoseArray.map(\.objectID).reversed())
    }

    /// CoreData-friendly AAPS exponential smoothing + storage.
    /// - Important: Only stores `smoothedGlucose`. UI/alerts should still use `glucose`.
    ///
    func exponentialSmoothingGlucose(context: NSManagedObjectContext) async {
        let startTime = Date()

        do {
            // get objectIDs
            let objectIDs = try await fetchGlucose(context: context)

            try await context.perform {
                // Load managed objects from object IDs
                // Filtering (isManual, date) already done at DB level in fetchGlucose
                let glucoseReadings = objectIDs.compactMap {
                    context.object(with: $0) as? GlucoseStored
                }

                guard !glucoseReadings.isEmpty else { return }

                // Static method call to avoid self-capture
                Self.applyExponentialSmoothingAndStore(
                    glucoseReadings: glucoseReadings,
                    minimumWindowSize: 4,
                    maximumAllowedGapMinutes: 12,
                    xDripErrorGlucose: 38,
                    minimumSmoothedGlucose: 39,
                    firstOrderWeight: 0.4,
                    firstOrderAlpha: 0.5,
                    secondOrderAlpha: 0.4,
                    secondOrderBeta: 1.0
                )

                try context.save()
            }

            let duration = Date().timeIntervalSince(startTime)
            debug(.cgm, String(format: "Glucose smoothing took %.3f s", duration))
        } catch {
            warning(.cgm, "Glucose smoothing failed", error: error)
        }
    }

    private static func applyExponentialSmoothingAndStore(
        glucoseReadings data: [GlucoseStored],
        minimumWindowSize: Int,
        maximumAllowedGapMinutes: Int,
        xDripErrorGlucose: Int,
        minimumSmoothedGlucose: Decimal,
        firstOrderWeight: Decimal,
        firstOrderAlpha: Decimal,
        secondOrderAlpha: Decimal,
        secondOrderBeta: Decimal
    ) {
        guard !data.isEmpty else { return }

        // Determine the size of the valid most-recent smoothing window.
        // We walk adjacent pairs from newest -> oldest to preserve the same window semantics
        // as the original implementation, but avoid manual reverse indexing.
        var validWindowCount = max(data.count - 1, 0)

        for (recentOffset, pair) in zip(data.dropFirst().reversed(), data.dropLast().reversed()).enumerated() {
            let (newer, older) = pair

            guard let newerDate = newer.date, let olderDate = older.date else { continue }

            let gapSeconds = newerDate.timeIntervalSince(olderDate)
            let gapMinutesRounded = Int((gapSeconds / 60.0).rounded())

            if gapMinutesRounded >= maximumAllowedGapMinutes {
                validWindowCount = recentOffset + 1 // include the more recent reading
                break
            }

            // Ported from AAPS: 38 mg/dL may represent an xDrip error state.
            if Int(newer.glucose) == xDripErrorGlucose {
                validWindowCount = recentOffset // exclude this 38 value
                break
            }
        }

        // Not enough recent contiguous readings to smooth (e.g. after CGM gap).
        // IMPORTANT: Only apply fallback to the recent window, not all data.
        // Otherwise a recent gap would overwrite historical smoothed values.
        guard validWindowCount >= minimumWindowSize else {
            let recentWindow = data.suffix(validWindowCount)

            for object in recentWindow {
                let raw = Decimal(Int(object.glucose))
                object.smoothedGlucose = max(raw, minimumSmoothedGlucose) as NSDecimalNumber
            }

            return
        }

        // Restrict smoothing to the valid most-recent window, still in chronological order.
        let validWindow = data.suffix(validWindowCount)

        guard let oldest = validWindow.first else { return }

        // ---- 1st order smoothing ----
        var firstOrderSmoothed: [Decimal] = []
        firstOrderSmoothed.reserveCapacity(validWindow.count)

        var firstOrderCurrent = Decimal(Int(oldest.glucose))
        firstOrderSmoothed.append(firstOrderCurrent)

        for sample in validWindow.dropFirst() {
            let raw = Decimal(Int(sample.glucose))
            firstOrderCurrent = firstOrderCurrent + firstOrderAlpha * (raw - firstOrderCurrent)
            firstOrderSmoothed.append(firstOrderCurrent)
        }

        // ---- 2nd order smoothing ----
        let secondOrderInput = Array(validWindow)
        guard secondOrderInput.count >= 2 else { return }

        var secondOrderSmoothed: [Decimal] = []
        secondOrderSmoothed.reserveCapacity(secondOrderInput.count)

        var secondOrderDeltas: [Decimal] = []
        secondOrderDeltas.reserveCapacity(secondOrderInput.count)

        var previousSecondOrderSmoothed = Decimal(Int(secondOrderInput[0].glucose))
        var previousSecondOrderDelta =
            Decimal(Int(secondOrderInput[1].glucose) - Int(secondOrderInput[0].glucose))

        secondOrderSmoothed.append(previousSecondOrderSmoothed)
        secondOrderDeltas.append(previousSecondOrderDelta)

        for sample in secondOrderInput.dropFirst() {
            let raw = Decimal(Int(sample.glucose))

            let nextSmoothed =
                secondOrderAlpha * raw
                    + (1 - secondOrderAlpha) * (previousSecondOrderSmoothed + previousSecondOrderDelta)

            let nextDelta =
                secondOrderBeta * (nextSmoothed - previousSecondOrderSmoothed)
                    + (1 - secondOrderBeta) * previousSecondOrderDelta

            previousSecondOrderSmoothed = nextSmoothed
            previousSecondOrderDelta = nextDelta

            secondOrderSmoothed.append(nextSmoothed)
            secondOrderDeltas.append(nextDelta)
        }

        // ---- Weighted blend ----
        let blended = zip(firstOrderSmoothed, secondOrderSmoothed).map { firstOrder, secondOrder in
            firstOrderWeight * firstOrder + (1 - firstOrderWeight) * secondOrder
        }

        // Apply to the most recent valid-window readings.
        for (object, blendedValue) in zip(validWindow, blended) {
            let rounded = blendedValue.rounded(toPlaces: 0) // nearest integer, ties away from zero
            let clamped = max(rounded, minimumSmoothedGlucose)
            object.smoothedGlucose = clamped as NSDecimalNumber
        }
    }
}
