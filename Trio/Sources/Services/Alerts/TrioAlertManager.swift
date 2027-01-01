import Combine
import Foundation
import LoopKit
import Swinject
import UIKit
import UserNotifications

extension LoopKit.Alert {
    /// Critical alerts pierce the snooze/mute window, and so does the meal-time reminder: the
    /// user armed it explicitly, so a snooze started before arming must not swallow it. Shared by
    /// every snooze/mute gate (`issueAlert`, the modal scheduler's fire timer, the snooze-clear
    /// paths, and cold-start replay) so they can't drift out of sync with each other.
    static func piercesSnooze(level: InterruptionLevel, identifier: Identifier) -> Bool {
        level == .critical || identifier == .mealTimeReminderEat
    }

    var piercesSnooze: Bool { Self.piercesSnooze(level: interruptionLevel, identifier: identifier) }
}

/// Receives the alerts Trio delivers, for example for a watch plugin. During a snooze
/// only those that pierce it (critical alerts, the meal-time reminder) get here.
protocol TrioAlertForwarder: AnyObject {
    func alertManager(didIssue alert: Alert, muted: Bool)
    /// The alert was retracted or acknowledged on the phone.
    func alertManager(didRetract identifier: Alert.Identifier)
}

protocol TrioAlertManager: AnyObject {
    func issueAlert(_ alert: Alert)
    func retractAlert(identifier: Alert.Identifier)
    /// Re-presents unacknowledged history alerts after a cold start — the
    /// in-app presentation state dies with the process, but the history
    /// entry and the OS-side notifications survive.
    func replayUnacknowledgedAlerts()

    func register(responder: AlertResponder, for managerIdentifier: String)
    func register(soundVendor: AlertSoundVendor, for managerIdentifier: String)
    func unregister(managerIdentifier: String)
    func addAlertForwarder(_ forwarder: TrioAlertForwarder)

    func handleAcknowledgement(identifier: Alert.Identifier)
    func handleNotificationResponse(_ response: UNNotificationResponse)
    func acknowledgeAllOutstanding()
    /// Canonical snooze entry point used by every snooze surface:
    /// Snooze module, phone UN action, watch UN action, in-app banner.
    /// Persists snoozeUntilDate, mutes AlertMuter, clears any pending
    /// non-critical UNs, broadcasts `SnoozeObserver`.
    @MainActor func applySnooze(for duration: TimeInterval) async
    /// Removes pending + already-delivered non-critical user notifications
    /// posted via the new alert pipeline. Used internally when a snooze
    /// begins so previously-scheduled delayed alerts (e.g. not-looping)
    /// don't fire during the snooze window. Critical UNs are left in
    /// place — they pierce snooze by design.
    func clearPendingNonCriticalNotifications()

    var muter: AlertMuter { get }
    var modalScheduler: TrioModalAlertScheduler { get }

    func soundURL(for alert: Alert) -> URL?
}

final class BaseTrioAlertManager: TrioAlertManager, Injectable {
    private struct WeakRef {
        weak var ref: AnyObject?
    }

    static let managerIdentifier = "Trio"
    static let soundsDirectoryName = "Sounds"

    @Injected() private var alertHistoryStorage: AlertHistoryStorage!
    @Injected() private var broadcaster: Broadcaster!

    let muter: AlertMuter
    private let throttler: AlertThrottler
    private let soundLoader: AlertSoundLoader
    /// Created lazily on first main-actor access. `CriticalAlertAudioPlayer`
    /// is `@MainActor` (its `MPVolumeView` + `Timer` members require main),
    /// but `BaseTrioAlertManager.init` runs on the Swinject resolve thread.
    @MainActor private var criticalAudioPlayer: CriticalAlertAudioPlayer?
    /// The alert `criticalAudioPlayer` is sounding for. Retracting or
    /// acknowledging any other alert must leave the audio running.
    @MainActor private var criticalAudioOwner: Alert.Identifier?
    /// Preferred audible channel on iOS 26+. Falls back to `criticalAudioPlayer`
    /// when AlarmKit is unavailable or the user hasn't authorized it.
    /// An alarm set for later outlives the process that set it, so this must always be there to cancel it.
    @MainActor private lazy var alarmScheduler = CriticalAlertAlarmScheduler()
    /// Mirror of `CriticalAlertAlarmScheduler.isAuthorizedAndAvailable`, read
    /// off the main actor so `issueAlert` can decide synchronously whether
    /// AlarmKit will sound this alert.
    private var alarmKitAvailable = false

