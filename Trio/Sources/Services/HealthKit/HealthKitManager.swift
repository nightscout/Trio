import Combine
import CoreData
import Foundation
import HealthKit
import LoopKit
import LoopKitUI
import Swinject

protocol HealthKitManager {
    /// Check all needed permissions
    /// Return false if one or more permissions are deny or not choosen
    var hasGrantedFullWritePermissions: Bool { get }
    /// Check availability to save data of BG type to Health store
    func hasGlucoseWritePermission() -> Bool
    /// Requests user to give permissions on using HealthKit
    func requestPermission() async throws -> Bool
    /// Checks whether permissions are granted for Trio to write to Health
    func checkWriteToHealthPermissions(objectTypeToHealthStore: HKObjectType) -> Bool
    /// Save blood glucose to Health store
    func uploadGlucose() async
    /// Save carbs to Health store
    func uploadCarbs() async
    /// Save Insulin to Health store
    func uploadInsulin() async
    /// Delete glucose with syncID
    func deleteGlucose(syncID: String) async
    /// delete carbs with syncID
    func deleteMealData(byID id: String, sampleType: HKSampleType) async
    /// delete insulin with syncID
    func deleteInsulin(syncID: String) async
}

public enum AppleHealthConfig {
    // unwraped HKObjects
    static var writePermissions: Set<HKSampleType> {
        Set([healthBGObject, healthCarbObject, healthFatObject, healthProteinObject, healthInsulinObject].compactMap { $0 }) }

    // link to object in HealthKit
    static let healthBGObject = HKObjectType.quantityType(forIdentifier: .bloodGlucose)
    static let healthCarbObject = HKObjectType.quantityType(forIdentifier: .dietaryCarbohydrates)
    static let healthFatObject = HKObjectType.quantityType(forIdentifier: .dietaryFatTotal)
    static let healthProteinObject = HKObjectType.quantityType(forIdentifier: .dietaryProtein)
    static let healthInsulinObject = HKObjectType.quantityType(forIdentifier: .insulinDelivery)

    // MetaDataKey of Trio data in HealthStore
    static let TrioInsulinType = "Trio Insulin Type"

    // Same key and values as Loop writes, so other apps recognize the insulin
    static let loopKitInsulinType = "com.loopkit.InsulinKit.MetadataKeyInsulinType"

    static func insulinTypeMetadata(_ insulinType: InsulinType?) -> [String: Any] {
        var metadata: [String: Any] = [TrioInsulinType: insulinType?.title ?? ""]
        if let insulinType { metadata[loopKitInsulinType] = insulinType.healthKitRepresentation }
        return metadata
    }
}

final class BaseHealthKitManager: HealthKitManager, Injectable {
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var healthKitStore: HKHealthStore!
    @Injected() private var settingsManager: SettingsManager!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var carbsStorage: CarbsStorage!
    @Injected() private var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() private var deviceDataManager: DeviceDataManager!

    let viewContext = CoreDataStack.shared.persistentContainer.viewContext

    // MARK: - Upload triggers

    //
    // Each upload pipeline is driven by an NSFetchedResultsController whose predicate is the
    // "not yet uploaded to Health" set. The controller fires whenever un-uploaded items appear
    // (or drop out after a successful upload), which we use to (re-)trigger the matching upload.
    // Bound to the viewContext, it also picks up batch-inserted glucose via the persistent history
    // merge in CoreDataStack — replacing the previous changedObjects publisher plus the separate
    // glucoseStorage.updatePublisher fallback.

