import CoreData
import Foundation
import Swinject
import Testing

@testable import Trio

@Suite("Sensor Change Storage Tests", .serialized) struct SensorChangeStorageTests: Injectable {
    @Injected() var storage: SensorChangeStorage!
    @Injected() var glucoseStorage: GlucoseStorage!
    @Injected() var fileStorage: FileStorage!
    let resolver: Resolver
    var coreDataStack: CoreDataStack!
    var testContext: NSManagedObjectContext!

    init() async throws {
        coreDataStack = try await CoreDataStack.createForTests()
        testContext = coreDataStack.newTaskContext()

        let assembler = Assembler([
            StorageAssembly(),
            ServiceAssembly(),
            APSAssembly(),
            NetworkAssembly(),
            UIAssembly(),
            SecurityAssembly(),
            TestAssembly(testContext: testContext)
        ])

        resolver = assembler.resolver
        injectServices(resolver)
    }

    private func reading(at date: Date = Date(), sensor: String, start: Date) -> BloodGlucose {
        BloodGlucose(
            direction: .flat,
            date: Decimal(Int(date.timeIntervalSince1970 * 1000)),
            dateString: date,
            glucose: 117,
            activationDate: start,
            sessionStartDate: start,
            transmitterID: sensor
        )
    }

    private func daysAgo(_ days: Double) -> Date {
        Date().addingTimeInterval(-days * 24 * 60 * 60)
    }

    /// Stored rows, oldest first. Runs on the storage's context, after the stores it has queued.
    private func storedRows() async -> [(notes: String?, date: Date?, isUploaded: Bool)] {
        await testContext.perform {
            let request = SensorChangeStored.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(keyPath: \SensorChangeStored.date, ascending: true)]
            let rows = (try? testContext.fetch(request)) ?? []
            return rows.map { ($0.notes, $0.date, $0.isUploadedToNS) }
        }
    }

    @Test("Stored glucose records its sensor change") func testRecordedWithGlucose() async throws {
        let start = daysAgo(2)
        try await glucoseStorage.storeGlucose([reading(sensor: "first", start: start)])

        let pending = try await storage.getSensorChangesNotYetUploadedToNightscout()
        #expect(pending.count == 1)
        let treatment = try #require(pending.first)
        #expect(treatment.eventType == .nsSensorChange)
        #expect(treatment.createdAt == start)
        #expect(treatment.enteredBy == NightscoutTreatment.local)
        #expect(treatment.notes == "first activated on \(start)")
        #expect(treatment.id == nil)
    }

    @Test("Readings of one session are stored once") func testOneRowPerSession() async {
        let first = daysAgo(10)
        let second = daysAgo(1)
        storage.storeSensorChanges(from: [
            reading(sensor: "first", start: first),
            reading(sensor: "first", start: first.addingTimeInterval(20))
        ])
        storage.storeSensorChanges(from: [reading(sensor: "second", start: second)])
        storage.storeSensorChanges(from: [
            reading(sensor: "second", start: second.addingTimeInterval(-20)),
            reading(sensor: "first", start: first)
        ])

        #expect(await storedRows().map(\.date) == [first, second])
    }

    @Test("An uploaded sensor change is not pending again") func testUploadedIsNotPending() async throws {
        storage.storeSensorChanges(from: [reading(sensor: "first", start: daysAgo(10))])
        let pending = try await storage.getSensorChangesNotYetUploadedToNightscout()
        #expect(pending.count == 1)

        // A sensor change recorded during the upload stays pending
        let secondStart = Date().addingTimeInterval(-26 * 60 * 60)
        storage.storeSensorChanges(from: [reading(sensor: "second", start: secondStart)])
        await storage.markUploadedToNightscout(pending)

        let next = try await storage.getSensorChangesNotYetUploadedToNightscout()
        #expect(next.map(\.createdAt) == [secondStart])

        await storage.markUploadedToNightscout(next)
        storage.storeSensorChanges(from: [reading(sensor: "second", start: secondStart)])
        #expect(try await storage.getSensorChangesNotYetUploadedToNightscout().isEmpty)
    }

    @Test("Sensor changes older than 30 days are stored but not uploaded") func testUploadWindow() async throws {
        storage.storeSensorChanges(from: [reading(sensor: "old", start: daysAgo(31))])

        #expect(await storedRows().count == 1)
        #expect(try await storage.getSensorChangesNotYetUploadedToNightscout().isEmpty)
    }

    @Test("Sensor changes older than 90 days are purged, keeping the latest") func testPurge() async {
        let latest = daysAgo(91)
        storage.storeSensorChanges(from: [
            reading(sensor: "first", start: daysAgo(101)),
            reading(sensor: "second", start: latest)
        ])

        await storage.deleteSensorChanges(olderThan: 90)
        #expect(await storedRows().map(\.date) == [latest])
    }

    @Test("The legacy file is migrated into rows once") func testLegacyMigration() async throws {
        let file = "monitor/cgm-state-\(UUID().uuidString).json"
        let uploadedFile = "upload/uploaded-cgm-state-\(UUID().uuidString).json"
        defer {
            fileStorage.remove(file)
            fileStorage.remove(uploadedFile)
        }
        let starts = [daysAgo(12), daysAgo(2)]
        let legacy = starts.enumerated().map { index, start in
            NightscoutTreatment(
                eventType: .nsSensorChange,
                createdAt: start,
                enteredBy: NightscoutTreatment.local,
                notes: "sensor \(index)",
                targetTop: nil,
                targetBottom: nil
            )
        }

        // A second round with the file still present stands for an interrupted migration
        for _ in 0 ..< 2 {
            fileStorage.save(legacy, as: file)
            fileStorage.save([legacy[0]], as: uploadedFile)
            let migrated = BaseSensorChangeStorage(
                resolver: resolver,
                contextProvider: { testContext },
                legacyFile: file,
                legacyUploadedFile: uploadedFile
            )
            #expect(fileStorage.retrieveRaw(file) != nil)
            await migrated.migrateLegacyFile()
            migrated.storeSensorChanges(from: [reading(sensor: "sensor 1", start: starts[1])])

            let rows = await storedRows()
            #expect(rows.map(\.notes) == ["sensor 0", "sensor 1"])
            #expect(rows.allSatisfy { !$0.isUploaded })
            for (row, start) in zip(rows, starts) {
                let date = try #require(row.date)
                #expect(abs(date.timeIntervalSince(start)) < 1)
            }
            #expect(fileStorage.retrieveRaw(file) == nil)
            #expect(fileStorage.retrieveRaw(uploadedFile) == nil)
        }
    }
}
