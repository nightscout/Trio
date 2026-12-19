import Combine
import CoreData
import CryptoKit
import Foundation
import HealthKit
import LoopKit
import LoopKitUI
import Swinject
import TidepoolServiceKit
import UIKit

protocol TidepoolManager {
    func addTidepoolService(service: Service)
    func getTidepoolServiceUI() -> ServiceUI?
    func getTidepoolPluginHost() -> PluginHost?
    var tidepoolLoginRequired: CurrentValueSubject<Bool, Never> { get }
    func uploadCarbs() async
    func deleteCarbs(withSyncId id: UUID, carbs: Decimal, at: Date, enteredBy: String)
    func uploadInsulin() async
    func deleteInsulin(withSyncId id: String, amount: Decimal, at: Date)
    func uploadGlucose() async
    func uploadSettings() async
    func forceTidepoolDataUpload()
}

final class BaseTidepoolManager: TidepoolManager, Injectable {
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var pluginManager: PluginManager!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var carbsStorage: CarbsStorage!
    @Injected() private var storage: FileStorage!
    @Injected() private var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() private var apsManager: APSManager!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var notificationCenter: NotificationCenter!
    @Injected() private var trioAlertManager: TrioAlertManager!

    /// Raised by `TidepoolService` when its login session is cleared
    static let authenticationAlertIdentifier = LoopKit.Alert.Identifier(
        managerIdentifier: TidepoolService.serviceIdentifier,
        alertIdentifier: "authentication-needed"
    )

    // Lazy access to avoid circular dependency (TidepoolManager ↔ FetchGlucoseManager)
    private var resolver: Resolver?

    private let processQueue = DispatchQueue(label: "BaseNetworkManager.processQueue")

    /// Serializes uploads so only one request is in flight at a time — concurrent uploads can each
    /// trigger a session refresh that reuses the single-use refresh token, corrupting the session —
    /// and coalesces request bursts per pipeline. The `performXxxUpload` bodies run inside the
    /// serializer and fetch their pending data at run time, which is what makes coalescing safe.
    private let uploadSerializer = TidepoolUploadSerializer()

    /// Pending debounce work item for settings upload; cancelled and rescheduled
    /// each time an observer fires, so rapid changes coalesce into one upload.
    /// - Important: Only access from `processQueue` to ensure thread safety.
    private var pendingSettingsUpload: DispatchWorkItem?

    /// Delay before a debounced settings upload fires.
    private static let settingsUploadDebounceDelay: TimeInterval = 1.5

    /// Last-seen therapy-relevant TrioSettings values.
    /// Used to filter `settingsDidChange` so UI-only changes don't trigger uploads.
    private var lastDosingSettings: TidepoolAlgorithmSettings.DosingSettings?
    private var lastUnits: GlucoseUnits?

    /// The fingerprint of the last settings built for upload and the sync identifier given to them.
    @PersistedProperty(key: "TidepoolSettingsFingerprint") var lastSettingsFingerprint: String?
    @PersistedProperty(key: "TidepoolSettingsSyncIdentifier") var lastSettingsSyncIdentifier: String?
    private var tidepoolService: RemoteDataService? {
        didSet {
            if let tidepoolService = tidepoolService {
                tidepoolService.remoteDataServiceDelegate = self
                rawTidepoolManager = tidepoolService.rawValue
            } else {
                rawTidepoolManager = nil
            }
        }
    }

    let viewContext = CoreDataStack.shared.persistentContainer.viewContext

    private var subscriptions = Set<AnyCancellable>()
    private var sessionSubscription: AnyCancellable?
    let tidepoolLoginRequired = CurrentValueSubject<Bool, Never>(false)

    // MARK: - Upload triggers

    //
    // Each upload pipeline is driven by an NSFetchedResultsController whose predicate is the
    // "not yet uploaded to Tidepool" set. The controller fires whenever un-uploaded items appear
    // (or drop out after a successful upload), which we use to (re-)trigger the matching upload.
    // Bound to the viewContext, it also picks up batch-inserted glucose via the persistent history
    // merge in CoreDataStack — replacing the previous changedObjects publisher plus the separate
    // glucoseStorage.updatePublisher fallback.

