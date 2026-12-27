import CoreData
import Foundation
import Swinject

protocol SensorChangeStorage {
    /// Moves the sensor changes of the legacy JSON file into Core Data. Call once the persistent stores are loaded.
    func migrateLegacyFile() async // FIXME: this can be removed in later releases
    /// Stores the sensor session starts found in the readings, once per session.
    func storeSensorChanges(from glucose: [BloodGlucose])
    /// Sensor changes from the last 30 days that Nightscout has not accepted yet, oldest first.
    func getSensorChangesNotYetUploadedToNightscout() async throws -> [NightscoutTreatment]
    func markUploadedToNightscout(_ treatments: [NightscoutTreatment]) async
    /// Deletes sensor changes older than the given number of days, keeping the latest one.
    func deleteSensorChanges(olderThan days: Int) async
}

final class BaseSensorChangeStorage: SensorChangeStorage, Injectable {
    @Injected() private var fileStorage: FileStorage!

    /// One context for all work, so each store compares against the sensor changes stored before it.
    private let context: NSManagedObjectContext

    private let legacyFile: String
    private let legacyUploadedFile: String

    private enum Config {
        /// Session starts closer than this belong to the same sensor.
        static let sameSessionTolerance: TimeInterval = 60
        static let uploadWindow: TimeInterval = 30.days.timeInterval
    }

    init(
        resolver: Resolver,
        contextProvider: (() -> NSManagedObjectContext)? = nil,
        legacyFile: String = "monitor/cgm-state.json",
        legacyUploadedFile: String = "upload/uploaded-cgm-state.json"
    ) {
        context = contextProvider?() ?? CoreDataStack.shared.newTaskContext()
        context.name = "sensorChangeStorage"
        self.legacyFile = legacyFile
        self.legacyUploadedFile = legacyUploadedFile
        injectServices(resolver)
    }

    func storeSensorChanges(from glucose: [BloodGlucose]) {
        let changes = glucose.compactMap { reading in
            reading.sessionStartDate.map {
                (date: $0, notes: Self.notes(transmitterID: reading.transmitterID, activationDate: reading.activationDate))
            }
        }
        guard changes.isNotEmpty else { return }

        context.perform { [self] in
            do {
                for date in try insert(changes) {
                    info(.cgm, "Recorded CGM sensor change at \(date)")
                }
            } catch {
                context.rollback()
                warning(.storage, "Saving sensor change failed", error: error)
            }
        }
    }

    func getSensorChangesNotYetUploadedToNightscout() async throws -> [NightscoutTreatment] {
        try await context.perform { [context] in
            let request = SensorChangeStored.fetchRequest()
            request.predicate = NSPredicate(
                format: "isUploadedToNS == NO AND date > %@",
                Date().addingTimeInterval(-Config.uploadWindow) as NSDate
            )
            request.sortDescriptors = [NSSortDescriptor(keyPath: \SensorChangeStored.date, ascending: true)]
            return try context.fetch(request).map(\.nightscoutTreatment)
        }
    }

    func markUploadedToNightscout(_ treatments: [NightscoutTreatment]) async {
        await context.perform { [context] in
            do {
                let request = SensorChangeStored.fetchRequest()
                request.predicate = NSPredicate(format: "date IN %@", treatments.compactMap(\.createdAt) as NSArray)
                for stored in try context.fetch(request) {
                    stored.isUploadedToNS = true
                }
                guard context.hasChanges else { return }
                try context.save()
            } catch {
                context.rollback()
                warning(.storage, "Failed to mark sensor changes as uploaded to Nightscout", error: error)
            }
        }
    }

    func deleteSensorChanges(olderThan days: Int) async {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else { return }

        await context.perform { [context] in
            do {
                guard let latestDate = try context.fetch(SensorChangeStored.fetchLast()).first?.date else { return }
                let request = SensorChangeStored.fetchRequest()
                request.predicate = NSPredicate(format: "date < %@ AND date < %@", cutoff as NSDate, latestDate as NSDate)
                for stored in try context.fetch(request) {
                    context.delete(stored)
                }
                guard context.hasChanges else { return }
                try context.save()
            } catch {
                context.rollback()
                warning(.storage, "Deleting old sensor changes failed", error: error)
            }
        }
    }

    /// Saves the changes that are not stored yet and returns their dates. Call on the context's queue.
    private func insert(_ changes: [(date: Date, notes: String?)]) throws -> [Date] {
        var storedDates = try context.fetch(SensorChangeStored.fetchRequest()).compactMap(\.date)
        var inserted: [Date] = []

        for change in changes {
            guard !storedDates.contains(where: {
                abs($0.timeIntervalSince(change.date)) < Config.sameSessionTolerance
            }) else { continue }

            let stored = SensorChangeStored(context: context)
            stored.date = change.date
            stored.notes = change.notes
            stored.isUploadedToNS = false
            storedDates.append(change.date)
            inserted.append(change.date)
        }

        if inserted.isNotEmpty {
            try context.save()
        }
        return inserted
    }

    private static func notes(transmitterID: String?, activationDate: Date?) -> String {
        var notes = transmitterID ?? ""
        if let activationDate {
            notes += " activated on \(activationDate)"
        }
        return notes
    }

    func migrateLegacyFile() async {
        guard let legacy = fileStorage.retrieve(legacyFile, as: [NightscoutTreatment].self) else { return }

        await context.perform { [self] in
            do {
                let migrated = try insert(legacy.compactMap { treatment in
                    treatment.createdAt.map { (date: $0, notes: treatment.notes) }
                })
                fileStorage.remove(legacyFile)
                fileStorage.remove(legacyUploadedFile)
                debug(.storage, "Legacy sensor changes migrated: \(migrated.count)")
            } catch {
                context.rollback()
                warning(.storage, "Migrating the legacy sensor changes failed", error: error)
            }
        }
    }
}
