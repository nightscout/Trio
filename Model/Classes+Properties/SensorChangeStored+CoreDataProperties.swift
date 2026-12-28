import CoreData
import Foundation

public extension SensorChangeStored {
    @nonobjc class func fetchRequest() -> NSFetchRequest<SensorChangeStored> {
        NSFetchRequest<SensorChangeStored>(entityName: "SensorChangeStored")
    }

    @NSManaged var date: Date?
    @NSManaged var isUploadedToNS: Bool
    @NSManaged var notes: String?
}

extension SensorChangeStored: Identifiable {}
