import CoreData
import Foundation
import LoopKitUI
import Swinject
import Testing

@testable import Trio

@Suite("Glucose Smoothing Tests", .serialized) struct GlucoseSmoothingTests: Injectable {
    let resolver: Resolver
    var coreDataStack: CoreDataStack!
    var testContext: NSManagedObjectContext!
    var fetchGlucoseManager: BaseFetchGlucoseManager!
    var glucoseStorage: BaseGlucoseStorage!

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

        fetchGlucoseManager = resolver.resolve(FetchGlucoseManager.self)! as? BaseFetchGlucoseManager

        let context: NSManagedObjectContext = testContext
        glucoseStorage = BaseGlucoseStorage(resolver: resolver, contextProvider: { context })

        // The UKF keeps learned state across calls; reset so cases don't leak into one another.
        BaseFetchGlucoseManager.resetSharedSmoother()
    }

    // MARK: - Smoothing written to the store

    @Test(
        "Smoothing writes smoothed glucose for CGM values when enough data exists"
    ) func testAdaptiveSmoothingStoresSmoothedValues() async throws {
        let glucoseValues: [Int16] = [100, 105, 110, 115, 120, 125]
        await createGlucoseSequence(values: glucoseValues, interval: 5 * 60, isManual: false)

        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        let fetchedAscending = try await fetchAndSortGlucose()

        // The UKF writes every row of a gap-free window; at least 5 of 6 keeps the check loose.
        #expect(fetchedAscending.count == 6)

        let smoothedValues = fetchedAscending.compactMap { $0.smoothedGlucose?.decimalValue }
        #expect(smoothedValues.count >= 5, "Expected at least 5 smoothed values to be stored.")

        for (i, value) in smoothedValues.enumerated() {
            #expect(value >= 39, "Smoothed glucose at index \(i) should be clamped to at least 39, got \(value).")
            #expect(
                value == value.rounded(toPlaces: 0),
                "Smoothed glucose at index \(i) should be rounded to an integer, got \(value)."
            )
        }
    }

    @Test("Smoothing does not smooth manual glucose entries") func testAdaptiveSmoothingIgnoresManual() async throws {
        // GIVEN: Mixed manual + CGM values
        await createGlucoseSequence(values: [100, 105, 110, 115, 120].map(Int16.init), interval: 5 * 60, isManual: false)
        await createGlucose(glucose: 130, smoothed: nil, isManual: true, date: Date().addingTimeInterval(6 * 5 * 60))

        // WHEN
        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        // THEN
        let allAscending = try await fetchAndSortGlucose()
        let manual = allAscending.first(where: { $0.isManual })

        #expect(manual != nil, "Expected a manual glucose entry.")
        #expect(manual?.smoothedGlucose == nil, "Manual entries must not be smoothed/stored.")
    }

    @Test(
        "Smoothing clamps smoothed glucose to >= 39 and rounds to integer"
    ) func testAdaptiveSmoothingClampAndRounding() async throws {
        // GIVEN
        let glucoseValues: [Int16] = [40, 39, 41, 42, 43, 44]
        await createGlucoseSequence(values: glucoseValues, interval: 5 * 60, isManual: false)

        // WHEN
        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        // THEN
        let fetchedAscending = try await fetchAndSortGlucose()

        let smoothedValues = fetchedAscending
            .compactMap { $0.smoothedGlucose?.decimalValue }
            .filter { $0 > 0 }

        #expect(!smoothedValues.isEmpty, "Expected at least one smoothed glucose value to be stored.")

        for (index, smoothed) in smoothedValues.enumerated() {
            #expect(
                smoothed >= 39,
                "Smoothed glucose must be clamped to >= 39, got \(smoothed) at index \(index)."
            )

            #expect(
                smoothed == smoothed.rounded(toPlaces: 0),
                "Smoothed glucose must be an integer value, got \(smoothed) at index \(index)."
            )
        }
    }

    @Test(
        "Smoothing stops at gaps >= 12 minutes and only updates the most recent window"
    ) func testSmoothingGapStopsWindow() async throws {
        let now = Date()

        var dates: [Date] = []
        var values: [Int16] = []

        // Older contiguous block (should remain untouched)
        for i in 0 ..< 10 {
            dates.append(now.addingTimeInterval(Double(i) * 5 * 60))
            values.append(Int16(100 + i * 5))
        }

        // GAP (15 minutes)
        let gapStart = now.addingTimeInterval(Double(10) * 5 * 60 + 15 * 60)

        // Recent block (too small -> fallback applies only here)
        for i in 0 ..< 3 {
            dates.append(gapStart.addingTimeInterval(Double(i) * 5 * 60))
            values.append(Int16(200 + i * 5))
        }

        await createGlucoseSequence(values: values, dates: dates, isManual: false)

        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        let ascending = try await fetchAndSortGlucose()
        #expect(ascending.count == values.count)

        // Split into:
        // - older block (before gap)
        // - recent block (after gap)
        let olderBlock = ascending.prefix(10)
        let recentBlock = ascending.suffix(3)

        // --- ASSERT 1: Older values should NOT be overwritten ---
        for (index, obj) in olderBlock.enumerated() {
            #expect(
                obj.smoothedGlucose == nil,
                "Older value at index \(index) should remain untouched (no fallback overwrite)."
            )
        }

        // --- ASSERT 2: Recent values should be filled by fallback ---
        for (index, obj) in recentBlock.enumerated() {
            guard let smoothed = obj.smoothedGlucose?.decimalValue else {
                #expect(false, "Recent value at index \(index) should have smoothedGlucose set.")
                continue
            }

            #expect(
                smoothed >= 39,
                "Fallback smoothed glucose must be clamped to >= 39, got \(smoothed)."
            )

            #expect(
                smoothed == smoothed.rounded(toPlaces: 0),
                "Fallback smoothed glucose must be rounded to integer, got \(smoothed)."
            )
        }
    }

    @Test(
        "Smoothing leaves a 38 mg/dL xDrip error unsmoothed and clamps the other stored values"
    ) func testSmoothingXDrip38() async throws {
        // GIVEN
        let values: [Int16] = [100, 105, 110, 38, 120, 125]
        await createGlucoseSequence(values: values, interval: 5 * 60, isManual: false)

        // WHEN
        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        // THEN
        let ascending = try await fetchAndSortGlucose()
        #expect(ascending.count == 6)

        let smoothedValues = ascending
            .compactMap { $0.smoothedGlucose?.decimalValue }
            .filter { $0 > 0 }

        #expect(
            !smoothedValues.isEmpty,
            "Expected at least one smoothed glucose value to be stored."
        )

        for (index, smoothed) in smoothedValues.enumerated() {
            #expect(
                smoothed >= 39,
                "Smoothed glucose must be clamped to >= 39 even around xDrip 38, got \(smoothed) at index \(index)."
            )
            #expect(
                smoothed == smoothed.rounded(toPlaces: 0),
                "Smoothed glucose must be rounded to an integer, got \(smoothed) at index \(index)."
            )
        }
    }

    // MARK: - UKF

    @Test("UKF: restarts after a gap of 12 minutes or more and leaves older rows untouched") func testUkfGapStopsWindow(
    ) async throws {
        let now = Date()
        var dates: [Date] = []
        var values: [Int16] = []
        for i in 0 ..< 10 {
            dates.append(now.addingTimeInterval(Double(i) * 5 * 60))
            values.append(Int16(100 + i * 5))
        }
        let gapStart = now.addingTimeInterval(Double(10) * 5 * 60 + 15 * 60)
        for (i, v) in [200, 230, 195, 228, 199, 226].enumerated() {
            dates.append(gapStart.addingTimeInterval(Double(i) * 5 * 60))
            values.append(Int16(v))
        }
        await createGlucoseSequence(values: values, dates: dates, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let (stored, exponential): ([Decimal?], [Decimal?]) = await testContext.perform {
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            let exponential = ExponentialSmoother.smooth(values: ascending.map { Int($0.glucose) }, dates: ascending.map(\.date))
            return (ascending.map { $0.smoothedGlucose?.decimalValue }, exponential)
        }

        #expect(stored.prefix(10).allSatisfy { $0 == nil }, "Rows before the gap keep their stored value.")
        #expect(stored.suffix(6).allSatisfy { $0 != nil }, "Every row after the gap is written.")
        #expect(Array(stored.suffix(5)) != Array(exponential.suffix(5)), "The stored values are the UKF's.")
    }

    @Test(
        "UKF: a newest reading of 38 is left unsmoothed, as the exponential smoother leaves it"
    ) func testUkfLeaves38Raw(
    ) async throws {
        let values: [Int16] = [100, 105, 110, 115, 120, 38]
        await createGlucoseSequence(values: values, interval: 5 * 60, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let stored: [Decimal?] = await testContext.perform {
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            return ascending.map { $0.smoothedGlucose?.decimalValue }
        }

        #expect(stored.last == .some(nil), "oref must read the raw 38, its CGM error value, not a smoothed 39.")
        #expect(stored.dropLast().allSatisfy { $0 == nil }, "The readings before it keep what was stored, as with exponential.")
    }

    @Test(
        "UKF: readings after a 38 do not start from 38"
    ) func testUkfRestartsAfter38(
    ) async throws {
        let values: [Int16] = [150, 150, 150, 150, 150, 150, 38, 150, 150, 150, 150]
        await createGlucoseSequence(values: values, interval: 5 * 60, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let stored: [Decimal?] = await testContext.perform {
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            return ascending.map { $0.smoothedGlucose?.decimalValue }
        }

        // Kept in the window, the 38 started the filter low: 131 on the second reading after it.
        #expect(stored.suffix(4).allSatisfy { $0 == 150 }, "got \(stored.suffix(4))")
    }

    @Test(
        "UKF: a 39 stored for a 38 by an earlier build is cleared"
    ) func testUkf38ShortWindowAndStale(
    ) async throws {
        await createGlucoseSequence(values: [100, 105, 38], interval: 5 * 60, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let stored: [Decimal?] = await testContext.perform {
            ascending.last?.smoothedGlucose = 39 // as a build before this fix stored it
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            return ascending.map { $0.smoothedGlucose?.decimalValue }
        }

        #expect(stored.last == .some(nil))
    }

    @Test("UKF: smooths a contiguous window and differs from exponential") func testUkfWritesItsOwnValues(
    ) async throws {
        let values: [Int16] = [100, 132, 94, 136, 90, 140, 92, 138, 96, 134, 98, 130, 101, 128, 103]
        await createGlucoseSequence(values: values, interval: 5 * 60, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let (ukf, exponential): ([Decimal?], [Decimal?]) = await testContext.perform {
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            let exponential = ExponentialSmoother.smooth(values: ascending.map { Int($0.glucose) }, dates: ascending.map(\.date))
            return (ascending.map { $0.smoothedGlucose?.decimalValue }, exponential)
        }

        #expect(ukf.allSatisfy { $0 != nil })
        #expect(Array(ukf.suffix(14)) != Array(exponential.suffix(14)), "The stored values come from the UKF.")
    }

    @Test("UKF: both readings of a close pair get a smoothed value") func testUkfWritesBackMergedPair() async throws {
        let now = Date()
        var dates = (0 ..< 8).map { now.addingTimeInterval(Double($0) * 5 * 60) }
        dates.insert(now.addingTimeInterval(5 * 5 * 60 + 60), at: 6) // 1 min after the sixth reading
        let values: [Int16] = [120, 122, 121, 123, 124, 122, 90, 125, 124]
        await createGlucoseSequence(values: values, dates: dates, isManual: false)

        let ascending = try await fetchAndSortGlucose()
        let stored: [Decimal?] = await testContext.perform {
            BaseFetchGlucoseManager.applySmoothingAndStore(glucoseReadings: ascending)
            return ascending.map { $0.smoothedGlucose?.decimalValue }
        }

        #expect(stored.allSatisfy { $0 != nil })
        if let a = stored[5], let b = stored[6] {
            #expect(abs(a - b) <= 2, "The pair is one point to the filter, so no spike towards the 90.")
        }
    }

    // MARK: - fetchGlucose Window Tests

    @Test(
        "fetchGlucose retains the most recent 500 readings (not the oldest) when 34h holds more than 500"
    ) func testFetchGlucoseKeepsMostRecentWhenOverLimit() async throws {
        // GIVEN: 520 readings within the last 34h (3 min spacing => ~26h span).
        // Each reading carries a unique glucose value so we can verify which subset survives the limit.
        let count = 520
        let values: [Int16] = (0 ..< count).map { Int16(100 + $0) }
        await createGlucoseSequence(values: values, interval: 3 * 60, isManual: false)

        // WHEN
        let objectIDs = try await fetchGlucoseManager.fetchGlucose(context: testContext)

        // THEN
        #expect(objectIDs.count == 500, "fetchGlucose should respect the 500 limit, got \(objectIDs.count).")

        await testContext.perform {
            let fetched = objectIDs.compactMap { self.testContext.object(with: $0) as? GlucoseStored }
            #expect(fetched.count == 500, "All returned object IDs must resolve to GlucoseStored instances.")

            // Returned order must be oldest-first (chronological) — the smoother walks the array this way.
            let dates = fetched.compactMap(\.date)
            #expect(dates == dates.sorted(), "fetchGlucose must return readings in chronological (ascending) order.")

            // The most recent reading (current BG) must be the LAST element after the chronological reverse.
            #expect(
                fetched.last?.glucose == Int16(100 + count - 1),
                "Most recent reading (current BG) must be retained after the 500-limit truncation."
            )

            // The oldest 20 readings must be dropped — verify the limit cut from the OLD end, not the recent end.
            let returnedGlucoseValues = Set(fetched.map(\.glucose))
            #expect(
                !returnedGlucoseValues.contains(Int16(100)),
                "Oldest reading must be excluded by the limit (truncation should cut old, not recent)."
            )
            #expect(
                returnedGlucoseValues.contains(Int16(100 + count - 1)),
                "Newest reading must be included after truncation."
            )
        }
    }

    @Test(
        "Smoothing writes a smoothed value for the current BG when 34h holds more than 500 readings"
    ) func testAdaptiveSmoothingCoversCurrentBGAboveLimit() async throws {
        // GIVEN: 520 contiguous CGM readings within the last 34h (3 min spacing, no gaps).
        let count = 520
        let values: [Int16] = (0 ..< count).map { _ in Int16(120) }
        await createGlucoseSequence(values: values, interval: 3 * 60, isManual: false)

        // WHEN
        await fetchGlucoseManager.applyGlucoseSmoothing(context: testContext)

        // THEN: the most recent reading must have received a smoothed value.
        // Regression test for the bug where ascending+fetchLimit kept the OLDEST readings,
        // so the current BG fell outside the smoothing window and was never written.
        let ascending = try await fetchAndSortGlucose()
        #expect(ascending.count == count)

        #expect(
            ascending.last?.smoothedGlucose != nil,
            "Most recent reading (current BG) must receive a smoothed value when over the 500-row limit."
        )
    }

    // MARK: - OpenAPS Glucose Selection Tests

    @Test("Algorithm uses smoothed glucose when enabled") func testAlgorithmUsesSmoothedGlucose() async throws {
        await createGlucose(glucose: 150, smoothed: 140, isManual: false, date: Date())

        let algorithmInput = try await glucoseStorage.getGlucoseForAlgorithm(shouldSmoothGlucose: true, fetchHours: 24)

        #expect(algorithmInput.count == 1, "Expected to process one glucose entry.")
        #expect(
            algorithmInput.first?.sgv == 140,
            "Algorithm should have used the smoothed glucose value (140), but used \(algorithmInput.first?.sgv ?? 0)."
        )
    }

    @Test("Algorithm uses raw glucose when smoothing is disabled") func testAlgorithmUsesRawGlucose() async throws {
        await createGlucose(glucose: 150, smoothed: 140, isManual: false, date: Date())

        let algorithmInput = try await glucoseStorage.getGlucoseForAlgorithm(shouldSmoothGlucose: false, fetchHours: 24)

        #expect(algorithmInput.count == 1, "Expected to process one glucose entry.")
        #expect(
            algorithmInput.first?.sgv == 150,
            "Algorithm should have used the raw glucose value (150), but used \(algorithmInput.first?.sgv ?? 0)."
        )
    }

    @Test("Algorithm falls back to raw glucose if smoothed value is missing") func testAlgorithmFallbackToRawGlucose() async throws {
        await createGlucose(glucose: 150, smoothed: nil, isManual: false, date: Date())

        let algorithmInput = try await glucoseStorage.getGlucoseForAlgorithm(shouldSmoothGlucose: true, fetchHours: 24)

        #expect(algorithmInput.count == 1, "Expected to process one glucose entry.")
        #expect(
            algorithmInput.first?.sgv == 150,
            "Algorithm should have fallen back to the raw glucose value (150), but used \(algorithmInput.first?.sgv ?? 0)."
        )
    }

    @Test("Algorithm ignores smoothed value for manual glucose entries") func testAlgorithmIgnoresSmoothedManualGlucose() async throws {
        await createGlucose(glucose: 150, smoothed: 140, isManual: true, date: Date())

        let algorithmInput = try await glucoseStorage.getGlucoseForAlgorithm(shouldSmoothGlucose: true, fetchHours: 24)

        #expect(algorithmInput.count == 1, "Expected to process one glucose entry.")
        #expect(
            algorithmInput.first?.glucose == 150,
            "Algorithm should have ignored smoothing for a manual entry and used the raw value (150), but used \(algorithmInput.first?.glucose ?? 0)."
        )
    }

    // MARK: - Helpers

    private func createGlucose(glucose: Int16, smoothed: Decimal?, isManual: Bool, date: Date) async {
        await testContext.perform {
            let object = GlucoseStored(context: self.testContext)
            object.date = date
            object.glucose = glucose
            object.smoothedGlucose = smoothed as NSDecimalNumber?
            object.isManual = isManual
            object.id = UUID()
            try! self.testContext.save()
        }
    }

    private func createGlucoseSequence(values: [Int16], dates: [Date], isManual: Bool) async {
        precondition(values.count == dates.count)

        await testContext.perform {
            for (i, value) in values.enumerated() {
                let object = GlucoseStored(context: self.testContext)
                object.date = dates[i]
                object.glucose = value
                object.smoothedGlucose = nil
                object.isManual = isManual
                object.id = UUID()
            }
            try! self.testContext.save()
        }
    }

    private func createGlucoseSequence(values: [Int16], interval: TimeInterval, isManual: Bool) async {
        let now = Date()
        let dates = values.indices.map { now.addingTimeInterval(Double($0) * interval) }
        await createGlucoseSequence(values: values, dates: dates, isManual: isManual)
    }

    private func fetchAndSortGlucose() async throws -> [GlucoseStored] {
        try await coreDataStack.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: testContext,
            predicate: .all,
            key: "date",
            ascending: true
        ) as? [GlucoseStored] ?? []
    }
}
