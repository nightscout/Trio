import Foundation
import Swinject

protocol IntentsRequestType {
    var intentRequest: BaseIntentsRequest { get set }
}

class BaseIntentsRequest: NSObject, Injectable {
    @Injected() var tempTargetsStorage: TempTargetsStorage!
    @Injected() var settingsManager: SettingsManager!
    @Injected() var storage: TempTargetsStorage!
    @Injected() var fileStorage: FileStorage!
    @Injected() var carbsStorage: CarbsStorage!
    @Injected() var glucoseStorage: GlucoseStorage!
    @Injected() var apsManager: APSManager!
    @Injected() var overrideStorage: OverrideStorage!
    @Injected() var adjustmentManager: AdjustmentManager!
    @Injected() var liveActivityManager: LiveActivityManager!
    @Injected() var pumpHistoryStorage: PumpHistoryStorage!
    @Injected() var iobService: IOBService!
    @Injected() var bolusSafetyValidator: BolusSafetyValidator!

    let resolver: Resolver

    let viewContext = CoreDataStack.shared.persistentContainer.viewContext

    override init() {
        resolver = TrioApp.resolver
        super.init()
        injectServices(resolver)
    }
}
