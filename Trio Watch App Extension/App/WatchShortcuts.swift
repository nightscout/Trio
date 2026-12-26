import AppIntents

/// Offers "Meal & Bolus" to the Shortcuts app, Siri and, as a shortcut, the Action button of an Apple Watch Ultra.
struct WatchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenMealBolusIntent(),
            phrases: [
                "\(.applicationName) meal and bolus",
                "Log a meal in \(.applicationName)"
            ],
            shortTitle: "Meal & Bolus",
            systemImageName: "fork.knife"
        )
    }
}
