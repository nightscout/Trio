import AppIntents
import Foundation
import Swinject

@available(iOS 16.0, *) struct OpenTreatmentsIntent: AppIntent {
    // Title of the action in the Shortcuts app
    static var title: LocalizedStringResource = "Open Treatments"

    // Description of the action in the Shortcuts app
    static var description = IntentDescription("Opens Trio with the treatment view showing.")

    // Bring Trio to the foreground when the shortcut runs
    static var openAppWhenRun: Bool = true

    @MainActor func perform() async throws -> some IntentResult {
        guard let router = TrioApp.resolver.resolve(Router.self) else {
            return .result()
        }
        router.mainModalScreen.send(.treatmentView)
        return .result()
    }
}
