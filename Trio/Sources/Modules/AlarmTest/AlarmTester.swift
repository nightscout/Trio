import Combine
import Foundation
import LoopKit
import UIKit

/// Fires a test of a `GlucoseAlert` through the real alarm pipeline.
///
/// The alert is built by `GlucoseAlertCoordinator.makeAlert`, the same builder
/// a real alarm uses, and issued with `TrioAlertManager.issueAlert`. Tone,
/// Override Silence & Focus, AlarmKit, the audio fallback, the notification
/// and the in-app banner are therefore the production code, not a copy.
///
/// Two things differ from a real alarm, on purpose:
///   - The title starts with "TEST" so nobody treats it as a real low or high.
///   - It has its own identifier. Dismissing a real glucose alarm snoozes that
///     type for 15 minutes; dismissing a test must never silence a real one.
@MainActor final class AlarmTester: ObservableObject {
    enum Phase: Equatable {
        case idle
        case countdown(secondsLeft: Int)
        case active
    }

    /// Shared so a countdown survives leaving the page, and only one test runs at a time.
    static let shared = AlarmTester()

    /// Time to lock the phone before a delayed test fires.
    nonisolated static let delaySeconds = 10

    /// Must not start with "glucose.", which is what routes a dismissal to the per-type snooze.
    nonisolated static let identifierPrefix = "alarmTest."

    @Published private(set) var phase: Phase = .idle

    private var countdownTask: Task<Void, Never>?
    private var activeIdentifier: Alert.Identifier?
    private var activeObserver: AnyCancellable?

    private var alertManager: TrioAlertManager? {
        TrioApp.resolver.resolve(TrioAlertManager.self)
    }

    private init() {}

    // MARK: - Actions

    func testNow(_ alarm: GlucoseAlert) {
        stop()
        fire(alarm)
    }

    /// Waits `delaySeconds`, then fires, so the alarm can be tested on a locked phone.
    func testAfterDelay(_ alarm: GlucoseAlert) {
        stop()
        phase = .countdown(secondsLeft: Self.delaySeconds)
        countdownTask = Task { [weak self] in
            let taskName = "Alarm test"
            var backgroundTask = startBackgroundTask(withName: taskName)
            defer { endBackgroundTaskSafely(&backgroundTask, taskName: taskName) }

            for secondsLeft in stride(from: Self.delaySeconds, to: 0, by: -1) {
                self?.phase = .countdown(secondsLeft: secondsLeft)
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self?.phase = .idle
            self?.fire(alarm)
            // Hold the background task while the sound starts.
            try? await Task.sleep(for: .seconds(3))
        }
    }

    /// Cancels a countdown and silences a test that is sounding.
    func stop() {
        countdownTask?.cancel()
        countdownTask = nil
        activeObserver = nil
        if let identifier = activeIdentifier {
            alertManager?.handleAcknowledgement(identifier: identifier)
        }
        activeIdentifier = nil
        phase = .idle
    }

    private func fire(_ alarm: GlucoseAlert) {
        guard let alertManager, blockReason(for: alarm) == nil else { return }
        let units = TrioApp.resolver.resolve(SettingsManager.self)?.settings.units ?? .mgdL
        let alert = Self.makeTestAlert(for: alarm, units: units)

        activeIdentifier = alert.identifier
        phase = .active
        // The banner leaves the list however the test is dismissed.
        activeObserver = alertManager.modalScheduler.$active
            .map { alerts in alerts.contains { $0.identifier == alert.identifier } }
            .removeDuplicates()
            .drop(while: { !$0 })
            .filter { !$0 }
            .sink { [weak self] _ in
                self?.activeIdentifier = nil
                self?.phase = .idle
            }
        alertManager.issueAlert(alert)
    }

    // MARK: - Status

    /// Why a test can't run right now, or nil if it can.
    func blockReason(for alarm: GlucoseAlert) -> String? {
        guard let alertManager else {
            return String(localized: "Alarms are not available right now.")
        }
        // A test would take over the audio of a real alarm that is sounding.
        let realCriticalActive = alertManager.modalScheduler.active.contains {
            $0.interruptionLevel == .critical && !Self.isTest(alertIdentifier: $0.identifier.alertIdentifier)
        }
        if realCriticalActive {
            return String(localized: "Dismiss the active alarm before testing.")
        }
        if !alarm.overridesSilenceAndDND, alertManager.muter.shouldMute(at: Date()) {
            return String(localized: "Alarms are snoozed. End the snooze to test this alarm.")
        }
        return nil
    }

    /// Reasons the real alarm would stay silent right now even though its test
    /// sounds. Uses the same checks as `GlucoseAlertCoordinator`.
    func realAlarmWarnings(for alarm: GlucoseAlert) -> [String] {
        let store = GlucoseAlertsStore.shared
        let now = Date()
        var warnings: [String] = []

        if !alarm.shouldEvaluate {
            warnings.append(String(localized: "This alarm is disabled."))
        }
        // An editor holds a copy that can predate a snooze, so read the stored alarm.
        let stored = store.alerts.first { $0.id == alarm.id } ?? alarm
        if GlucoseAlertCoordinator.isAlarmSnoozed(stored, at: now), let until = stored.snoozedUntil {
            warnings.append(String(
                format: String(localized: "This alarm is snoozed until %@."),
                until.formatted(.timeOfDay)
            ))
        }
        if !GlucoseAlertCoordinator.isActive(alarm, at: now, configuration: store.configuration) {
            warnings.append(String(localized: "This alarm is outside its day or night window."))
        }
        let fetchGlucoseManager = TrioApp.resolver.resolve(FetchGlucoseManager.self)
        if alarm.type.isReadingDriven,
           !store.configuration.forceTrioAlertsWhenCGMProvidesOwn,
           CGMManagerAlertOwnership.providesOwnGlucoseAlerts(
               manager: fetchGlucoseManager?.cgmManager,
               sourceType: fetchGlucoseManager?.cgmGlucoseSourceType ?? .none
           )
        {
            warnings.append(String(localized: "Your CGM app handles this alarm, so Trio won't sound it."))
        }
        return warnings
    }

    // MARK: - Building the test alert

    nonisolated static func isTest(alertIdentifier: String) -> Bool {
        alertIdentifier.hasPrefix(identifierPrefix)
    }

    /// The real alert for `alarm` at a value that would trigger it, marked as
    /// a test. A new identifier each time keeps the 5-minute repeat limit from
    /// swallowing a second test.
    nonisolated static func makeTestAlert(for alarm: GlucoseAlert, units: GlucoseUnits) -> Alert {
        var testAlarm = alarm
        testAlarm.name = String(
            format: String(localized: "TEST: %@", comment: "Title of a test alarm, followed by the alarm's name"),
            alarm.name.isEmpty ? alarm.type.displayName : alarm.name
        )
        return GlucoseAlertCoordinator.makeAlert(
            for: testAlarm,
            identifier: Alert.Identifier(
                managerIdentifier: BaseTrioAlertManager.managerIdentifier,
                alertIdentifier: identifierPrefix + UUID().uuidString
            ),
            // Rate alarms store a rate in `thresholdMgDL`, so show their glucose limit instead.
            valueMgDL: alarm.type.isRateDriven
                ? alarm.glucoseLimitMgDL ?? alarm.type.defaultGlucoseLimitMgDL ?? alarm.thresholdMgDL
                : alarm.thresholdMgDL,
            units: units
        )
    }
}