    let modalScheduler: TrioModalAlertScheduler
    private let userNotificationScheduler: TrioUserNotificationAlertScheduler

    private let queue = DispatchQueue(label: "BaseTrioAlertManager.queue")
    private var responders: [String: WeakRef] = [:]
    private var soundVendors: [String: WeakRef] = [:]
    private var liveAlerts: [Alert.Identifier: Alert] = [:]
    private var alertForwarders: [WeakRef] = []

    init(resolver: Resolver) {
        muter = AlertMuter()
        throttler = AlertThrottler()
        let soundsRoot = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)
            .last!
            .appendingPathComponent(Self.soundsDirectoryName, isDirectory: true)
        soundLoader = AlertSoundLoader(destination: soundsRoot)
        modalScheduler = TrioModalAlertScheduler()
        userNotificationScheduler = TrioUserNotificationAlertScheduler(
            notificationCenter: UNUserNotificationCenter.current()
        )
        injectServices(resolver)
        modalScheduler.responder = self
        userNotificationScheduler.responder = self
        // Rehydrate the in-memory mute window from the persisted snoozeUntilDate
        // so a force-quit + relaunch during an active snooze still suppresses
        // non-critical alerts until the originally-chosen end time.
        let persistedSnoozeUntil = UserDefaults.standard
            .object(forKey: "UserNotificationsManager.snoozeUntilDate") as? Date
        if let until = persistedSnoozeUntil, until > Date() {
            muter.mute(for: until.timeIntervalSinceNow)
        }

        // Seed AlarmKit availability now; `didBecomeActive` refreshes it later.
        // Without this an alarm firing before the first foreground would get
        // both the notification sound and the AlarmKit alarm.
        Task { @MainActor [weak self] in
            guard let self else { return }
            alarmKitAvailable = alarmScheduler.isAuthorizedAndAvailable
        }

        // AlarmKit's Stop button runs an AppIntent in a fresh process slice
        // with no reference to this manager, so it routes through the shared
        // bridge. Register here; taps queued before this point are flushed.
        Task { @MainActor [weak self] in
            // Stopping an AlarmKit alarm is a dismissal like any other, so it
            // snoozes rather than silencing the alarm for the whole excursion.
            CriticalAlertAcknowledgementBridge.shared.setHandler { identifier in
                self?.requestSnooze(identifier: identifier, duration: BaseTrioAlertManager.quickSnooze)
            }
        }

