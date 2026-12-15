import CoreData
import Foundation

extension History.StateModel {
    /// Initiates the glucose deletion process asynchronously
    /// - Parameter treatmentObjectID: NSManagedObjectID to be able to transfer the object safely from one thread to another thread
    func invokeGlucoseDeletionTask(_ treatmentObjectID: NSManagedObjectID) {
        Task {
            await deleteGlucose(treatmentObjectID)
        }
    }

    /// Readings dated further ahead than this are treated as corrupt (e.g. misparsed backfill).
    static let futureGlucoseTolerance: TimeInterval = 5 * 60

    /// Deletes every glucose reading dated in the future, including its Nightscout and Apple Health copies.
    /// A future-dated reading blocks new CGM data, because the newest reading sets the sync date.
    func invokeFutureGlucoseDeletionTask() {
        Task {
            let ids = await futureGlucoseObjectIDs()
            for id in ids {
                await deleteGlucose(id)
            }
            debug(.treatments, "Deleted \(ids.count) future-dated glucose readings")
        }
    }

    private func futureGlucoseObjectIDs() async -> [NSManagedObjectID] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "futureGlucose"
        let cutoff = Date().addingTimeInterval(Self.futureGlucoseTolerance)

        return await context.perform {
            let request = NSFetchRequest<NSManagedObjectID>(entityName: "GlucoseStored")
            request.resultType = .managedObjectIDResultType
            request.predicate = NSPredicate(format: "date > %@", cutoff as NSDate)
            do {
                return try context.fetch(request)
            } catch {
                warning(.treatments, "Fetching future-dated glucose failed", error: error)
                return []
            }
        }
    }

    func deleteGlucose(_ treatmentObjectID: NSManagedObjectID) async {
        // Delete from Apple Health/Tidepool
        await deleteGlucoseFromServices(treatmentObjectID)

        // Delete from Core Data
        await glucoseStorage.deleteGlucose(treatmentObjectID)
    }

    func deleteGlucoseFromServices(_ treatmentObjectID: NSManagedObjectID) async {
        let taskContext = CoreDataStack.shared.newTaskContext()
        taskContext.name = "deleteContext"
        taskContext.transactionAuthor = "deleteGlucoseFromServices"

        await taskContext.perform {
            do {
                let result = try taskContext.existingObject(with: treatmentObjectID) as? GlucoseStored

                guard let glucoseToDelete = result else {
                    warning(.treatments, "Glucose entry to delete not found")
                    return
                }

                // Delete from Nightscout
                if let id = glucoseToDelete.id?.uuidString, let date = glucoseToDelete.date {
                    self.provider.deleteGlucoseFromNightscout(withID: id, withDate: date)
                }

                // Delete from Apple Health
                if let id = glucoseToDelete.id?.uuidString {
                    self.provider.deleteGlucoseFromHealth(withSyncID: id)
                }

                debug(.treatments, "Glucose deletion sent to Nightscout and Apple Health")
            } catch {
                warning(.treatments, "Deleting glucose from remote services failed", error: error)
            }
        }
    }
}
