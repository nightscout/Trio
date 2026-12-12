import Foundation
import HealthKit
import Swinject

final class ServiceAssembly: Assembly {
    func assemble(container: Container) {
        container.register(NotificationCenter.self) { _ in Foundation.NotificationCenter.default }
        container.register(Broadcaster.self) { _ in BaseBroadcaster() }
        container.register(CalendarManager.self) { r in BaseCalendarManager(resolver: r) }
        container.register(HKHealthStore.self) { _ in HKHealthStore() }
        container.register(HealthKitManager.self) { r in BaseHealthKitManager(resolver: r) }
        container.register(TrioAlertManager.self) { r in BaseTrioAlertManager(resolver: r) }
            .inObjectScope(.container)
        container.register(GlucoseAlertCoordinator.self) { r in GlucoseAlertCoordinator(resolver: r) }
            .inObjectScope(.container)
        container.register(NotLoopingMonitor.self) { r in NotLoopingMonitor(resolver: r) }
            .inObjectScope(.container)
        container.register(UserNotificationsManager.self) { r in BaseUserNotificationsManager(resolver: r) }
        container.register(WatchManager.self) { r in BaseWatchManager(resolver: r) }
        container.register(BolusCalculationManager.self) { r in BaseBolusCalculationManager(resolver: r) }
        container.register(GarminManager.self) { r in BaseGarminManager(resolver: r) }
        container.register(SmartwatchHost.self) { r in BaseSmartwatchHost(resolver: r) }
            .inObjectScope(.container)
        container.register(ContactImageManager.self) { r in BaseContactImageManager(resolver: r) }
        container.register(AlertPermissionsChecker.self) { r in AlertPermissionsChecker(resolver: r) }
        if #available(iOS 16.2, *) {
            container.register(LiveActivityManager.self) { r in
                LiveActivityManager(resolver: r)
            }
        }
        container.register(IOBService.self) { r in BaseIOBService(resolver: r) }
        container.register(MealTimeReminderService.self) { r in BaseMealTimeReminderService(resolver: r) }
            .inObjectScope(.container)
        container.register(BolusSafetyValidator.self) { r in BaseBolusSafetyValidator(resolver: r) }
        container.register(CarbEntryMutationService.self) { r in BaseCarbEntryMutationService(resolver: r) }
            .inObjectScope(.container)
        container.register(AdjustmentManager.self) { r in BaseAdjustmentManager(resolver: r) }
            .inObjectScope(.container)
        container.register(TherapyProfileManager.self) { r in BaseTherapyProfileManager(resolver: r) }
            .inObjectScope(.container)
        container.register(TrioRemoteControl.self) { r in TrioRemoteControl(resolver: r) }
            .inObjectScope(.container)
        container.register(TelemetryClient.self) { r in TelemetryClient(resolver: r) }
            .inObjectScope(.container)
        container.register(TelemetryAttestor.self) { r in TelemetryAttestor(resolver: r) }
            .inObjectScope(.container)
        container.register(LogExport.self) { r in LogExport(resolver: r) }
    }
}