        // iOS doesn't fire `didReceive` on swipe for critical UNs, so we
        // can't rely on the callback for alerts that override Silence & DnD.
        // On foreground, mirror iOS: any banner whose UN is no longer in the
        // delivered list gets hidden.
        Foundation.NotificationCenter.default.addObserver(
            self,
            selector: #selector(reconcileBannersWithDeliveredNotifications),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    @objc private func reconcileBannersWithDeliveredNotifications() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            alarmKitAvailable = alarmScheduler.isAuthorizedAndAvailable
        }

        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            // Without authorization nothing is ever "delivered", so a missing
            // notification carries no dismissal signal — bail entirely.
            guard settings.authorizationStatus == .authorized else { return }
            center.getDeliveredNotifications { delivered in
                center.getPendingNotificationRequests { pending in
                    guard let self else { return }
                    // Delivered ∪ pending — a replayed .delayed banner may fire
                    // moments before its OS notification moves pending→delivered.
                    let knownIDs = Set(
                        (delivered.map(\.request) + pending).compactMap { request -> Alert.Identifier? in
                            let userInfo = request.content.userInfo
                            guard
                                let managerId = userInfo[AlertUserInfoKey.managerIdentifier.rawValue] as? String,
                                let alertId = userInfo[AlertUserInfoKey.alertIdentifier.rawValue] as? String
                            else { return nil }
                            return Alert.Identifier(managerIdentifier: managerId, alertIdentifier: alertId)
                        }
                    )
                    DispatchQueue.main.async {
                        let stale = self.modalScheduler.active
                            .map(\.identifier)
                            .filter { !knownIDs.contains($0) }
                        for identifier in stale {
                            // The notification is gone from Notification Center —
                            // same gesture as swiping it away, so treat it as a
                            // dismissal: ack (history + device) + 15-min snooze.
                            self.requestSnooze(identifier: identifier, duration: Self.quickSnooze)
                            self.modalScheduler.unschedule(identifier: identifier)
                        }
                    }
                }
            }
        }
    }

    /// Falls back to in-process AVAudioPlayer for `.critical` alerts on
    /// builds without the Critical Alerts entitlement. iOS silently
    /// downgrades `.criticalSoundNamed` and `.defaultCritical` to a regular
    /// notification without the entitlement, which DnD / silent switch /
    /// Focus modes then mute — dangerous for an overnight urgent-low.
    /// `.playback` audio session bypasses those.
    ///
    /// For immediate alerts, and for delayed ones when their timer fires. No-op when muted or non-critical.
    private func playCriticalAudioFallbackIfNeeded(_ alert: Alert, muted: Bool) {
        guard alert.interruptionLevel == .critical, !muted else { return }
        // Honor `playsSound: false` (alert was issued with sound: nil) —
        // user explicitly opted out of audio on this alarm.
        guard let soundName = alert.sound?.filename else { return }
        Task { @MainActor in
            // the system already rang it, on time even while Trio was suspended
            guard !alarmScheduler.isScheduledForLater(alert.identifier) else { return }
            // AlarmKit pierces silent/Focus and survives app suspension.
            let now = Alert(
                identifier: alert.identifier,
                foregroundContent: alert.foregroundContent,
                backgroundContent: alert.backgroundContent,
                trigger: .immediate,
                interruptionLevel: alert.interruptionLevel,
                sound: alert.sound
            )
            let scheduled = alarmScheduler.scheduleAlarm(for: now) { [weak self] in
                Task { @MainActor in self?.playAudioFallback(soundNamed: soundName, for: alert.identifier) }
            }
            guard !scheduled else { return }
            // Fallback: in-process audio. Only sounds while Trio is running.
            playAudioFallback(soundNamed: soundName, for: alert.identifier)
        }
    }

    /// Hands a delayed critical alert to the system now: Trio's own timer stands still while iOS has Trio suspended.
    private func scheduleDelayedAlarm(_ alert: Alert) {
        Task { @MainActor in
            // without AlarmKit the notification has to make the sound
            let soundNotification = { [weak self] in
                guard let self else { return }
                userNotificationScheduler.schedule(alert, muted: false, soundURL: soundLoader.url(for: alert))
            }
            if !alarmScheduler.scheduleAlarm(for: alert, onScheduleFailure: soundNotification) { soundNotification() }
        }
    }

    @MainActor private func playAudioFallback(soundNamed soundName: String, for identifier: Alert.Identifier) {
        if criticalAudioPlayer == nil { criticalAudioPlayer = CriticalAlertAudioPlayer() }
        criticalAudioOwner = identifier
        criticalAudioPlayer?.play(soundNamed: soundName)
    }

    @MainActor private func stopCriticalAudio(for identifier: Alert.Identifier) {
        guard criticalAudioOwner == identifier else { return }
        criticalAudioOwner = nil
        criticalAudioPlayer?.stop()
    }

    // MARK: - Issue / Retract

    func issueAlert(_ alert: Alert) {
        info(.alerts, "Alert \(alert.identifier.value) issued, level \(alert.interruptionLevel)")

        let now = Date()
        let fireDate: Date
        switch alert.trigger {
        case .immediate: fireDate = now
        case let .delayed(interval),
             let .repeating(interval): fireDate = now.addingTimeInterval(interval)
        }

        // Catalog-known alerts (pump, CGM lifecycle, Trio algorithm) get the
        // user's Device Alarms tier config applied — tone, Play Sound,
        // Override Silence & Focus, day/night window. Everything else
        // (Trio-internal glucose, owned by `GlucoseAlertCoordinator`) is
        // passed through with the level and sound its producer chose.
        let effective: Alert
        if let entry = AlertCatalogRegistry.lookup(alert.identifier) {
            // Tier comes from the catalog, never from the post-override
            // level: a Time-Sensitive alarm with "Override Silence & Focus"
            // on still snoozes and configures as Time-Sensitive.
            guard let tier = DeviceAlertSeverity(level: entry.interruptionLevel) else { return }

            // Per-tier snooze. Critical tier ignores snooze.
            if tier != .critical, DeviceAlertsStore.shared.isTierSnoozed(tier, at: fireDate) {
                debug(.alerts, "Alert \(alert.identifier.value) dropped, tier \(tier) snoozed")
                return
            }
            // nil = every variant in the tier disabled, user opted out.
            let isNight = GlucoseAlertsStore.shared.configuration.isNight(at: now)
            guard let config = DeviceAlertsStore.shared.config(for: tier, at: now, isNight: isNight) else {
                debug(.alerts, "Alert \(alert.identifier.value) dropped, all variants in tier \(tier) disabled")
                return
            }
            effective = Self.applyDeviceSeverityConfig(config, entry: entry, to: alert)
        } else {
            effective = alert
        }

        // Everything that doesn't pierce the snooze/mute window is suppressed entirely while
        // muted (no modal, no UN sound, no critical audio fallback).
        let piercesSnooze = effective.piercesSnooze
        if !piercesSnooze, muter.shouldMute(at: fireDate) {
            debug(.alerts, "Alert \(effective.identifier.value) muted, snooze window active")
            return
        }
        guard throttler.shouldDeliver(effective) else {
            debug(.alerts, "Alert \(effective.identifier.value) throttled")
            return
        }
        queue.async {
            self.liveAlerts[effective.identifier] = effective
        }
        recordIssued(effective)
        // Snooze-piercing alerts keep their sound while the window is active.
        let muted = piercesSnooze ? false : muter.shouldMute(at: now)
        modalScheduler.schedule(effective)
        // AlarmKit sounds critical alerts itself; posting the notification with
        // a sound too would play the tone twice, at once.
        let alarmKitWillSound = alarmKitAvailable
            && effective.interruptionLevel == .critical
            && effective.sound?.filename != nil
            && !muted
        userNotificationScheduler.schedule(
            effective,
            muted: muted,
            soundURL: soundLoader.url(for: effective),
            silenced: alarmKitWillSound
        )
        // Without AlarmKit, `.delayed`/`.repeating` alerts start their audio
        // when the timer fires (`alertDidFire`), not now.
        switch effective.trigger {
        case .immediate: playCriticalAudioFallbackIfNeeded(effective, muted: muted)
        case .delayed where alarmKitWillSound: scheduleDelayedAlarm(effective)
        default: break
        }
        forwarders.forEach { $0.alertManager(didIssue: effective, muted: muted) }
    }

    /// Overlays the user's Device Alarms tier config onto a catalog-known
    /// alert. Plugins issue their alerts without a sound, so this is what
    /// gives a pump/CGM alarm the tone the user picked — and what engages
    /// `CriticalAlertAudioPlayer`, which needs a filename to play.
    /// Static so tests can exercise it without the Swinject graph.
    static func applyDeviceSeverityConfig(
        _ config: DeviceAlertSeverityConfig,
        entry: Alert.CatalogEntry,
        to alert: Alert
    ) -> Alert {
        Alert(
            identifier: alert.identifier,
            foregroundContent: alert.foregroundContent,
            backgroundContent: alert.backgroundContent,
            trigger: alert.trigger,
            // Escalate only — the catalog level is the floor, so the override
            // toggle can't demote a Critical alarm or promote a Normal one
            // past what the catalog says it is.
            interruptionLevel: config.overridesSilenceAndDND ? .critical : entry.interruptionLevel,
            sound: config.playsSound ? .sound(name: config.soundFilename) : nil,
            metadata: alert.metadata
        )
    }

    func retractAlert(identifier: Alert.Identifier) {
        queue.async {
            self.liveAlerts.removeValue(forKey: identifier)
        }
        modalScheduler.unschedule(identifier: identifier)
        userNotificationScheduler.unschedule(identifier: identifier)
        throttler.reset(identifier: identifier)
        Task { @MainActor in
            stopCriticalAudio(for: identifier)
            alarmScheduler.cancelAlarm(for: identifier)
        }
        alertHistoryStorage.removeAlert(identifier: identifier.alertIdentifier)
        forwarders.forEach { $0.alertManager(didRetract: identifier) }
    }

    /// Cold-start replay. Deliberately skips `recordIssued` (entry already
    /// exists), the UN scheduler (pending/delivered notifications survive
    /// termination at OS level), the throttler (a genuine producer re-issue
    /// must still deliver fully), and critical audio.
    func replayUnacknowledgedAlerts() {
        let now = Date()
        let entries = AlertColdStartReplay.newestPerIdentifier(
            alertHistoryStorage.unacknowledgedAlertsWithinLast24Hours()
        )
        let muted = muter.shouldMute(at: now)
        for entry in entries {
            switch AlertColdStartReplay.decision(
                for: entry,
                now: now,
                isTierSnoozed: { DeviceAlertsStore.shared.isTierSnoozed($0, at: now) },
                isMuted: muted
            ) {
            case let .replay(alert):
                debug(.alerts, "Alert \(alert.identifier.value) replayed after launch")
                queue.async { self.liveAlerts[alert.identifier] = alert }
                modalScheduler.schedule(alert)
            case .acknowledgeSilently:
                alertHistoryStorage.acknowledgeAlert(entry.issuedDate, nil)
            case .skip:
                break
            }
        }
    }

    // MARK: - Acknowledgement

    func handleAcknowledgement(identifier: Alert.Identifier) {
        modalScheduler.unschedule(identifier: identifier)
        userNotificationScheduler.unschedule(identifier: identifier)
        Task { @MainActor in
            stopCriticalAudio(for: identifier)
            alarmScheduler.cancelAlarm(for: identifier)
        }
        // All matching entries — replay + a genuine re-issue can coexist.
        alertHistoryStorage.acknowledgeAllEntries(
            managerIdentifier: identifier.managerIdentifier,
            alertIdentifier: identifier.alertIdentifier
        )
        queue.async {
            self.liveAlerts.removeValue(forKey: identifier)
        }
        acknowledgeOnDevice(identifier: identifier)
        forwarders.forEach { $0.alertManager(didRetract: identifier) }
    }

    /// Forwards the user's response to the issuing device manager — pump alerts
    /// need this to also clear the alert on the device itself (e.g. pod beeps).
    /// Only device managers register as responders (currently just the pump
    /// manager), so Trio-internal alerts (glucose, not-looping, algorithm)
    /// never match and bail out here.
    private func acknowledgeOnDevice(identifier: Alert.Identifier) {
        guard let responder = queue.sync(execute: { responders[identifier.managerIdentifier]?.ref as? AlertResponder })
        else { return }
        Task {
            do {
                try await responder.acknowledgeAlert(alertIdentifier: identifier.alertIdentifier)
            } catch {
                warning(.alerts, "Acknowledging alert \(identifier.value) on device failed", error: error)
            }
        }
    }

    /// What a dismissal buys when the user didn't name a duration.
    static let quickSnooze: TimeInterval = NotificationResponseAction.snooze15.duration

    /// How long a notification response snoozes for: the action's own
    /// duration if the user picked one, the quick 15 minutes for a swipe, a
    /// tap or OK. Extracted for unit testing.
    static func snoozeDuration(forActionIdentifier actionIdentifier: String) -> TimeInterval {
        NotificationResponseAction(rawValue: actionIdentifier)?.duration ?? quickSnooze
    }

    func handleNotificationResponse(_ response: UNNotificationResponse) {
        let userInfo = response.notification.request.content.userInfo
        guard
            let managerId = userInfo[AlertUserInfoKey.managerIdentifier.rawValue] as? String,
            let alertId = userInfo[AlertUserInfoKey.alertIdentifier.rawValue] as? String
        else { return }
        let identifier = Alert.Identifier(managerIdentifier: managerId, alertIdentifier: alertId)

        // Clearing an alert is always a snooze, never a permanent dismissal:
        // the chosen duration if the user picked one, the quick 15 minutes for
        // a swipe, a tap or the OK button. The in-app banner already works
        // this way; only the notification didn't, so acknowledging a High
        // meant never hearing it again for that whole excursion.
        //
        // The snooze path acknowledges too, so history and the issuing device
        // still see the user's response.
        let duration = Self.snoozeDuration(forActionIdentifier: response.actionIdentifier)
        modalScheduler.snooze(identifier: identifier, duration: duration)
        userNotificationScheduler.unschedule(identifier: identifier)
    }

    func acknowledgeAllOutstanding() {
        let outstanding = alertHistoryStorage.unacknowledgedAlertsWithinLast24Hours()
        for entry in outstanding {
            let identifier = Alert.Identifier(
                managerIdentifier: entry.managerIdentifier,
                alertIdentifier: entry.alertIdentifier
            )
            handleAcknowledgement(identifier: identifier)
        }
    }

    /// Mirrors `Alert.piercesSnooze` for the raw `UserNotifications` requests this clears:
    /// identifiers are compared against `Alert.Identifier.value`, the string a request is
    /// actually scheduled under (see `TrioUserNotificationAlertScheduler.makeRequest`).
    private func clearsOnSnooze(interruptionLevel: UNNotificationInterruptionLevel, identifier: String) -> Bool {
        interruptionLevel != .critical && identifier != Alert.Identifier.mealTimeReminderEat.value
    }

    private func clearPendingNonCriticalNotificationsAndWait() async {
        await withCheckedContinuation { continuation in
            let center = UNUserNotificationCenter.current()
            center.getPendingNotificationRequests { requests in
                let ids = requests
                    .filter { self.clearsOnSnooze(interruptionLevel: $0.content.interruptionLevel, identifier: $0.identifier) }
                    .map(\.identifier)
                if !ids.isEmpty { center.removePendingNotificationRequests(withIdentifiers: ids) }
                center.getDeliveredNotifications { delivered in
                    let ids = delivered
                        .filter {
                            self.clearsOnSnooze(
                                interruptionLevel: $0.request.content.interruptionLevel,
                                identifier: $0.request.identifier
                            )
                        }
                        .map(\.request.identifier)
                    if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
                    continuation.resume()
                }
            }
        }
    }

    func clearPendingNonCriticalNotifications() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ids = requests
                .filter { self.clearsOnSnooze(interruptionLevel: $0.content.interruptionLevel, identifier: $0.identifier) }
                .map(\.identifier)
            guard !ids.isEmpty else { return }
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        center.getDeliveredNotifications { delivered in
            let ids = delivered
                .filter {
                    self.clearsOnSnooze(
                        interruptionLevel: $0.request.content.interruptionLevel,
                        identifier: $0.request.identifier
                    )
                }
                .map(\.request.identifier)
            guard !ids.isEmpty else { return }
            center.removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    /// Persisted under the same key UN reads, so a force-quit + relaunch
    /// during a snooze sees the same end-date.
    private static let snoozeUntilDateKey = "UserNotificationsManager.snoozeUntilDate"
    private static let legacyGlucoseNotificationID = "Trio.glucoseNotification"

    @MainActor func applySnooze(for duration: TimeInterval) async {
        let untilDate = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        UserDefaults.standard.set(untilDate, forKey: Self.snoozeUntilDateKey)

        // Legacy glucose-notification UN cleanup (the new pipeline uses
        // per-alarm identifiers; this catches anything still lingering
        // from older installs).
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.legacyGlucoseNotificationID])
        center.removePendingNotificationRequests(withIdentifiers: [Self.legacyGlucoseNotificationID])

        if duration > 0 {
            muter.mute(for: duration)
            await clearPendingNonCriticalNotificationsAndWait()
            modalScheduler.clearNonCriticalBanners()
        } else {
            muter.unmute()
        }

        broadcaster.notify(SnoozeObserver.self, on: .main) { (observer: SnoozeObserver) in
            observer.snoozeDidChange(untilDate)
        }
    }

    // MARK: - Registry

    func register(responder: AlertResponder, for managerIdentifier: String) {
        queue.async {
            self.responders[managerIdentifier] = WeakRef(ref: responder as AnyObject)
        }
    }

    func register(soundVendor: AlertSoundVendor, for managerIdentifier: String) {
        queue.async {
            self.soundVendors[managerIdentifier] = WeakRef(ref: soundVendor as AnyObject)
        }
        soundLoader.copySounds(from: soundVendor, managerIdentifier: managerIdentifier)
    }

    func addAlertForwarder(_ forwarder: TrioAlertForwarder) {
        queue.sync {
            alertForwarders.removeAll { $0.ref == nil || $0.ref === forwarder }
            alertForwarders.append(WeakRef(ref: forwarder))
        }
    }

    private var forwarders: [TrioAlertForwarder] {
        queue.sync { alertForwarders.compactMap { $0.ref as? TrioAlertForwarder } }
    }

    func unregister(managerIdentifier: String) {
        queue.async {
            self.responders.removeValue(forKey: managerIdentifier)
            self.soundVendors.removeValue(forKey: managerIdentifier)
        }
    }

    func soundURL(for alert: Alert) -> URL? {
        soundLoader.url(for: alert)
    }

    // MARK: - Persistence bridge

    private func recordIssued(_ alert: Alert) {
        let entry = AlertEntry(
            alertIdentifier: alert.identifier.alertIdentifier,
            primitiveInterruptionLevel: alert.interruptionLevel.storedValue as? Decimal,
            issuedDate: Date(),
            managerIdentifier: alert.identifier.managerIdentifier,
            triggerType: alert.trigger.storedType,
            triggerInterval: alert.trigger.storedInterval as? Decimal,
            contentTitle: alert.foregroundContent?.title ?? alert.backgroundContent.title,
            contentBody: alert.foregroundContent?.body ?? alert.backgroundContent.body
        )
        alertHistoryStorage.addAlert(entry)
    }
}