    let glucoseUploadControllerDelegate = FetchedResultsControllerDelegate()
    private lazy var glucoseUploadController: NSFetchedResultsController<GlucoseStored> = {
        let request = NSFetchRequest<GlucoseStored>(entityName: "GlucoseStored")
        request.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: true)]
        request.predicate = NSPredicate.glucoseNotYetUploadedToHealth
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
        request.predicate = NSPredicate.carbsNotYetUploadedToHealth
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
        request.predicate = NSPredicate.pumpEventsNotYetUploadedToHealth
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

    var isAvailableOnCurrentDevice: Bool {
        HKHealthStore.isHealthDataAvailable()
    }

    init(resolver: Resolver) {
        injectServices(resolver)

        registerUploadControllers()

        guard isAvailableOnCurrentDevice,
              AppleHealthConfig.healthBGObject != nil else { return }

        debug(.healthKit, "HealthKit manager created")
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

        // performFetch must run on the viewContext's queue (main).
        Task { @MainActor in
            do {
                try self.glucoseUploadController.performFetch()
                try self.carbsUploadController.performFetch()
                try self.insulinUploadController.performFetch()
            } catch {
                warning(.healthKit, "Setting up Apple Health upload controllers failed", error: error)
            }
        }
    }

    func checkWriteToHealthPermissions(objectTypeToHealthStore: HKObjectType) -> Bool {
        healthKitStore.authorizationStatus(for: objectTypeToHealthStore) == .sharingAuthorized
    }

    var hasGrantedFullWritePermissions: Bool {
        Set(AppleHealthConfig.writePermissions.map { healthKitStore.authorizationStatus(for: $0) })
            .intersection([.sharingDenied, .notDetermined])
            .isEmpty
    }

    func hasGlucoseWritePermission() -> Bool {
        AppleHealthConfig.healthBGObject.map { checkWriteToHealthPermissions(objectTypeToHealthStore: $0) } ?? false
    }

    func requestPermission() async throws -> Bool {
        guard isAvailableOnCurrentDevice else {
            throw HKError.notAvailableOnCurrentDevice
        }

        return try await withCheckedThrowingContinuation { continuation in
            healthKitStore.requestAuthorization(
                toShare: AppleHealthConfig.writePermissions,
                read: nil
            ) { status, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: status)
                }
            }
        }
    }

    // Glucose Upload

    func uploadGlucose() async {
        do {
            let glucose = try await glucoseStorage.getGlucoseNotYetUploadedToHealth()
            await uploadGlucose(glucose)

            let manualGlucose = try await glucoseStorage.getManualGlucoseNotYetUploadedToHealth()
            await uploadGlucose(manualGlucose)
        } catch {
            warning(.healthKit, "Fetching glucose for Apple Health upload failed", error: error)
        }
    }

    func uploadGlucose(_ glucose: [BloodGlucose]) async {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = AppleHealthConfig.healthBGObject,
              checkWriteToHealthPermissions(objectTypeToHealthStore: sampleType),
              glucose.isNotEmpty
        else { return }

        do {
            // Create HealthKit samples from all the passed glucose values
            let glucoseSamples = glucose.compactMap { glucoseSample -> HKQuantitySample? in
                guard let glucoseValue = glucoseSample.glucose else { return nil }

                return HKQuantitySample(
                    type: sampleType,
                    quantity: HKQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(glucoseValue)),
                    start: glucoseSample.dateString,
                    end: glucoseSample.dateString,
                    metadata: [
                        HKMetadataKeyExternalUUID: glucoseSample.id,
                        HKMetadataKeySyncIdentifier: glucoseSample.id,
                        HKMetadataKeySyncVersion: 1,
                        AppleHealthConfig.TrioInsulinType: deviceDataManager?.pumpManager?.status.insulinType?.title ?? ""
                    ]
                )
            }

            guard glucoseSamples.isNotEmpty else {
                debug(.healthKit, "No glucose samples to upload")
                return
            }

            // Attempt to save the blood glucose samples to Apple Health
            try await healthKitStore.save(glucoseSamples)
            debug(.healthKit, "Uploaded \(glucoseSamples.count) glucose samples to Apple Health")

            // After successful upload, update the isUploadedToHealth flag in Core Data
            await updateGlucoseAsUploaded(glucose)

        } catch {
            warning(.healthKit, "Uploading glucose samples to Apple Health failed", error: error)
        }
    }

    private func updateGlucoseAsUploaded(_ glucose: [BloodGlucose]) async {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "updateGlucoseAsUploaded"
        await context.perform {
            let ids = glucose.map(\.id) as NSArray
            let fetchRequest: NSFetchRequest<GlucoseStored> = GlucoseStored.fetchRequest()
            fetchRequest.predicate = NSPredicate(format: "id IN %@", ids)

            do {
                let results = try context.fetch(fetchRequest)
                for result in results {
                    result.isUploadedToHealth = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch {
                warning(.healthKit, "Marking glucose as uploaded to Apple Health failed", error: error)
            }
        }
    }

    // Carbs Upload

    func uploadCarbs() async {
        do {
            let carbs = try await carbsStorage.getCarbsNotYetUploadedToHealth()
            await uploadCarbs(carbs)
        } catch {
            warning(.healthKit, "Fetching carbs for Apple Health upload failed", error: error)
        }
    }

    func uploadCarbs(_ carbs: [CarbsEntry]) async {
        guard settingsManager.settings.useAppleHealth,
              let carbSampleType = AppleHealthConfig.healthCarbObject,
              let fatSampleType = AppleHealthConfig.healthFatObject,
              let proteinSampleType = AppleHealthConfig.healthProteinObject,
              checkWriteToHealthPermissions(objectTypeToHealthStore: carbSampleType),
              carbs.isNotEmpty
        else { return }

        do {
            var samples: [HKQuantitySample] = []

            // Create HealthKit samples for carbs, fat, and protein
            for allSamples in carbs {
                guard let id = allSamples.id else { continue }
                let fpuID = allSamples.fpuID ?? id
                let startDate = allSamples.actualDate ?? Date()

                // Carbs Sample (only if value is greater than 0)
                let carbValue = allSamples.carbs
                if carbValue > 0 {
                    let carbSample = HKQuantitySample(
                        type: carbSampleType,
                        quantity: HKQuantity(unit: .gram(), doubleValue: Double(carbValue)),
                        start: startDate,
                        end: startDate,
                        metadata: [
                            HKMetadataKeyExternalUUID: id,
                            HKMetadataKeySyncIdentifier: id,
                            HKMetadataKeySyncVersion: 1
                        ]
                    )
                    samples.append(carbSample)
                }

                // Fat Sample (only if value is greater than 0)
                if let fatValue = allSamples.fat, fatValue > 0 {
                    let fatSample = HKQuantitySample(
                        type: fatSampleType,
                        quantity: HKQuantity(unit: .gram(), doubleValue: Double(fatValue)),
                        start: startDate,
                        end: startDate,
                        metadata: [
                            HKMetadataKeyExternalUUID: fpuID,
                            HKMetadataKeySyncIdentifier: fpuID,
                            HKMetadataKeySyncVersion: 1
                        ]
                    )
                    samples.append(fatSample)
                }

                // Protein Sample (only if value is greater than 0)
                if let proteinValue = allSamples.protein, proteinValue > 0 {
                    let proteinSample = HKQuantitySample(
                        type: proteinSampleType,
                        quantity: HKQuantity(unit: .gram(), doubleValue: Double(proteinValue)),
                        start: startDate,
                        end: startDate,
                        metadata: [
                            HKMetadataKeyExternalUUID: fpuID,
                            HKMetadataKeySyncIdentifier: fpuID,
                            HKMetadataKeySyncVersion: 1
                        ]
                    )
                    samples.append(proteinSample)
                }
            }

            // Attempt to save the samples to Apple Health
            guard samples.isNotEmpty else {
                debug(.healthKit, "No carb samples to upload")
                return
            }

            try await healthKitStore.save(samples)
            debug(.healthKit, "Uploaded \(samples.count) carb samples to Apple Health")

            // After successful upload, update the isUploadedToHealth flag in Core Data
            await updateCarbsAsUploaded(carbs)

        } catch {
            warning(.healthKit, "Uploading carb samples to Apple Health failed", error: error)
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
                    result.isUploadedToHealth = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch {
                warning(.healthKit, "Marking carbs as uploaded to Apple Health failed", error: error)
            }
        }
    }

    // Insulin Upload

    func uploadInsulin() async {
        do {
            let events = try await pumpHistoryStorage.getPumpHistoryNotYetUploadedToHealth()
            await uploadInsulin(events)
        } catch {
            warning(.healthKit, "Fetching insulin for Apple Health upload failed", error: error)
        }
    }

    func uploadInsulin(_ insulinEvents: [PumpHistoryEvent]) async {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = AppleHealthConfig.healthInsulinObject,
              checkWriteToHealthPermissions(objectTypeToHealthStore: sampleType),
              insulinEvents.isNotEmpty else { return }

        do {
            let context = CoreDataStack.shared.newTaskContext()
            context.name = "uploadInsulin"
            let fetchedInsulinEntries = try await CoreDataStack.shared.fetchEntitiesAsync(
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

            var insulinSamples: [HKQuantitySample] = []

            try await context.perform {
                guard let existingTempBasalEntries = fetchedInsulinEntries as? [PumpEventStored] else {
                    throw CoreDataError.fetchError(function: #function, file: #file)
                }

                for event in insulinEvents {
                    switch event.type {
                    case .bolus:
                        // For bolus events, create a HealthKit sample directly
                        if let sample = self.createSample(for: event, sampleType: sampleType) {
                            insulinSamples.append(sample)
                        }
                    case .tempBasal:
                        // For temp basal events, process them and adjust overlapping durations if necessary
                        guard let duration = event.duration, let amount = event.amount else { continue }

                        // pump-reported delivery wins; rate x duration is the fallback
                        let value = event.deliveredUnits ?? (Decimal(duration) / 60.0) * amount
                        let valueRounded = self.deviceDataManager?.pumpManager?
                            .roundToSupportedBolusVolume(units: Double(value)) ?? Double(value)

                        // Use binary search for efficient lookup of matching entry
                        if let matchingIndex = self.binarySearch(entries: existingTempBasalEntries, timestamp: event.timestamp) {
                            let predecessorIndex = matchingIndex - 1

                            if predecessorIndex >= 0 {
                                let predecessorEntry = existingTempBasalEntries[predecessorIndex]

                                if let adjustedSample = self.processPredecessorEntry(
                                    predecessorEntry,
                                    nextEventTimestamp: event.timestamp,
                                    sampleType: sampleType
                                ) {
                                    insulinSamples.append(adjustedSample)
                                }
                            }

                            let newEvent = PumpHistoryEvent(
                                id: event.id,
                                type: .tempBasal,
                                timestamp: event.timestamp,
                                amount: Decimal(valueRounded),
                                duration: event.duration
                            )

                            if let sample = self.createSample(for: newEvent, sampleType: sampleType) {
                                insulinSamples.append(sample)
                            }
                        }

                    default:
                        break
                    }
                }
            }

            do {
                guard insulinSamples.isNotEmpty else {
                    debug(.healthKit, "No insulin samples to upload")
                    return
                }

                try await healthKitStore.save(insulinSamples)
                debug(.healthKit, "Uploaded \(insulinSamples.count) insulin samples to Apple Health")
                await updateInsulinAsUploaded(insulinEvents)
            } catch {
                warning(.healthKit, "Uploading insulin samples to Apple Health failed", error: error)
            }
        } catch {
            warning(.healthKit, "Fetching temp basals for Apple Health upload failed", error: error)
        }
    }

    // Helper function to perform binary search on the sorted entries by timestamp
    private func binarySearch(entries: [PumpEventStored], timestamp: Date) -> Int? {
        var lowerBound = 0
        var upperBound = entries.count - 1

        while lowerBound <= upperBound {
            let midIndex = (lowerBound + upperBound) / 2
            guard let midTimestamp = entries[midIndex].timestamp else { return nil }

            if midTimestamp == timestamp {
                return midIndex
            } else if midTimestamp < timestamp {
                lowerBound = midIndex + 1
            } else {
                upperBound = midIndex - 1
            }
        }

        return nil
    }

    /// Insulin type recorded with the dose; the pump's current type is only a
    /// fallback for rows stored before it was persisted per event. External
    /// doses are not the pump's insulin, so they get no fallback.
    private func insulinTypeMetadata(_ storedIdentifier: String?, isExternal: Bool = false) -> [String: Any] {
        if let storedIdentifier, let insulinType = InsulinType(identifier: storedIdentifier) {
            return AppleHealthConfig.insulinTypeMetadata(insulinType)
        }
        guard !isExternal else { return AppleHealthConfig.insulinTypeMetadata(nil) }
        return AppleHealthConfig.insulinTypeMetadata(deviceDataManager?.pumpManager?.status.insulinType)
    }

    // Helper function to create a HealthKit sample from a PumpHistoryEvent
    private func createSample(
        for event: PumpHistoryEvent,
        sampleType: HKQuantityType
    ) -> HKQuantitySample? {
        // Ensure the event has a valid insulin amount
        guard let insulinValue = event.amount else { return nil }

        // Determine the insulin delivery reason based on the event type
        let deliveryReason: HKInsulinDeliveryReason
        switch event.type {
        case .bolus:
            deliveryReason = .bolus
        case .tempBasal:
            deliveryReason = .basal
        default:
            return nil
        }

        // Calculate the end date based on the event duration
        let endDate = event.timestamp.addingTimeInterval(TimeInterval(minutes: Double(event.duration ?? 0)))

        // HealthKit raises an uncatchable exception for a sample that ends before it starts, which
        // terminates the app, so one misdated row would crash every upload attempt.
        guard endDate >= event.timestamp else {
            warning(
                .healthKit,
                "Skipping insulin sample \(event.id): ends \(endDate) before it starts \(event.timestamp)"
            )
            return nil
        }

        // Create the HealthKit quantity sample with the appropriate metadata
        let sample = HKQuantitySample(
            type: sampleType,
            quantity: HKQuantity(unit: .internationalUnit(), doubleValue: Double(insulinValue)),
            start: event.timestamp,
            end: endDate,
            metadata: [
                HKMetadataKeyExternalUUID: event.id,
                HKMetadataKeySyncIdentifier: event.id,
                HKMetadataKeySyncVersion: 1,
                HKMetadataKeyInsulinDeliveryReason: deliveryReason.rawValue
            ].merging(insulinTypeMetadata(event.insulinModel?.typeIdentifier, isExternal: event.isExternal ?? false)) { $1 }
        )

        return sample
    }

    // Helper function to process a predecessor temp basal entry and adjust overlapping durations
    private func processPredecessorEntry(
        _ predecessorEntry: PumpEventStored,
        nextEventTimestamp: Date,
        sampleType: HKQuantityType
    ) -> HKQuantitySample? {
        // Ensure the predecessor entry has the necessary data
        guard let predecessorTimestamp = predecessorEntry.timestamp,
              let predecessorEntryId = predecessorEntry.id else { return nil }

        // Calculate the original end date of the predecessor temp basal
        let predecessorDurationMinutes = predecessorEntry.tempBasal?.duration ?? 0
        let predecessorEndDate = predecessorTimestamp.addingTimeInterval(TimeInterval(predecessorDurationMinutes * 60))

        // Check if the predecessor temp basal overlaps with the next event
        if predecessorEndDate > nextEventTimestamp {
            // Same uncatchable-exception guard as `createSample`: the adjustment can only shorten
            // the span, never invert it.
            guard nextEventTimestamp >= predecessorTimestamp else {
                warning(
                    .healthKit,
                    "Skipping temporary basal \(predecessorEntryId): ends \(nextEventTimestamp) before it starts \(predecessorTimestamp)"
                )
                return nil
            }
            // Adjust the end date to the start of the next event to prevent overlap
            let adjustedEndDate = nextEventTimestamp
            // Precise duration in seconds
            let adjustedDuration = adjustedEndDate.timeIntervalSince(predecessorTimestamp)
            // Precise duration in hours
            let adjustedDurationHours = adjustedDuration / 3600

            // Calculate the insulin rate and adjusted delivered units;
            // a finalized row already reports what the truncated span delivered
            let predecessorEntryRate = predecessorEntry.tempBasal?.rate?.doubleValue ?? 0
            let adjustedDeliveredUnits = predecessorEntry.tempBasal?.deliveredUnits?.doubleValue
                ?? adjustedDurationHours * predecessorEntryRate
            let adjustedDeliveredUnitsRounded = deviceDataManager?.pumpManager?
                .roundToSupportedBolusVolume(units: adjustedDeliveredUnits) ?? adjustedDeliveredUnits

            // Create the HealthKit quantity sample with the appropriate metadata
            // Intentionally do it here manually and do not use `createSample()` to handle utmost precise `end`.
            let sample = HKQuantitySample(
                type: sampleType,
                quantity: HKQuantity(unit: .internationalUnit(), doubleValue: Double(adjustedDeliveredUnitsRounded)),
                start: predecessorTimestamp,
                end: adjustedEndDate,
                metadata: [
                    HKMetadataKeyExternalUUID: predecessorEntryId,
                    HKMetadataKeySyncIdentifier: predecessorEntryId,
                    HKMetadataKeySyncVersion: 2, // set the version # to 2, as we update an entry. initial version is 1.
                    HKMetadataKeyInsulinDeliveryReason: HKInsulinDeliveryReason.basal.rawValue
                ].merging(insulinTypeMetadata(predecessorEntry.insulinType)) { $1 }
            )

            // Create and return the HealthKit sample for the adjusted event
            return sample
        }

        // If there is no overlap, no adjustment is needed
        return nil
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
                    result.isUploadedToHealth = true
                }

                guard context.hasChanges else { return }
                try context.save()
            } catch {
                warning(.healthKit, "Marking insulin as uploaded to Apple Health failed", error: error)
            }
        }
    }

    // Delete Glucose/Carbs/Insulin

    func deleteGlucose(syncID: String) async {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = AppleHealthConfig.healthBGObject,
              checkWriteToHealthPermissions(objectTypeToHealthStore: sampleType)
        else { return }

        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            operatorType: .equalTo,
            value: syncID
        )

        do {
            try await deleteObjects(of: sampleType, predicate: predicate)
            debug(.healthKit, "Deleted glucose sample \(syncID) from Apple Health")
        } catch {
            warning(.healthKit, "Deleting glucose sample \(syncID) from Apple Health failed", error: error)
        }
    }

    func deleteMealData(byID id: String, sampleType: HKSampleType) async {
        guard settingsManager.settings.useAppleHealth else { return }

        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            operatorType: .equalTo,
            value: id
        )

        do {
            try await deleteObjects(of: sampleType, predicate: predicate)
            debug(.healthKit, "Deleted carb sample \(id) from Apple Health")
        } catch {
            warning(.healthKit, "Deleting carb sample \(id) from Apple Health failed", error: error)
        }
    }

    func deleteInsulin(syncID: String) async {
        guard settingsManager.settings.useAppleHealth,
              let sampleType = AppleHealthConfig.healthInsulinObject,
              checkWriteToHealthPermissions(objectTypeToHealthStore: sampleType)
        else {
            debug(.healthKit, "No Apple Health write permission, skipping insulin deletion")
            return
        }

        let predicate = HKQuery.predicateForObjects(
            withMetadataKey: HKMetadataKeySyncIdentifier,
            operatorType: .equalTo,
            value: syncID
        )

        do {
            try await deleteObjects(of: sampleType, predicate: predicate)
            debug(.healthKit, "Deleted insulin sample \(syncID) from Apple Health")
        } catch {
            warning(.healthKit, "Deleting insulin sample \(syncID) from Apple Health failed", error: error)
        }
    }

    private func deleteObjects(of sampleType: HKSampleType, predicate: NSPredicate) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            healthKitStore.deleteObjects(of: sampleType, predicate: predicate) { _, _, error in
                if let error = error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}

enum HealthKitPermissionRequestStatus {
    case needRequest
    case didRequest
}

enum HKError: Error {
    // HealthKit work only iPhone (not on iPad)
    case notAvailableOnCurrentDevice
    // Some data can be not available on current iOS-device
    case dataNotAvailable
}

private struct InsulinBolus {
    var id: String
    var amount: Decimal
    var date: Date
}

private struct InsulinBasal {
    var id: String
    var amount: Decimal
    var startDelivery: Date
    var endDelivery: Date
}
