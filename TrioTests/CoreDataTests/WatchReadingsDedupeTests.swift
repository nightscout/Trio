import CoreData
import Foundation
import Swinject
import Testing

@testable import Trio

/// Readings the watch read itself reach the phone besides the phone's own CGM (`FetchGlucoseManager.newGlucoseFromWatch`):
/// the same sensor reading can come twice, a few seconds apart, in either order, and WatchConnectivity can deliver one
/// batch twice. None of that may store a reading twice. A current reading goes the CGM's way (`filterTooFrequentGlucose`
/// against the sync date, then `storeGlucose`), a late one is backfilled (`backfillGlucose`).
@Suite("Watch readings dedupe", .serialized) struct WatchReadingsDedupeTests: Injectable {
    @Injected() var storage: GlucoseStorage!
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

    /// As `newGlucoseFromWatch` stores them, without the loop.
    private func storeFromWatch(_ readings: [BloodGlucose], now: Date = Date()) async throws {
        let syncDate = storage.syncDate()
        let (fresh, late) = BaseFetchGlucoseManager.splitWatchReadings(readings, syncDate: syncDate, now: now)
        if late.isNotEmpty { try await storage.backfillGlucose(late) }
        let current = storage.filterTooFrequentGlucose(fresh, at: syncDate)
        if current.isNotEmpty { try await storage.storeGlucose(current) }
    }

    /// As the phone's own CGM stores them (`glucoseStoreAndHeartDecision`).
    private func storeFromPhoneCGM(_ readings: [BloodGlucose]) async throws {
        let syncDate = storage.syncDate()
        let older = readings.filter { $0.dateString <= syncDate }
        if older.isNotEmpty { try await storage.backfillGlucose(older) }
        let newer = storage.filterTooFrequentGlucose(readings.filter { $0.dateString > syncDate }, at: syncDate)
        if newer.isNotEmpty { try await storage.storeGlucose(newer) }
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
        try await storeFromPhoneCGM([reading(130, at: taken)])

        // the watch's timestamp of the same reading, a few seconds later or earlier
        try await storeFromWatch([reading(130, at: taken.addingTimeInterval(7))])
        try await storeFromWatch([reading(130, at: taken.addingTimeInterval(-7))])

        #expect(try await storedCount(since: taken, values: 130 ... 130) == 1)
    }

    @Test("The phone's copy arriving after the watch's is left out") func phoneCopyAfterWatch() async throws {
        let taken = Date().addingTimeInterval(-60)
        try await storeFromWatch([reading(140, at: taken)])

        try await storeFromPhoneCGM([reading(140, at: taken.addingTimeInterval(5))])
        try await storeFromPhoneCGM([reading(140, at: taken.addingTimeInterval(-5))])

        #expect(try await storedCount(since: taken, values: 140 ... 140) == 1)
    }

    @Test("A gap is filled once, also when the batch arrives twice") func gapFilledOnce() async throws {
        let now = Date()
        let before = now.addingTimeInterval(-35 * 60)
        try await storeFromPhoneCGM([reading(100, at: before)])
        try await storeFromPhoneCGM([reading(110, at: now.addingTimeInterval(-60))])

        // the watch's readings of the 30 minutes the phone missed, delivered late
        let gap = (1 ... 5).map { reading(100 + $0, at: before.addingTimeInterval(Double($0) * 5 * 60)) }
        try await storeFromWatch(gap, now: now)
        // sendMessage reported a failure although it got through, and the queued copy arrives as well
        try await storeFromWatch(gap, now: now)

        #expect(try await storedCount(since: before, values: 100 ... 110) == 7)
    }

    @Test("The Dexcom app's later backfill of the same gap adds nothing") func dexcomBackfillAfterWatch() async throws {
        let now = Date()
        let before = now.addingTimeInterval(-25 * 60)
        try await storeFromPhoneCGM([reading(200, at: before)])
        let gap = (1 ... 3).map { reading(200 + $0, at: before.addingTimeInterval(Double($0) * 5 * 60)) }
        try await storeFromWatch(gap, now: now)

        // the sensor's backfill through the Dexcom app: the same readings, seconds apart from the watch's
        try await storeFromPhoneCGM(gap.map { reading($0.glucose ?? 0, at: $0.dateString.addingTimeInterval(4)) })

        #expect(try await storedCount(since: before, values: 200 ... 203) == 4)
    }
}