/// What a dismissal snoozes. Never global: that's only the Snooze screen / Watch.
enum DismissalSnoozeScope: Equatable {
    case acknowledgeOnly
    case glucoseType(GlucoseAlertType)
    case deviceTier(DeviceAlertSeverity)
}

extension BaseTrioAlertManager: TrioModalAlertResponder, TrioUserNotificationAlertResponder {
    /// Critical, escalation-step and uncatalogued alerts are only acknowledged.
    static func dismissalSnoozeScope(for identifier: Alert.Identifier) -> DismissalSnoozeScope {
        if let glucoseType = GlucoseAlertType(slug: identifier.alertIdentifier) {
            return .glucoseType(glucoseType)
        }
        guard let entry = AlertCatalogRegistry.lookup(identifier),
              let tier = DeviceAlertSeverity(level: entry.interruptionLevel),
              tier != .critical,
              !entry.concept.isEscalationStep
        else { return .acknowledgeOnly }
        return .deviceTier(tier)
    }

    func requestSnooze(identifier: Alert.Identifier, duration: TimeInterval) {
        // Dismissal is the user's response — full ack (history + device) first.
        handleAcknowledgement(identifier: identifier)
        let untilDate = duration > 0 ? Date().addingTimeInterval(duration) : .distantPast
        switch Self.dismissalSnoozeScope(for: identifier) {
        case .acknowledgeOnly:
            return
        case let .glucoseType(glucoseType):
            // Per-type snooze for glucose alarms — the coordinator stamps
            // `snoozedUntil` on every matching alarm AND retracts each of
            // their in-flight alerts, so a stacked deck of multiple lows
            // dismisses together rather than one card at a time.
            broadcaster.notify(GlucoseSnoozeObserver.self, on: .main) { (observer: GlucoseSnoozeObserver) in
                observer.snoozeGlucoseType(glucoseType, until: untilDate)
            }
        case let .deviceTier(tier):
            // Per-tier snooze for device alarms — mirrors the glucose
            // behavior. Records the tier snooze on `DeviceAlertsStore`,
            // dismisses every in-flight alert in this tier so any
            // stacked siblings dismiss together.
            DeviceAlertsStore.shared.snoozeTier(tier, until: untilDate)
            dismissAlertsInTier(tier, excluding: identifier)
        }
    }

