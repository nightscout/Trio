import AppIntents

/// Opens the watch app on the carbs entry of "Meal & Bolus"; it only navigates.
struct OpenMealBolusIntent: AppIntent {
    static var title: LocalizedStringResource = "Meal & Bolus"
    static var description = IntentDescription("Opens Trio to log a meal and a bolus")
    static var openAppWhenRun = true

    /// Set by the watch app at launch; unset in the complication extension.
    @MainActor static var onPerform: (() -> Void)?

    @MainActor func perform() async throws -> some IntentResult {
        Self.onPerform?()
        return .result()
    }
}
