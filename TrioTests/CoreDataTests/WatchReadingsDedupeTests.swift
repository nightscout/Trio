import CoreData
import Foundation
import Swinject
import Testing

@testable import Trio

/// The same sensor reading can reach the phone from its own CGM and from the watch, a few seconds apart, in either
/// order, and WatchConnectivity can deliver a batch twice: none of that may store a reading twice. Both arrive through
/// the real entry points, `newGlucoseFromCgmManager` and `newGlucoseFromWatch`.
@Suite("Watch readings dedupe", .serialized) struct WatchReadingsDedupeTests: Injectable {
    let resolver: Resolver
    var coreDataStack: CoreDataStack!
    var testContext: NSManagedObjectContext!
    var fetchGlucoseManager: BaseFetchGlucoseManager!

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
            TestAssembly(testContext: testContext),
            NoCalibrationAssembly()
        ])
        resolver = assembler.resolver
        injectServices(resolver)
        fetchGlucoseManager = resolver.resolve(FetchGlucoseManager.self)! as? BaseFetchGlucoseManager
    }

    private func reading(_ glucose: Int, at date: Date) -> BloodGlucose {
        BloodGlucose(
            sgv: glucose,
            direction: .flat,
            date: Decimal(Int64(date.timeIntervalSince1970 * 1000)),
            dateString: date,
            glucose: glucose,
            type: "sgv"
        )
    }

    private func fromWatch(_ readings: [BloodGlucose]) async {
        fetchGlucoseManager.newGlucoseFromWatch(readings)
        await fetchGlucoseManager.glucoseStoreSettled()
    }

    private func fromPhoneCGM(_ readings: [BloodGlucose]) async {
        fetchGlucoseManager.newGlucoseFromCgmManager(newGlucose: readings)
        await fetchGlucoseManager.glucoseStoreSettled()
    }

    /// CGM readings stored from `date` on with one of `values` (each test uses its own values).
    private func storedCount(since date: Date, values: ClosedRange<Int>) async throws -> Int {
        let stored = try await coreDataStack.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: testContext,
            predicate: NSPredicate(
                format: "date >= %@ AND isManual == NO AND glucose >= %d AND glucose <= %d",
                date.addingTimeInterval(-60) as NSDate,
                values.lowerBound,
                values.upperBound
            ),
            key: "date",
            ascending: true
        ) as? [GlucoseStored]
        return stored?.count ?? 0
    }

    @Test("A current reading is looped on; one past 5.5 min or not newer than the sync date only fills the history")
    func splitByAgeAtArrival() {
        let now = Date()
        let syncDate = now.addingTimeInterval(-10 * 60)
        let current = reading(120, at: now.addingTimeInterval(-60))
        let lateButNewer = reading(118, at: now.addingTimeInterval(-6 * 60))
        let older = reading(116, at: now.addingTimeInterval(-15 * 60))

        let (fresh, late) = BaseFetchGlucoseManager.splitWatchReadings(
            [older, lateButNewer, current],
            syncDate: syncDate,
            now: now
        )

        #expect(fresh == [current])
        #expect(late == [older, lateButNewer])
    }

    @Test("The watch's copy of a reading the phone already stored is left out") func watchCopyAfterPhone() async throws {
        let taken = Date().addingTimeInterval(-60)
        await fromPhoneCGM([reading(130, at: taken)])

        // the watch's timestamp of the same reading, a few seconds later or earlier
        await fromWatch([reading(130, at: taken.addingTimeInterval(7))])
        await fromWatch([reading(130, at: taken.addingTimeInterval(-7))])

        let stored = try await storedCount(since: taken, values: 130 ... 130)
        #expect(stored == 1)
    }

    @Test("The phone's copy arriving after the watch's is left out") func phoneCopyAfterWatch() async throws {
        let taken = Date().addingTimeInterval(-60)
        await fromWatch([reading(140, at: taken)])

        await fromPhoneCGM([reading(140, at: taken.addingTimeInterval(5))])
        await fromPhoneCGM([reading(140, at: taken.addingTimeInterval(-5))])

        let stored = try await storedCount(since: taken, values: 140 ... 140)
        #expect(stored == 1)
    }

    @Test("A gap is filled once, also when the batch arrives twice") func gapFilledOnce() async throws {
        let now = Date()
        let before = now.addingTimeInterval(-35 * 60)
        await fromPhoneCGM([reading(100, at: before)])
        await fromPhoneCGM([reading(110, at: now.addingTimeInterval(-60))])

        // the watch's readings of the 30 minutes the phone missed, delivered late, and the same batch again
        let gap = (1 ... 5).map { reading(100 + $0, at: before.addingTimeInterval(Double($0) * 5 * 60)) }
        await fromWatch(gap)
        await fromWatch(gap)

        let stored = try await storedCount(since: before, values: 100 ... 110)
        #expect(stored == 7)
    }

    @Test("The phone CGM's later backfill of the same gap adds nothing") func phoneBackfillAfterWatch() async throws {
        let now = Date()
        let before = now.addingTimeInterval(-25 * 60)
        await fromPhoneCGM([reading(200, at: before)])
        let gap = (1 ... 3).map { reading(200 + $0, at: before.addingTimeInterval(Double($0) * 5 * 60)) }
        await fromWatch(gap)

        // the sensor's backfill to the phone once it reconnects: the same readings, seconds apart from the watch's
        await fromPhoneCGM(gap.map { reading($0.glucose ?? 0, at: $0.dateString.addingTimeInterval(4)) })

        let stored = try await storedCount(since: before, values: 200 ... 203)
        #expect(stored == 4)
    }

    @Test("Readings are taken only from the phone's current sensor") func sensorMustMatch() {
        #expect(BaseWatchManager.isPhoneSensor("A1", phoneSensor: "A1"))
        // after a sensor change the watch still reads the old one
        #expect(!BaseWatchManager.isPhoneSensor("A1", phoneSensor: "B2"))
        // a watch or phone that can't name its sensor
        #expect(!BaseWatchManager.isPhoneSensor(nil, phoneSensor: "B2"))
        #expect(!BaseWatchManager.isPhoneSensor("A1", phoneSensor: nil))
    }

    @Test("Not taken while the phone reads the G7 through the Dexcom app") func dexcomAppMode() {
        #expect(BaseWatchManager.readsThroughDexcomApp(["sessionMode": "eavesdropping", "sensorID": "A1"]))
        #expect(!BaseWatchManager.readsThroughDexcomApp(["sessionMode": "direct", "sensorID": "A1"]))
        // a CGM whose export has no session mode (not a G7)
        #expect(!BaseWatchManager.readsThroughDexcomApp(["sensorID": "A1"]))
    }

    @Test("Implausible values and times from the watch are dropped") func parseWatchReadings() {
        let now = Date()
        let seconds = now.timeIntervalSince1970
        let readings = BaseWatchManager.watchReadings(
            from: [
                [seconds - 300, 120, "Flat"],
                [seconds - 600, 30, "Flat"], // below 39
                [seconds + 600, 120, ""], // in the future
                [seconds - 25 * 3600, 120, ""], // older than a day
                [seconds - 900, 115]
            ],
            now: now
        )
        #expect(readings.map(\.glucose) == [115, 120])
        #expect(readings.last?.direction == .flat)
    }
}

/// Calibrations are kept on disk, shared with the app and other suites (`CalibrationTests` leaves one behind), and
/// would shift the stored values these tests count by.
private final class NoCalibrationAssembly: Assembly {
    func assemble(container: Container) {
        container.register(CalibrationService.self) { _ in NoCalibration() }.inObjectScope(.container)
    }
}

private final class NoCalibration: CalibrationService {
    let slope: Double = 1
    let intercept: Double = 0
    let calibrations: [Calibration] = []
    func addCalibration(_: Calibration) {}
    func removeCalibration(_: Calibration) {}
    func removeAllCalibrations() {}
    func removeLast() {}
    func calibrate(value: Int) -> Double { Double(value) }
}