    /// Same-tier siblings visible when the user snoozes one alert get the
    /// same treatment — acknowledged (history + device), not silently
    /// retracted with their history entries deleted.
    private func dismissAlertsInTier(_ tier: DeviceAlertSeverity, excluding: Alert.Identifier) {
        let toDismiss: [Alert.Identifier] = queue.sync {
            liveAlerts.compactMap { id, _ in
                guard id != excluding,
                      let entry = AlertCatalogRegistry.lookup(id),
                      !entry.concept.isEscalationStep,
                      DeviceAlertSeverity(level: entry.interruptionLevel) == tier
                else { return nil }
                return id
            }
        }
        for id in toDismiss {
            handleAcknowledgement(identifier: id)
        }
    }

    /// Global snooze for the Snooze screen / Watch; never reached by dismissal.
    func requestSnooze(duration: TimeInterval) {
        Task { @MainActor [weak self] in
            await self?.applySnooze(for: duration)
        }
    }

    func alertDidFire(_ alert: Alert) {
        playCriticalAudioFallbackIfNeeded(alert, muted: muter.shouldMute(at: Date()))
    }

    func isAlertActive(identifier: Alert.Identifier) -> Bool {
        queue.sync { liveAlerts[identifier] != nil }
    }

    func isSnoozeActive(at date: Date) -> Bool {
        muter.shouldMute(at: date)
    }
}

