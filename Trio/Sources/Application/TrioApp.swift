import BackgroundTasks
import CoreData
import Foundation
import SwiftUI
import Swinject

extension Notification.Name {
    static let initializationCompleted = Notification.Name("initializationCompleted")
    static let initializationError = Notification.Name("initializationError")
    static let onboardingCompleted = Notification.Name("onboardingCompleted")
}

@main struct TrioApp: App {
    @Environment(\.scenePhase) var scenePhase

    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    // Read the color scheme preference from UserDefaults; defaults to system default setting
    @AppStorage("colorSchemePreference") private var colorSchemePreference: ColorSchemeOption = .systemDefault

    let coreDataStack = CoreDataStack.shared
    let onboardingManager = OnboardingManager.shared

    class InitState {
        var complete: Bool = false
        var error: Bool = false
        var migrationErrors: [String] = []
        var migrationFailed: Bool = false
        /// Where the import of the therapy settings of an earlier version stands.
        var therapySettingsImport: LegacyTherapySettingsImportState = .done
    }

    // We use both InitState and @State variables to track coreDataStack
    // initialization. We need both to handle the cases when the coreDataStack
    // finishes before the UI and when it finishes after. SwiftUI doesn't have
    // clean mechanisms for handling background thread updates, thus this solution.
    let initState = InitState()

    @State private var appState = AppState()
    @StateObject private var icons = Icons()
    @State private var developmentBranchAlerter = DevelopmentBranchAlerter.shared
    @State private var showLoadingView = true
    @State private var showLoadingError = false
    @State private var showOnboardingCompletedSplash = false
    @State private var showMigrationError: Bool = false
    @State private var showTherapySettingsImportError: Bool = false
    @State private var showTherapySettingsRecovery: Bool = false
    @State private var showTherapySettingsConfirmation: Bool = false

    var resolver: Resolver {
        TrioApp.resolver
    }

    static let resolver = makeResolver()

    /// Swinject passes the synchronized resolver to every factory as `r`, so stored resolvers are locked too.
    /// `extra` goes last so its registrations replace the app's; tests use it to swap in their CoreData stack.
    static func makeResolver(adding extra: [Assembly] = []) -> Resolver {
        let container = Container(defaultObjectScope: .container)
        _ = Assembler([
            StorageAssembly(),
            ServiceAssembly(),
            APSAssembly(),
            NetworkAssembly(),
            UIAssembly(),
            SecurityAssembly()
        ] + extra, container: container)
        return container.synchronize()
    }

    private func loadServices() {
        resolver.resolve(AppearanceManager.self)!.setupGlobalAppearance()
        _ = resolver.resolve(DeviceDataManager.self)!
        _ = resolver.resolve(APSManager.self)!
        _ = resolver.resolve(FetchGlucoseManager.self)!
        _ = resolver.resolve(FetchTreatmentsManager.self)!
        _ = resolver.resolve(CalendarManager.self)!
        _ = resolver.resolve(UserNotificationsManager.self)!
        _ = resolver.resolve(WatchManager.self)!
        _ = resolver.resolve(ContactImageManager.self)!
        _ = resolver.resolve(HealthKitManager.self)!
        _ = resolver.resolve(GarminManager.self)!
        _ = resolver.resolve(BluetoothStateManager.self)!
        _ = resolver.resolve(PluginManager.self)!
        _ = resolver.resolve(AlertPermissionsChecker.self)!
        _ = resolver.resolve(LiveActivityManager.self)!
        _ = resolver.resolve(IOBService.self)!
        _ = resolver.resolve(MealTimeReminderService.self)!
        _ = resolver.resolve(GlucoseAlertCoordinator.self)!
        _ = resolver.resolve(NotLoopingMonitor.self)!
        _ = DeviceAlertsStore.shared
        // Last: needs the pump manager's AlertResponder registration and the
        // seeded DeviceAlertsStore in place before re-presenting alerts.
        resolver.resolve(TrioAlertManager.self)!.replayUnacknowledgedAlerts()

        startTelemetry()
    }

