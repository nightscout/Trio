import AppIntents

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