/// Observer for per-type glucose snoozes triggered from an in-app banner.
/// `GlucoseAlertCoordinator` registers and applies the snooze to its
/// `snoozedUntil` field on every matching `GlucoseAlert`.
protocol GlucoseSnoozeObserver {
    func snoozeGlucoseType(_ type: GlucoseAlertType, until: Date)
}

enum AlertUserInfoKey: String {
    case managerIdentifier = "trio.alert.managerIdentifier"
    case alertIdentifier = "trio.alert.alertIdentifier"
}

// MARK: - Muter

final class AlertMuter: ObservableObject {
    @Published private(set) var startDate: Date?
    @Published private(set) var duration: TimeInterval = 0

    func mute(for duration: TimeInterval, from start: Date = Date()) {
        startDate = start
        self.duration = duration
    }

    func unmute() {
        startDate = nil
        duration = 0
    }

    func shouldMute(at date: Date) -> Bool {
        guard let start = startDate else { return false }
        return date >= start && date < start.addingTimeInterval(duration)
    }

    var endsAt: Date? {
        guard let start = startDate else { return nil }
        return start.addingTimeInterval(duration)
    }
}

// MARK: - Throttler

final class AlertThrottler {
    private let queue = DispatchQueue(label: "AlertThrottler.queue")
    private var lastDelivered: [Alert.Identifier: Date] = [:]
    private let minimumInterval: TimeInterval = 5 * 60

