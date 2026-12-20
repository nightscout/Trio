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
    /// When the phone's own CGM last delivered a current reading, stored or not.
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

    /// Only a reading still current on arrival shows the phone reads the sensor itself; a late backfill doesn't.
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

    /// A watch reading at most this old on arrival is stored as the CGM's newest and starts a loop.
    static let watchReadingFreshFor: TimeInterval = 5 * 60 + 30

    /// Stored the CGM's way on `processQueue`; a reading past `watchReadingFreshFor` only backfills, without a loop.
    func newGlucoseFromWatch(_ readings: [BloodGlucose]) {
        processQueue.async { [weak self] in
            guard let self else { return }
            self.glucoseStoreAndHeartLock.wait()
            let syncDate = self.glucoseStorage.syncDate()
            let calibrated = self.overcalibrate(entries: readings.filter { $0.sgv != nil })
            let (fresh, late) = Self.splitWatchReadings(calibrated, syncDate: syncDate, now: Date())
            Task {
                if late.isNotEmpty {
                    info(.cgm, "Backfilling \(late.count) reading(s) from the watch; too late for a loop")
                    do {
                        try await self.glucoseStorage.backfillGlucose(late)
                    } catch {
                        warning(.cgm, "Backfilling glucose from the watch failed", error: error)
                    }
                }
                if fresh.isNotEmpty {
                    info(.cgm, "\(fresh.count) current reading(s) from the watch, stored as the CGM's")
                    do {
                        try await self.glucoseStoreAndHeartDecision(syncDate: syncDate, glucose: fresh, calibrate: false)
                    } catch {
                        warning(.cgm, "Storing glucose from the watch failed", error: error)
                    }
                }
                self.glucoseStoreAndHeartLock.signal()
            }
        }
    }

    /// Returns once glucose already handed to `newGlucoseFromWatch` or `newGlucoseFromCgmManager` is stored.
    func glucoseStoreSettled() async {
        await withCheckedContinuation { continuation in
            processQueue.async {
                self.glucoseStoreAndHeartLock.wait()
                self.glucoseStoreAndHeartLock.signal()
                continuation.resume()
            }
        }
    }

    /// `fresh`: newer than the newest stored reading and current on arrival; `late`: the rest, history only.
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
            smoothingContext.name = "smoothingGlucose"
            await applyGlucoseSmoothing(context: smoothingContext)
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
                let smoothingContext = CoreDataStack.shared.newTaskContext()
                smoothingContext.name = "smoothingGlucose"
                await self.applyGlucoseSmoothing(context: smoothingContext)
                self.glucoseStoreAndHeartLock.signal()
            }
        }
    }
}

extension BaseFetchGlucoseManager {
    func fetchGlucose(context: NSManagedObjectContext) async throws -> [NSManagedObjectID] {
        // 34 h (24 h + 10 h maximum DIA), the history AndroidAPS feeds its smoother.
        let timePredicate = NSPredicate.predicateForThirtyFourHoursAgo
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
            // Newest first so the cap keeps the most recent; reversed below. 500 covers 34 h at 5-min spacing
            // (408 readings); a 1-min CGM gets its newest 8 h.
            predicate: compoundPredicate,
            key: "date",
            ascending: false,
            fetchLimit: 500
        )

        guard let glucoseArray = results as? [GlucoseStored] else {
            throw CoreDataError.fetchError(function: #function, file: #file)
        }

        return Array(glucoseArray.map(\.objectID).reversed())
    }

    /// Writes the UKF's values to `smoothedGlucose` and logs them beside the exponential smoother's for
    /// comparison. UI and alerts keep using `glucose`.
    func applyGlucoseSmoothing(context: NSManagedObjectContext) async {
        let startTime = Date()
        do {
            let objectIDs = try await fetchGlucose(context: context)

            try await context.perform {
                let glucoseReadings = objectIDs.compactMap {
                    context.object(with: $0) as? GlucoseStored
                }
                guard !glucoseReadings.isEmpty else { return }
                Self.applySmoothingAndStore(glucoseReadings: glucoseReadings)
                try context.save()
            }

            let duration = Date().timeIntervalSince(startTime)
            debug(.cgm, String(format: "Glucose smoothing took %.3f s", duration))
        } catch {
            warning(.cgm, "Glucose smoothing failed", error: error)
        }
    }

    /// The UKF keeps learned state across cycles (as AAPS does), so one shared instance, serialised by
    /// `smootherLock` and saved under `ukfStateKey` so it survives a restart.
    private static let smootherLock = NSLock()
    private static let ukfStateKey = "adaptiveSmoothing.ukfPersistedState"
    /// Set from the CGM sensor-start path; the next pass resets learning, as AAPS does on SENSOR_CHANGE.
    private static var pendingSensorChange = false
    private static var didRestoreUkfState = false
    private static var sharedSmoother = makeSharedSmoother()

