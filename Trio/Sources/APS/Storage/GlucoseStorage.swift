import AVFAudio
import Combine
import CoreData
import Foundation
import LoopKit
import SwiftDate
import SwiftUI
import Swinject

protocol GlucoseStorage {
    var updatePublisher: AnyPublisher<Void, Never> { get }
    func storeGlucose(_ glucose: [BloodGlucose]) async throws
    func backfillGlucose(_ glucose: [BloodGlucose]) async throws
    func addManualGlucose(glucose: Int)
    func isGlucoseDataFresh(_ glucoseDate: Date?) -> Bool
    func syncDate() -> Date
    func filterTooFrequentGlucose(_ glucose: [BloodGlucose], at: Date) -> [BloodGlucose]
    func lastGlucoseDate() -> Date?
    func isGlucoseFresh() -> Bool
    func getGlucoseForAlgorithm(shouldSmoothGlucose: Bool, fetchHours: Decimal) async throws -> [BloodGlucose]
    func getGlucoseNotYetUploadedToNightscout() async throws -> [BloodGlucose]
    func getCGMStateNotYetUploadedToNightscout() async throws -> [NightscoutTreatment]
    func markCGMStateUploadedToNightscout(_ treatments: [NightscoutTreatment]) async
    func getGlucoseNotYetUploadedToHealth() async throws -> [BloodGlucose]
    func getManualGlucoseNotYetUploadedToHealth() async throws -> [BloodGlucose]
    func getGlucoseNotYetUploadedToTidepool() async throws -> [StoredGlucoseSample]
    func getManualGlucoseNotYetUploadedToTidepool() async throws -> [StoredGlucoseSample]
//    func getGlucoseStatus() async throws -> GlucoseStatus? // FIXME: prepared for later use
    var alarm: GlucoseAlarm? { get }
    func deleteGlucose(_ treatmentObjectID: NSManagedObjectID) async
}

final class BaseGlucoseStorage: GlucoseStorage, Injectable {
    private let processQueue = DispatchQueue(label: "BaseGlucoseStorage.processQueue")
    @Injected() private var storage: FileStorage!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() private var settingsManager: SettingsManager!

    private let updateSubject = PassthroughSubject<Void, Never>()

    var updatePublisher: AnyPublisher<Void, Never> {
        updateSubject.eraseToAnyPublisher()
    }

    private enum Config {
        static let filterTime: TimeInterval = 3.5 * 60
        static let minimumGlucose: Int = 39
    }

    private let makeContext: () -> NSManagedObjectContext

    init(resolver: Resolver, contextProvider: (() -> NSManagedObjectContext)? = nil) {
        makeContext = contextProvider ?? { CoreDataStack.shared.newTaskContext() }
        injectServices(resolver)
    }

    /// Backfills glucose values and stores in CoreData
    ///
    /// CGM managers will sometimes backfill glucose readings. To handle these backfilled values
    /// correctly, we need some logic to handle a few cases:
    ///  - _Not_ adding back previously deleted glucose
    ///  - Avoiding duplicate values for the same reading
    ///  - Avoiding overlapping glucose readings when switching sources
    ///  Of these corner cases, overlapping glucose readings when switching sources is both
    ///  the most challenging and most rare since it would happen if wearing two devices and
    ///  switching or moving from direct glucose handling to xdrip. It's not worth the complexity
    ///  to deal with source switching perfectly, so instead we will backfill glucose if and only if
    ///  it isn't within 3.5 minutes of an existing glucose reading, which is simple but not perfect.
    ///  But since this is a corner case that really shouldn't happen often, it's good enough.
    func backfillGlucose(_ glucose: [BloodGlucose]) async throws {
        let context = makeContext()
        context.name = "backfillGlucose"
        let clamped = clampToMinimum(dropFutureGlucose(glucose))

        try await context.perform {
            // remove already deleted glucose values
            let withoutDeletedGlucose = self.filterGlucoseValues(
                clamped,
                fetchRequest: DeletedGlucoseStored.fetchRequest(),
                timeBuffer: 1,
                context: context
            )

            // check for a 3.5 minute difference between existing values
            let filteredGlucose = self.filterGlucoseValues(
                withoutDeletedGlucose,
                fetchRequest: GlucoseStored.fetchRequest(),
                timeBuffer: 3.5 * 60,
                // Manual entries must not shadow CGM readings
                predicate: .cgmGlucose,
                context: context
            )

            guard !filteredGlucose.isEmpty else { return }

            do {
                // Store glucose values in Core Data
                try self.storeGlucoseInCoreData(filteredGlucose, context: context)
            } catch {
                throw CoreDataError.creationError(
                    function: #function,
                    file: #fileID
                )
            }
        }
    }

