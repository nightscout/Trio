import CoreData
import Foundation

public extension PumpEventStored {
    @nonobjc class func fetchRequest() -> NSFetchRequest<PumpEventStored> {
        NSFetchRequest<PumpEventStored>(entityName: "PumpEventStored")
    }

    @NSManaged var actionDuration: NSDecimalNumber?
    /// The id given to the pump with the command; `OrefDetermination` holds the same one for the doses it drove.
    @NSManaged var doseId: UUID?
    @NSManaged var id: String?
    @NSManaged var insulinType: String?
    @NSManaged var isMutable: Bool
    @NSManaged var isUploadedToNS: Bool
    @NSManaged var isUploadedToHealth: Bool
    @NSManaged var isUploadedToTidepool: Bool
    @NSManaged var note: String?
    @NSManaged var peakTime: NSDecimalNumber?
    @NSManaged var syncIdentifier: String?
    @NSManaged var timestamp: Date?
    @NSManaged var type: String?
    @NSManaged var bolus: BolusStored?
    @NSManaged var tempBasal: TempBasalStored?
}

extension PumpEventStored: Identifiable {}