    func shouldDeliver(_ alert: Alert) -> Bool {
        queue.sync {
            let now = Date()
            if let last = lastDelivered[alert.identifier], now.timeIntervalSince(last) < minimumInterval {
                return false
            }
            lastDelivered[alert.identifier] = now
            return true
        }
    }

    func reset(identifier: Alert.Identifier) {
        queue.sync { _ = lastDelivered.removeValue(forKey: identifier) }
    }
}

// MARK: - Sound loader

final class AlertSoundLoader {
    private let destination: URL
    private let fileManager: FileManager

    init(destination: URL, fileManager: FileManager = .default) {
        self.destination = destination
        self.fileManager = fileManager
        try? fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
    }

    func copySounds(from vendor: AlertSoundVendor, managerIdentifier: String) {
        guard let sourceBase = vendor.getSoundBaseURL() else { return }
        for sound in vendor.getSounds() {
            guard let filename = sound.filename else { continue }
            let source = sourceBase.appendingPathComponent(filename)
            let dest = destination.appendingPathComponent(Self.namespaced(managerIdentifier, filename))
            guard fileManager.fileExists(atPath: source.path) else { continue }
            if fileManager.fileExists(atPath: dest.path) { continue }
            try? fileManager.copyItem(at: source, to: dest)
        }
    }

    func url(for alert: Alert) -> URL? {
        guard let filename = alert.sound?.filename else { return nil }
        let url = destination
            .appendingPathComponent(Self.namespaced(alert.identifier.managerIdentifier, filename))
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    /// iOS only resolves `UNNotificationSoundName` against the flat top level of
    /// `Library/Sounds`, so vendor sounds are namespaced instead of nested.
    static func namespaced(_ managerIdentifier: String, _ filename: String) -> String {
        "\(managerIdentifier)-\(filename)"
    }
}