    func storeGlucose(_ glucose: [BloodGlucose]) async throws {
        let context = makeContext()
        context.name = "storeGlucose"
        let clamped = clampToMinimum(dropFutureGlucose(glucose))

        try await context.perform {
            // Get new glucose values that don't exist yet
            let newGlucose = self.filterGlucoseValues(
                clamped,
                fetchRequest: GlucoseStored.fetchRequest(),
                timeBuffer: 1,
                context: context
            )
            guard !newGlucose.isEmpty else { return }

            do {
                // Store glucose values in Core Data
                try self.storeGlucoseInCoreData(newGlucose, context: context)
            } catch {
                throw CoreDataError.creationError(
                    function: #function,
                    file: #fileID
                )
            }

            // Store CGM state if needed
            self.storeCGMState(clamped)
        }
    }

    /// Drops readings dated in the future, e.g. from a misparsed CGM backfill.
    /// A stored future reading would become the sync date and block all new CGM data.
    private func dropFutureGlucose(_ glucose: [BloodGlucose]) -> [BloodGlucose] {
        let limit = Date.glucoseFutureLimit
        let dropped = glucose.filter { $0.dateString > limit }
        guard dropped.isNotEmpty else { return glucose }
        warning(.cgm, "Dropped \(dropped.count) future-dated glucose readings: \(dropped.map(\.dateString))")
        return glucose.filter { $0.dateString <= limit }
    }

    /// Clamps CGM-sourced glucose readings to a minimum of `Config.minimumGlucose`
    /// (39 mg/dL — the official Libre/Dexcom algorithmic floor). Some CGM plugins
    /// (notably LibreTransmitter) deliberately bypass the vendor floor and forward
    /// values down to 1 mg/dL; the JS oref `glucose-get-last` filter then drops them
    /// (`> 38`) and the loop has no fresh BG during the most dangerous range. We
    /// clamp here so determination always has a usable value and emit a debug log
    /// line so the raw reading survives for diagnostics.
    private func clampToMinimum(_ glucose: [BloodGlucose]) -> [BloodGlucose] {
        glucose.map { entry in
            var clamped = entry
            if let raw = entry.glucose, raw < Config.minimumGlucose {
                debug(.cgm, "Clamped BG \(raw) mg/dL at \(entry.dateString) to \(Config.minimumGlucose) mg/dL")
                clamped.glucose = Config.minimumGlucose
            }
            if let raw = entry.sgv, raw < Config.minimumGlucose {
                clamped.sgv = Config.minimumGlucose
            }
            return clamped
        }
    }