    /// Telemetry starts here, not in `AppDelegate.didFinishLaunching`: resolving
    /// `TelemetryClient` constructs the APS/device graph, whose first pump/CGM
    /// save crashes while the persistent stores are still loading.
    ///
    /// Materialize the install ID even when sharing is disabled, then record
    /// this cold launch into the sliding 7-day window, then drive cadence via
    /// layered triggers — listed below in priority of reliability:
    ///
    ///   1. SHA-change ping: build updated since last send. Awaited so
    ///      the lastSentAt stamp is fresh before the overdue check.
    ///   2. checkAndSendIfOverdue: covers the regular cold launch on the
    ///      same build when >24h has passed since the last successful
    ///      send. Together with the foreground-transition hook
    ///      (`AppDelegate.applicationWillEnterForeground`), this keeps daily
    ///      pings flowing on iOS. Fresh CGM processing performs the same check
    ///      under its own bounded background task for background-heavy use.
    ///   3. scheduleRecurring: best-effort fallback for the rare case
    ///      where the app stays foregrounded for a full 24h.
    private func startTelemetry() {
        let telemetry = resolver.resolve(TelemetryClient.self)!
        // hands the foreground-transition hook its reference; nil until now
        appDelegate.telemetry = telemetry
        telemetry.initializeInstallID()
        telemetry.recordColdLaunch()
        Task.detached {
            if telemetry.buildShaChangedSinceLastSend() {
                await telemetry.maybeSend(reason: .buildChange)
            }
            telemetry.scheduleRecurring()
            telemetry.checkAndSendIfOverdue(reason: .coldLaunch)
        }
    }

    init() {
        TrioLogger.install(AppLogStore.shared)
        FileProtectionFixer.fixFlagFileProtectionForPropertyPersistentFlags() // TODO: ‼️ REMOVE ME BEFORE PUBLIC BETA / RELEASE

        let notificationCenter = Foundation.NotificationCenter.default
        notificationCenter.addObserver(
            forName: .initializationCompleted,
            object: nil,
            queue: .main
        ) { [self] _ in
            showLoadingView = false
        }
        notificationCenter.addObserver(
            forName: .initializationError,
            object: nil,
            queue: .main
        ) { [self] _ in
            showLoadingError = true
        }
        notificationCenter.addObserver(
            forName: .onboardingCompleted,
            object: nil,
            queue: .main
        ) { [self] _ in
            showOnboardingCompletedSplash = true
        }

        /// The current development version of the app.
        ///
        /// Follows a semantic pattern where release versions are like `0.5.0`, and
        /// development versions increment with a fourth component (e.g., `0.5.0.1`, `0.5.0.2`)
        /// after the base release. For example:
        /// - After release `0.5.0` → `0.5.0`
        /// - First dev push → `0.5.0.1`
        /// - Next dev push → `0.5.0.2`
        /// - Next release `0.6.0` → `0.6.0`
        /// - Next dev push → `0.6.0.1`
        ///
        /// If the dev version is unavailable, `"unknown"` is returned.
        let devVersion = Bundle.main.appDevVersion ?? "unknown"

        // Submodules can change between launches within one exported window
        let submodules = BuildDetails.shared.submodules.sorted { $0.key < $1.key }
            .map { "\($0.key) \($0.value.commitSHA.prefix(7))" }
            .joined(separator: ", ")
        info(
            .lifecycle,
            "Trio started: v\(devVersion) (\(Bundle.main.buildVersionNumber ?? "")) \(BuildDetails.shared.branchAndSha); \(submodules)"
        )
        // Fix bug in iOS 18 related to the translucent tab bar
        configureTabBarAppearance()

        deferredInitialization()
    }

    /// Handles the deferred initialization of core components.
    ///
    /// Performs CoreDataStack initialization asynchronously and notifies the UI
    /// of completion or errors via notifications.
    private func deferredInitialization() {
        Task {
            do {
                try await coreDataStack.initializeStack()

                // TODO: possibly wrap this in a UserDefault / TinyStorage flag check, so we do not even attempt to fetch files unnecessary, but early exit the import
                await performJsonToCoreDataMigrationIfNeeded()

                await Task { @MainActor in
                    // Only load services after successful Core Data initialization
                    loadServices()
                    alertBlockedTherapySettingsIfNeeded()

                    // Clear the persistentHistory and the NSManagedObjects that are older than 90 days every time the app starts
                    cleanupOldData()

                    self.initState.complete = true

                    // Notifications handling
                    // Notify of completed initialization
                    Foundation.NotificationCenter.default.post(name: .initializationCompleted, object: nil)
                    UIApplication.shared.registerForRemoteNotifications()
                    // Cancel scheduled not looping notifications when app was completely shut down and has now re-initialized completely
                    self.clearNotLoopingNotifications()

                    do {
                        try await BuildDetails.shared.handleExpireDateChange()
                    } catch {
                        warning(.nightscout, "Uploading profile after build change failed", error: error)
                    }
                    requestNightscoutUpload([.profiles], source: "TrioApp")
                    await resolver.resolve(TherapyProfileManager.self)?.runDueScheduledSwitch()
                }.value
            } catch let initError {
                error(.storage, "Core Data stack could not be initialized", error: initError)

                await MainActor.run {
                    self.initState.error = true
                    Foundation.NotificationCenter.default.post(name: .initializationError, object: nil)
                }
            }
        }
    }