    let glucoseUploadControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var glucoseUploadController: NSFetchedResultsController<GlucoseStored> = {
        let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: true)]
        request.predicate = NSPredicate.glucoseNotYetUploadedToTidepool
        request.fetchBatchSize = 50
        let controller = NSFetchedResultsController(
            fetchRequest: request,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
        controller.delegate = glucoseUploadControllerDelegate
        return controller
    }()

    let carbsUploadControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var carbsUploadController: NSFetchedResultsController<CarbEntryStored> = {
        let request = NSFetchRequest<CarbEntryStored>(entityName: "CarbEntryStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \CarbEntryStored.date, ascending: true)]
        request.predicate = NSPredicate.carbsNotYetUploadedToTidepool
        request.fetchBatchSize = 50
        let controller = NSFetchedResultsController(
            fetchRequest: request,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
        controller.delegate = carbsUploadControllerDelegate
        return controller
    }()

    let insulinUploadControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var insulinUploadController: NSFetchedResultsController<PumpEventStored> = {
        let request = NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \PumpEventStored.timestamp, ascending: true)]
        request.predicate = NSPredicate.pumpEventsNotYetUploadedToTidepool
        request.fetchBatchSize = 50
        let controller = NSFetchedResultsController(
            fetchRequest: request,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
        controller.delegate = insulinUploadControllerDelegate
        return controller
    }()

    /// Override and temp target presets are part of the uploaded settings, so editing one triggers a settings upload.
    let overridePresetsControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var overridePresetsController: NSFetchedResultsController<OverrideStored> = {
        let request = NSFetchRequest<OverrideStored>(entityName: "OverrideStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideStored.orderPosition, ascending: true)]
        request.predicate = NSPredicate.allOverridePresets
        let controller = NSFetchedResultsController(
            fetchRequest: request,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
        controller.delegate = overridePresetsControllerDelegate
        return controller
    }()

    let tempTargetPresetsControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var tempTargetPresetsController: NSFetchedResultsController<TempTargetStored> = {
        let request = NSFetchRequest<TempTargetStored>(entityName: "TempTargetStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetStored.orderPosition, ascending: true)]
        request.predicate = NSPredicate.allTempTargetPresets
        let controller = NSFetchedResultsController(
            fetchRequest: request,
            managedObjectContext: viewContext,
            sectionNameKeyPath: nil,
            cacheName: nil
        )
        controller.delegate = tempTargetPresetsControllerDelegate
        return controller
    }()

    /// The presets as uploaded when the preset controllers last fired. The controllers also fire when a preset is
    /// activated, cancelled or uploaded to Nightscout, which changes nothing uploaded, so only a change here
    /// schedules a settings upload.
    /// - Important: Only access on the viewContext's queue (main), where the preset controllers deliver changes.
    private var lastSeenPresets: TidepoolAlgorithmSettings.Presets?

    private func currentPresets() -> TidepoolAlgorithmSettings.Presets {
        TidepoolAlgorithmSettings.Presets(
            overrides: overridePresetsController.fetchedObjects ?? [],
            tempTargets: tempTargetPresetsController.fetchedObjects ?? []
        )
    }

    private func presetsDidChange() {
        let presets = currentPresets()
        guard presets != lastSeenPresets else { return }
        lastSeenPresets = presets
        scheduleSettingsUpload()
    }

    @PersistedProperty(key: "TidepoolState") var rawTidepoolManager: Service.RawValue?
    @PersistedProperty(key: "TidepoolLoginRequired") var persistedLoginRequired: Bool?

    init(resolver: Resolver) {
        self.resolver = resolver
        injectServices(resolver)
        loadTidepoolManager()

        registerUploadControllers()

        // Enqueues stall while the pipeline is backlogged, so foregrounding is the reliable
        // recovery point for a wedged upload chain.
        notificationCenter
            .publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self = self else { return }
                Task(priority: .utility) { await self.uploadSerializer.recoverIfWedged() }
            }
            .store(in: &subscriptions)
    }

    private func registerUploadControllers() {
        glucoseUploadControllerDelegate.onContentChange = { [weak self] in
            Task { await self?.uploadGlucose() }
        }
        carbsUploadControllerDelegate.onContentChange = { [weak self] in
            Task { await self?.uploadCarbs() }
        }
        insulinUploadControllerDelegate.onContentChange = { [weak self] in
            Task { await self?.uploadInsulin() }
        }
        overridePresetsControllerDelegate.onContentChange = { [weak self] in
            self?.presetsDidChange()
        }
        tempTargetPresetsControllerDelegate.onContentChange = { [weak self] in
            self?.presetsDidChange()
        }

        // performFetch must run on the viewContext's queue (main).
        Task { @MainActor in
            do {
                try self.glucoseUploadController.performFetch()
                try self.carbsUploadController.performFetch()
                try self.insulinUploadController.performFetch()
                try self.overridePresetsController.performFetch()
                try self.tempTargetPresetsController.performFetch()
                self.lastSeenPresets = self.currentPresets()
            } catch {
                warning(.tidepool, "Failed to set up Tidepool upload controllers", error: error)
            }
        }

        broadcaster.register(SettingsObserver.self, observer: self)
        broadcaster.register(PreferencesObserver.self, observer: self)
    }

    /// Persisted because `TidepoolService` can't be restored without a session, so the flag must outlive a relaunch
    private func setLoginRequired(_ required: Bool) {
        persistedLoginRequired = required ? true : nil
        tidepoolLoginRequired.send(required)
    }

    /// Loads the Tidepool service from saved state
    fileprivate func loadTidepoolManager() {
        tidepoolLoginRequired.send(persistedLoginRequired ?? false)
        if let rawTidepoolManager = rawTidepoolManager {
            tidepoolService = tidepoolServiceFromRaw(rawTidepoolManager)
            tidepoolService?.serviceDelegate = self
            tidepoolService?.stateDelegate = self
            observeTidepoolSession()
        }
    }

    /// Tracks whether the Tidepool service lost its login; retracts the re-login alert once it is back
    private func observeTidepoolSession() {
        sessionSubscription = (tidepoolService as? TidepoolService)?.$session
            .sink { [weak self] session in
                guard let self else { return }
                self.setLoginRequired(session == nil)
                if session != nil {
                    self.trioAlertManager.retractAlert(identifier: Self.authenticationAlertIdentifier)
                }
            }
    }

    /// Returns the Tidepool service UI if available
    func getTidepoolServiceUI() -> ServiceUI? {
        tidepoolService as? ServiceUI
    }

    /// Returns the Tidepool plugin host
    func getTidepoolPluginHost() -> PluginHost? {
        self as PluginHost
    }

    /// Adds a Tidepool service
    func addTidepoolService(service: Service) {
        tidepoolService = service as? RemoteDataService
        tidepoolService?.serviceDelegate = self
        tidepoolService?.stateDelegate = self
        observeTidepoolSession()
    }

    /// Loads the Tidepool service from raw stored data
    private func tidepoolServiceFromRaw(_ rawValue: [String: Any]) -> RemoteDataService? {
        let serviceType = TidepoolService.self
        guard let rawState = rawValue["state"] as? Service.RawStateValue
        else { return nil }

        if let service = serviceType.init(rawState: rawState) {
            return service as RemoteDataService
        }
        return nil
    }

    func sourceInfo() -> [String: Any]? {
        nil
    }

    /// Forces a full data upload to Tidepool
    func forceTidepoolDataUpload() {
        Task {
            await uploadInsulin()
            await uploadCarbs()
            await uploadGlucose()
            await uploadSettings()
        }
    }
}

extension BaseTidepoolManager: RemoteDataServiceDelegate {
    /// Device logs are not uploaded.
    func fetchDeviceLogs(startDate _: Date, endDate _: Date) async throws -> [StoredDeviceLogEntry] {
        []
    }

    /// Empty on purpose: a non-empty history makes `DoseEntry.annotated(with:)` hit a `preconditionFailure`
    /// for temp basals with unit `.units`, which is how Trio builds them.
    func getBasalHistory(startDate _: Date, endDate _: Date) async throws -> [AbsoluteScheduleValue<Double>] {
        []
    }

    func automationHistory(from start: Date, to end: Date) async throws -> [AbsoluteScheduleValue<Bool>] {
        let isAutomated = settingsManager.settings.dosingMode == .closed
        return [AbsoluteScheduleValue(startDate: start, endDate: end, value: isAutomated)]
    }
}

extension BaseTidepoolManager: ServiceDelegate {
    var hostIdentifier: String {
        "org.nightscout.Trio"
    }

    var hostVersion: String {
        var semanticVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String

        while semanticVersion.split(separator: ".").count < 3 {
            semanticVersion += ".0"
        }

        semanticVersion += "+\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as! String)"

        return semanticVersion
    }

    func issueAlert(_ alert: LoopKit.Alert) {
        trioAlertManager.issueAlert(alert)
    }

    func retractAlert(identifier: LoopKit.Alert.Identifier) {
        trioAlertManager.retractAlert(identifier: identifier)
    }

    func enactRemoteOverride(name _: String, durationTime _: TimeInterval?, remoteAddress _: String) async throws {}

    func cancelRemoteOverride() async throws {}

    func deliverRemoteCarbs(
        amountInGrams _: Double,
        absorptionTime _: TimeInterval?,
        foodType _: String?,
        startDate _: Date?
    ) async throws {}

    func deliverRemoteBolus(amountInUnits _: Double, decisionId _: UUID?) async throws {}
}

/// Carb Upload and Deletion Functionality
extension BaseTidepoolManager {
    func uploadCarbs() async {
        guard tidepoolService != nil else { return }
        await uploadSerializer.enqueue(.carbs) { [weak self] generation in
            await self?.performCarbsUpload(generation: generation)
        }
    }

    /// Runs inside the serializer; fetches pending carbs at run time so coalesced requests lose nothing.
    private func performCarbsUpload(generation: Int) async {
        guard let tidepoolService = self.tidepoolService else { return }

        let carbs: [CarbsEntry]
        do {
            carbs = try await carbsStorage.getCarbsNotYetUploadedToTidepool()
        } catch {
            warning(.tidepool, "Failed to load pending carbs for Tidepool upload", error: error)
            return
        }
        guard !carbs.isEmpty else { return }

        for chunk in carbs.chunks(ofCount: tidepoolService.carbDataLimit ?? 100) {
            guard await uploadSerializer.isCurrent(generation) else { return }

            let syncCarb: [SyncCarbObject] = Array(chunk).map { $0.convertSyncCarb() }

            let result = await TidepoolUploadSerializer.awaitUpload("carbs") {
                try await tidepoolService.uploadCarbData(created: syncCarb, updated: [], deleted: [])
            }

            switch result {
            case .success:
                info(.tidepool, "Uploaded \(chunk.count) carb entries to Tidepool")
                // After successful upload, update the isUploadedToTidepool flag in Core Data
                await updateCarbsAsUploaded(Array(chunk))
            case let .failure(error):
                warning(.tidepool, "Tidepool upload of \(chunk.count) carb entries failed", error: error)
            }
        }
    }

    private func updateCarbsAsUploaded(_ carbs: [CarbsEntry]) async {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "updateCarbsAsUploaded"
        await context.perform {
            let ids = carbs.map(\.id) as NSArray
            let fetchRequest: NSFetchRequest<CarbEntryStored> = CarbEntryStored.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "id IN %@", ids)

            do {
                let results = try context.fetch(fetchRequest)
                for result in results {
                    result.isUploadedToTidepool = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch let error as NSError {
                warning(.storage, "Failed to mark carb entries as uploaded to Tidepool", error: error)
            }
        }
    }

    func deleteCarbs(withSyncId id: UUID, carbs: Decimal, at: Date, enteredBy: String) {
        guard let tidepoolService = self.tidepoolService else { return }

        let syncCarb: [SyncCarbObject] = [SyncCarbObject(
            absorptionTime: nil,
            createdByCurrentApp: true,
            foodType: nil,
            grams: Double(carbs),
            startDate: at,
            uuid: id,
            provenanceIdentifier: enteredBy,
            syncIdentifier: id.uuidString,
            syncVersion: nil,
            userCreatedDate: nil,
            userUpdatedDate: nil,
            userDeletedDate: nil,
            operation: LoopKit.Operation.delete,
            addedDate: nil,
            supercededDate: nil
        )]

        Task { [weak self] in
            await self?.uploadSerializer.enqueue(.carbsDelete) { _ in
                let result = await TidepoolUploadSerializer.awaitUpload("carbs-delete") {
                    try await tidepoolService.uploadCarbData(created: [], updated: [], deleted: syncCarb)
                }
                switch result {
                case .success:
                    debug(.tidepool, "Carb entry deletion synced to Tidepool")
                case let .failure(error):
                    warning(.tidepool, "Tidepool carb entry deletion failed", error: error)
                }
            }
        }
    }
}

/// Insulin Upload and Deletion Functionality
extension BaseTidepoolManager {
    func uploadInsulin() async {
        guard tidepoolService != nil else { return }
        await uploadSerializer.enqueue(.dose) { [weak self] generation in
            await self?.performDoseUpload(generation: generation)
        }
    }

    /// Runs inside the serializer; fetches pump events and builds payloads at run time so
    /// coalesced requests lose nothing.
    private func performDoseUpload(generation: Int) async {
        guard let tidepoolService = self.tidepoolService else { return }

        let events: [PumpHistoryEvent]
        do {
            events = try await pumpHistoryStorage.getPumpHistoryNotYetUploadedToTidepool()
        } catch {
            warning(.tidepool, "Failed to load pending pump history for Tidepool upload", error: error)
            return
        }
        guard !events.isEmpty else { return }

        do {
            let context = CoreDataStack.shared.newTaskContext()
            context.name = "uploadDose"
            // Fetch all temp basal entries from Core Data for the last 24 hours
            let results = try await CoreDataStack.shared.fetchEntitiesAsync(
                ofType: PumpEventStored.self,
                onContext: context,
                predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                    NSPredicate.pumpHistoryLast24h,
                    NSPredicate(format: "tempBasal != nil")
                ]),
                key: "timestamp",
                ascending: true,
                batchSize: 50
            )

            // Build the upload payloads in the task context, then upload off the queue.
            let (insulinDoseEvents, pumpEvents): ([DoseEntry], [PersistedPumpEvent]) = try await context
                .perform {
                    guard let existingTempBasalEntries = results as? [PumpEventStored] else {
                        throw CoreDataError.fetchError(function: #function, file: #file)
                    }

                    let insulinDoseEvents: [DoseEntry] = events.reduce([]) { result, event in
                        var result = result
                        switch event.type {
                        case .tempBasal:
                            result
                                .append(
                                    contentsOf: self
                                        .processTempBasalEvent(event, existingTempBasalEntries: existingTempBasalEntries)
                                )
                        case .bolus:
                            guard let amount = event.amount else { return result }
                            // an interrupted bolus programmed more than it delivered
                            let programmed = event.programmedAmount ?? amount
                            let bolusDoseEntry = DoseEntry(
                                type: .bolus,
                                startDate: event.timestamp,
                                endDate: event.timestamp,
                                value: Double(programmed),
                                unit: .units,
                                decisionId: nil,
                                deliveredUnits: Double(amount),
                                syncIdentifier: event.id,
                                scheduledBasalRate: nil,
                                insulinType: self.insulinType(for: event),
                                automatic: event.isSMB ?? true,
                                manuallyEntered: event.isExternal ?? false
                            )
                            result.append(bolusDoseEntry)
                        default:
                            break
                        }
                        return result
                    }

                    debug(.tidepool, "Uploading \(insulinDoseEvents.count) dose entries to Tidepool")

                    let pumpEvents: [PersistedPumpEvent] = events.compactMap { event -> PersistedPumpEvent? in
                        if let pumpEventType = event.type.mapEventTypeToPumpEventType() {
                            let dose: DoseEntry? = switch pumpEventType {
                            case .suspend:
                                DoseEntry(suspendDate: event.timestamp, automatic: true)
                            case .resume:
                                DoseEntry(resumeDate: event.timestamp, automatic: true)
                            default:
                                nil
                            }

                            return PersistedPumpEvent(
                                date: event.timestamp,
                                persistedDate: event.timestamp,
                                dose: dose,
                                isUploaded: true,
                                objectIDURL: URL(string: "x-coredata:///PumpEvent/\(event.id)")!,
                                raw: event.id.data(using: .utf8),
                                title: event.note,
                                type: pumpEventType
                            )
                        } else {
                            return nil
                        }
                    }

                    return (insulinDoseEvents, pumpEvents)
                }

            let doseResult = await TidepoolUploadSerializer.awaitUpload("dose") {
                try await tidepoolService.uploadDoseData(created: insulinDoseEvents, deleted: [])
            }
            switch doseResult {
            case .success:
                info(.tidepool, "Uploaded \(insulinDoseEvents.count) dose entries to Tidepool")
                let insulinEvents = events.filter {
                    $0.type == .tempBasal || $0.type == .tempBasalDuration || $0.type == .bolus
                }
                await updateInsulinAsUploaded(insulinEvents)
            case let .failure(error):
                warning(.tidepool, "Tidepool upload of \(insulinDoseEvents.count) dose entries failed", error: error)
            }

            guard await uploadSerializer.isCurrent(generation) else { return }

            let pumpResult = await TidepoolUploadSerializer.awaitUpload("pumpEvents") {
                try await tidepoolService.uploadPumpEventData(pumpEvents)
            }
            switch pumpResult {
            case .success:
                info(.tidepool, "Uploaded \(pumpEvents.count) pump events to Tidepool")
                let pumpEventsToMark = events.filter { $0.type.mapEventTypeToPumpEventType() != nil }
                await updateInsulinAsUploaded(pumpEventsToMark)
            case let .failure(error):
                warning(.tidepool, "Tidepool upload of \(pumpEvents.count) pump events failed", error: error)
            }
        } catch {
            warning(.tidepool, "Failed to prepare dose entries for Tidepool upload", error: error)
        }
    }

    private func updateInsulinAsUploaded(_ insulin: [PumpHistoryEvent]) async {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "updateInsulinAsUploaded"
        await context.perform {
            let ids = insulin.map(\.id) as NSArray
            let fetchRequest: NSFetchRequest<PumpEventStored> = PumpEventStored.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "id IN %@", ids)

            do {
                let results = try context.fetch(fetchRequest)
                for result in results {
                    result.isUploadedToTidepool = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch let error as NSError {
                warning(.storage, "Failed to mark pump events as uploaded to Tidepool", error: error)
            }
        }
    }

    func deleteInsulin(withSyncId id: String, amount: Decimal, at: Date) {
        guard let tidepoolService = self.tidepoolService else { return }

        // must be an array here, because `tidepoolService.uploadDoseData` expects a `deleted` array
        let doseDataToDelete: [DoseEntry] = [DoseEntry(
            type: .bolus,
            startDate: at,
            value: Double(amount),
            unit: .units,
            decisionId: nil,
            syncIdentifier: id
        )]

        Task { [weak self] in
            await self?.uploadSerializer.enqueue(.doseDelete) { _ in
                let result = await TidepoolUploadSerializer.awaitUpload("dose-delete") {
                    try await tidepoolService.uploadDoseData(created: [], deleted: doseDataToDelete)
                }
                switch result {
                case .success:
                    debug(.tidepool, "Dose deletion synced to Tidepool")
                case let .failure(error):
                    warning(.tidepool, "Tidepool dose deletion failed", error: error)
                }
            }
        }
    }
}

/// Insulin Helper Functions
extension BaseTidepoolManager {
    /// Insulin type recorded with the dose; the pump's current type is only a
    /// fallback for rows stored before it was persisted per event.
    private func insulinType(for storedIdentifier: String?) -> InsulinType? {
        if let storedIdentifier, let insulinType = InsulinType(identifier: storedIdentifier) {
            return insulinType
        }
        return apsManager.pumpManager?.status.insulinType
    }

    private func insulinType(for event: PumpHistoryEvent) -> InsulinType? {
        // external doses are not the pump's insulin, so don't fall back to its type
        guard event.isExternal != true else { return nil }
        return insulinType(for: event.insulinType)
    }

    private func processTempBasalEvent(
        _ event: PumpHistoryEvent,
        existingTempBasalEntries: [PumpEventStored]
    ) -> [DoseEntry] {
        var insulinDoseEvents: [DoseEntry] = []

        // Caller (uploadDose) already executes within context.perform, so we run directly here
        guard let duration = event.duration, let amount = event.amount,
              let currentBasalRate = getCurrentBasalRate()
        else {
            return insulinDoseEvents
        }
        // pump-reported delivery wins; rate x duration is the fallback
        let value = event.deliveredUnits ?? (Decimal(duration) / 60.0) * amount

        // Find the corresponding temp basal entry in existingTempBasalEntries
        if let matchingEntryIndex = existingTempBasalEntries.firstIndex(where: { $0.timestamp == event.timestamp }) {
            // Check for a predecessor (the entry before the matching entry)
            let predecessorIndex = matchingEntryIndex - 1
            if predecessorIndex >= 0 {
                let predecessorEntry = existingTempBasalEntries[predecessorIndex]
                if let predecessorTimestamp = predecessorEntry.timestamp,
                   let predecessorEntrySyncIdentifier = predecessorEntry.id
                {
                    let predecessorEndDate = predecessorTimestamp
                        .addingTimeInterval(TimeInterval(
                            Int(predecessorEntry.tempBasal?.duration ?? 0) *
                                60
                        )) // parse duration to minutes

                    // If the predecessor's end date is later than the current event's start date, adjust it
                    if predecessorEndDate > event.timestamp {
                        let adjustedEndDate = event.timestamp
                        let adjustedDuration = adjustedEndDate.timeIntervalSince(predecessorTimestamp)
                        // a finalized row already reports what the truncated span delivered
                        let adjustedDeliveredUnits = predecessorEntry.tempBasal?.deliveredUnits
                            .map { Double(truncating: $0) }
                            ?? (adjustedDuration / 3600) * Double(truncating: predecessorEntry.tempBasal?.rate ?? 0)

                        // Create updated predecessor dose entry
                        let updatedPredecessorEntry = DoseEntry(
                            type: .tempBasal,
                            startDate: predecessorTimestamp,
                            endDate: adjustedEndDate,
                            value: adjustedDeliveredUnits,
                            unit: .units,
                            decisionId: nil,
                            deliveredUnits: adjustedDeliveredUnits,
                            syncIdentifier: predecessorEntrySyncIdentifier,
                            insulinType: insulinType(for: predecessorEntry.insulinType),
                            automatic: true,
                            manuallyEntered: false,
                            isMutable: false
                        )
                        // Add the updated predecessor entry to the result
                        insulinDoseEvents.append(updatedPredecessorEntry)
                    }
                }
            }

            // Create a new dose entry for the current event
            let currentEndDate = event.timestamp.addingTimeInterval(TimeInterval(minutes: Double(duration)))
            let newDoseEntry = DoseEntry(
                type: .tempBasal,
                startDate: event.timestamp,
                endDate: currentEndDate,
                value: Double(value),
                unit: .units,
                decisionId: nil,
                deliveredUnits: Double(value),
                syncIdentifier: event.id,
                scheduledBasalRate: LoopQuantity(
                    unit: .internationalUnitsPerHour,
                    doubleValue: Double(currentBasalRate.rate)
                ),
                insulinType: insulinType(for: event),
                automatic: true,
                manuallyEntered: false,
                isMutable: false
            )
            // Add the new event entry to the result
            insulinDoseEvents.append(newDoseEntry)
        }

        return insulinDoseEvents
    }

    private func getCurrentBasalRate() -> BasalProfileEntry? {
        let now = Date()
        let calendar = Calendar.current

        let basalEntries = storage.retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self)
            ?? [BasalProfileEntry](from: OpenAPS.defaults(for: OpenAPS.Settings.basalProfile))
            ?? []

        var currentRate: BasalProfileEntry = basalEntries[0]

        for (index, entry) in basalEntries.enumerated() {
            guard let entryTime = TherapySettingsUtil.parseTime(entry.start) else {
                warning(.settings, "Basal profile entry has invalid start time \(entry.start)")
                continue
            }

            let entryComponents = calendar.dateComponents([.hour, .minute, .second], from: entryTime)
            let entryStartTime = calendar.date(
                bySettingHour: entryComponents.hour!,
                minute: entryComponents.minute!,
                second: entryComponents.second!,
                of: now
            )!

            let entryEndTime: Date
            if index < basalEntries.count - 1,
               let nextEntryTime = TherapySettingsUtil.parseTime(basalEntries[index + 1].start)
            {
                let nextEntryComponents = calendar.dateComponents([.hour, .minute, .second], from: nextEntryTime)
                entryEndTime = calendar.date(
                    bySettingHour: nextEntryComponents.hour!,
                    minute: nextEntryComponents.minute!,
                    second: nextEntryComponents.second!,
                    of: now
                )!
            } else {
                entryEndTime = calendar.date(byAdding: .day, value: 1, to: entryStartTime)!
            }

            if now >= entryStartTime, now < entryEndTime {
                currentRate = entry
            }
        }

        return currentRate
    }
}

/// Glucose Upload Functionality
extension BaseTidepoolManager {
    func uploadGlucose() async {
        guard tidepoolService != nil else { return }
        await uploadSerializer.enqueue(.glucose) { [weak self] generation in
            await self?.performGlucoseUpload(generation: generation)
        }
    }

    /// Runs inside the serializer; fetches pending samples (CGM and manual) at run time so
    /// coalesced requests lose nothing.
    private func performGlucoseUpload(generation: Int) async {
        guard let tidepoolService = self.tidepoolService else { return }

        let glucose: [StoredGlucoseSample]
        do {
            let cgmGlucose = try await glucoseStorage.getGlucoseNotYetUploadedToTidepool()
            let manualGlucose = try await glucoseStorage.getManualGlucoseNotYetUploadedToTidepool()
            glucose = cgmGlucose + manualGlucose
        } catch {
            warning(.tidepool, "Failed to load pending glucose for Tidepool upload", error: error)
            return
        }
        guard !glucose.isEmpty else { return }

        for chunk in glucose.chunks(ofCount: tidepoolService.glucoseDataLimit ?? 100) {
            guard await uploadSerializer.isCurrent(generation) else { return }

            let result = await TidepoolUploadSerializer.awaitUpload("glucose") {
                try await tidepoolService.uploadGlucoseData(chunk)
            }

            switch result {
            case .success:
                info(.tidepool, "Uploaded \(chunk.count) glucose values to Tidepool")
                // After successful upload, update the isUploadedToTidepool flag in Core Data
                await updateGlucoseAsUploaded(Array(chunk))
            case let .failure(error):
                warning(.tidepool, "Tidepool upload of \(chunk.count) glucose values failed", error: error)
            }
        }
    }

    private func updateGlucoseAsUploaded(_ glucose: [StoredGlucoseSample]) async {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "updateGlucoseAsUploaded"
        await context.perform {
            let ids = glucose.map(\.syncIdentifier) as NSArray
            let fetchRequest: NSFetchRequest<GlucoseStored> = GlucoseStored.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "id IN %@", ids)

            do {
                let results = try context.fetch(fetchRequest)
                for result in results {
                    result.isUploadedToTidepool = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch let error as NSError {
                warning(.storage, "Failed to mark glucose as uploaded to Tidepool", error: error)
            }
        }
    }
}

/// Settings Upload Functionality
extension BaseTidepoolManager {
    /// Debounces settings upload requests.
    /// Cancels any pending upload and schedules a new one after the debounce delay.
    /// This prevents redundant uploads when multiple settings observers fire in rapid succession.
    /// All access to `pendingSettingsUpload` is serialized on `processQueue`.
    private func scheduleSettingsUpload() {
        processQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingSettingsUpload?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                Task {
                    await self.uploadSettings()
                }
            }
            self.pendingSettingsUpload = workItem
            self.processQueue.asyncAfter(
                deadline: .now() + Self.settingsUploadDebounceDelay,
                execute: workItem
            )
        }
    }

    func uploadSettings() async {
        guard tidepoolService is TidepoolService else { return }
        await uploadSerializer.enqueue(.settings) { [weak self] _ in
            await self?.performSettingsUpload()
        }
    }

    /// Runs inside the serializer; builds the payload at run time so a coalesced request
    /// uploads the latest settings state.
    private func performSettingsUpload() async {
        guard let tidepoolService = self.tidepoolService as? TidepoolService else {
            return
        }

        // Get CGM device info (lazily resolved to avoid circular dependency)
        let fetchGlucoseManager = resolver?.resolve(FetchGlucoseManager.self)
        let cgmDevice = fetchGlucoseManager?.cgmManager?.cgmManagerStatus.device

        guard let presets = await fetchPresetsForTidepool(),
              let built = createStoredSettings(
                  cgmDevice: cgmDevice,
                  overridePresets: presets.overrides,
                  tempTargetPresets: presets.tempTargets
              )
        else {
            return
        }
        let (settings, algorithmSettings) = built

        let result = await TidepoolUploadSerializer.awaitUpload("settings") {
            try await tidepoolService.uploadSettingsData(
                [settings],
                algorithmSettings: algorithmSettings.map { [settings.syncIdentifier: $0] } ?? [:]
            )
        }
        switch result {
        case .success:
            info(.tidepool, "Settings uploaded to Tidepool")
        case let .failure(error):
            warning(.tidepool, "Tidepool settings upload failed", error: error)
        }
    }
}

// MARK: - Settings Change Observers

extension BaseTidepoolManager: SettingsObserver {
    func settingsDidChange(_ settings: TrioSettings) {
        // Only trigger upload when therapy-relevant properties change.
        // TrioSettings has ~56 properties, most are UI-only (badges, colors, etc.).
        let dosingSettings = TidepoolAlgorithmSettings.DosingSettings(settings)
        let dosingSettingsChanged = lastDosingSettings != dosingSettings
        let unitsChanged = lastUnits != settings.units

        lastDosingSettings = dosingSettings
        lastUnits = settings.units

        guard dosingSettingsChanged || unitsChanged else { return }
        scheduleSettingsUpload()
    }
}

extension BaseTidepoolManager: PreferencesObserver {
    func preferencesDidChange(_: Preferences) {
        scheduleSettingsUpload()
    }
}

extension BaseTidepoolManager: StatefulPluggableDelegate {
    func pluginDidUpdateState(_: LoopKit.StatefulPluggable) {}

    func pluginWantsDeletion(_: LoopKit.StatefulPluggable) {
        // deleteService() logs out right after, which would raise the re-login alert
        tidepoolService?.serviceDelegate = nil
        tidepoolService = nil
        sessionSubscription = nil
        setLoginRequired(false)
        trioAlertManager.retractAlert(identifier: Self.authenticationAlertIdentifier)
    }
}

// MARK: - Settings Conversion

extension BaseTidepoolManager {
    /// Reads the override and temp target presets on a background context.
    /// Returns nil when they can't be read, so the upload is skipped rather than recording settings without presets.
    private func fetchPresetsForTidepool() async -> TidepoolAlgorithmSettings.Presets? {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "fetchPresetsForTidepool"
        return await context.perform {
            let overrideRequest = NSFetchRequest<OverrideStored>(entityName: "OverrideStored")
            overrideRequest.predicate = NSPredicate.allOverridePresets
            overrideRequest.sortDescriptors = [NSSortDescriptor(keyPath: \OverrideStored.orderPosition, ascending: true)]
            let tempTargetRequest = NSFetchRequest<TempTargetStored>(entityName: "TempTargetStored")
            tempTargetRequest.predicate = NSPredicate.allTempTargetPresets
            tempTargetRequest.sortDescriptors = [NSSortDescriptor(keyPath: \TempTargetStored.orderPosition, ascending: true)]
            do {
                return TidepoolAlgorithmSettings.Presets(
                    overrides: try context.fetch(overrideRequest),
                    tempTargets: try context.fetch(tempTargetRequest)
                )
            } catch {
                warning(.tidepool, "Tidepool settings upload skipped: presets could not be loaded", error: error)
                return nil
            }
        }
    }

    /// Creates a StoredSettings object from current Trio settings, and the oref settings that StoredSettings
    /// has no field for (uploaded in the controllerSettings payload).
    /// - Parameter cgmDevice: Optional CGM device info (pass from FetchGlucoseManager to avoid circular dependency)
    func createStoredSettings(
        cgmDevice: HKDevice? = nil,
        overridePresets: [TidepoolAlgorithmSettings.OverridePreset] = [],
        tempTargetPresets: [TidepoolAlgorithmSettings.TempTargetPreset] = []
    ) -> (StoredSettings, [String: Any]?)? {
        guard let basalProfile: [BasalProfileEntry] = storage
            .retrieve(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self),
            let carbRatios: CarbRatios = storage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self),
            let insulinSensitivities: InsulinSensitivities = storage.retrieve(
                OpenAPS.Settings.insulinSensitivities,
                as: InsulinSensitivities.self
            ),
            let bgTargets: BGTargets = storage.retrieve(OpenAPS.Settings.bgTargets, as: BGTargets.self)
        else {
            warning(.tidepool, "Tidepool settings upload skipped: therapy settings could not be loaded")
            return nil
        }

        let pumpSettings = settingsManager.pumpSettings
        let preferences: Preferences? = storage.retrieve(OpenAPS.Settings.preferences, as: Preferences.self)

        let basalRateSchedule = convertBasalProfile(basalProfile)
        let carbRatioSchedule = convertCarbRatios(carbRatios)
        let insulinSensitivitySchedule = convertInsulinSensitivities(insulinSensitivities)
        let glucoseTargetRangeSchedule = convertBGTargets(bgTargets)

        let pumpDevice = apsManager.pumpManager?.status.device
        let bgUnit: LoopUnit = settingsManager.settings.units == .mmolL ? .millimolesPerLiter : .milligramsPerDeciliter

        // threshold_setting is always stored in mg/dL; TidepoolServiceKit calls
        // convertTo(unit:) internally, so we pass it through in its native unit
        let suspendThreshold: GlucoseThreshold? = preferences.map { prefs in
            let thresholdValue = Double(prefs.threshold_setting)
            return GlucoseThreshold(unit: .milligramsPerDeciliter, value: thresholdValue)
        }

        let algorithmSettings = TidepoolAlgorithmSettings(
            preferences: preferences,
            trioSettings: TidepoolAlgorithmSettings.DosingSettings(settingsManager.settings),
            overridePresets: overridePresets,
            tempTargetPresets: tempTargetPresets
        )
        let insulinType = apsManager.pumpManager?.status.insulinType
        let insulinModel = convertInsulinModel(preferences: preferences, pumpSettings: pumpSettings)

        let fingerprint = Self.settingsFingerprint(
            basalProfile: basalProfile,
            carbRatios: carbRatios,
            insulinSensitivities: insulinSensitivities,
            bgTargets: bgTargets,
            pumpSettings: pumpSettings,
            preferences: preferences,
            dosingMode: settingsManager.settings.dosingMode,
            units: settingsManager.settings.units,
            insulinType: insulinType,
            insulinModel: insulinModel,
            algorithmSettings: algorithmSettings
        )

        let storedSettings = StoredSettings(
            date: Date(),
            controllerTimeZone: TimeZone.current,
            dosingEnabled: settingsManager.settings.dosingMode.automation != .off,
            glucoseTargetRangeSchedule: glucoseTargetRangeSchedule,
            preMealTargetRange: nil,
            overridePresets: [],
            maximumBasalRatePerHour: Double(pumpSettings.maxBasal),
            maximumBolus: Double(pumpSettings.maxBolus),
            suspendThreshold: suspendThreshold,
            insulinType: insulinType,
            defaultRapidActingModel: insulinModel,
            basalRateSchedule: basalRateSchedule,
            insulinSensitivitySchedule: insulinSensitivitySchedule,
            carbRatioSchedule: carbRatioSchedule,
            notificationSettings: nil,
            controllerDevice: createControllerDevice(),
            cgmDevice: cgmDevice,
            pumpDevice: pumpDevice,
            bloodGlucoseUnit: bgUnit,
            syncIdentifier: syncIdentifier(forFingerprint: fingerprint)
        )
        return (storedSettings, algorithmSettings.dictionary)
    }

    /// The sync identifier for settings with this fingerprint: unchanged settings keep their identifier, and
    /// every change gets a new one, including a change back to settings used before (A → B → A).
    /// Tidepool's dataset deduplicator acts on the origin id, which comes from the sync identifier, so reusing
    /// an earlier identifier would overwrite the record of the earlier period instead of adding a new one.
    private func syncIdentifier(forFingerprint fingerprint: String) -> UUID {
        if fingerprint == lastSettingsFingerprint,
           let stored = lastSettingsSyncIdentifier,
           let identifier = UUID(uuidString: stored)
        {
            return identifier
        }
        let identifier = UUID()
        lastSettingsFingerprint = fingerprint
        lastSettingsSyncIdentifier = identifier.uuidString
        return identifier
    }

    private func convertBasalProfile(_ entries: [BasalProfileEntry]) -> BasalRateSchedule? {
        let items = entries.map { entry in
            let startTime = TimeInterval(entry.minutes * 60)
            return RepeatingScheduleValue(startTime: startTime, value: Double(entry.rate))
        }
        return BasalRateSchedule(dailyItems: items, timeZone: TimeZone.current)
    }

    private func convertCarbRatios(_ carbRatios: CarbRatios) -> CarbRatioSchedule? {
        let items = carbRatios.schedule.map { entry in
            let startTime = TimeInterval(entry.offset * 60)
            return RepeatingScheduleValue(startTime: startTime, value: Double(entry.ratio))
        }
        return CarbRatioSchedule(unit: .gram, dailyItems: items, timeZone: TimeZone.current)
    }

    private func convertInsulinSensitivities(_ sensitivities: InsulinSensitivities) -> InsulinSensitivitySchedule? {
        // sensitivities.units comes from the data model itself, not the user's display preference
        let unit: LoopUnit = sensitivities.units == .mgdL ? .milligramsPerDeciliter : .millimolesPerLiter
        let items = sensitivities.sensitivities.map { entry in
            let startTime = TimeInterval(entry.offset * 60)
            return RepeatingScheduleValue(startTime: startTime, value: Double(entry.sensitivity))
        }
        return InsulinSensitivitySchedule(unit: unit, dailyItems: items, timeZone: TimeZone.current)
    }

    private func convertBGTargets(_ bgTargets: BGTargets) -> GlucoseRangeSchedule? {
        // bgTargets.units comes from the data model itself, not the user's display preference
        let unit: LoopUnit = bgTargets.units == .mgdL ? .milligramsPerDeciliter : .millimolesPerLiter
        let items = bgTargets.targets.map { entry in
            let startTime = TimeInterval(entry.offset * 60)
            let minValue = Double(entry.low)
            let maxValue = Double(entry.high)
            return RepeatingScheduleValue(startTime: startTime, value: DoubleRange(minValue: minValue, maxValue: maxValue))
        }
        let schedule = DailyQuantitySchedule(unit: unit, dailyItems: items, timeZone: TimeZone.current)
        return schedule.map { GlucoseRangeSchedule(rangeSchedule: $0) }
    }

    private func convertInsulinModel(preferences: Preferences?, pumpSettings: PumpSettings) -> StoredInsulinModel? {
        guard let curve = preferences?.curve else { return nil }

        let modelType: StoredInsulinModel.ModelType
        let preset: ExponentialInsulinModelPreset
        switch curve {
        case .bilinear,
             .rapidActing:
            modelType = .rapidAdult
            preset = .rapidActingAdult
        case .ultraRapid:
            // Distinguish Fiasp vs Lyumjev using the pump's configured insulin type
            let isLyumjev = apsManager.pumpManager?.status.insulinType == .lyumjev
            modelType = isLyumjev ? .lyumjev : .fiasp
            preset = isLyumjev ? .lyumjev : .fiasp
        }

        let dia = Double(pumpSettings.insulinActionCurve)

        // Use custom peak time if enabled, otherwise fall back to LoopKit preset default
        let peakActivity: TimeInterval
        if let prefs = preferences, prefs.useCustomPeakTime {
            peakActivity = .minutes(Double(prefs.insulinPeakTime))
        } else {
            peakActivity = preset.peakActivity
        }

        return StoredInsulinModel(
            modelType: modelType,
            delay: preset.delay,
            actionDuration: .hours(dia),
            peakActivity: peakActivity
        )
    }

    /// A hash of everything the settings upload carries, so any change to it is detected.
    static func settingsFingerprint(
        basalProfile: [BasalProfileEntry],
        carbRatios: CarbRatios,
        insulinSensitivities: InsulinSensitivities,
        bgTargets: BGTargets,
        pumpSettings: PumpSettings,
        preferences: Preferences?,
        dosingMode: DosingMode,
        units: GlucoseUnits,
        insulinType: InsulinType?,
        insulinModel: StoredInsulinModel?,
        algorithmSettings: TidepoolAlgorithmSettings
    ) -> String {
        var hasher = SHA256()

        for entry in basalProfile {
            hasher.update(data: Data("\(entry.minutes):\(entry.rate)".utf8))
        }
        for entry in carbRatios.schedule {
            hasher.update(data: Data("\(entry.offset):\(entry.ratio)".utf8))
        }
        hasher.update(data: Data("isfUnits:\(insulinSensitivities.units.rawValue)".utf8))
        for entry in insulinSensitivities.sensitivities {
            hasher.update(data: Data("\(entry.offset):\(entry.sensitivity)".utf8))
        }
        hasher.update(data: Data("targetUnits:\(bgTargets.units.rawValue)".utf8))
        for entry in bgTargets.targets {
            hasher.update(data: Data("\(entry.offset):\(entry.low):\(entry.high)".utf8))
        }

        hasher.update(data: Data("maxBasal:\(pumpSettings.maxBasal)".utf8))
        hasher.update(data: Data("maxBolus:\(pumpSettings.maxBolus)".utf8))
        hasher.update(data: Data("dia:\(pumpSettings.insulinActionCurve)".utf8))

        if let prefs = preferences {
            hasher.update(data: Data("threshold:\(prefs.threshold_setting)".utf8))
        }

        hasher.update(data: Data("dosingMode:\(dosingMode.rawValue)".utf8))
        hasher.update(data: Data("units:\(units.rawValue)".utf8))
        hasher.update(data: Data("insulinType:\(insulinType.map { String(describing: $0) } ?? "none")".utf8))
        if let model = insulinModel {
            hasher.update(data: Data(
                "insulinModel:\(model.modelType.rawValue):\(model.delay):\(model.actionDuration):\(model.peakActivity)".utf8
            ))
        }
        hasher.update(data: algorithmSettings.canonicalData)

        return Data(hasher.finalize()).base64EncodedString()
    }

    private func createControllerDevice() -> StoredSettings.ControllerDevice {
        let device = UIDevice.current
        return StoredSettings.ControllerDevice(
            name: "Trio",
            systemName: device.systemName,
            systemVersion: device.systemVersion,
            model: device.model,
            modelIdentifier: device.getDeviceId
        )
    }
}

// Service extension for rawValue
extension Service {
    typealias RawValue = [String: Any]

    var rawValue: RawValue {
        [
            "serviceIdentifier": pluginIdentifier,
            "state": rawState
        ]
    }
}
