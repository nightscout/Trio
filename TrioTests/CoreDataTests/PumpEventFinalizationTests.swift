import CoreData
import Foundation
import LoopKit
import MockKit
import MockKitUI
import Swinject
import Testing

@testable import LoopKit
@testable import Trio

/// Ports LoopKit DoseStore finalization semantics to Trio's storage:
/// mutable rows update in place, finalized rows freeze, a complete pending
/// report purges unasserted mutable rows (replacePendingEvents).
@Suite("Pump Event Finalization Tests", .serialized) struct PumpEventFinalizationTests: Injectable {
    @Injected() var storage: PumpHistoryStorage!
    let resolver: Resolver
    var coreDataStack: CoreDataStack!
    var testContext: NSManagedObjectContext!
    typealias PumpEvent = PumpEventStored.EventType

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

    // MARK: - Event factories

    // NewPumpEvent overwrites dose.syncIdentifier with raw.hexadecimalString, so raw carries identity
    private func storedIdentifier(_ identifier: String) -> String {
        Data(identifier.utf8).hexadecimalString
    }

    private func bolusEvent(
        date: Date,
        units: Double,
        deliveredUnits: Double? = nil,
        syncIdentifier: String?,
        isMutable: Bool,
        automatic: Bool = true,
        wasProgrammedByPumpUI: Bool = false,
        insulinType: LoopKit.InsulinType? = .lyumjev
    ) -> LoopKit.NewPumpEvent {
        LoopKit.NewPumpEvent(
            date: date,
            dose: LoopKit.DoseEntry(
                type: .bolus,
                startDate: date,
                value: units,
                unit: .units,
                decisionId: nil,
                deliveredUnits: deliveredUnits,
                description: nil,
                syncIdentifier: syncIdentifier,
                scheduledBasalRate: nil,
                insulinType: insulinType,
                automatic: automatic,
                manuallyEntered: false,
                isMutable: isMutable,
                wasProgrammedByPumpUI: wasProgrammedByPumpUI
            ),
            raw: Data((syncIdentifier ?? UUID().uuidString).utf8),
            title: "Test Bolus",
            type: .bolus
        )
    }

    private func tempBasalEvent(
        start: Date,
        end: Date,
        rate: Double,
        deliveredUnits: Double? = nil,
        syncIdentifier: String?,
        isMutable: Bool,
        insulinType: LoopKit.InsulinType? = .lyumjev
    ) -> LoopKit.NewPumpEvent {
        LoopKit.NewPumpEvent(
            date: start,
            dose: LoopKit.DoseEntry(
                type: .tempBasal,
                startDate: start,
                endDate: end,
                value: rate,
                unit: .unitsPerHour,
                decisionId: nil,
                deliveredUnits: deliveredUnits,
                description: nil,
                syncIdentifier: syncIdentifier,
                scheduledBasalRate: nil,
                insulinType: insulinType,
                automatic: true,
                manuallyEntered: false,
                isMutable: isMutable
            ),
            raw: Data((syncIdentifier ?? UUID().uuidString).utf8),
            title: "Test Temp Basal",
            type: .tempBasal
        )
    }

    private func fetchAllEvents() async throws -> [PumpEventStored] {
        try await testContext.perform {
            try testContext.fetch(PumpEventStored.fetchRequest())
        }
    }

    #if targetEnvironment(simulator)
    @Test("Omnipod setup and removal keep the bolus increment in sync")
    @MainActor func testOmnipodBolusIncrement() async throws {
        let stateFile = PersistedProperty<LoopKit.PumpManager.RawValue>(key: "PumpManagerState")
        try #require(!FileManager.default.fileExists(atPath: stateFile.storageURL.path))
        try #require(UserDefaults.standard.legacyPumpManagerRawValue == nil)

        let files = InMemoryFileStorage()
        let key = OpenAPS.Settings.preferences
        files.save(Preferences(), as: key)
        let container = Container(defaultObjectScope: .container)
        let assemblies: [Assembly] = [StorageAssembly(), ServiceAssembly(), APSAssembly(), TestAssembly(testContext: testContext)]
        _ = Assembler(assemblies, container: container)
        container.register(FileStorage.self) { _ in files }
        container.register(TrioAlertManager.self) { _ in SpyAlertManager() }
        container.register(DeviceLogStore.self) { _ in DeviceLogStore(preflight: { _ in false }) }
        let services = container.synchronize()
        let settings = try #require(services.resolve(SettingsManager.self))
        let devices = BaseDeviceDataManager(resolver: services)

        func expectIncrement(_ value: Decimal, at location: SourceLocation = #_sourceLocation) {
            #expect(settings.preferences.bolusIncrement == value, sourceLocation: location)
            #expect(files.retrieve(key, as: Preferences.self)?.bolusIncrement == value, sourceLocation: location)
        }

        let state = MockPumpManagerState(deliverableIncrements: .omnipod, insulinType: .lyumjev)
        let pump = try #require(MockPumpManager(rawState: ["state": state.rawValue]))
        expectIncrement(0.10)
        devices.pumpManager = pump
        expectIncrement(0.05)
        settings.updateInsulinCurve(pump.status.insulinType)
        expectIncrement(0.05)
        await devices.pumpManagerWantsDeletion(pump)
        expectIncrement(0.10)
    }
    #endif

    // MARK: - Mutable lifecycle

    @Test("Mutable temp basal is updated in place, not duplicated") func testMutableTempBasalUpdatedInPlace() async throws {
        let start = Date().addingTimeInterval(-20.minutes.timeInterval)

        try await storage.storePumpEvents(
            [tempBasalEvent(
                start: start,
                end: start.addingTimeInterval(30.minutes.timeInterval),
                rate: 1.375,
                syncIdentifier: "tbr-1",
                isMutable: true
            )],
            replacePendingEvents: false
        )
        // pump re-asserts the same running temp with revised rate and end
        try await storage.storePumpEvents(
            [tempBasalEvent(
                start: start,
                end: start.addingTimeInterval(20.minutes.timeInterval),
                rate: 0.875,
                syncIdentifier: "tbr-1",
                isMutable: true
            )],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.count == 1, "Re-asserted mutable event must not duplicate")
        let row = events.first
        #expect(row?.isMutable == true, "Row should still be mutable")
        #expect(row?.tempBasal?.rate as? Decimal == 0.875, "Rate should be updated")
        #expect(row?.tempBasal?.duration == 20, "Duration should be updated")
    }

