import CoreData
import Foundation

extension SensorChangeStored {
    static func fetchLast() -> NSFetchRequest<SensorChangeStored> {
        let request = SensorChangeStored.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(keyPath: \SensorChangeStored.date, ascending: false)]
        request.fetchLimit = 1
        return request
    }

    var nightscoutTreatment: NightscoutTreatment {
        NightscoutTreatment(
            eventType: .nsSensorChange,
            createdAt: date,
            enteredBy: NightscoutTreatment.local,
            notes: notes,
            targetTop: nil,
            targetBottom: nil
        )
    }
}