    @MainActor private func performJsonToCoreDataMigrationIfNeeded() async {
        let importer = JSONImporter(context: coreDataStack.newTaskContext(), coreDataStack: coreDataStack)
        var importErrors: [String] = []

        do {
            try await importer.importGlucoseHistoryIfNeeded()
        } catch {
            importErrors
                .append(String(localized: "Failed to import glucose history."))
            warning(.storage, "Importing legacy glucose history failed", error: error)
        }

        do {
            try await importer.importPumpHistoryIfNeeded()
        } catch {
            importErrors.append(String(localized: "Failed to import pump history."))
            warning(.storage, "Importing legacy pump history failed", error: error)
        }

        do {
            try await importer.importCarbHistoryIfNeeded()
        } catch {
            importErrors.append(String(localized: "Failed to import algorithm data."))
            warning(.storage, "Importing legacy carb history failed", error: error)
        }

        do {
            try await importer.importDeterminationIfNeeded()
        } catch {
            importErrors
                .append(
                    String(localized: "Migration of JSON-based OpenAPS Determination Data failed: \(error.localizedDescription)")
                )
            warning(.storage, "Importing legacy determinations failed", error: error)
        }

        initState.therapySettingsImport = await importLegacyTherapySettings()
        initState.migrationErrors = importErrors
        initState.migrationFailed = importErrors.isNotEmpty
    }

    /// Reads the therapy settings files of earlier versions and loads the stored profiles, before any service reads them.
    /// Values that are not stored yet wait for the user to confirm them, and files that cannot be imported wait for the
    /// user to set the therapy settings up again. The profiles are blocked until then, so that oref does not dose with
    /// other values than the user confirmed.
    @MainActor private func importLegacyTherapySettings() async -> LegacyTherapySettingsImportState {
        guard let fileStorage = resolver.resolve(FileStorage.self),
              let profileStorage = resolver.resolve(TherapyProfileStorage.self)
        else { return .done }
        let importer = LegacyTherapySettingsImporter(fileStorage: fileStorage, profileStorage: profileStorage)
        do {
            // A broken file is no reason to block while the values it copied are stored.
            try await importer.setAsideBrokenFiles()
            if try await importer.needsConfirmation() {
                profileStorage.blockProfiles(.legacyImportUnconfirmed)
                info(.storage, "Legacy therapy settings wait for the user to confirm them")
                return .unconfirmed
            }
            // Stores values from the files that are not stored yet, and writes any missing file from the stored values.
            try await importer.importIfNeeded()
        } catch {
            profileStorage.blockProfiles(.legacyImportFailed(error.localizedDescription))
            warning(.storage, "Importing legacy therapy settings failed", error: error)
            return .failed(error.localizedDescription)
        }
        do {
            _ = try profileStorage.storedProfiles()
        } catch {
            warning(.storage, "Loading the therapy profiles failed", error: error)
        }
        return .done
    }

    /// Trio may be launched in the background after an update, so nobody sees the confirmation screen.
    /// Notify the user that Trio is not looping and arm the not-looping alarms.
    @MainActor private func alertBlockedTherapySettingsIfNeeded() {
        guard initState.therapySettingsImport != .done else { return }
        resolver.resolve(TherapyProfileManager.self)?.alertIfBlockedByLegacyImport()
        resolver.resolve(NotLoopingMonitor.self)?.armWhileLoopIsBlocked()
    }

    /// Shows the screen the legacy import waits on. Onboarding has the user enter and confirm the therapy settings
    /// itself, so there the import is settled with onboarding's save.
    @MainActor private func presentTherapySettingsImportIfNeeded() {
        guard !onboardingManager.shouldShowOnboarding else { return }
        switch initState.therapySettingsImport {
        case .done: break
        case .unconfirmed: showTherapySettingsConfirmation = true
        case .failed: showTherapySettingsImportError = true
        }
    }