    /// filter out duplicate CGM readings using matching timestamps
    ///
    /// This function will fetch dates from the `fetchRequest` and remove any glucose
    /// values that are within `timeBuffer` of the fetched dates. This logic is useful for
    /// deduplication checks or removing deleted CGM values from a list of backfilled readings.
    private func filterGlucoseValues(
        _ glucose: [BloodGlucose],
        fetchRequest: NSFetchRequest<NSFetchRequestResult>,
        timeBuffer: TimeInterval,
        predicate: NSPredicate? = nil,
        context: NSManagedObjectContext
    ) -> [BloodGlucose] {
        let datesToCheck = glucose.map(\.dateString).sorted()
        guard let firstDate = datesToCheck.first.map({ $0.addingTimeInterval(-timeBuffer) }),
              let lastDate = datesToCheck.last.map({ $0.addingTimeInterval(timeBuffer) })
        else {
            return glucose
        }
        fetchRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "date >= %@", firstDate as NSDate),
            NSPredicate(format: "date <= %@", lastDate as NSDate)
        ] + [predicate].compactMap { $0 })
        fetchRequest.propertiesToFetch = ["date"]
        fetchRequest.resultType = .dictionaryResultType

        var existingDates = [Date]()
        do {
            let results = try context.fetch(fetchRequest) as? [NSDictionary]
            existingDates = results?.compactMap({ $0["date"] as? Date }) ?? []
        } catch {
            warning(.storage, "Fetching existing glucose dates failed", error: error)
        }

        // This is an inefficient filtering algorithm, but I'm assuming that the
        // time spans are short and that duplicates are rare, so in the common
        // case there won't be any existing dates.
        return glucose.filter { glucose in
            for existingDate in existingDates {
                let difference = abs(existingDate.timeIntervalSince(glucose.dateString))
                if difference <= timeBuffer {
                    return false
                }
            }
            return true
        }
    }

    private func storeGlucoseInCoreData(_ glucose: [BloodGlucose], context: NSManagedObjectContext) throws {
        if glucose.count > 1 {
            try storeGlucoseBatch(glucose, context: context)
        } else {
            try storeGlucoseRegular(glucose, context: context)
        }
    }

    private func storeGlucoseRegular(_ glucose: [BloodGlucose], context: NSManagedObjectContext) throws {
        for entry in glucose {
            let glucoseEntry = GlucoseStored(context: context)
            configureGlucoseEntry(glucoseEntry, with: entry)
        }

        guard context.hasChanges else { return }
        try context.save()
        updateSubject.send()
    }

    private func storeGlucoseBatch(_ glucose: [BloodGlucose], context: NSManagedObjectContext) throws {
        var remainingGlucose = glucose
        let batchInsert = NSBatchInsertRequest(
            entity: GlucoseStored.entity(),
            managedObjectHandler: { (managedObject: NSManagedObject) -> Bool in
                guard let glucoseEntry = managedObject as? GlucoseStored,
                      !remainingGlucose.isEmpty
                else {
                    return true
                }
                let entry = remainingGlucose.removeFirst()
                self.configureGlucoseEntry(glucoseEntry, with: entry)
                return false
            }
        )
        try context.execute(batchInsert)
        updateSubject.send()
    }

    private func configureGlucoseEntry(_ entry: GlucoseStored, with glucose: BloodGlucose) {
        entry.id = UUID()
        entry.glucose = Int16(glucose.glucose ?? 0)
        entry.date = glucose.dateString
        entry.direction = glucose.direction?.rawValue
        entry.isManual = glucose.mbg != nil
        entry.isUploadedToNS = false
        entry.isUploadedToHealth = false
        entry.isUploadedToTidepool = false
    }

    private func storeCGMState(_ glucose: [BloodGlucose]) {
        storage.transaction { storage in
            let file = OpenAPS.Monitor.cgmState
            var treatments = storage.retrieve(file, as: [NightscoutTreatment].self) ?? []
            var updated = false

            for x in glucose {
                guard let sessionStartDate = x.sessionStartDate else { continue }

                // Skip if we already have a recent treatment
                if let lastTreatment = treatments.last,
                   let createdAt = lastTreatment.createdAt,
                   abs(createdAt.timeIntervalSince(sessionStartDate)) < TimeInterval(60)
                {
                    continue
                }

                let notes = createCGMStateNotes(transmitterID: x.transmitterID, activationDate: x.activationDate)
                let treatment = createCGMStateTreatment(sessionStartDate: sessionStartDate, notes: notes)

                info(.cgm, "Recorded CGM sensor change at \(sessionStartDate)")
                treatments.append(treatment)
                updated = true
            }

            if updated {
                storage.save(
                    treatments.filter { $0.createdAt?.addingTimeInterval(30.days.timeInterval) ?? .distantPast > Date() },
                    as: file
                )
            }
        }
    }

    private func createCGMStateNotes(transmitterID: String?, activationDate: Date?) -> String {
        var notes = ""
        if let t = transmitterID {
            notes = t
        }
        if let a = activationDate {
            notes = "\(notes) activated on \(a)"
        }
        return notes
    }

    private func createCGMStateTreatment(sessionStartDate: Date, notes: String) -> NightscoutTreatment {
        NightscoutTreatment(
            duration: nil,
            rawDuration: nil,
            rawRate: nil,
            absolute: nil,
            rate: nil,
            eventType: .nsSensorChange,
            createdAt: sessionStartDate,
            enteredBy: NightscoutTreatment.local,
            bolus: nil,
            insulin: nil,
            notes: notes,
            carbs: nil,
            fat: nil,
            protein: nil,
            targetTop: nil,
            targetBottom: nil
        )
    }

    func addManualGlucose(glucose: Int) {
        let context = makeContext()
        context.name = "addManualGlucose"

        context.perform {
            let newItem = GlucoseStored(context: context)
            newItem.id = UUID()
            newItem.date = Date()
            newItem.glucose = Int16(glucose)
            newItem.isManual = true
            newItem.isUploadedToNS = false
            newItem.isUploadedToHealth = false
            newItem.isUploadedToTidepool = false

            do {
                guard context.hasChanges else { return }
                try context.save()

                // Glucose subscribers already listen to the update publisher, so call here to update glucose-related data.
                self.updateSubject.send()
            } catch let error as NSError {
                warning(.storage, "Saving manual glucose failed", error: error)
            }
        }
    }

    func isGlucoseDataFresh(_ glucoseDate: Date?) -> Bool {
        guard let glucoseDate = glucoseDate else { return false }
        return glucoseDate > Date().addingTimeInterval(-6 * 60)
    }

    func syncDate() -> Date {
        let context = makeContext()
        context.name = "syncDate"

        // Optimize fetch request to only get the date
        let fr = NSFetchRequest<NSDictionary>(entityName: "GlucoseStored")
        // Only CGM readings; a manual entry would filter out the next CGM reading
        fr.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate.predicateForOneDayAgo,
            NSPredicate.cgmGlucose,
            NSPredicate.glucoseNotInFuture
        ])
        fr.propertiesToFetch = ["date"]
        fr.fetchLimit = 1
        fr.resultType = .dictionaryResultType
        fr.sortDescriptors = [NSSortDescriptor(key: "date", ascending: false)]

        var fetchedDate: Date = .distantPast

        context.performAndWait {
            do {
                if let result = try context.fetch(fr).first,
                   let date = result["date"] as? Date
                {
                    fetchedDate = date
                }
            } catch {
                warning(.storage, "Fetching latest glucose date failed", error: error)
            }
        }

        return fetchedDate
    }

    func lastGlucoseDate() -> Date? {
        let context = makeContext()
        context.name = "lastGlucoseDate"

        let fetchRequest = GlucoseStored.fetchRequest()
        // CGM plugins drop readings older than this, so manual entries must not count
        fetchRequest.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate.predicateForOneDayAgo,
            NSPredicate.cgmGlucose,
            NSPredicate.glucoseNotInFuture
        ])
        fetchRequest.sortDescriptors = [NSSortDescriptor(keyPath: \GlucoseStored.date, ascending: false)]
        fetchRequest.fetchLimit = 1

        var date: Date?
        context.performAndWait {
            do {
                let results = try context.fetch(fetchRequest)
                date = results.first?.date
            } catch let error as NSError {
                warning(.storage, "Fetching last glucose date failed", error: error)
            }
        }

        return date
    }

    func isGlucoseFresh() -> Bool {
        Date().timeIntervalSince(lastGlucoseDate() ?? .distantPast) <= Config.filterTime
    }

    func filterTooFrequentGlucose(_ glucose: [BloodGlucose], at date: Date) -> [BloodGlucose] {
        var lastDate = date
        var filtered: [BloodGlucose] = []
        let sorted = glucose.sorted { $0.date < $1.date }

        for entry in sorted {
            guard entry.dateString.addingTimeInterval(-Config.filterTime) > lastDate else {
                continue
            }
            filtered.append(entry)
            lastDate = entry.dateString
        }

        return filtered
    }

    func fetchLatestGlucose(context: NSManagedObjectContext) throws -> GlucoseStored? {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate.predicateFor20MinAgo,
            NSPredicate.glucoseNotInFuture
        ])
        return (try CoreDataStack.shared.fetchEntities(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: predicate,
            key: "date",
            ascending: false,
            fetchLimit: 1
        ) as? [GlucoseStored] ?? []).first
    }

    /// Fetches recent glucose and converts it into the `BloodGlucose` values the oref algorithm consumes.
    ///
    /// The fetch window is bounded by `fetchHours`: determineBasal feeds `maxMealAbsorptionTime + 0.5h`
    /// (just enough glucose to cover the longest tracked meal absorption plus a small lead-in); Autosens
    /// uses the default 24h because its sensitivity algorithm needs that full window.
    func getGlucoseForAlgorithm(shouldSmoothGlucose: Bool, fetchHours: Decimal) async throws -> [BloodGlucose] {
        let context = makeContext()
        let cutoff = Date().addingTimeInterval(-(Double(truncating: fetchHours as NSNumber) * 3600))

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                NSPredicate(format: "date >= %@", cutoff as NSDate),
                NSPredicate.glucoseNotInFuture
            ]),
            key: "date",
            ascending: false,
            batchSize: 48
        )

        return try await context.perform {
            guard let glucoseResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            // extracting handler to only create it 1x
            let roundingBehavior = NSDecimalNumberHandler(
                roundingMode: .plain,
                scale: 0,
                raiseOnExactness: false,
                raiseOnOverflow: false,
                raiseOnUnderflow: false,
                raiseOnDivideByZero: false
            )

            return glucoseResults.map {
                Self.mapToBloodGlucose($0, shouldSmoothGlucose: shouldSmoothGlucose, roundingBehavior: roundingBehavior)
            }
        }
    }

    /// The glucose value the algorithm consumes for a stored reading: the smoothed value when
    /// smoothing is on and a valid non-zero smoothed CGM value exists, otherwise the raw value
    /// (finger pricks/manual entries always use the raw value — cf.
    /// https://github.com/nightscout/Trio/issues/1054).
    static func algorithmGlucoseValue(
        for glucose: GlucoseStored,
        shouldSmoothGlucose: Bool,
        roundingBehavior: NSDecimalNumberHandler
    ) -> Int16 {
        if shouldSmoothGlucose {
            if !glucose.isManual, let smoothedGlucose = glucose.smoothedGlucose, smoothedGlucose != 0 {
                return smoothedGlucose.rounding(accordingToBehavior: roundingBehavior).int16Value
            } else {
                return glucose.glucose
            }
        } else {
            return glucose.glucose
        }
    }

    /// Maps a `GlucoseStored` to the `BloodGlucose` the algorithm consumes, reproducing exactly
    /// the coercions the old `AlgorithmGlucose` → JSON → `JSONBridge.glucose` round-trip applied:
    /// - CGM readings populate `sgv`, manual readings populate `glucose` (driven by `isManual`).
    /// - `dateString` is the stored reading date. The old path round-tripped it through an ISO8601
    ///   fractional-seconds string, truncating it to millisecond precision; we keep the full-precision
    ///   `Date` instead, since the extra sub-millisecond precision is harmless to the algorithm and
    ///   the JSON representation is unaffected (`dateString` still encodes to 3-digit-ms ISO8601).
    /// - `date` is the unix-millisecond timestamp as a `Decimal`.
    /// - `type` is always "sgv" (matching the old hardcoded encode).
    static func mapToBloodGlucose(
        _ glucose: GlucoseStored,
        shouldSmoothGlucose: Bool,
        roundingBehavior: NSDecimalNumberHandler
    ) -> BloodGlucose {
        let glucoseValue = algorithmGlucoseValue(
            for: glucose,
            shouldSmoothGlucose: shouldSmoothGlucose,
            roundingBehavior: roundingBehavior
        )
        let isManual = glucose.isManual
        // The ?? Date() is problematic, but this is how it worked previously
        // so we'll retain it
        let dateString = glucose.date ?? Date()
        let dateMilliseconds = Decimal(Int64(dateString.timeIntervalSince1970 * 1000))

        return BloodGlucose(
            id: glucose.id?.uuidString ?? UUID().uuidString,
            sgv: isManual ? nil : Int(glucoseValue),
            direction: glucose.direction.flatMap { BloodGlucose.Direction(rawValue: $0) },
            date: dateMilliseconds,
            dateString: dateString,
            glucose: isManual ? Int(glucoseValue) : nil,
            type: "sgv"
        )
    }

    // Fetch glucose that is not uploaded to Nightscout yet
    /// - Returns: Array of BloodGlucose to ensure the correct format for the NS Upload
    func getGlucoseNotYetUploadedToNightscout() async throws -> [BloodGlucose] {
        let context = makeContext()
        context.name = "getGlucoseNotYetUploadedToNightscout"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.glucoseNotYetUploadedToNightscout,
            key: "date",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map { result in
                let dateString = result.date ?? Date()
                let dateMilliseconds = Decimal(dateString.timeIntervalSince1970 * 1000).rounded()
                if result.isManual {
                    return BloodGlucose(
                        id: result.id?.uuidString ?? UUID().uuidString,
                        mbg: Int(result.glucose),
                        date: dateMilliseconds,
                        dateString: dateString,
                        type: "mbg"
                    )
                } else {
                    return BloodGlucose(
                        id: result.id?.uuidString ?? UUID().uuidString,
                        sgv: Int(result.glucose),
                        direction: BloodGlucose.Direction(from: result.direction ?? ""),
                        date: dateMilliseconds,
                        dateString: dateString,
                        unfiltered: Decimal(result.glucose),
                        filtered: Decimal(result.glucose),
                        noise: nil,
                        glucose: Int(result.glucose),
                        type: "sgv"
                    )
                }
            }
        }
    }

    func getCGMStateNotYetUploadedToNightscout() async -> [NightscoutTreatment] {
        async let alreadyUploaded: [NightscoutTreatment] = storage
            .retrieveAsync(OpenAPS.Nightscout.uploadedCGMState, as: [NightscoutTreatment].self) ?? []
        async let allValues: [NightscoutTreatment] = storage
            .retrieveAsync(OpenAPS.Monitor.cgmState, as: [NightscoutTreatment].self) ?? []

        let (alreadyUploadedValues, allValuesSet) = await (alreadyUploaded, allValues)
        return Array(Set(allValuesSet).subtracting(Set(alreadyUploadedValues)))
    }

    /// Remembers uploaded sensor changes for as long as `cgmState` holds them.
    func markCGMStateUploadedToNightscout(_ treatments: [NightscoutTreatment]) async {
        storage.transaction { storage in
            let file = OpenAPS.Nightscout.uploadedCGMState
            let alreadyUploaded = storage.retrieve(file, as: [NightscoutTreatment].self) ?? []
            let allValues = storage.retrieve(OpenAPS.Monitor.cgmState, as: [NightscoutTreatment].self) ?? []
            let uploaded = Set(alreadyUploaded).union(treatments)
            storage.save(allValues.filter { uploaded.contains($0) }, as: file)
        }
    }

    // Fetch glucose that is not uploaded to Nightscout yet
    /// - Returns: Array of BloodGlucose to ensure the correct format for the NS Upload
    func getGlucoseNotYetUploadedToHealth() async throws -> [BloodGlucose] {
        let context = makeContext()
        context.name = "getGlucoseNotYetUploadedToHealth"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.glucoseNotYetUploadedToHealth,
            key: "date",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map { result in
                BloodGlucose(
                    id: result.id?.uuidString ?? UUID().uuidString,
                    sgv: Int(result.glucose),
                    direction: BloodGlucose.Direction(from: result.direction ?? ""),
                    date: Decimal(result.date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000,
                    dateString: result.date ?? Date(),
                    unfiltered: Decimal(result.glucose),
                    filtered: Decimal(result.glucose),
                    noise: nil,
                    glucose: Int(result.glucose)
                )
            }
        }
    }

    // Fetch manual glucose that is not uploaded to Nightscout yet
    /// - Returns: Array of NightscoutTreatment to ensure the correct format for the NS Upload
    func getManualGlucoseNotYetUploadedToHealth() async throws -> [BloodGlucose] {
        let context = makeContext()
        context.name = "getManualGlucoseNotYetUploadedToHealth"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.manualGlucoseNotYetUploadedToHealth,
            key: "date",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map { result in
                BloodGlucose(
                    id: result.id?.uuidString ?? UUID().uuidString,
                    sgv: Int(result.glucose),
                    direction: BloodGlucose.Direction(from: result.direction ?? ""),
                    date: Decimal(result.date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000,
                    dateString: result.date ?? Date(),
                    unfiltered: Decimal(result.glucose),
                    filtered: Decimal(result.glucose),
                    noise: nil,
                    glucose: Int(result.glucose)
                )
            }
        }
    }

    // Fetch glucose that is not uploaded to Tidepool yet
    /// - Returns: Array of StoredGlucoseSample to ensure the correct format for Tidepool upload
    func getGlucoseNotYetUploadedToTidepool() async throws -> [StoredGlucoseSample] {
        let context = makeContext()
        context.name = "getGlucoseNotYetUploadedToTidepool"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.glucoseNotYetUploadedToTidepool,
            key: "date",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map { result in
                BloodGlucose(
                    id: result.id?.uuidString ?? UUID().uuidString,
                    sgv: Int(result.glucose),
                    direction: BloodGlucose.Direction(from: result.direction ?? ""),
                    date: Decimal(result.date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000,
                    dateString: result.date ?? Date(),
                    unfiltered: Decimal(result.glucose),
                    filtered: Decimal(result.glucose),
                    noise: nil,
                    glucose: Int(result.glucose)
                )
            }
            .map { $0.convertStoredGlucoseSample(isManualGlucose: false) }
        }
    }

    // Fetch manual glucose that is not uploaded to Tidepool yet
    /// - Returns: Array of StoredGlucoseSample to ensure the correct format for the Tidepool upload
    func getManualGlucoseNotYetUploadedToTidepool() async throws -> [StoredGlucoseSample] {
        let context = makeContext()
        context.name = "getManualGlucoseNotYetUploadedToTidepool"

        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate.manualGlucoseNotYetUploadedToTidepool,
            key: "date",
            ascending: false
        )

        return try await context.perform {
            guard let fetchedResults = results as? [GlucoseStored] else {
                throw CoreDataError.fetchError(function: #function, file: #file)
            }

            return fetchedResults.map { result in
                BloodGlucose(
                    id: result.id?.uuidString ?? UUID().uuidString,
                    sgv: Int(result.glucose),
                    direction: BloodGlucose.Direction(from: result.direction ?? ""),
                    date: Decimal(result.date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000,
                    dateString: result.date ?? Date(),
                    unfiltered: Decimal(result.glucose),
                    filtered: Decimal(result.glucose),
                    noise: nil,
                    glucose: Int(result.glucose)
                )
            }.map { $0.convertStoredGlucoseSample(isManualGlucose: true) }
        }
    }

    // FIXME: use this after we know oref-swift is good
//    /// Fetches the most recent glucose readings from Core Data, filters and smooths them,
//    /// and computes rolling delta statistics (last, short-term, and long-term).
//    ///
//    /// Mirrors JavaScript oref `glucose-get-last.js` logic.
//    ///
//    /// - Returns: A `GlucoseStatus` containing:
//    ///   - `glucose`: the most recent glucose value (mg/dL),
//    ///   - `delta`: the 5-minute delta (mg/dL per 5m),
//    ///   - `shortAvgDelta`: the average delta over ~5–15 minutes,
//    ///   - `longAvgDelta`: the average delta over ~20–40 minutes,
//    ///   - `noise`: the CGM noise level (if any),
//    ///   - `date`: the timestamp of the “now” reading,
//    ///   - `lastCalIndex`: index of the last calibration record (always `nil` here),
//    ///   - `device`: the source device string.
//    ///
//    /// - Throws: Any `CoreDataError` or other error encountered during fetch or context work.
//    /// - Returns: `nil` if no valid glucose readings are found in the past day.
//    public func getGlucoseStatus() async throws -> GlucoseStatus? {
//        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
//            ofType: GlucoseStored.self,
//            onContext: context,
//            predicate: NSPredicate(
//                format: "date >= %@ AND isManual == %@",
//                Date.oneDayAgoInMinutes as NSDate,
//                false as NSNumber
//            ),
//            key: "date",
//            ascending: false
//        )
//
//        guard let stored = results as? [GlucoseStored], !stored.isEmpty else {
//            return nil
//        }
//
//        let validReadings: [BloodGlucose] = await context.perform {
//            stored.compactMap { entry in
//                BloodGlucose(
//                    _id: entry.id?.uuidString ?? UUID().uuidString,
//                    sgv: Int(entry.glucose),
//                    direction: BloodGlucose.Direction(from: entry.direction ?? ""),
//                    date: Decimal(entry.date?.timeIntervalSince1970 ?? Date().timeIntervalSince1970) * 1000,
//                    dateString: entry.date ?? Date(),
//                    unfiltered: Decimal(entry.glucose),
//                    filtered: Decimal(entry.glucose),
//                    noise: nil,
//                    glucose: Int(entry.glucose),
//                    type: "sgv"
//                )
//            }
//        }
//
//        guard !validReadings.isEmpty else {
//            return nil
//        }
//
//        // Sort descending (newest first)
//        let sorted = validReadings.sorted { $0.date > $1.date }
//
//        let mostRecentGlucose = sorted[0]
//        var mostRecentGlucoseReading: Int = mostRecentGlucose.glucose!
//        var mostRecentGlucoseDate: Date = mostRecentGlucose.dateString
//
//        var lastDeltas: [Decimal] = []
//        var shortDeltas: [Decimal] = []
//        var longDeltas: [Decimal] = []
//
//        // Walk older entries to compute deltas
//        for entry in sorted.dropFirst() {
//            // JS oref has logic here around skipping calibration readings.
//            // We never calibration record (never happens here, since type=="sgv")
//            // so we omit this check
//
//            // only use readings >38 mg/dL (to skip code values, <39)
//            guard let glucose = entry.glucose, glucose > 38 else { continue }
//
//            let minutesAgo = mostRecentGlucoseDate.timeIntervalSince(entry.dateString) / 60
//            guard minutesAgo != 0 else { continue }
//            // compute mg/dL per 5 m as a Decimal:
//            let change = Decimal(mostRecentGlucoseReading - glucose)
//            let avgDelta = (change / Decimal(minutesAgo)) * Decimal(5)
//
//            // very-recent (<2.5 m) smooths "now"
//            if minutesAgo > -2, minutesAgo <= 2.5 {
//                mostRecentGlucoseReading = (mostRecentGlucoseReading + glucose) / 2
//                mostRecentGlucoseDate = Date(
//                    timeIntervalSince1970: (
//                        mostRecentGlucoseDate.timeIntervalSince1970 + entry.dateString
//                            .timeIntervalSince1970
//                    ) / 2
//                )
//            }
//            // short window (~5–15 m)
//            else if minutesAgo > 2.5, minutesAgo <= 17.5 {
//                shortDeltas.append(avgDelta)
//                if minutesAgo < 7.5 {
//                    lastDeltas.append(avgDelta)
//                }
//            }
//            // long window (~20–40 m)
//            else if minutesAgo > 17.5, minutesAgo < 42.5 {
//                longDeltas.append(avgDelta)
//            }
//        }
//
//        // compute means (or zero)
//        let lastDelta: Decimal = lastDeltas.mean
//        let shortAvg: Decimal = shortDeltas.mean
//        let longAvg: Decimal = longDeltas.mean
//
//        return GlucoseStatus(
//            delta: lastDelta.rounded(toPlaces: 2),
//            glucose: Decimal(mostRecentGlucoseReading),
//            noise: Int(sorted[0].noise ?? 0),
//            shortAvgDelta: shortAvg.rounded(toPlaces: 2),
//            longAvgDelta: longAvg.rounded(toPlaces: 2),
//            date: mostRecentGlucoseDate,
//            lastCalIndex: nil,
//            device: settingsManager.settings.cgm.rawValue
//        )
//    }

    func deleteGlucose(_ treatmentObjectID: NSManagedObjectID) async {
        let context = makeContext()
        context.name = "deleteGlucose"
        context.transactionAuthor = "deleteGlucose"

        await context.perform {
            do {
                let result = try context.existingObject(with: treatmentObjectID) as? GlucoseStored

                guard let glucoseToDelete = result else {
                    warning(.storage, "Glucose entry to delete not found")
                    return
                }

                // Create a new DeletedGlucoseStored object and copy the properties
                if let date = glucoseToDelete.date {
                    let deletedEntry = DeletedGlucoseStored(context: context)
                    deletedEntry.date = date
                    deletedEntry.glucose = glucoseToDelete.glucose
                    deletedEntry.isManualGlucoseEntry = glucoseToDelete.isManual
                }

                context.delete(glucoseToDelete)

                guard context.hasChanges else { return }
                try context.save()
                debug(.storage, "Deleted glucose entry")
            } catch {
                warning(.storage, "Deleting glucose entry failed", error: error)
            }
        }
    }

    var alarm: GlucoseAlarm? {
        let context = makeContext()
        context.name = "alarm"

        /// glucose can not be older than 20 minutes due to the predicate in the fetch request
        return context.performAndWait {
            do {
                guard let glucose = try fetchLatestGlucose(context: context) else { return nil }

                let glucoseValue = glucose.glucose

                if Decimal(glucoseValue) <= settingsManager.settings.low {
                    return .low
                }

                if Decimal(glucoseValue) >= settingsManager.settings.high {
                    return .high
                }

                return nil
            } catch {
                warning(.storage, "Fetching latest glucose for alarm failed", error: error)
                return nil
            }
        }
    }
}

protocol GlucoseObserver {
    func glucoseDidUpdate(_ glucose: [BloodGlucose])
}

enum GlucoseAlarm {
    case high
    case low

    var displayName: String {
        switch self {
        case .high:
            return String(localized: "LOWALERT!", comment: "LOWALERT!")
        case .low:
            return String(localized: "HIGHALERT!", comment: "HIGHALERT!")
        }
    }
}