    private static func makeSharedSmoother() -> UnscentedKalmanFilter {
        UnscentedKalmanFilter(sensorChangedSinceLastCall: {
            let changed = pendingSensorChange
            pendingSensorChange = false
            return changed
        })
    }

    static func notifySensorChange() {
        smootherLock.lock()
        pendingSensorChange = true
        smootherLock.unlock()
    }

    /// Clean-start smoother with no persisted state, for test isolation.
    static func resetSharedSmoother() {
        smootherLock.lock()
        sharedSmoother = makeSharedSmoother()
        pendingSensorChange = false
        didRestoreUkfState = true
        UserDefaults.standard.removeObject(forKey: ukfStateKey)
        smootherLock.unlock()
    }

    /// `data` is oldest-first. Runs on the context queue; static to avoid capturing self.
    static func applySmoothingAndStore(glucoseReadings data: [GlucoseStored]) {
        let exponential = ExponentialSmoother.smooth(values: data.map { Int($0.glucose) }, dates: data.map(\.date))
        let ukf = ukfSmoothed(data)

        for (stored, value) in zip(data, ukf.values) {
            // A 38 holds no smoothed value, clearing one an earlier build wrote, so oref reads the raw error value
            if stored.glucose == 38 {
                stored.smoothedGlucose = nil
                continue
            }
            guard let value else { continue }
            stored.smoothedGlucose = value as NSDecimalNumber
        }

        func describe(_ values: [Decimal?]) -> String {
            guard let now = values.last ?? nil else { return "nil" }
            let previous = values.count > 1 ? values[values.count - 2] : nil
            return "\(now)" + (previous.map { " (delta \(now - $0))" } ?? "")
        }
        debug(
            .cgm,
            "Smoothing in mg/dL (ukf feeds oref): raw=\(data.last.map { Int($0.glucose) } ?? 0) " +
                "exponential=\(describe(exponential)) ukf=\(describe(ukf.values)) " +
                "ukfWindow=\(ukf.windowCount) points learnedR=\(String(format: "%.1f", ukf.learnedR)) (mg/dL)²" +
                (ukf.didReset ? " ukfLearningReset" : "")
        )
    }

    /// UKF values aligned with `data` (oldest-first): nil for rows before the newest gap of 12 min or
    /// more or the newest 38, floored raw while fewer than 4 readings follow it (as the exponential
    /// smoother does).
    private static func ukfSmoothed(_ data: [GlucoseStored])
        -> (values: [Decimal?], windowCount: Int, learnedR: Double, didReset: Bool)
    {
        let minimumSmoothedGlucose: Decimal = 39
        let timestamps = data.map { $0.date.map { Int64($0.timeIntervalSince1970 * 1000) } }
        let newestFirst = zip(data, timestamps).reversed().compactMap { stored, ts in
            ts.map { InMemoryGlucoseValue(timestamp: $0, value: Double(stored.glucose)) }
        }
        let window = GlucoseBucketing.recentWindow(newestFirst)
        var values = [Decimal?](repeating: nil, count: data.count)

        smootherLock.lock()
        defer { smootherLock.unlock() }
        if !didRestoreUkfState {
            if let saved = UserDefaults.standard.data(forKey: ukfStateKey),
               let state = try? JSONDecoder().decode(UnscentedKalmanFilter.PersistedState.self, from: saved)
            {
                sharedSmoother.restore(state)
            }
            didRestoreUkfState = true
        }

        // A merge keeps the newest timestamp, so absorbed rows sit up to 2 min before the oldest point.
        guard let oldest = window.last?.timestamp else {
            return (values, 0, sharedSmoother.persistedState.learnedR, false)
        }
        let cutoff = oldest - 2 * 60000
        let rows = data.indices.filter { (timestamps[$0] ?? .min) >= cutoff && data[$0].glucose > 38 }

        // Count stored readings, as the exponential smoother does, not merged points.
        guard rows.count >= 4 else {
            for i in rows { values[i] = max(Decimal(Int(data[i].glucose)), minimumSmoothedGlucose) }
            return (values, window.count, sharedSmoother.persistedState.learnedR, false)
        }

        let sessionBefore = sharedSmoother.persistedState.sensorSessionId
        let grid = sharedSmoother.smooth(window)
        let state = sharedSmoother.persistedState
        if let encoded = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(encoded, forKey: ukfStateKey)
        }

        for i in rows {
            guard let ts = timestamps[i], let s = GlucoseBucketing.interpolatedSmoothed(at: ts, grid: grid) else { continue }
            values[i] = max(Decimal(s).rounded(toPlaces: 0), minimumSmoothedGlucose)
        }
        return (values, window.count, state.learnedR, state.sensorSessionId != sessionBefore)
    }
}
