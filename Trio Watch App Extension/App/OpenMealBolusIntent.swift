import AppIntents

/// Opens the watch app on the carbs entry of "Meal & Bolus". It only navigates: every amount starts at 0 and is
/// confirmed as usual.
///
/// Part of the watch app and the complication extension, whose control runs it. Since it opens the app, the system
/// performs it there, where `onPerform` is set.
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