    /// Clears any legacy (Trio 0.2.x) delivered and pending notifications related to non-looping alerts.
    /// It targets the following notifications:
    /// - `noLoopFirstNotification`: The first notification for non-looping alerts.
    /// - `noLoopSecondNotification`: The second notification for non-looping alerts.
    ///
    /// It ensures that any notifications that have already been shown to the user, as well as
    /// any that are scheduled for the future, are removed when the system no longer needs to
    /// alert about non-looping conditions.
    ///
    /// This function is typically used when the app was completely shut down and restarted,
    /// i.e., underwent a fresh initialization and boot-up,  to avoid bogus not looping notifications
    /// due to dangling "zombie" pending notification requests for users that update from
    /// old Trio versions to the new generation of the app.
    ///
    /// Delivered notifications are cleared for completeness.
    private func clearNotLoopingNotifications() {
        let legacyNoLoopFirstNotification = "FreeAPS.noLoopFirstNotification"
        let legacyNoLoopSecondNotification = "FreeAPS.noLoopSecondNotification"
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [
            legacyNoLoopFirstNotification,
            legacyNoLoopSecondNotification
        ])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [
            legacyNoLoopFirstNotification,
            legacyNoLoopSecondNotification
        ])
    }

    /// Attempts to initialize the CoreDataStack again after a previous failure.
    ///
    /// Resets error states and triggers the initialization process from the beginning. Called in response
    /// to a UI "retry" button press from the Main.LoadingView
    private func retryCoreDataInitialization() {
        showLoadingError = false
        initState.error = false
        deferredInitialization()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if self.showLoadingView {
                    Main.LoadingView(showError: $showLoadingError, retry: retryCoreDataInitialization)
                        .onAppear {
                            if self.initState.complete {
                                Task { @MainActor in
                                    try? await Task.sleep(for: .seconds(1.8))
                                    self.showLoadingView = false
                                    if self.initState.migrationErrors.isNotEmpty {
                                        self.showMigrationError = true
                                    }
                                    self.presentTherapySettingsImportIfNeeded()
                                }
                            }
                            if self.initState.error {
                                self.showLoadingError = true
                            }
                        }
                        .onReceive(Foundation.NotificationCenter.default.publisher(for: .initializationCompleted)) { _ in
                            Task { @MainActor in
                                try? await Task.sleep(for: .seconds(1.8))
                                self.showLoadingView = false
                                if self.initState.migrationErrors.isNotEmpty {
                                    self.showMigrationError = true
                                }
                                self.presentTherapySettingsImportIfNeeded()
                            }
                        }
                        .onReceive(Foundation.NotificationCenter.default.publisher(for: .initializationError)) { _ in
                            self.showLoadingError = true
                        }
                } else if showTherapySettingsImportError, case let .failed(cause) = initState.therapySettingsImport {
                    Main.TherapySettingsImportErrorView(
                        cause: cause,
                        onSetUp: { showTherapySettingsRecovery = true }
                    )
                    .sheet(isPresented: $showTherapySettingsRecovery, onDismiss: {
                        // If the sheet was closed after the settings were stored, do not keep the error screen up
                        if resolver.resolve(TherapyProfileManager.self)?.isBlockedByLegacyImport == false {
                            initState.therapySettingsImport = .done
                            showTherapySettingsImportError = false
                        }
                    }) {
                        TherapySettingsRecoveryView(resolver: resolver, purpose: .setUpAfterFailedImport) {
                            initState.therapySettingsImport = .done
                            showTherapySettingsImportError = false
                        }
                    }
                } else if showTherapySettingsConfirmation {
                    TherapySettingsRecoveryView(resolver: resolver, purpose: .confirmImport) {
                        initState.therapySettingsImport = .done
                        showTherapySettingsConfirmation = false
                    }
                } else if showMigrationError {
                    Main.MainMigrationErrorView(migrationErrors: self.initState.migrationErrors, onConfirm: {
                        Task { @MainActor in
                            showMigrationError = false
                            initState.migrationErrors = []
                        }
                    })
                } else if showOnboardingCompletedSplash {
                    LogoBurstSplash(isActive: $showOnboardingCompletedSplash) {
                        Main.RootView(resolver: resolver)
                            .preferredColorScheme(colorScheme(for: colorSchemePreference))
                            .environment(
                                \.managedObjectContext,
                                coreDataStack.persistentContainer.viewContext
                            )
                            .environment(appState)
                            .environmentObject(icons)
                            .onOpenURL(perform: handleURL)
                    }
                } else if onboardingManager.shouldShowOnboarding {
                    // Show onboarding if needed
                    Onboarding.RootView(
                        resolver: resolver,
                        onboardingManager: onboardingManager,
                        wasMigrationSuccessful: !initState.migrationFailed,
                        therapySettingsImport: initState.therapySettingsImport
                    )
                    .preferredColorScheme(colorScheme(for: .dark) ?? nil)
                    .transition(.opacity)
                } else {
                    Main.RootView(resolver: resolver)
                        .preferredColorScheme(colorScheme(for: colorSchemePreference) ?? nil)
                        .environment(\.managedObjectContext, coreDataStack.persistentContainer.viewContext)
                        .environment(appState)
                        .environmentObject(icons)
                        .onOpenURL(perform: handleURL)
                }
            }
            // Global upper bound on Dynamic Type: keep accessibility scaling but stop before the
            // extreme sizes that shatter dense layouts. Fragile screens cap tighter (see Home, Statistics).
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .onReceive(Foundation.NotificationCenter.default.publisher(for: .onboardingCompleted)) { _ in
                Task { @MainActor in
                    self.showOnboardingCompletedSplash = true
                }
            }
            // The scene is already active by the time Core Data finishes loading, so the scene
            // phase change below cannot carry the warning on a cold launch. Fire it here instead,
            // as the loading screen gives way to the app itself.
            .onChange(of: showLoadingView) { _, isLoading in
                if !isLoading {
                    presentDevelopmentBranchWarningIfNeeded()
                    requestAlarmAuthorizationIfNeeded()
                }
            }
            // A first-time user is still in onboarding when the loading screen goes away, so the
            // warning is held back there. Raise it as the completion splash gives way to the app.
            .onChange(of: showOnboardingCompletedSplash) { _, isShowingSplash in
                if !isShowingSplash {
                    presentDevelopmentBranchWarningIfNeeded()
                }
            }
            // The warning waits for the therapy settings screens of the legacy import, so raise it as they go away.
            .onChange(of: showTherapySettingsConfirmation) { _, isShowing in
                if !isShowing {
                    presentDevelopmentBranchWarningIfNeeded()
                }
            }
            .onChange(of: showTherapySettingsImportError) { _, isShowing in
                if !isShowing {
                    presentDevelopmentBranchWarningIfNeeded()
                }
            }
            .developmentBranchWarning(developmentBranchAlerter)
        }
        .onChange(of: scenePhase) { _, newScenePhase in
            info(.lifecycle, "Scene phase changed to \(newScenePhase)")

            /// If the App goes to the background we should ensure that all the changes are saved from the viewContext to the Persistent Container
            if newScenePhase == .background {
                coreDataStack.save()
            }

            if newScenePhase == .active {
                if let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                   let rootVC = windowScene.windows.first(where: { $0.isKeyWindow })?.rootViewController
                {
                    rootVC.excludeKeyboardFromSafeAreaTree()
                    AppVersionChecker.shared.checkAndNotifyVersionStatus(in: rootVC)
                }
                presentDevelopmentBranchWarningIfNeeded()
                requestAlarmAuthorizationIfNeeded()
                if initState.complete {
                    performCleanupIfNecessary()
                }
            }
        }
    }

    /// Warns the user if this build did not come from the released `main` branch.
    ///
    /// Held back until Core Data has loaded and onboarding is behind us, so the warning never lands
    /// on the launch splash or interrupts first-time setup. It also waits for the therapy settings
    /// screens of the legacy import.
    @MainActor private func presentDevelopmentBranchWarningIfNeeded() {
        guard initState.complete, !onboardingManager.shouldShowOnboarding else {
            return
        }
        guard !showTherapySettingsConfirmation, !showTherapySettingsImportError else {
            return
        }

        developmentBranchAlerter.alertIfNeeded()
    }

    /// Onboarding asks for AlarmKit, but users who onboarded before it existed were never asked,
    /// leaving critical alarms on the in-app audio fallback. No-op once decided or below iOS 26.
    @MainActor private func requestAlarmAuthorizationIfNeeded() {
        guard initState.complete, !onboardingManager.shouldShowOnboarding else {
            return
        }

        Task { await CriticalAlertAlarmScheduler.requestAuthorization() }
    }

    func configureTabBarAppearance() {
        let appearance = UITabBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.backgroundEffect = UIBlurEffect(style: .systemChromeMaterial)
        appearance.backgroundColor = UIColor.clear

        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    private func colorScheme(for colorScheme: ColorSchemeOption) -> ColorScheme? {
        switch colorScheme {
        case .systemDefault:
            return nil // Uses the system theme.
        case .light:
            return .light
        case .dark:
            return .dark
        }
    }

    private func performCleanupIfNecessary() {
        if let lastCleanupDate = PropertyPersistentFlags.shared.lastCleanupDate {
            let sevenDaysAgo = Date().addingTimeInterval(-7 * 24 * 60 * 60)
            if lastCleanupDate < sevenDaysAgo {
                cleanupOldData()
            }
        }
    }

    private func cleanupOldData() {
        Task {
            async let cleanupTokens: () = coreDataStack.cleanupPersistentHistoryTokens(before: Date.oneWeekAgo)
            async let purgeData: () = purgeOldNSManagedObjects()

            await cleanupTokens
            try await purgeData

            // Update the last cleanup date
            PropertyPersistentFlags.shared.lastCleanupDate = Date()
        }
    }

    private func purgeOldNSManagedObjects() async throws {
        async let glucoseDeletion: () = coreDataStack.batchDeleteOlderThan(GlucoseStored.self, dateKey: "date", days: 90)
        async let archivedGlucoseDeletion: () = coreDataStack
            .batchDeleteOlderThan(DeletedGlucoseStored.self, dateKey: "date", days: 90)
        async let pumpEventDeletion: () = coreDataStack.batchDeleteOlderThan(PumpEventStored.self, dateKey: "timestamp", days: 90)
        async let bolusDeletion: () = coreDataStack.batchDeleteOlderThan(
            parentType: PumpEventStored.self,
            childType: BolusStored.self,
            dateKey: "timestamp",
            days: 90,
            relationshipKey: "pumpEvent"
        )
        async let tempBasalDeletion: () = coreDataStack.batchDeleteOlderThan(
            parentType: PumpEventStored.self,
            childType: TempBasalStored.self,
            dateKey: "timestamp",
            days: 90,
            relationshipKey: "pumpEvent"
        )
        async let determinationDeletion: () = coreDataStack
            .batchDeleteOlderThan(OrefDetermination.self, dateKey: "deliverAt", days: 90)
        async let batteryDeletion: () = coreDataStack.batchDeleteOlderThan(OpenAPS_Battery.self, dateKey: "date", days: 90)
        async let pumpStatusDeletion: () = resolver.resolve(PumpStatusStorage.self)!.deleteStatuses(olderThan: 90)
        async let carbEntryDeletion: () = coreDataStack.batchDeleteOlderThan(CarbEntryStored.self, dateKey: "date", days: 90)
        async let forecastDeletion: () = coreDataStack.batchDeleteOlderThan(Forecast.self, dateKey: "date", days: 2)
        async let forecastValueDeletion: () = coreDataStack.batchDeleteOlderThan(
            parentType: Forecast.self,
            childType: ForecastValue.self,
            dateKey: "date",
            days: 2,
            relationshipKey: "forecast"
        )
        async let overrideDeletion: () = coreDataStack
            .batchDeleteOlderThan(OverrideStored.self, dateKey: "date", days: 3, isPresetKey: "isPreset")
        async let overrideRunDeletion: () = coreDataStack
            .batchDeleteOlderThan(OverrideRunStored.self, dateKey: "startDate", days: 3)
        async let profileSwitchDeletion: () = coreDataStack
            .batchDeleteOlderThan(TherapyProfileSwitchStored.self, dateKey: "date", days: 90)

        // Await each task to ensure they are all completed
        try await glucoseDeletion
        try await archivedGlucoseDeletion
        try await pumpEventDeletion
        try await bolusDeletion
        try await tempBasalDeletion
        try await determinationDeletion
        try await batteryDeletion
        await pumpStatusDeletion
        try await carbEntryDeletion
        try await forecastDeletion
        try await forecastValueDeletion
        try await overrideDeletion
        try await overrideRunDeletion
        try await profileSwitchDeletion
    }

    private func handleURL(_ url: URL) {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)

        switch components?.host {
        case "device-select-resp":
            resolver.resolve(NotificationCenter.self)!.post(name: .openFromGarminConnect, object: url)
        default: break
        }
    }
}

public extension Bundle {
    var appDevVersion: String? {
        object(forInfoDictionaryKey: "AppDevVersion") as? String
    }
}
