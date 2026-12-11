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

    @Test("Every stored type the pump writes has a name")  func everyStoredTypeHasAName() throws {
        let expected: [PumpEventStored.EventType: String] = [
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
        for (type, label) in expected {
            #expect(event(type: type.rawValue).historyLabel == label)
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

    @Test("A type with no name and no note shows the raw type")  func aTypeWithNoNameAndNoNoteShowsTheRawType() throws {
        #expect(event(type: "Something").historyLabel == "Something")
    }

    @Test("An empty note never leaves the row blank")  func anEmptyNoteNeverLeavesTheRowBlank() throws {
        #expect(event(type: "Something", note: "").historyLabel == "Something")
        #expect(event(type: "", note: "").historyLabel == "Pump event")
        #expect(event(type: nil, note: nil).historyLabel == "Pump event")
    }
}
