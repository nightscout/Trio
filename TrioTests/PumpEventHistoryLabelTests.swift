import CoreData
import Foundation
import Testing

@testable import Trio

@Suite("Pump Event History Label Tests", .serialized) struct PumpEventHistoryLabelTests {
    let coreDataStack: CoreDataStack
    let testContext: NSManagedObjectContext

    init() async throws {
        coreDataStack = try await CoreDataStack.createForTests()
        testContext = coreDataStack.newTaskContext()
    }

    private func event(type: String?, note: String? = nil) -> PumpEventStored {
        let event = PumpEventStored(context: testContext)
        event.id = UUID().uuidString
        event.timestamp = Date.now
        event.type = type
        event.note = note
        return event
    }

    /// Every case of the stored enum, so a new one cannot arrive without a name.
    @Test("Every stored type has a name, and none shows a raw value")
    func everyStoredTypeHasAName() throws {
        let named: [PumpEventStored.EventType: String] = [
            .pumpSuspend: "Delivery suspended",
            .pumpResume: "Delivery resumed",
            .pumpAlarm: "Pump alarm",
            .pumpBattery: "Battery change",
            .nsBatteryChange: "Battery change",
            .rewind: "Rewind",
            .prime: "Prime",
            .siteChange: "Site change",
            .nsSiteChange: "Site change",
            .nsInsulinChange: "Insulin change"
        ]
        let allTypes: [PumpEventStored.EventType] = [
            .bolus, .smb, .isExternal, .mealBolus, .correctionBolus, .snackBolus, .bolusWizard,
            .tempBasal, .tempBasalDuration, .pumpSuspend, .pumpResume, .pumpAlarm, .pumpBattery,
            .rewind, .prime, .journalCarbs, .siteChange, .nsNote, .nsTempBasal, .nsCarbCorrection,
            .nsTempTarget, .nsInsulinChange, .nsSiteChange, .nsBatteryChange, .nsAnnouncement,
            .nsSensorChange, .nsExercise, .nsProfileSwitch, .capillaryGlucose
        ]
        for type in allTypes {
            let label = event(type: type.rawValue).historyLabel
            #expect(label == (named[type] ?? "Pump event"), "\(type.rawValue)")
            #expect(label != type.rawValue || label == "Rewind" || label == "Prime", "\(type.rawValue)")
        }
    }

    @Test("A site change the pump wrote reads the same as one from Nightscout")  func bothSiteChangeSpellingsMatch() throws {
        let fromPump = event(type: PumpEventStored.EventType.siteChange.rawValue)
        let fromNightscout = event(type: PumpEventStored.EventType.nsSiteChange.rawValue)
        #expect(fromPump.historyLabel == fromNightscout.historyLabel)
    }

    @Test("An alarm shows its own name")  func anAlarmShowsItsOwnName() throws {
        let alarm = event(type: PumpEventStored.EventType.pumpAlarm.rawValue, note: "Occlusion")
        #expect(alarm.historyLabel == "Occlusion")
    }

    @Test("An alarm with an empty name falls back")  func anAlarmWithAnEmptyNameFallsBack() throws {
        let alarm = event(type: PumpEventStored.EventType.pumpAlarm.rawValue, note: "")
        #expect(alarm.historyLabel == "Pump alarm")
    }

    @Test("A type with no name shows the note")  func aTypeWithNoNameShowsTheNote() throws {
        #expect(event(type: "Something", note: "A note").historyLabel == "A note")
    }

    @Test("An unknown raw value never reaches the screen")
    func anUnknownRawValueNeverReachesTheScreen() throws {
        #expect(event(type: "SomeNewEvent").historyLabel == "Pump event")
        #expect(event(type: "SomeNewEvent", note: "").historyLabel == "Pump event")
        #expect(event(type: "", note: "").historyLabel == "Pump event")
        #expect(event(type: nil, note: nil).historyLabel == "Pump event")
    }
}
