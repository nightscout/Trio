import CoreData
import Foundation
import Swinject
@testable import Trio

class TestAssembly: Assembly {
    private let testContext: NSManagedObjectContext

    init(testContext: NSManagedObjectContext) {
        self.testContext = testContext
    }

    func assemble(container: Container) {
        // Memory only: the default store is one file shared by the host app and every test container.
        // Both closures return false, so the store never opens that file and never moves it aside.
        container.register(DeviceLogStore.self) { _ in
            DeviceLogStore(
                storageURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("DeviceLog-\(UUID().uuidString).sqlite"),
                preflight: { _ in false },
                isProtectedDataAvailable: { false }
            )
        }.inObjectScope(.container)

        // Override PumpHistoryStorage registration for tests
        container.register(PumpHistoryStorage.self) { r in
            BasePumpHistoryStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        container.register(PumpStatusStorage.self) { r in
            BasePumpStatusStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Names legacy files that do not exist, so tests leave the app's own files alone
        container.register(SensorChangeStorage.self) { r in
            BaseSensorChangeStorage(
                resolver: r,
                contextProvider: { self.testContext },
                legacyFile: "monitor/cgm-state-tests.json",
                legacyUploadedFile: "upload/uploaded-cgm-state-tests.json"
            )
        }.inObjectScope(.container)

        container.register(TherapyProfileStorage.self) { _ in
            BaseTherapyProfileStorage(contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override DeterminationStorage registration for tests
        container.register(DeterminationStorage.self) { r in
            BaseDeterminationStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override CarbsStorage registration for tests
        container.register(CarbsStorage.self) { r in
            BaseCarbsStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override GlucoseStorage registration for tests
        container.register(GlucoseStorage.self) { r in
            BaseGlucoseStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override TempTargetStorage registration for tests
        container.register(TempTargetsStorage.self) { r in
            BaseTempTargetsStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override OverrideStorage registration for tests
        container.register(OverrideStorage.self) { r in
            BaseOverrideStorage(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        container.register(CarbEntryMutationService.self) { r in
            BaseCarbEntryMutationService(resolver: r, contextProvider: { self.testContext })
        }.inObjectScope(.container)

        // Override AdjustmentManager registration for tests
        container.register(AdjustmentManager.self) { r in
            BaseAdjustmentManager(resolver: r, contextProvider: { self.testContext }, recompute: {})
        }.inObjectScope(.container)
    }
}