    @Test("Interrupted bolus finalizes with delivered units on the same row") func testInterruptedBolusFinalized() async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 5.0, syncIdentifier: "bolus-1", isMutable: true)],
            replacePendingEvents: false
        )
        // interruption: pump reports actual delivery, dose finalized
        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 5.0, deliveredUnits: 2.4, syncIdentifier: "bolus-1", isMutable: false)],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.count == 1, "Finalization must reuse the mutable row")
        let row = events.first
        #expect(row?.isMutable == false, "Row should be finalized")
        // Double→Decimal rounding leaves binary noise; compare with tolerance
        let amount = row?.bolus?.amount?.doubleValue ?? 0
        #expect(abs(amount - 2.4) < 0.0001, "Amount should be the delivered units, not programmed units")
        let programmed = row?.bolus?.programmedAmount?.doubleValue ?? 0
        #expect(abs(programmed - 5.0) < 0.0001, "Programmed amount must survive finalization")
    }

    @Test("Finalizing an uploaded bolus with changed delivery resets the NS upload flag") func testChangedFinalizationResetsNSFlag(
    ) async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 5.0, syncIdentifier: "bolus-ns", isMutable: true)],
            replacePendingEvents: false
        )
        // mutable row was uploaded to NS
        try await testContext.perform {
            let rows = try testContext.fetch(PumpEventStored.fetchRequest())
            rows.forEach { $0.isUploadedToNS = true }
            try testContext.save()
        }
        // cancelled: delivered less than programmed
        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 5.0, deliveredUnits: 2.4, syncIdentifier: "bolus-ns", isMutable: false)],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.first?.isUploadedToNS == false, "Changed values must re-upload so NS upserts the document")
    }

    @Test("Finalizing an uploaded bolus without changes keeps the NS upload flag") func testUnchangedFinalizationKeepsNSFlag(
    ) async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 1.5, syncIdentifier: "bolus-ns2", isMutable: true)],
            replacePendingEvents: false
        )
        try await testContext.perform {
            let rows = try testContext.fetch(PumpEventStored.fetchRequest())
            rows.forEach { $0.isUploadedToNS = true }
            try testContext.save()
        }
        // delivered exactly as programmed
        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 1.5, deliveredUnits: 1.5, syncIdentifier: "bolus-ns2", isMutable: false)],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.first?.isUploadedToNS == true, "Unchanged finalization must not re-upload")
    }

    @Test("Insulin model snapshot is stored per event") func testInsulinSnapshotStored() async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 1.0, deliveredUnits: 1.0, syncIdentifier: "bolus-snap", isMutable: false)],
            replacePendingEvents: false
        )

        let settings = resolver.resolve(SettingsManager.self)!
        let events = try await fetchAllEvents()
        let row = events.first
        #expect(row?.insulinType == LoopKit.InsulinType.lyumjev.identifier, "Pump-reported insulin type must be stored")
        #expect(row?.actionDuration as? Decimal == settings.pumpSettings.insulinActionCurve, "DIA snapshot must match settings")
        #expect(row?.peakTime as? Decimal == 75, "Default rapid-acting peak is 75 min")
    }

    /// `IobCalculation` can't import LoopKit (the algorithm package compiles it
    /// without it), so its default peaks are literals. Pin them to the presets
    /// they mirror; this fails if LoopKit ever changes them.
    @Test("Default peaks match LoopKit's exponential presets") func testDefaultPeaksMatchLoopKit() throws {
        let rapidActing = IobCalculation.lookupPeak(curve: .rapidActing, useCustomPeakTime: false, insulinPeakTime: 0)
        let ultraRapid = IobCalculation.lookupPeak(curve: .ultraRapid, useCustomPeakTime: false, insulinPeakTime: 0)

        #expect(rapidActing == ExponentialInsulinModelPreset.rapidActingAdult.peakActivity / 60)
        #expect(ultraRapid == ExponentialInsulinModelPreset.fiasp.peakActivity / 60)
        #expect(IobCalculation.Afrezza.identifier == LoopKit.InsulinType.afrezza.identifier)
    }

    /// A pump cannot deliver an inhaled insulin. Storing the type anyway would halve the dose in
    /// IOB and TDD and curve it as an inhaled dose, i.e. read too low.
    @Test("A pump dose reported as inhaled is stored without that type") func testPumpDoseDropsInhaledType() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage

        try await storage.storePumpEvents(
            [
                bolusEvent(
                    date: date,
                    units: 3.0,
                    deliveredUnits: 3.0,
                    syncIdentifier: "inhaled-bolus",
                    isMutable: false,
                    insulinType: .afrezza
                ),
                tempBasalEvent(
                    start: date.addingTimeInterval(5.minutes.timeInterval),
                    end: date.addingTimeInterval(35.minutes.timeInterval),
                    rate: 1.0,
                    deliveredUnits: 0.5,
                    syncIdentifier: "inhaled-tbr",
                    isMutable: false,
                    insulinType: .afrezza
                )
            ],
            replacePendingEvents: false
        )

        let settings = resolver.resolve(SettingsManager.self)!
        let events = try await fetchAllEvents()
        #expect(events.count == 2)
        #expect(events.allSatisfy { $0.insulinType == nil }, "An inhaled type must not reach the row")
        #expect(
            events.allSatisfy { $0.actionDuration as? Decimal == settings.pumpSettings.insulinActionCurve },
            "The untyped fallback still snapshots the configured model"
        )
        #expect(events.allSatisfy { $0.peakTime as? Decimal == 75 })

        let history = await testContext.perform { events.flatMap { $0.toPumpHistoryEvents() } }
        let bolus = try #require(history.first { $0.type == .bolus })
        #expect(IobCalculation.subcutaneousEquivalent(of: bolus.computedEvent()) == 3.0, "IOB counts the pump dose in full")
        #expect(history.allSatisfy { $0.insulinType == nil }, "The inhaled curve must not be resolved for a pump dose")
        #expect(tddStorage.calculateBolusInsulin(history.filter { $0.type == .bolus }) == 3.0)
    }

    /// Pinned because the pickers are the only reason an inhaled type cannot be configured today.
    /// `PumpManagerExtensions`' own list is an inline literal in a `UIViewController` factory and
    /// is not reachable from here.
    @Test("The pump insulin picker offers no inhaled insulin") func testAllowedInsulinTypesExcludeAfrezza() {
        #expect(!DeviceCatalog.defaultAllowedInsulinTypes.contains(.afrezza))
        #expect(DeviceCatalog.defaultAllowedInsulinTypes.allSatisfy { $0.pumpAdministerable })
    }

    // MARK: - Remote payloads

    @Test("Health and Tidepool payloads carry the dose's own insulin data") func testUploadPayloadsCarryDoseData() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        try await storage.storePumpEvents(
            [
                bolusEvent(date: date, units: 5.0, deliveredUnits: 2.4, syncIdentifier: "bolus-payload", isMutable: false),
                tempBasalEvent(
                    start: date,
                    end: date.addingTimeInterval(30.minutes.timeInterval),
                    rate: 1.0,
                    deliveredUnits: 0.35,
                    syncIdentifier: "tbr-payload",
                    isMutable: false
                )
            ],
            replacePendingEvents: false
        )

        let health = try await storage.getPumpHistoryNotYetUploadedToHealth()
        let tidepool = try await storage.getPumpHistoryNotYetUploadedToTidepool()

        for payload in [health, tidepool] {
            let bolus = payload.first { $0.type == .bolus }
            let tempBasal = payload.first { $0.type == .tempBasal }
            #expect(
                bolus?.insulinModel?.typeIdentifier == LoopKit.InsulinType.lyumjev.identifier,
                "Dose insulin type must reach the uploader"
            )
            #expect(tempBasal?.deliveredUnits == 0.35, "Pump-reported delivery must reach the uploader")
        }
        // programmed vs delivered is a Tidepool-only distinction today;
        // Double->Decimal rounding leaves binary noise, so compare with tolerance
        let tidepoolBolus = tidepool.first { $0.type == .bolus }
        #expect(abs((tidepoolBolus?.amount ?? 0) - 2.4) < 0.0001, "Delivered units")
        #expect(abs((tidepoolBolus?.programmedAmount ?? 0) - 5.0) < 0.0001, "Programmed units")
    }

    @Test("Nightscout payload marks boluses programmed on the pump") func testNightscoutPayloadCarriesPumpUIFlag() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        try await storage.storePumpEvents(
            [
                bolusEvent(
                    date: date,
                    units: 1.0,
                    syncIdentifier: "bolus-pump-ui",
                    isMutable: false,
                    automatic: false,
                    wasProgrammedByPumpUI: true
                ),
                bolusEvent(
                    date: date.addingTimeInterval(5.minutes.timeInterval),
                    units: 2.0,
                    syncIdentifier: "bolus-app",
                    isMutable: false,
                    automatic: false
                )
            ],
            replacePendingEvents: false
        )

        let treatments = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        // event ids are UUIDs; tell the rows apart by amount, away from rounding noise
        let pumpUI = treatments.first { ($0.insulin ?? 0) < 1.5 }
        let app = treatments.first { ($0.insulin ?? 0) > 1.5 }
        #expect(pumpUI?.isProgrammedByPumpUI == true, "Pump-programmed bolus must say so in NS")
        #expect(app?.isProgrammedByPumpUI == nil, "Unset flag is omitted from the NS document")
    }

    @Test("Finalizing an uploaded bolus as pump-programmed resets the NS upload flag") func testPumpUIFinalizationResetsNSFlag(
    ) async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 1.5, syncIdentifier: "bolus-ns3", isMutable: true)],
            replacePendingEvents: false
        )
        try await testContext.perform {
            let rows = try testContext.fetch(PumpEventStored.fetchRequest())
            rows.forEach { $0.isUploadedToNS = true }
            try testContext.save()
        }
        // same delivery, but the final report attributes it to the pump UI
        try await storage.storePumpEvents(
            [bolusEvent(
                date: date,
                units: 1.5,
                deliveredUnits: 1.5,
                syncIdentifier: "bolus-ns3",
                isMutable: false,
                wasProgrammedByPumpUI: true
            )],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.first?.isUploadedToNS == false, "A changed NS-visible flag must re-upload")
    }

    @Test("External doses expose no insulin type to uploaders") func testExternalDoseHasNoInsulinType() async throws {
        await storage.storeExternalInsulinEvent(
            amount: 2.0,
            timestamp: Date().addingTimeInterval(-10.minutes.timeInterval),
            insulinType: nil
        )

        let tidepool = try await storage.getPumpHistoryNotYetUploadedToTidepool()
        let health = try await storage.getPumpHistoryNotYetUploadedToHealth()
        #expect(tidepool.first?.insulinType == nil, "External insulin is not the pump's insulin")
        #expect(tidepool.first?.isExternal == true)
        #expect(health.first?.isExternal == true, "Health needs this to suppress the pump-type fallback")
    }

    @Test("Typed external doses carry their own insulin type to every uploader") func testTypedExternalDoseUploads() async throws {
        await storage.storeExternalInsulinEvent(
            amount: 2.0,
            timestamp: Date().addingTimeInterval(-10.minutes.timeInterval),
            insulinType: .lyumjev
        )

        let tidepool = try await storage.getPumpHistoryNotYetUploadedToTidepool()
        let health = try await storage.getPumpHistoryNotYetUploadedToHealth()
        let nightscout = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        #expect(tidepool.first?.insulinModel?.typeIdentifier == "lyumjev")
        #expect(health.first?.insulinModel?.typeIdentifier == "lyumjev")
        #expect(nightscout.first?.insulinType == InsulinType.lyumjev.brandName)
    }

    @Test("Untyped external doses send no insulin type to Nightscout") func testUntypedExternalDoseNightscout() async throws {
        await storage.storeExternalInsulinEvent(
            amount: 2.0,
            timestamp: Date().addingTimeInterval(-10.minutes.timeInterval),
            insulinType: nil
        )

        let nightscout = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        #expect(nightscout.count == 1)
        #expect(nightscout.first?.insulinType == nil)
    }

    @Test(
        "Pump boluses, SMBs and temp basals send their stored insulin type to Nightscout"
    ) func testPumpDosesNightscoutInsulinType() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        try await storage.storePumpEvents(
            [
                bolusEvent(date: date, units: 2.0, deliveredUnits: 2.0, syncIdentifier: "ns-type-bolus", isMutable: false),
                bolusEvent(
                    date: date.addingTimeInterval(1.minutes.timeInterval),
                    units: 0.3,
                    deliveredUnits: 0.3,
                    syncIdentifier: "ns-type-smb",
                    isMutable: false,
                    automatic: true
                ),
                tempBasalEvent(
                    start: date,
                    end: date.addingTimeInterval(30.minutes.timeInterval),
                    rate: 1.0,
                    syncIdentifier: "ns-type-tbr",
                    isMutable: false
                )
            ],
            replacePendingEvents: false
        )

        let nightscout = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        #expect(nightscout.count == 3)
        #expect(nightscout.allSatisfy { $0.insulinType == InsulinType.lyumjev.brandName })
    }

    @Test("Pump doses and suspends without a stored type send none to Nightscout") func testUntypedRowsNightscoutInsulinType(
    ) async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        try await storage.storePumpEvents(
            [
                bolusEvent(date: date, units: 2.0, deliveredUnits: 2.0, syncIdentifier: "ns-none-bolus", isMutable: false),
                tempBasalEvent(
                    start: date,
                    end: date.addingTimeInterval(30.minutes.timeInterval),
                    rate: 1.0,
                    syncIdentifier: "ns-none-tbr",
                    isMutable: false
                )
            ],
            replacePendingEvents: false
        )
        try await testContext.perform {
            for row in try testContext.fetch(PumpEventStored.fetchRequest()) {
                row.insulinType = nil
            }
            let suspend = PumpEventStored(context: testContext)
            suspend.id = UUID().uuidString
            suspend.timestamp = date
            suspend.type = PumpEvent.pumpSuspend.rawValue
            suspend.insulinType = LoopKit.InsulinType.lyumjev.identifier
            suspend.isUploadedToNS = false
            try testContext.save()
        }

        let nightscout = try await storage.getPumpHistoryNotYetUploadedToNightscout()
        #expect(nightscout.count == 3)
        #expect(nightscout.allSatisfy { $0.insulinType == nil }, "Suspends never carry a type")
        #expect(nightscout.allSatisfy { !$0.rawJSON.contains("insulinType") }, "Nil is omitted, not sent as null")
    }

    @Test("Apple Health metadata carries Trio's and Loop's insulin type keys") func testHealthInsulinTypeMetadata() {
        let typed = AppleHealthConfig.insulinTypeMetadata(.afrezza)
        #expect(typed[AppleHealthConfig.TrioInsulinType] as? String == LoopKit.InsulinType.afrezza.title)
        #expect(typed[AppleHealthConfig.loopKitInsulinType] as? String == "Afrezza")
        #expect(AppleHealthConfig.loopKitInsulinType == MetadataKeyInsulinType)

        let lyumjev = AppleHealthConfig.insulinTypeMetadata(.lyumjev)
        #expect(lyumjev[AppleHealthConfig.loopKitInsulinType] as? String == "Lyumjev")

        let untyped = AppleHealthConfig.insulinTypeMetadata(nil)
        #expect(untyped[AppleHealthConfig.TrioInsulinType] as? String == "")
        #expect(untyped[AppleHealthConfig.loopKitInsulinType] == nil)
    }

    @Test("Finalized rows are frozen against later reports") func testFinalizedRowIsFrozen() async throws {
        let date = Date().addingTimeInterval(-10.minutes.timeInterval)

        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 1.0, deliveredUnits: 1.0, syncIdentifier: "bolus-2", isMutable: false)],
            replacePendingEvents: false
        )
        try await storage.storePumpEvents(
            [bolusEvent(date: date, units: 3.0, deliveredUnits: 3.0, syncIdentifier: "bolus-2", isMutable: false)],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.count == 1, "Same syncIdentifier must not duplicate")
        #expect(events.first?.bolus?.amount as? Decimal == 1.0, "Finalized amount must not change")
    }

    // MARK: - replacePendingEvents purge (LoopKit contract)

    @Test("Unasserted mutable events are purged when pending events are replaced") func testReplacePendingEventsPurgesUnasserted(
    ) async throws {
        let now = Date()

        // finalized row must survive any purge
        try await storage.storePumpEvents(
            [bolusEvent(
                date: now.addingTimeInterval(-30.minutes.timeInterval),
                units: 0.5,
                deliveredUnits: 0.5,
                syncIdentifier: "bolus-final",
                isMutable: false
            )],
            replacePendingEvents: false
        )
        // mutable temp basal the pump later stops reporting (missed finalization)
        try await storage.storePumpEvents(
            [tempBasalEvent(
                start: now.addingTimeInterval(-15.minutes.timeInterval),
                end: now.addingTimeInterval(15.minutes.timeInterval),
                rate: 2.0,
                syncIdentifier: "tbr-orphan",
                isMutable: true
            )],
            replacePendingEvents: false
        )
        // next complete pending report no longer contains the orphan
        try await storage.storePumpEvents(
            [bolusEvent(date: now, units: 1.0, deliveredUnits: 1.0, syncIdentifier: "bolus-3", isMutable: false)],
            replacePendingEvents: true
        )

        let events = try await fetchAllEvents()
        let identifiers = events.compactMap(\.syncIdentifier)
        #expect(!identifiers.contains(storedIdentifier("tbr-orphan")), "Unasserted mutable event must be purged")
        #expect(identifiers.contains(storedIdentifier("bolus-final")), "Finalized rows must survive the purge")
        #expect(identifiers.contains(storedIdentifier("bolus-3")), "Newly reported event must be stored")
    }

    @Test("Purged uploaded events report their ids for remote deletion") func testPurgeReportsUploadedIds() async throws {
        let start = Date().addingTimeInterval(-15.minutes.timeInterval)

        try await storage.storePumpEvents(
            [tempBasalEvent(
                start: start,
                end: start.addingTimeInterval(30.minutes.timeInterval),
                rate: 2.0,
                syncIdentifier: "tbr-ghost",
                isMutable: true
            )],
            replacePendingEvents: false
        )
        // orphan was already uploaded to NS before the pump withdrew it
        try await testContext.perform {
            let rows = try testContext.fetch(PumpEventStored.fetchRequest())
            rows.forEach { $0.isUploadedToNS = true }
            try testContext.save()
        }

        let purged = try await storage.storePumpEvents(
            [bolusEvent(date: Date(), units: 1.0, deliveredUnits: 1.0, syncIdentifier: "bolus-x", isMutable: false)],
            replacePendingEvents: true
        )

        #expect(purged.count == 1, "The uploaded orphan must be reported for remote deletion")
        let events = try await fetchAllEvents()
        #expect(!events.compactMap(\.syncIdentifier).contains(storedIdentifier("tbr-ghost")), "Orphan must be purged locally")
    }

    @Test("Asserted mutable events survive pending replacement") func testReplacePendingEventsKeepsAsserted() async throws {
        let start = Date().addingTimeInterval(-10.minutes.timeInterval)
        let event = tempBasalEvent(
            start: start,
            end: start.addingTimeInterval(30.minutes.timeInterval),
            rate: 1.2,
            syncIdentifier: "tbr-live",
            isMutable: true
        )

        try await storage.storePumpEvents([event], replacePendingEvents: false)
        try await storage.storePumpEvents([event], replacePendingEvents: true)

        let events = try await fetchAllEvents()
        #expect(events.count == 1, "Re-asserted event must survive as a single row")
        #expect(events.first?.syncIdentifier == storedIdentifier("tbr-live"))
        #expect(events.first?.isMutable == true)
    }

    // MARK: - History query date (LoopKit DoseStore rule)

    private var referenceDate: Date { Date(timeIntervalSince1970: 1_767_225_600) }

    private func minutesAfterReference(_ offset: Int) -> Date {
        referenceDate.addingTimeInterval(offset.minutes.timeInterval)
    }

    @Test("A pending-only or empty batch does not move the query date") func testQueryDateIgnoresPendingOnlyBatch() throws {
        let batch = [
            bolusEvent(date: minutesAfterReference(0), units: 1.0, syncIdentifier: "q-bolus", isMutable: true),
            tempBasalEvent(
                start: minutesAfterReference(5),
                end: minutesAfterReference(35),
                rate: 1.0,
                syncIdentifier: "q-tbr",
                isMutable: true
            )
        ]

        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: batch) == nil)
        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: []) == nil)
    }

    @Test("Finalized-only batch yields its latest date, not its last") func testQueryDateUsesLatestFinalizedDate() throws {
        let batch = [
            bolusEvent(
                date: minutesAfterReference(30),
                units: 1.0,
                deliveredUnits: 1.0,
                syncIdentifier: "q-late",
                isMutable: false
            ),
            bolusEvent(
                date: minutesAfterReference(10),
                units: 1.0,
                deliveredUnits: 1.0,
                syncIdentifier: "q-early",
                isMutable: false
            )
        ]

        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: batch) == minutesAfterReference(30))
    }

    @Test("A pending event older than the last finalized one holds the query date back") func testQueryDateHeldByEarlierPending(
    ) throws {
        let batch = [
            bolusEvent(date: minutesAfterReference(5), units: 1.0, syncIdentifier: "q-pending", isMutable: true),
            tempBasalEvent(
                start: minutesAfterReference(10),
                end: minutesAfterReference(40),
                rate: 1.0,
                deliveredUnits: 0.5,
                syncIdentifier: "q-final",
                isMutable: false
            )
        ]

        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: batch) == minutesAfterReference(5))
    }

    @Test("A running temp basal reported last does not advance the query date") func testQueryDateIgnoresLaterPending() throws {
        // MinimedKit appends the running temp basal after the reconciled history
        let batch = [
            tempBasalEvent(
                start: minutesAfterReference(0),
                end: minutesAfterReference(30),
                rate: 1.0,
                deliveredUnits: 0.5,
                syncIdentifier: "q-final",
                isMutable: false
            ),
            tempBasalEvent(
                start: minutesAfterReference(30),
                end: minutesAfterReference(60),
                rate: 2.0,
                syncIdentifier: "q-running",
                isMutable: true
            )
        ]

        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: batch) == minutesAfterReference(0))
    }

    @Test("An event without a dose counts as finalized") func testQueryDateCountsDoselessEventAsFinalized() throws {
        let resume = LoopKit.NewPumpEvent(
            date: minutesAfterReference(10),
            dose: nil,
            raw: Data("q-resume".utf8),
            title: "Resume",
            type: .resume
        )

        #expect(BaseDeviceDataManager.pumpEventQueryDate(after: [resume]) == minutesAfterReference(10))
    }

    // MARK: - Purge scope (coveredSince)

    private func markAllUploadedToNS() async throws {
        try await testContext.perform {
            let rows = try testContext.fetch(PumpEventStored.fetchRequest())
            rows.forEach { $0.isUploadedToNS = true }
            try testContext.save()
        }
    }

    private func storedRow(_ identifier: String) async throws -> PumpEventStored? {
        try await fetchAllEvents().first { $0.syncIdentifier == storedIdentifier(identifier) }
    }

    @Test("Unasserted pending bolus before the covered range survives") func testPurgeSparesRowsBeforeCoveredSince(
    ) async throws {
        try await storage.storePumpEvents(
            [bolusEvent(date: minutesAfterReference(0), units: 1.0, syncIdentifier: "bolus-old", isMutable: true)],
            replacePendingEvents: false
        )
        try await markAllUploadedToNS()

        let purged = try await storage.storePumpEvents(
            [tempBasalEvent(
                start: minutesAfterReference(30),
                end: minutesAfterReference(60),
                rate: 1.0,
                deliveredUnits: 0.5,
                syncIdentifier: "tbr-covered",
                isMutable: false
            )],
            replacePendingEvents: true,
            coveredSince: minutesAfterReference(15)
        )

        let bolus = try await storedRow("bolus-old")
        #expect(purged.isEmpty, "A row the report did not cover must not be deleted remotely")
        #expect(bolus != nil, "A row the report did not cover must stay in IOB")
    }

    @Test("Unasserted pending bolus in the covered range is purged") func testPurgeRemovesRowsFromCoveredSince() async throws {
        try await storage.storePumpEvents(
            [bolusEvent(date: minutesAfterReference(15), units: 1.0, syncIdentifier: "bolus-covered", isMutable: true)],
            replacePendingEvents: false
        )
        try await markAllUploadedToNS()
        let stored = try await storedRow("bolus-covered")
        let bolusId = try #require(stored?.id)

        let purged = try await storage.storePumpEvents(
            [tempBasalEvent(
                start: minutesAfterReference(30),
                end: minutesAfterReference(60),
                rate: 1.0,
                deliveredUnits: 0.5,
                syncIdentifier: "tbr-covered",
                isMutable: false
            )],
            replacePendingEvents: true,
            coveredSince: minutesAfterReference(15)
        )

        let bolus = try await storedRow("bolus-covered")
        #expect(purged == [bolusId], "The covered range starts inclusive")
        #expect(bolus == nil)
    }

    // MARK: - History read outage (MinimedKit)

    private struct OutageFixture {
        let bolusId: String
        let legacyFilterDate: Date
    }

    // one finalized read, then pending-only batches; mirrors the device manager's lastEventDate update
    private func replayHistoryReadOutage() async throws -> OutageFixture {
        let bolusDate = minutesAfterReference(20)
        let bolus = bolusEvent(date: bolusDate, units: 2.0, syncIdentifier: "bolus-outage", isMutable: true)
        var batches = [[tempBasalEvent(
            start: minutesAfterReference(0),
            end: minutesAfterReference(30),
            rate: 1.0,
            deliveredUnits: 0.5,
            syncIdentifier: "tbr-0",
            isMutable: false
        )]]
        // MinimedKit keeps reporting the unreconciled bolus, with the running temp basal last
        for (index, start) in [25, 35, 45, 55].enumerated() {
            batches.append([bolus, tempBasalEvent(
                start: minutesAfterReference(start),
                end: minutesAfterReference(start + 30),
                rate: 1.0 + Double(index) * 0.5,
                syncIdentifier: "tbr-\(index + 1)",
                isMutable: true
            )])
        }

        var lastEventDate: Date?
        var legacyLastEventDate: Date?
        for batch in batches {
            try await storage.storePumpEvents(
                batch,
                replacePendingEvents: true,
                coveredSince: lastEventDate?.addingTimeInterval(-15.minutes.timeInterval)
            )
            if let queryDate = BaseDeviceDataManager.pumpEventQueryDate(after: batch) {
                lastEventDate = queryDate
            }
            legacyLastEventDate = batch.last?.date

            let filterDate = try #require(lastEventDate).addingTimeInterval(-15.minutes.timeInterval)
            #expect(filterDate <= bolusDate, "The history read must keep reaching the pending bolus")
        }
        try await markAllUploadedToNS()

        let legacyFilterDate = try #require(legacyLastEventDate).addingTimeInterval(-15.minutes.timeInterval)
        #expect(legacyFilterDate > bolusDate, "The outage must be long enough for the old rule to slide past the bolus")
        let stored = try await storedRow("bolus-outage")
        return OutageFixture(bolusId: try #require(stored?.id), legacyFilterDate: legacyFilterDate)
    }

    // reconciled from a window that started after the bolus, so MinimedKit dropped it
    private func historyReadWithoutBolus() -> [LoopKit.NewPumpEvent] {
        [25, 35, 45].enumerated().map { index, start in
            tempBasalEvent(
                start: minutesAfterReference(start),
                end: minutesAfterReference(start + 10),
                rate: 1.0 + Double(index) * 0.5,
                deliveredUnits: 0.2,
                syncIdentifier: "tbr-\(index + 1)",
                isMutable: false
            )
        }
    }

    @Test("A pending bolus survives a history read outage") func testPendingBolusSurvivesHistoryReadOutage() async throws {
        let fixture = try await replayHistoryReadOutage()

        let purged = try await storage.storePumpEvents(
            historyReadWithoutBolus(),
            replacePendingEvents: true,
            coveredSince: fixture.legacyFilterDate
        )

        let bolus = try await storedRow("bolus-outage")
        #expect(bolus != nil, "A delivered bolus the read did not cover must stay in IOB")
        #expect(!purged.contains(fixture.bolusId), "Its Nightscout treatment must not be deleted")
    }

    // MARK: - Identity edge cases

    @Test("Same-timestamp bolus and temp basal don't shadow each other") func testSameTimestampBolusAndTempBasal() async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)

        // no syncIdentifiers: storage must fall back to timestamp+type, not timestamp alone
        try await storage.storePumpEvents(
            [
                bolusEvent(date: date, units: 0.5, deliveredUnits: 0.5, syncIdentifier: nil, isMutable: false),
                tempBasalEvent(
                    start: date,
                    end: date.addingTimeInterval(30.minutes.timeInterval),
                    rate: 1.5,
                    syncIdentifier: nil,
                    isMutable: false
                )
            ],
            replacePendingEvents: false
        )

        let events = try await fetchAllEvents()
        #expect(events.count == 2, "Both events must be stored")
        #expect(events.contains { $0.type == PumpEvent.bolus.rawValue })
        #expect(events.contains { $0.type == PumpEvent.tempBasal.rawValue })
    }

    @Test("Duplicate events within one batch are deduplicated") func testDuplicateEventsWithinBatch() async throws {
        let date = Date().addingTimeInterval(-5.minutes.timeInterval)
        let event = bolusEvent(date: date, units: 0.5, deliveredUnits: 0.5, syncIdentifier: "bolus-dup", isMutable: false)

        try await storage.storePumpEvents([event, event], replacePendingEvents: false)

        let events = try await fetchAllEvents()
        #expect(events.count == 1, "Same event twice in one batch must yield one row")
    }

    @Test("Purging a pump event cascades to its dose child") func testPurgeCascadesToChild() async throws {
        let start = Date().addingTimeInterval(-10.minutes.timeInterval)

        try await storage.storePumpEvents(
            [tempBasalEvent(
                start: start,
                end: start.addingTimeInterval(30.minutes.timeInterval),
                rate: 1.0,
                syncIdentifier: "tbr-cascade",
                isMutable: true
            )],
            replacePendingEvents: false
        )
        try await storage.storePumpEvents(
            [bolusEvent(date: Date(), units: 0.5, deliveredUnits: 0.5, syncIdentifier: "bolus-y", isMutable: false)],
            replacePendingEvents: true
        )

        let orphanedChildren = try await testContext.perform {
            try testContext.fetch(TempBasalStored.fetchRequest() as NSFetchRequest<TempBasalStored>)
                .filter { $0.pumpEvent == nil }
        }
        #expect(orphanedChildren.isEmpty, "Purging the parent must delete the dose child, not orphan it")
    }

    @Test("Same sync identifier cannot exist twice, nil identifiers can") func testSyncIdentifierUniqueness() async throws {
        try await testContext.perform {
            for _ in 0 ..< 2 {
                let event = PumpEventStored(context: testContext)
                event.id = UUID().uuidString
                event.timestamp = Date()
                event.type = PumpEvent.bolus.rawValue
                event.syncIdentifier = "constraint-dup"
            }
            for _ in 0 ..< 2 {
                let event = PumpEventStored(context: testContext)
                event.id = UUID().uuidString
                event.timestamp = Date()
                event.type = PumpEvent.pumpSuspend.rawValue
                event.syncIdentifier = nil
            }
            testContext.mergePolicy = NSMergeByPropertyStoreTrumpMergePolicy
            try testContext.save()
        }

        let events = try await fetchAllEvents()
        #expect(events.filter { $0.syncIdentifier == "constraint-dup" }.count == 1, "Constraint must dedupe by syncIdentifier")
        #expect(events.filter { $0.syncIdentifier == nil }.count == 2, "Nil identifiers must not be constrained")
    }

    @Test("External insulin is born finalized with a sync identifier") func testExternalInsulinBornFinal() async throws {
        await storage.storeExternalInsulinEvent(
            amount: 1.5,
            timestamp: Date().addingTimeInterval(-5.minutes.timeInterval),
            insulinType: nil
        )

        let events = try await fetchAllEvents()
        #expect(events.count == 1)
        let row = events.first
        #expect(row?.isMutable == false, "Trio-created records are their own source of truth")
        #expect(row?.syncIdentifier != nil, "External insulin needs a stable identity")
        #expect(row?.bolus?.isExternal == true)
        #expect(row?.bolus?.amount as? Decimal == 1.5)
        #expect(row?.bolus?.programmedAmount as? Decimal == 1.5)
        #expect(row?.insulinType == nil, "Insulin type is unknown for doses external to the pump")
        #expect(row?.actionDuration == nil, "External doses don't snapshot the pump insulin model")
        #expect(row?.peakTime == nil, "External doses don't snapshot the pump insulin model")
    }

    @Test("Typed subcutaneous external dose stores its type and curve snapshot") func testExternalTypedSnapshot() async throws {
        let settings = resolver.resolve(SettingsManager.self)!
        let now = Date()
        await storage.storeExternalInsulinEvent(
            amount: 1.0,
            timestamp: now.addingTimeInterval(-5.minutes.timeInterval),
            insulinType: .novolog
        )
        await storage.storeExternalInsulinEvent(
            amount: 1.0,
            timestamp: now.addingTimeInterval(-6.minutes.timeInterval),
            insulinType: .lyumjev
        )

        let events = try await fetchAllEvents()
        let novolog = events.first { $0.insulinType == LoopKit.InsulinType.novolog.identifier }
        let lyumjev = events.first { $0.insulinType == LoopKit.InsulinType.lyumjev.identifier }
        #expect(novolog?.peakTime as? Decimal == 75, "Rapid-acting curve peak")
        #expect(lyumjev?.peakTime as? Decimal == 55, "Ultra-rapid curve default peak")
        #expect(novolog?.actionDuration as? Decimal == settings.pumpSettings.insulinActionCurve)
        #expect(lyumjev?.actionDuration as? Decimal == settings.pumpSettings.insulinActionCurve)

        let history = try await testContext.perform { events.flatMap { $0.toPumpHistoryEvents() } }
        let event = history.first { $0.insulinModel?.typeIdentifier == LoopKit.InsulinType.lyumjev.identifier }
        #expect(event?.isExternal == true)
        #expect(event?.insulinModel?.peakTime == 55)
        #expect(event?.insulinModel?.actionDuration == settings.pumpSettings.insulinActionCurve)
    }

    @Test("Custom peak never applies to an external dose") func testExternalDoseIgnoresCustomPeak() async throws {
        // SettingsManager is not a singleton here; a fresh storage reads the saved preferences
        let fileStorage = resolver.resolve(FileStorage.self)!
        let original = resolver.resolve(SettingsManager.self)!.preferences
        defer { fileStorage.save(original, as: OpenAPS.Settings.preferences) }
        var prefs = original
        prefs.curve = .rapidActing
        prefs.useCustomPeakTime = true
        prefs.insulinPeakTime = 90
        fileStorage.save(prefs, as: OpenAPS.Settings.preferences)
        let customStorage = BasePumpHistoryStorage(resolver: resolver, contextProvider: { testContext })

        await customStorage.storeExternalInsulinEvent(
            amount: 1.0,
            timestamp: Date().addingTimeInterval(-5.minutes.timeInterval),
            insulinType: .humalog
        )
        await customStorage.storeExternalInsulinEvent(
            amount: 1.0,
            timestamp: Date().addingTimeInterval(-6.minutes.timeInterval),
            insulinType: .fiasp
        )

        let events = try await fetchAllEvents()
        #expect(events.first { $0.insulinType == LoopKit.InsulinType.humalog.identifier }?.peakTime as? Decimal == 75)
        #expect(events.first { $0.insulinType == LoopKit.InsulinType.fiasp.identifier }?.peakTime as? Decimal == 55)
    }

    @Test("Afrezza external dose stores the type only") func testExternalAfrezzaTypeOnly() async throws {
        await storage.storeExternalInsulinEvent(
            amount: 4.0,
            timestamp: Date().addingTimeInterval(-5.minutes.timeInterval),
            insulinType: .afrezza
        )

        let row = try await fetchAllEvents().first
        #expect(row?.insulinType == LoopKit.InsulinType.afrezza.identifier)
        #expect(row?.peakTime == nil)
        #expect(row?.actionDuration == nil)
    }

    @Test("Pump bolus and temp basal snapshots reach the oref events") func testPumpSnapshotsInHistoryEvents() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        try await storage.storePumpEvents(
            [
                bolusEvent(date: date, units: 1.0, deliveredUnits: 1.0, syncIdentifier: "bolus-hist", isMutable: false),
                tempBasalEvent(
                    start: date.addingTimeInterval(5.minutes.timeInterval),
                    end: date.addingTimeInterval(20.minutes.timeInterval),
                    rate: 1.2,
                    deliveredUnits: 0.3,
                    syncIdentifier: "temp-hist",
                    isMutable: false
                )
            ],
            replacePendingEvents: false
        )

        let settings = resolver.resolve(SettingsManager.self)!
        let events = try await fetchAllEvents()
        let history = try await testContext.perform { events.flatMap { $0.toPumpHistoryEvents() } }
        let bolus = history.first { $0.type == .bolus }
        let rate = history.first { $0.type == .tempBasal }
        let duration = history.first { $0.type == .tempBasalDuration }
        for event in [bolus, rate] {
            #expect(event?.insulinModel?.typeIdentifier == LoopKit.InsulinType.lyumjev.identifier)
            #expect(event?.insulinModel?.peakTime == 75)
            #expect(event?.insulinModel?.actionDuration == settings.pumpSettings.insulinActionCurve)
        }
        #expect(duration?.insulinModel == nil, "The duration entry only carries a number; the rate entry carries the model")
    }

    @Test("Suspends and resumes flow into pump history for TDD") func testSuspendResumeInPumpHistory() async throws {
        let date = Date().addingTimeInterval(-30.minutes.timeInterval)
        let suspend = LoopKit.NewPumpEvent(date: date, dose: nil, raw: Data("suspend-1".utf8), title: "Suspend", type: .suspend)
        let resume = LoopKit.NewPumpEvent(
            date: date.addingTimeInterval(10.minutes.timeInterval),
            dose: nil,
            raw: Data("resume-1".utf8),
            title: "Resume",
            type: .resume
        )
        try await storage.storePumpEvents([suspend, resume], replacePendingEvents: false)

        let history = try await storage.getPumpHistory()
        #expect(history.contains { $0.type == .pumpSuspend }, "Suspends feed the inference timeline")
        #expect(history.contains { $0.type == .pumpResume }, "Resumes feed the inference timeline")
    }

    // MARK: - Scheduled basal

    /// A driver's `.basal` report, with whatever end it claims: MinimedKit sends a 24 h
    /// placeholder it expects the caller to reconcile; DanaKit, MedtrumKit and TandemKit send a
    /// zero-length dose. OmnipodKit reports no `.basal` at all, so it has no shape to test here.
    private func scheduledBasalEvent(
        start: Date,
        rate: Double,
        claimedDuration: TimeInterval,
        syncIdentifier: String
    ) -> LoopKit.NewPumpEvent {
        LoopKit.NewPumpEvent(
            date: start,
            dose: LoopKit.DoseEntry(
                type: .basal,
                startDate: start,
                endDate: start.addingTimeInterval(claimedDuration),
                value: rate,
                unit: .unitsPerHour,
                decisionId: nil,
                deliveredUnits: nil,
                description: nil,
                syncIdentifier: syncIdentifier,
                scheduledBasalRate: nil,
                insulinType: .lyumjev,
                automatic: nil,
                manuallyEntered: false,
                isMutable: false
            ),
            raw: Data(syncIdentifier.utf8),
            title: "Scheduled Basal",
            type: .basal
        )
    }

    @Test("Scheduled basal is stored open-ended, whatever span the driver claims") func testScheduledBasalStoredOpenEnded() async throws {
        let start = Date().addingTimeInterval(-40.minutes.timeInterval)
        try await storage.storePumpEvents([
            // MinimedKit's 24 h placeholder, then the zero-length shape Dana, Medtrum and Tandem send
            scheduledBasalEvent(start: start, rate: 1.0, claimedDuration: 24 * 60 * 60, syncIdentifier: "sbr-minimed"),
            scheduledBasalEvent(start: start.addingTimeInterval(60), rate: 0.625, claimedDuration: 0, syncIdentifier: "sbr-dana"),
            scheduledBasalEvent(start: start.addingTimeInterval(120), rate: 0.8, claimedDuration: 0, syncIdentifier: "sbr-tandem")
        ], replacePendingEvents: false)

        let rows = try await fetchAllEvents().compactMap(\.tempBasal)
        let allTagged = rows.allSatisfy(\.isScheduledBasal)
        let allOpenEnded = rows.allSatisfy { $0.duration == 0 && $0.startDate == $0.endDate }
        #expect(rows.count == 3)
        #expect(allTagged)
        #expect(allOpenEnded, "A rate assertion carries no delivery span")
    }

    @Test(
        "A schedule report at a cancel's exact second does not hijack its row"
    ) func testScheduledBasalDoesNotHijackSameSecondCancel() async throws {
        // Medtronic resumes the schedule the instant a temp basal is cancelled, so it reports both
        // at the very same pump second: a still-mutable zero-value Cancel Temp Basal, and a
        // Scheduled Basal carrying the 24 h placeholder.
        let moment = Date().addingTimeInterval(-60.minutes.timeInterval)
        try await storage.storePumpEvents([
            tempBasalEvent(
                start: moment,
                end: moment,
                rate: 0,
                syncIdentifier: "cancel-temp",
                isMutable: true
            ),
            scheduledBasalEvent(
                start: moment,
                rate: 1.0,
                claimedDuration: 24 * 60 * 60,
                syncIdentifier: "scheduled-basal"
            )
        ], replacePendingEvents: false)

        let rows = try await fetchAllEvents().compactMap(\.tempBasal)
        let scheduledCount = rows.filter(\.isScheduledBasal).count
        // A hijacked row keeps the cancel's non-scheduled identity and inherits the 24 h
        // placeholder as a real span: ~24 h read as temp-basal delivery, and as the earliest
        // event it marks a whole day covered and mutes the gap sweep for that long.
        let noneClaimsASpan = rows.allSatisfy { $0.duration == 0 }

        #expect(rows.count == 2, "The schedule report must not overwrite the cancel")
        #expect(scheduledCount == 1)
        #expect(noneClaimsASpan)
    }

    @Test(
        "Overlapping scheduled-basal rows accrue delivery once, not once per row"
    ) func testOverlappingScheduledBasalRowsDoNotMultiply() throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        let now = Date()
        let start = now.addingTimeInterval(-60.minutes.timeInterval)
        // five 24 h rows a minute apart, as one basal-schedule edit produces on Medtronic
        let history = (0 ..< 5).map { index in
            PumpHistoryEvent(
                id: "sbr-\(index)",
                type: .tempBasal,
                timestamp: start.addingTimeInterval(Double(index) * 60),
                amount: 4.0,
                duration: 1440,
                isScheduledBasal: true
            )
        }

        let segments = ScheduledBasalInference.segments(
            events: BaseTDDStorage.timelineEvents(from: history),
            profile: [BasalProfileEntry(start: "00:00", minutes: 0, rate: 1.0)],
            now: now
        )
        let insulin = tddStorage.calculateScheduledBasalInsulin(
            segments,
            roundToSupportedBasalRate: { $0 }
        )

        // one hour of the 1 U/hr profile, however many rows asserted it and whatever rate they claim
        #expect(abs(Double(truncating: insulin as NSNumber) - 1.0) < 0.02)
    }

    @Test(
        "A scheduled-basal row claims no coverage, so the sweep still sizes the gap"
    ) func testScheduledBasalRowDoesNotMuteTheSweep() throws {
        let now = Date()
        let start = now.addingTimeInterval(-60.minutes.timeInterval)
        let history = [
            PumpHistoryEvent(
                id: "sbr",
                type: .tempBasal,
                timestamp: start,
                amount: 1.0,
                duration: 1440,
                isScheduledBasal: true
            )
        ]

        let events = BaseTDDStorage.timelineEvents(from: history)
        #expect(events.count == 1)
        #expect(events[0].end == events[0].start, "A 24 h placeholder must not mark a day covered")

        let segments = ScheduledBasalInference.segments(
            events: events,
            profile: [BasalProfileEntry(start: "00:00", minutes: 0, rate: 1.0)],
            now: now
        )
        #expect(!segments.isEmpty, "The hour since the row was reported is still swept")
    }

    @Test("A temp basal covering the span leaves nothing for the sweep to bill") func testTempBasalCoverageLeavesNoScheduledBasal() throws {
        let now = Date()
        let start = now.addingTimeInterval(-30.minutes.timeInterval)
        // Minimed reports a schedule boundary while a temp basal is running: the temp delivers
        let history = [
            PumpHistoryEvent(
                id: "sbr",
                type: .tempBasal,
                timestamp: start,
                amount: 1.0,
                duration: 1440,
                isScheduledBasal: true
            ),
            PumpHistoryEvent(
                id: "temp",
                type: .tempBasal,
                timestamp: start,
                amount: 0.5,
                duration: 30
            )
        ]

        let segments = ScheduledBasalInference.segments(
            events: BaseTDDStorage.timelineEvents(from: history),
            profile: [BasalProfileEntry(start: "00:00", minutes: 0, rate: 1.0)],
            now: now
        )

        // the temp basal covers the whole window, so scheduled basal is not billed on top of it
        let nothingSubstantial = segments.allSatisfy { $0.end.timeIntervalSince($0.start) < 60 }
        #expect(nothingSubstantial)
    }

    @Test("A gap no row describes is still inferred from the profile") func testUncoveredGapStillInferred() throws {
        let now = Date()
        let start = now.addingTimeInterval(-60.minutes.timeInterval)
        // a temp basal that expired half an hour ago, and nothing since: Omnipod's shape
        let history = [
            PumpHistoryEvent(
                id: "temp",
                type: .tempBasal,
                timestamp: start,
                amount: 0.5,
                duration: 30
            )
        ]

        let segments = ScheduledBasalInference.segments(
            events: BaseTDDStorage.timelineEvents(from: history),
            profile: [BasalProfileEntry(start: "00:00", minutes: 0, rate: 1.0)],
            now: now
        )

        #expect(!segments.isEmpty, "No row covers the last half hour, so the profile fills it")
    }

    // MARK: - Suspension pairing

    private func suspendEvent(_ date: Date) -> PumpHistoryEvent {
        PumpHistoryEvent(id: UUID().uuidString, type: .pumpSuspend, timestamp: date)
    }

    private func resumeEvent(_ date: Date) -> PumpHistoryEvent {
        PumpHistoryEvent(id: UUID().uuidString, type: .pumpResume, timestamp: date)
    }

    @Test("An unresumed suspension still pairs the earlier one") func testUnbalancedSuspensionPairing() throws {
        // pump history arrives newest-first: S1 R1 S2, still suspended
        let now = Date()
        let s1 = now.addingTimeInterval(-3.hours.timeInterval)
        let r1 = now.addingTimeInterval(-2.hours.timeInterval)
        let s2 = now.addingTimeInterval(-1.hours.timeInterval)

        let spans = BaseTDDStorage.suspensionSpans(
            suspends: [suspendEvent(s2), suspendEvent(s1)],
            resumes: [resumeEvent(r1)],
            now: now
        )

        #expect(spans.count == 2, "Both the closed and the open suspension must be represented")
        #expect(spans.first?.start == s1 && spans.first?.end == r1, "S1 must pair with R1, not be dropped")
        #expect(spans.last?.start == s2 && spans.last?.end == now, "An unresumed suspension runs to now")
    }

    @Test("Balanced suspensions pair chronologically") func testBalancedSuspensionPairing() throws {
        let now = Date()
        let s1 = now.addingTimeInterval(-4.hours.timeInterval)
        let r1 = now.addingTimeInterval(-3.hours.timeInterval)
        let s2 = now.addingTimeInterval(-2.hours.timeInterval)
        let r2 = now.addingTimeInterval(-1.hours.timeInterval)

        let spans = BaseTDDStorage.suspensionSpans(
            suspends: [suspendEvent(s2), suspendEvent(s1)],
            resumes: [resumeEvent(r2), resumeEvent(r1)],
            now: now
        )

        #expect(spans.count == 2)
        #expect(spans.first?.end == r1 && spans.last?.end == r2, "Each suspend pairs with the resume that ends it")
    }

    @Test("A leading resume without its suspend is ignored") func testLeadingResumeIgnored() throws {
        let now = Date()
        let r0 = now.addingTimeInterval(-3.hours.timeInterval)
        let s1 = now.addingTimeInterval(-2.hours.timeInterval)
        let r1 = now.addingTimeInterval(-1.hours.timeInterval)

        let spans = BaseTDDStorage.suspensionSpans(
            suspends: [suspendEvent(s1)],
            resumes: [resumeEvent(r1), resumeEvent(r0)],
            now: now
        )

        #expect(spans.count == 1)
        #expect(spans.first?.start == s1 && spans.first?.end == r1)
    }

    @Test("A suspension inside a running temp basal is not counted as delivered") func testSuspensionReducesTempBasalInsulin(
    ) throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        let now = Date()
        let start = now.addingTimeInterval(-4.hours.timeInterval)
        // 1 U/hr for 4 h, suspended for the middle hour
        let tempBasal = PumpHistoryEvent(id: "tbr", type: .tempBasal, timestamp: start, amount: 1.0, duration: 240)
        let spans = BaseTDDStorage.suspensionSpans(
            suspends: [suspendEvent(start.addingTimeInterval(1.hours.timeInterval))],
            resumes: [resumeEvent(start.addingTimeInterval(2.hours.timeInterval))],
            now: now
        )

        let insulin = tddStorage.calculateTempBasalInsulin(
            [tempBasal],
            suspensions: spans,
            now: now,
            roundToSupportedBasalRate: { $0 }
        )

        #expect(abs(Double(truncating: insulin as NSNumber) - 3.0) < 0.001, "Only the three unsuspended hours deliver")
    }

    @Test("A running temp basal is clamped to now and to its successor") func testTempBasalClampedToNowAndSuccessor() throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        let now = Date()
        let first = now.addingTimeInterval(-2.hours.timeInterval)
        // 2 U/hr scheduled for 2 h but replaced after 1 h, then 1 U/hr still running with 1 h elapsed
        let superseded = PumpHistoryEvent(id: "tbr1", type: .tempBasal, timestamp: first, amount: 2.0, duration: 120)
        let running = PumpHistoryEvent(
            id: "tbr2",
            type: .tempBasal,
            timestamp: now.addingTimeInterval(-1.hours.timeInterval),
            amount: 1.0,
            duration: 120
        )

        let insulin = tddStorage.calculateTempBasalInsulin(
            [superseded, running],
            suspensions: [],
            now: now,
            roundToSupportedBasalRate: { $0 }
        )

        #expect(abs(Double(truncating: insulin as NSNumber) - 3.0) < 0.001, "2 U for the first hour, 1 U so far for the second")
    }

    // MARK: - Inhaled insulin in TDD

    private func bolusHistoryEvent(_ identifier: String, amount: Decimal, insulinType: LoopKit.InsulinType?) -> PumpHistoryEvent {
        PumpHistoryEvent(
            id: identifier,
            type: .bolus,
            timestamp: Date().addingTimeInterval(-1.hours.timeInterval),
            amount: amount,
            insulinModel: insulinType.map { InsulinModelSnapshot(typeIdentifier: $0.identifier) }
        )
    }

    @Test("An inhaled dose counts toward TDD at its potency") func testAfrezzaCountsHalfTowardTDD() throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        let boluses = [
            bolusHistoryEvent("pump-1", amount: 2.0, insulinType: .lyumjev),
            bolusHistoryEvent("pump-2", amount: 3.0, insulinType: .lyumjev),
            bolusHistoryEvent("inhaled", amount: 12.0, insulinType: .afrezza)
        ]

        #expect(tddStorage.calculateBolusInsulin(boluses) == 11, "5 U pumped plus 12 labelled units at 0.5")
    }

    @Test("A day without inhaled insulin sums unchanged") func testBolusInsulinUnchangedWithoutAfrezza() throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        let boluses = [
            bolusHistoryEvent("pump-1", amount: 2.0, insulinType: .lyumjev),
            bolusHistoryEvent("pump-2", amount: 3.0, insulinType: nil),
            bolusHistoryEvent("pump-3", amount: 0.45, insulinType: .fiasp)
        ]

        #expect(tddStorage.calculateBolusInsulin(boluses) == 5.45)
    }

    @Test("An external inhaled dose reaches TDD with its insulin type") func testAfrezzaReachesTDDPath() async throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        await storage.storeExternalInsulinEvent(
            amount: 12,
            timestamp: Date().addingTimeInterval(-1.hours.timeInterval),
            insulinType: .afrezza
        )

        let history = try await storage.getPumpHistory()
        let boluses = history.filter { $0.type == .bolus }
        #expect(
            boluses.first?.insulinModel?.typeIdentifier == LoopKit.InsulinType.afrezza.identifier,
            "The type must survive the mapping"
        )
        #expect(tddStorage.calculateBolusInsulin(boluses) == 6)
    }

    // MARK: - Inhaled insulin in statistics

    @Test("Hourly insulin statistics sum to the stored daily total") func testHourlyStatsMatchTDD() async throws {
        let tddStorage = resolver.resolve(TDDStorage.self) as! BaseTDDStorage
        await storage.storeExternalInsulinEvent(
            amount: 5,
            timestamp: Date().addingTimeInterval(-6.hours.timeInterval),
            insulinType: .lyumjev
        )
        await storage.storeExternalInsulinEvent(
            amount: 12,
            timestamp: Date().addingTimeInterval(-2.hours.timeInterval),
            insulinType: .afrezza
        )

        let events = try await fetchAllEvents()
        let (hourly, total) = try await testContext.perform {
            (
                Stat.StateModel.hourlyBolusInsulin(events.compactMap(\.bolus), calendar: Calendar.current),
                tddStorage.calculateBolusInsulin(events.flatMap { $0.toPumpHistoryEvents() })
            )
        }

        #expect(hourly.count == 2, "One bar per hour the doses fall in")
        #expect(hourly.values.reduce(0, +) == 11, "5 U pumped plus 12 labelled units at 0.5")
        #expect(Double(truncating: total as NSNumber) == hourly.values.reduce(0, +), "The bars sum to the daily bar")
    }

    // MARK: - NS upload race (values changed while a POST was in flight)

    private func nsTreatment(insulin: Decimal?, rate: Decimal?, duration: Int?, eventType: PumpEvent) -> NightscoutTreatment {
        NightscoutTreatment(
            duration: duration,
            rawDuration: nil,
            rawRate: nil,
            absolute: rate,
            rate: rate,
            eventType: eventType,
            createdAt: Date(),
            enteredBy: NightscoutTreatment.local,
            bolus: nil,
            insulin: insulin,
            notes: nil,
            carbs: nil,
            fat: nil,
            protein: nil,
            targetTop: nil,
            targetBottom: nil,
            id: "race-row"
        )
    }

    @Test("Upload completion only stamps rows that still match what was sent") func testUploadStampVerifiesValues() async throws {
        try await testContext.perform {
            let event = PumpEventStored(context: testContext)
            event.id = "race-row"
            event.timestamp = Date()
            event.type = PumpEvent.bolus.rawValue
            let bolus = BolusStored(context: testContext)
            bolus.amount = 2.4 as NSDecimalNumber
            bolus.pumpEvent = event
            try testContext.save()

            // finalized to 2.4 U while the 5 U POST was in flight
            #expect(!BaseNightscoutManager.uploadStillCurrent(event, self.nsTreatment(
                insulin: 5.0,
                rate: nil,
                duration: nil,
                eventType: .bolus
            )))
            #expect(BaseNightscoutManager.uploadStillCurrent(event, self.nsTreatment(
                insulin: 2.4,
                rate: nil,
                duration: nil,
                eventType: .bolus
            )))
        }
    }

    @Test("Upload stamp verification covers temp basal rate and duration") func testUploadStampVerifiesTempBasal() async throws {
        try await testContext.perform {
            let event = PumpEventStored(context: testContext)
            event.id = "race-row"
            event.timestamp = Date()
            event.type = PumpEvent.tempBasal.rawValue
            let tempBasal = TempBasalStored(context: testContext)
            tempBasal.rate = 1.2 as NSDecimalNumber
            tempBasal.duration = 20
            tempBasal.pumpEvent = event
            try testContext.save()

            #expect(BaseNightscoutManager.uploadStillCurrent(event, self.nsTreatment(
                insulin: nil,
                rate: 1.2,
                duration: 20,
                eventType: .tempBasal
            )))
            // cancelled early while the 30 min POST was in flight
            #expect(!BaseNightscoutManager.uploadStillCurrent(event, self.nsTreatment(
                insulin: nil,
                rate: 1.2,
                duration: 30,
                eventType: .tempBasal
            )))
        }
    }
}
