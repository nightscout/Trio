import CoreData
import Foundation
import LoopKit
import Swinject
import Testing

@testable import Trio

@Suite("Quick-Pick Afrezza", .serialized) struct QuickPickAfrezzaTests: Injectable {
    @Injected() var storage: PumpHistoryStorage!
    let coreDataStack: CoreDataStack
    let testContext: NSManagedObjectContext

    init() async throws {
        coreDataStack = try await CoreDataStack.createForTests()
        testContext = coreDataStack.newTaskContext()
        let assemblies: [Assembly] = [StorageAssembly(), ServiceAssembly(), APSAssembly(), TestAssembly(testContext: testContext)]
        injectServices(Assembler(assemblies).resolver)
    }

    @Test("Cartridges inhaled together are logged as one dose of their labelled total") func cartridgesCombineIntoOneDose() {
        let picks = AfrezzaCartridgePicks([.units4, .units4])
        let dose = picks.dose(inhaledAt: Date())

        #expect(dose.amount == 8)
        // The amount matches an 8 U cartridge, which is the point: the curve follows the dose inhaled.
        #expect(dose.amount == AfrezzaCartridgePicks([.units8]).dose(inhaledAt: Date()).amount)
        // The picks still know what was handled, and say so in the note.
        #expect(picks != AfrezzaCartridgePicks([.units8]))
        #expect(dose.note == "Afrezza 2 x 4 \(String(localized: "U"))")
    }

    @Test("The note names the cartridges, including a single one") func noteNamesCartridges() {
        let unit = String(localized: "U")
        #expect(AfrezzaCartridgePicks([.units12, .units4, .units4]).note == "Afrezza 2 x 4 \(unit) + 12 \(unit)")
        #expect(AfrezzaCartridgePicks([.units8]).note == "Afrezza 8 \(unit)")
    }

    @Test("Adding and removing keeps the count per cartridge") func addAndRemove() {
        var picks = AfrezzaCartridgePicks([.units4, .units12, .units4])
        #expect(picks.cartridges == [.units4, .units4, .units12])
        #expect(picks.labelledTotal == 20)

        picks.remove(.units4)
        picks.remove(.units12)
        picks.remove(.units12)
        #expect(picks == AfrezzaCartridgePicks([.units4]))

        picks.remove(.units4)
        #expect(picks.isEmpty)
    }

    @Test("The dose carries the time it was inhaled and the sum of every cartridge") func doseTimeAndTotal() {
        let now = Date()
        let dose = AfrezzaCartridgePicks([.units4, .units4, .units4, .units12]).dose(inhaledAt: now)

        #expect(dose.timestamp == now)
        #expect(dose.amount == 24)
    }

    @Test("The breakdown names each cartridge size") func breakdown() {
        let unit = String(localized: "U")
        #expect(
            AfrezzaCartridgePicks([.units12, .units4, .units4])
                .breakdown == "2\u{00A0}×\u{00A0}4\u{00A0}\(unit) + 12\u{00A0}\(unit)"
        )
        #expect(AfrezzaCartridgePicks([.units8]).breakdown == "8\u{00A0}\(unit)")
    }

    @Test("The external cap applies to the counted total, not to the labelled one") func capAppliesToCountedDose() {
        let labelled = AfrezzaCartridgePicks([.units12, .units12]).labelledTotal
        let counted = Treatments.StateModel.countedInsulin(amount: labelled, insulinType: .afrezza)

        #expect(!Home.StateModel.exceedsMaxExternal(afrezzaDose: labelled, maxExternal: counted))
        #expect(Home.StateModel.exceedsMaxExternal(afrezzaDose: labelled, maxExternal: counted - 0.1))
    }

    @Test("The sitting is stored as one external Afrezza dose carrying its note") func storesOneCombinedEvent() async throws {
        let picks = AfrezzaCartridgePicks([.units4, .units4, .units12])
        #expect(await storage.storeExternalInsulinEvents([picks.dose(inhaledAt: Date())], insulinType: .afrezza))

        let results: Any = try await coreDataStack.fetchEntitiesAsync(
            ofType: PumpEventStored.self, onContext: testContext, predicate: .all, key: "timestamp", ascending: true
        )
        await testContext.perform {
            let events = results as? [PumpEventStored] ?? []
            #expect(events.map { $0.bolus?.amount as? Decimal } == [20])
            #expect(events.map(\.note) == [picks.note])
            #expect(events.allSatisfy { $0.insulinType == InsulinType.afrezza.identifier && $0.bolus?.isExternal == true })
        }

        let uploads = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        #expect(uploads.count == 1)
        // The breakdown travels with the treatment, so a reader elsewhere still sees the cartridges.
        #expect(uploads.first?.notes == picks.note)
        #expect(uploads.first?.insulin == 20)
    }

    @Test("An ordinary external dose still has no note") func plainExternalDoseHasNoNote() {
        #expect(ExternalInsulinDose(amount: 3, timestamp: Date()).note == nil)
    }

    @Test("Storing nothing reports that nothing was saved") func storesNothing() async {
        #expect(await storage.storeExternalInsulinEvents([], insulinType: .afrezza) == false)
    }
}
