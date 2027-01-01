import Foundation
import LoopKit

// MARK: - Restored watch alerts

extension BaseSmartwatchHost {
    /// Clears glucose alerts the plugin restored from before a relaunch: Trio never
    /// retracts an alarm that ended while it wasn't running.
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
    /// Trio's glucose alarms (`Trio.glucose.<type>.<UUID>`) the watch gets; Carbs
    /// Required asks for an action on the phone and isn't sent.
    private static let watchGlucoseAlarms: Set<String> = [
        "urgentLow",
        "low",
        "high",
        "forecastedLow",
        "fallingFast",
        "risingFast"
    ]

    private static func glucoseAlarmName(of identifier: Alert.Identifier) -> String? {
        guard identifier.managerIdentifier == BaseTrioAlertManager.managerIdentifier else { return nil }
        let parts = identifier.alertIdentifier.split(separator: ".")
        guard parts.count >= 2, parts[0] == "glucose" else { return nil }
        return String(parts[1])
    }

    static func isWatchGlucoseAlert(_ identifier: Alert.Identifier) -> Bool {
        glucoseAlarmName(of: identifier).map(watchGlucoseAlarms.contains) ?? false
    }

    /// LoopKit has no type for Falling Fast and Rising Fast: they go untyped.
    static func glucoseAlertType(of identifier: Alert.Identifier) -> SmartwatchGlucoseAlertType? {
        switch glucoseAlarmName(of: identifier) {
        case "urgentLow": return .urgentLow
        case "low": return .low
        case "high": return .high
        case "forecastedLow": return .predictedLow
        default: return nil
        }
    }

    /// Forwards Trio's immediate glucose alerts; critical ones also while snoozed.
    func alertManager(didIssue alert: Alert, muted _: Bool) {
        guard let manager = smartwatchManager else { return }
        // Only glucose alerts as they fire; scheduled ones are dropped.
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

/// Runs main-actor work in the order it was handed in, so a retraction never
/// reaches the watch before its alert.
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
