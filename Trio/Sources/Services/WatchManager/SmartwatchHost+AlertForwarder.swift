import Foundation
import LoopKit

// MARK: - Restored watch alerts

extension BaseSmartwatchHost {
    /// When to clear glucose alerts the plugin restored from before a relaunch.
    /// Trio keeps which alarms are firing in memory only: after a relaunch it
    /// issues an alarm that still applies again once its launch quiet window is
    /// over, but never retracts one that ended while it wasn't running. So the
    /// host waits for a glucose update after the quiet window, and one at least a
    /// minute after that, then retracts every glucose alarm it hasn't forwarded
    /// since launch. The plugin ignores alerts it doesn't have.
    struct RestoredWatchAlerts {
        /// `GlucoseAlertCoordinator`'s launch quiet window.
        static let launchQuietWindow: TimeInterval = 30
        /// Time Trio gets after its first update to issue again what still applies.
        static let reissueTime: TimeInterval = 60

        let launchedAt: Date
        /// Glucose alerts forwarded since launch and not retracted, by `Alert.Identifier.value`.
        var forwarded: Set<String> = []
        private(set) var isCleared = false
        private var firstUpdateAfterQuietWindow: Date?

        init(launchedAt: Date) {
            self.launchedAt = launchedAt
        }

        /// Called on each glucose update; true once, when it's time to clear.
        mutating func glucoseDidUpdate(at now: Date) -> Bool {
            guard !isCleared, now.timeIntervalSince(launchedAt) >= Self.launchQuietWindow else { return false }
            guard let first = firstUpdateAfterQuietWindow else {
                firstUpdateAfterQuietWindow = now
                return false
            }
            guard now.timeIntervalSince(first) >= Self.reissueTime else { return false }
            isCleared = true
            return true
        }

        /// Of the glucose alarms' alerts, those to retract: the ones not forwarded since launch.
        func toRetract(alarmAlerts: [String]) -> [String] {
            alarmAlerts.filter { !forwarded.contains($0) }
        }
    }

    @MainActor func clearRestoredAlertsIfDue() {
        guard let manager = smartwatchManager, restoredAlerts.glucoseDidUpdate(at: Date()) else { return }
        let alarmAlerts = GlucoseAlertsStore.shared.alerts
            .map { GlucoseAlertCoordinator.alertID(for: $0) }
            .filter { Self.isWatchGlucoseAlert($0) }
        let toRetract = Set(restoredAlerts.toRetract(alarmAlerts: alarmAlerts.map(\.value)))
        for identifier in alarmAlerts where toRetract.contains(identifier.value) {
            manager.hostDidRetractAlert(identifier)
        }
    }
}

// MARK: - TrioAlertForwarder

extension BaseSmartwatchHost: TrioAlertForwarder {
    /// The glucose alarms the watch gets: Trio's glucose alerts are
    /// `Trio.glucose.<type>.<UUID>`. All but Carbs Required, which asks for an
    /// action on the phone.
    private static let watchGlucoseAlarms: Set<String> = ["urgentLow", "low", "high", "forecastedLow", "fallingFast", "risingFast"]

    private static func glucoseAlarmName(of identifier: Alert.Identifier) -> String? {
        guard identifier.managerIdentifier == BaseTrioAlertManager.managerIdentifier else { return nil }
        let parts = identifier.alertIdentifier.split(separator: ".")
        guard parts.count >= 2, parts[0] == "glucose" else { return nil }
        return String(parts[1])
    }

    /// Whether the watch gets this alert: one of Trio's glucose alarms, Carbs
    /// Required aside.
    static func isWatchGlucoseAlert(_ identifier: Alert.Identifier) -> Bool {
        glucoseAlarmName(of: identifier).map(watchGlucoseAlarms.contains) ?? false
    }

    /// The watch's type for a glucose alarm. Falling Fast and Rising Fast have
    /// none in LoopKit, so they reach the watch untyped: it buzzes, without a low
    /// or high colour. Every alert the watch doesn't get is nil too.
    static func glucoseAlertType(of identifier: Alert.Identifier) -> SmartwatchGlucoseAlertType? {
        switch glucoseAlarmName(of: identifier) {
        case "urgentLow": return .urgentLow
        case "low": return .low
        case "high": return .high
        case "forecastedLow": return .predictedLow
        default: return nil
        }
    }

    /// Forwards Trio's immediate glucose alerts. Trio's mute drops non-critical
    /// alerts before they get here, so critical ones reach the watch while muted,
    /// as they reach the phone.
    func alertManager(didIssue alert: Alert, muted _: Bool) {
        guard let manager = smartwatchManager else { return }
        // Trio hands every alert to its forwarders; the watch only gets glucose
        // alerts as they fire. Others (and scheduled ones, such as the not-looping
        // ladder Trio re-arms on every loop) are dropped without a log line.
        guard Self.isWatchGlucoseAlert(alert.identifier) else { return }
        let glucoseAlertType = Self.glucoseAlertType(of: alert.identifier)
        guard case .immediate = alert.trigger else {
            log(manager, .delegate, "\(alert.identifier.alertIdentifier) not sent to the watch: a scheduled glucose alert")
            return
        }
        let issuedAt = Date()
        watchAlertOrder.enqueue {
            self.restoredAlerts.forwarded.insert(alert.identifier.value)
            manager.hostDidIssueAlert(alert, glucoseAlertType: glucoseAlertType, issuedAt: issuedAt)
        }
    }

    func alertManager(didRetract identifier: Alert.Identifier) {
        guard let manager = smartwatchManager, Self.isWatchGlucoseAlert(identifier) else { return }
        watchAlertOrder.enqueue {
            self.restoredAlerts.forwarded.remove(identifier.value)
            manager.hostDidRetractAlert(identifier)
        }
    }
}

/// Runs main-actor work in the order it was handed in, from any thread. Trio
/// issues and retracts alerts on any thread; each forward waits for the one
/// before it, so a retraction never reaches the watch before its alert.
final class WatchAlertForwardOrder: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Task<Void, Never>?

    @discardableResult func enqueue(_ work: @escaping @MainActor() -> Void) -> Task<Void, Never> {
        lock.withLock {
            let previous = last
            let task = Task { @MainActor in
                await previous?.value
                work()
            }
            last = task
            return task
        }
    }
}
