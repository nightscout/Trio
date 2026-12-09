import Combine
import CoreData
import Foundation
import LoopKit
import LoopKitUI
import LupedSmartwatchKit
import LupedSmartwatchKitUI
import os
import struct SwiftUI.AnyView
import Swinject

/// A watch plugin Trio can host. Trio links its plugins statically.
struct SmartwatchPlugin {
    let managerType: SmartwatchManagerUI.Type
    let descriptor: SmartwatchManagerDescriptor

    static let all: [SmartwatchPlugin] = [
        SmartwatchPlugin(
            managerType: LupedSmartwatchManager.self,
            descriptor: SmartwatchManagerDescriptor(
                identifier: LupedSmartwatchManager.pluginIdentifier,
                localizedTitle: LupedSmartwatchManager.localizedTitle,
                subtitle: "Pebble Time 2 and Pebble Round 2",
                manufacturer: "Core Devices",
                image: LupedSmartwatchManager.onboardingImage
            )
        )
    ]

    static func managerType(for identifier: String) -> SmartwatchManagerUI.Type? {
        all.first { $0.descriptor.identifier == identifier }?.managerType
    }
}

/// Hosts one watch plugin (such as Pebble) next to the Apple Watch and Garmin
/// integrations.
protocol SmartwatchHost: AnyObject {
    var smartwatchManager: SmartwatchManagerUI? { get }
    /// Fires when a watch manager is added or removed.
    var smartwatchManagerChanged: AnyPublisher<Void, Never> { get }
    var availableSmartwatchManagers: [SmartwatchManagerDescriptor] { get }

    /// The plugin's setup view for a new watch, shown in Trio's navigation;
    /// `nil` for an unknown plugin. The sheet gives it `dismissAction`.
    @MainActor func setupView(for identifier: String) -> AnyView?
    /// The watch's settings view, shown in Trio's navigation; `nil` without a watch.
    @MainActor func settingsView() -> AnyView?
    /// Trio's glucose unit, for the plugin views' environment.
    @MainActor func displayGlucosePreference() -> DisplayGlucosePreference

    /// Offers a URL Trio doesn't handle itself, such as a companion app's callback.
    @MainActor func handle(_ url: URL) -> Bool
}

/// The watch plugin's `SmartwatchManagerDelegate`: answers its reads, takes its
/// log lines and alerts, and signals what changed.
final class BaseSmartwatchHost: SmartwatchHost, Injectable {
    @Injected() var settingsManager: SettingsManager!
    @Injected() var apsManager: APSManager!
    @Injected() var deviceDataManager: DeviceDataManager!
    @Injected() private var glucoseStorage: GlucoseStorage!
    @Injected() private var iobService: IOBService!
    @Injected() var trioAlertManager: TrioAlertManager!
    @Injected() var deviceLogStore: DeviceLogStore!
    @Injected() private var broadcaster: Broadcaster!
    @Injected() var adjustmentManager: AdjustmentManager!
    @Injected() private var overrideStorage: OverrideStorage!
    @Injected() private var tempTargetStorage: TempTargetsStorage!
    @Injected() var carbsStorage: CarbsStorage!
    @Injected() var bolusCalculationManager: BolusCalculationManager!
    @Injected() var bolusSafetyValidator: BolusSafetyValidator!

    @PersistedProperty(key: "SmartwatchManagerState") private var rawSmartwatchManager: [String: Any]?

    private let changedSubject = PassthroughSubject<Void, Never>()
    private var subscriptions = Set<AnyCancellable>()
    private let coreDataQueue = DispatchQueue(label: "BaseSmartwatchHost.coreData", qos: .utility)

    /// Changes not yet sent; sent together on the next main run loop turn.
    private lazy var changeBatch = SmartwatchChangeBatch { [weak self] in self?.smartwatchManager }
    /// Whether a watch bolus is being delivered, so a second one gets `inProgress`.
    @MainActor var isDeliveringWatchBolus = false
    /// Carb entries from the watch that the latest determination may not count yet.
    @MainActor var watchCarbEntries: [WatchCarbEntry] = []
    /// When this host first saw the latest determination.
    @MainActor var determinationSighting = DeterminationSighting()
    /// Glucose alerts the plugin restored from before a relaunch that Trio doesn't issue again.
    @MainActor var restoredAlerts = RestoredWatchAlerts(launchedAt: Date())
    /// Keeps forwarded alerts and retractions in Trio's order.
    let watchAlertOrder = WatchAlertForwardOrder()

    private(set) var smartwatchManager: SmartwatchManagerUI? {
        didSet {
            if let oldValue, oldValue !== smartwatchManager {
                tearDown(oldValue)
            }
            if let smartwatchManager {
                setUp(smartwatchManager)
            }
            rawSmartwatchManager = smartwatchManager.map(Self.rawValue(of:))
            changedSubject.send()
            Task { @MainActor in self.refresh() }
        }
    }

    var smartwatchManagerChanged: AnyPublisher<Void, Never> { changedSubject.eraseToAnyPublisher() }

    var availableSmartwatchManagers: [SmartwatchManagerDescriptor] { SmartwatchPlugin.all.map(\.descriptor) }

    init(resolver: Resolver) {
        injectServices(resolver)
        restoreManager()
        trioAlertManager.addAlertForwarder(self)
        broadcaster.register(SettingsObserver.self, observer: self)
        broadcaster.register(PumpSettingsObserver.self, observer: self)
        broadcaster.register(SnoozeObserver.self, observer: self)
        subscribeToChanges()
    }

    // MARK: - Persistence

    private static func rawValue(of manager: SmartwatchManager) -> [String: Any] {
        ["managerIdentifier": manager.pluginIdentifier, "state": manager.rawState]
    }

    private func restoreManager() {
        guard let raw = rawSmartwatchManager else { return }
        guard let identifier = raw["managerIdentifier"] as? String,
              let state = raw["state"] as? SmartwatchManager.RawStateValue,
              let managerType = SmartwatchPlugin.managerType(for: identifier),
              let manager = managerType.init(rawState: state)
        else {
            // As for the pump and CGM: keep the saved state for a build that has the plugin.
            warning(.watch, "Saved watch manager unavailable; keeping its state for a later launch")
            return
        }
        smartwatchManager = manager
    }

    /// A new or restored watch manager: Trio becomes its delegate and alert responder.
    private func setUp(_ manager: SmartwatchManagerUI) {
        manager.smartwatchManagerDelegate = self
        trioAlertManager.register(responder: manager, for: manager.pluginIdentifier)
        trioAlertManager.register(soundVendor: manager, for: manager.pluginIdentifier)
    }

    /// A removed or replaced watch manager hears nothing more from Trio.
    private func tearDown(_ manager: SmartwatchManagerUI) {
        manager.smartwatchManagerDelegate = nil
        trioAlertManager.unregister(managerIdentifier: manager.pluginIdentifier)
    }

    /// Whether `manager` is the current watch manager; only its requests are acted on.
    func isCurrentWatch(_ manager: SmartwatchManager) -> Bool {
        smartwatchManager.map { ($0 as AnyObject) === (manager as AnyObject) } ?? false
    }

    // MARK: - Setup and settings

    @MainActor func setupView(for identifier: String) -> AnyView? {
        guard let managerType = SmartwatchPlugin.managerType(for: identifier) else { return nil }
        return managerType.setupView(didCreate: { [weak self] manager in
            self?.smartwatchManagerCreated(manager)
        })
    }

    @MainActor func settingsView() -> AnyView? {
        smartwatchManager?.settingsView()
    }

    func displayGlucosePreference() -> DisplayGlucosePreference {
        DisplayGlucosePreference(displayGlucoseUnit: displayUnit)
    }

    private var displayUnit: LoopUnit {
        settingsManager.settings.units == .mmolL ? .millimolesPerLiter : .milligramsPerDeciliter
    }

    @MainActor func handle(_ url: URL) -> Bool {
        smartwatchManager?.hostDidReceiveURL(url) ?? false
    }

    // MARK: - Change signals

    private func subscribeToChanges() {
        glucoseStorage.updatePublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.signal(.glucose)
                    self?.clearRestoredAlertsIfDue()
                }
            }
            .store(in: &subscriptions)

        // Upload flag changes alone don't signal.
        CoreDataStack.shared.contentChangePublisher
            .receive(on: coreDataQueue)
            .filteredByEntityName("GlucoseStored")
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.glucose) } }
            .store(in: &subscriptions)

        CoreDataStack.shared.contentChangePublisher
            .receive(on: coreDataQueue)
            .filteredByEntityName("OrefDetermination")
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.determinationDidChange() } }
            .store(in: &subscriptions)

        iobService.iobPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.loop) } }
            .store(in: &subscriptions)

        apsManager.lastLoopDateSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.loop) } }
            .store(in: &subscriptions)

        // A manual temp basal starting or ending: Trio enacts nothing while one runs.
        deviceDataManager.manualTempBasal
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.loop) } }
            .store(in: &subscriptions)

        // A new or removed pump: the bolus volumes the watch rounds to.
        deviceDataManager.pumpDisplayState
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.settings) } }
            .store(in: &subscriptions)

        for entity in ["OverrideStored", "TempTargetStored"] {
            CoreDataStack.shared.contentChangePublisher
                .receive(on: coreDataQueue)
                .filteredByEntityName(entity)
                .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.signal(.presets) } }
                .store(in: &subscriptions)
        }
    }

    /// Tells the watch manager that everything changed.
    @MainActor func refresh() {
        changeBatch.discardPending()
        smartwatchManager?.hostDataDidChange(.all)
    }

    /// Tells the watch manager what changed, batched until the next run loop turn.
    @MainActor func signal(_ changes: SmartwatchHostDataChange) {
        changeBatch.signal(changes)
    }

    /// A new determination: notes when it was first seen, then tells the watch.
    @MainActor private func determinationDidChange() {
        guard smartwatchManager != nil else { return }
        Task { @MainActor in
            let determination = try? await latestDetermination()
            _ = determinationSighting.seenAt(calculatedAt: determination?.calculatedAt, now: Date())
            signal(.loop)
        }
    }

    // MARK: - Trio's stores

    struct DeterminationValues {
        /// When it was calculated (`deliverAt`); its IOB counts insulin delivered before.
        var calculatedAt: Date?
        var cob: Double?
        var eventualGlucose: Double?
        var insulinSensitivity: Double?
        var sensitivityRatio: Double?
        var target: Double?
        var scheduledBasal: Double?
        var minPredBG: Decimal?
        /// oref's forecast curves by type (`iob`, `zt`, `cob`, `uam`), mg/dL, 5 min apart.
        var forecasts: [String: [Int]] = [:]
        /// When the forecasts start, as Trio's charts anchor them: `deliverAt`, else `timestamp`.
        var forecastStart: Date?
    }

    /// The newest determination from the last 30 minutes, enacted or suggested.
    func latestDetermination() async throws -> DeterminationValues? {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchDetermination"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: OrefDetermination.self,
            onContext: context,
            predicate: NSPredicate.predicateFor30MinAgoForDetermination,
            key: "deliverAt",
            ascending: false,
            fetchLimit: 1
        )
        return await context.perform {
            guard let determination = (results as? [OrefDetermination])?.first else { return nil }
            let double = { (value: NSDecimalNumber?) in value.map { Double(truncating: $0) } }
            return DeterminationValues(
                calculatedAt: determination.deliverAt,
                cob: Double(determination.cob),
                eventualGlucose: double(determination.eventualBG),
                insulinSensitivity: double(determination.insulinSensitivity),
                sensitivityRatio: double(determination.sensitivityRatio),
                target: double(determination.currentTarget),
                scheduledBasal: double(determination.scheduledBasal),
                minPredBG: determination.minPredBGFromReason,
                forecasts: (determination.forecasts ?? []).reduce(into: [:]) { forecasts, forecast in
                    guard let type = forecast.type else { return }
                    forecasts[type] = forecast.forecastValuesArray.map { Int($0.value) }
                },
                forecastStart: determination.deliverAt ?? determination.timestamp
            )
        }
    }

    /// Stored readings since `start`, oldest first, in mg/dL.
    func fetchGlucoseSamples(since start: Date) async throws -> [StoredGlucoseSample] {
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchReadings"
        let results = try await CoreDataStack.shared.fetchEntitiesAsync(
            ofType: GlucoseStored.self,
            onContext: context,
            predicate: NSPredicate(format: "date >= %@", start as NSDate),
            key: "date",
            ascending: true,
            fetchLimit: 0
        )
        return await context.perform {
            (results as? [GlucoseStored] ?? []).compactMap(Self.glucoseSample(from:))
        }
    }

    /// One stored reading as LoopKit's sample; call it on the reading's context.
    static func glucoseSample(from stored: GlucoseStored) -> StoredGlucoseSample? {
        guard let date = stored.date else { return nil }
        return StoredGlucoseSample(
            syncIdentifier: stored.id?.uuidString,
            startDate: date,
            quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(stored.glucose)),
            trend: stored.direction.flatMap { BloodGlucose.Direction(from: $0) }?.glucoseTrend,
            wasUserEntered: stored.isManual
        )
    }

    /// Trio's override presets, in Trio's order.
    private func fetchOverridePresets() async throws -> [TemporaryPreset] {
        let ids = try await overrideStorage.fetchForOverridePresets()
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchOverridePresets"
        let rows: [OverrideStored] = try await CoreDataStack.shared.getNSManagedObject(with: ids, context: context)
        return await context.perform { rows.compactMap(Self.preset(for:)) }
    }

    /// The enabled override, if any: a preset or a custom one.
    private func fetchActiveOverride() async throws -> TemporaryScheduleOverride? {
        guard let id = try await overrideStorage.fetchLatestActiveOverride() else { return nil }
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchActiveOverride"
        let rows: [OverrideStored] = try await CoreDataStack.shared.getNSManagedObject(with: [id], context: context)
        return await context.perform {
            guard let row = rows.first, let startDate = row.date else { return nil }
            return TemporaryScheduleOverride(
                context: row.isPreset ? Self.preset(for: row).map { .preset($0) } ?? .custom : .custom,
                settings: Self.settings(for: row),
                startDate: startDate,
                duration: Self.duration(for: row),
                enactTrigger: .local,
                syncIdentifier: row.id.flatMap(UUID.init(uuidString:)) ?? UUID()
            )
        }
    }

    /// Trio's temp target presets, in Trio's order.
    private func fetchTempTargetPresets() async throws -> [TemporaryPreset] {
        let ids = try await tempTargetStorage.fetchForTempTargetPresets()
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchTempTargetPresets"
        let rows: [TempTargetStored] = try await CoreDataStack.shared.getNSManagedObject(with: ids, context: context)
        return await context.perform { rows.compactMap(Self.preset(for:)) }
    }

    /// The enabled temp target, if any: a preset or a custom one.
    private func fetchActiveTempTarget() async throws -> TemporaryScheduleOverride? {
        guard let id = try await tempTargetStorage.loadLatestTempTargetConfigurations(fetchLimit: 1).first else {
            return nil
        }
        let context = CoreDataStack.shared.newTaskContext()
        context.name = "smartwatchActiveTempTarget"
        let rows: [TempTargetStored] = try await CoreDataStack.shared.getNSManagedObject(with: [id], context: context)
        return await context.perform {
            guard let row = rows.first, let startDate = row.date else { return nil }
            return TemporaryScheduleOverride(
                context: row.isPreset ? Self.preset(for: row).map { .preset($0) } ?? .custom : .custom,
                settings: Self.settings(for: row),
                startDate: startDate,
                duration: Self.duration(minutes: row.duration, indefinite: false),
                enactTrigger: .local,
                syncIdentifier: row.id ?? UUID()
            )
        }
    }

    // MARK: Presets in LoopKit's types

    /// An override as a `TemporaryPreset`: its target (none when 0) and percentage.
    static func preset(for row: OverrideStored) -> TemporaryPreset? {
        guard let id = row.id, let name = row.name else { return nil }
        return TemporaryPreset(
            id: id,
            symbol: nil,
            name: name,
            settings: settings(for: row),
            duration: duration(for: row)
        )
    }

    /// A temp target as a `TemporaryPreset` that sets only a target range.
    static func preset(for row: TempTargetStored) -> TemporaryPreset? {
        guard let id = row.id, let name = row.name else { return nil }
        return TemporaryPreset(
            id: id.uuidString,
            symbol: nil,
            name: name,
            settings: settings(for: row),
            duration: duration(minutes: row.duration, indefinite: false)
        )
    }

    private static func settings(for row: OverrideStored) -> TemporaryPresetSettings {
        TemporaryPresetSettings(
            targetRange: targetRange(milligramsPerDeciliter: row.target),
            insulinNeedsScaleFactor: row.percentage == 100 ? nil : row.percentage / 100
        )
    }

    private static func settings(for row: TempTargetStored) -> TemporaryPresetSettings {
        TemporaryPresetSettings(targetRange: targetRange(milligramsPerDeciliter: row.target))
    }

    /// A single-value range; `nil` for none or 0, which Trio stores for "no target".
    private static func targetRange(milligramsPerDeciliter target: NSDecimalNumber?) -> ClosedRange<LoopQuantity>? {
        guard let target, target.doubleValue > 0 else { return nil }
        let quantity = LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: target.doubleValue)
        return quantity ... quantity
    }

    private static func duration(for row: OverrideStored) -> TemporaryScheduleOverride.Duration {
        duration(minutes: row.duration, indefinite: row.indefinite)
    }

    /// Trio stores durations in minutes; none or 0 is shown as indefinite.
    static func duration(minutes: NSDecimalNumber?, indefinite: Bool) -> TemporaryScheduleOverride.Duration {
        let minutes = minutes.map { Double(truncating: $0) } ?? 0
        return indefinite || minutes <= 0 ? .indefinite : .finite(minutes * 60)
    }

    // MARK: - Device log

    func log(_ manager: SmartwatchManager, _ type: DeviceLogEntryType, _ message: String, device: String? = nil) {
        deviceLogStore.log(managerIdentifier: manager.pluginIdentifier, deviceIdentifier: device, type: type, message: message)
    }

    /// A watch plugin's alert as Trio issues it: under the plugin's identifier, so it
    /// can't stand in for another device's alert, and at most time-sensitive.
    static func watchPluginAlert(_ alert: Alert, from pluginIdentifier: String) -> Alert {
        Alert(
            identifier: watchPluginAlertIdentifier(alert.identifier, from: pluginIdentifier),
            foregroundContent: alert.foregroundContent,
            backgroundContent: alert.backgroundContent,
            trigger: alert.trigger,
            interruptionLevel: alert.interruptionLevel == .critical ? .timeSensitive : alert.interruptionLevel,
            sound: alert.sound,
            metadata: alert.metadata,
            categoryIdentifier: alert.categoryIdentifier
        )
    }

    static func watchPluginAlertIdentifier(_ identifier: Alert.Identifier, from pluginIdentifier: String) -> Alert.Identifier {
        Alert.Identifier(managerIdentifier: pluginIdentifier, alertIdentifier: identifier.alertIdentifier)
    }
}

// MARK: - Observers

extension BaseSmartwatchHost: SettingsObserver {
    /// Units, Max Carbs, the display limits or closed loop may have changed.
    func settingsDidChange(_: TrioSettings) {
        Task { @MainActor in self.signal([.settings, .loop]) }
    }
}

extension BaseSmartwatchHost: PumpSettingsObserver {
    /// Max Bolus may have changed.
    func pumpSettingsDidChange(_: PumpSettings) {
        Task { @MainActor in self.signal(.settings) }
    }
}

extension BaseSmartwatchHost: SnoozeObserver {
    @MainActor func snoozeDidChange(_: Date) {
        signal(.alertMute)
    }
}

// MARK: - SmartwatchManagerDelegate: state and reads

extension BaseSmartwatchHost: SmartwatchManagerDelegate {
    nonisolated func smartwatchManagerDidUpdateState(_ manager: SmartwatchManager) {
        // A removed manager must not bring its saved state back.
        guard isCurrentWatch(manager) else { return }
        rawSmartwatchManager = Self.rawValue(of: manager)
    }

    func smartwatchManagerWantsDeletion(_ manager: SmartwatchManager) async {
        await MainActor.run {
            debug(.watch, "Watch manager \(manager.pluginIdentifier) wants deletion")
            guard isCurrentWatch(manager) else { return }
            smartwatchManager = nil
        }
    }

    func smartwatchManagerGlucoseDisplayUnit(_: SmartwatchManager) async -> LoopUnit {
        displayUnit
    }

    func smartwatchManager(_: SmartwatchManager, glucoseSamplesSince date: Date) async throws -> [StoredGlucoseSample] {
        try await fetchGlucoseSamples(since: date)
    }

    /// COB, eventual BG, sensitivity ratio and forecasts from the newest determination;
    /// IOB as on the Home screen.
    func smartwatchManagerLoopState(_ manager: SmartwatchManager) async -> SmartwatchLoopState {
        let determination: DeterminationValues?
        do {
            determination = try await latestDetermination()
        } catch {
            log(manager, .error, "Unable to read the latest determination for the watch: \(error)")
            determination = nil
        }
        let lastLoop = apsManager.lastLoopDate
        return SmartwatchLoopState(
            lastLoopCompleted: lastLoop == .distantPast ? nil : lastLoop,
            isClosedLoop: Self.isClosedLoop(
                dosingMode: settingsManager.settings.dosingMode,
                isManualTempBasal: apsManager.isManualTempBasal
            ),
            insulinOnBoard: iobService.currentIOB.map {
                InsulinValue(startDate: Date(), value: Double(truncating: $0 as NSNumber))
            },
            carbsOnBoard: determination.flatMap { determination in
                determination.cob.map { CarbValue(startDate: determination.calculatedAt ?? Date(), value: $0) }
            },
            predictedGlucose: determination.map { Self.forecastCurves($0.forecasts, start: $0.forecastStart) } ?? [],
            eventualGlucose: determination?.eventualGlucose.map {
                LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: $0)
            },
            sensitivityRatio: determination?.sensitivityRatio
        )
    }

    /// oref's forecast curves (IOB, ZT, COB, UAM first), 5 min apart, in mg/dL, cut at
    /// `SmartwatchLoopState.forecastHorizon`.
    static func forecastCurves(_ forecasts: [String: [Int]], start: Date?) -> [[PredictedGlucoseValue]] {
        guard let start else { return [] }
        let known = ["iob", "zt", "cob", "uam"]
        let types = known.filter { forecasts[$0] != nil } + forecasts.keys.filter { !known.contains($0) }.sorted()
        let points = Int(SmartwatchLoopState.forecastHorizon / (5 * 60)) + 1
        return types.compactMap { type in
            guard let values = forecasts[type], !values.isEmpty else { return nil }
            return values.prefix(points).enumerated().map { index, value in
                PredictedGlucoseValue(
                    startDate: start.addingTimeInterval(Double(index) * 5 * 60),
                    quantity: LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(value))
                )
            }
        }
    }

    /// Closed only while no manual temp basal runs, as Trio's loop ring shows it.
    static func isClosedLoop(dosingMode: DosingMode, isManualTempBasal: Bool) -> Bool {
        dosingMode == .closed && !isManualTempBasal
    }

    /// The scheduled basal rate the latest determination used.
    func smartwatchManagerScheduledBasalRate(_: SmartwatchManager) async -> LoopQuantity? {
        guard let rate = (try? await latestDetermination())?.scheduledBasal else { return nil }
        return LoopQuantity(unit: .internationalUnitsPerHour, doubleValue: rate)
    }

    func smartwatchManagerTempBasal(_: SmartwatchManager) async -> DoseEntry? {
        guard case let .tempBasal(dose) = deviceDataManager.pumpManager?.status.basalDeliveryState else { return nil }
        return dose
    }

    /// The ISF the latest determination used, overrides and autosens included.
    func smartwatchManagerInsulinSensitivity(_: SmartwatchManager) async -> LoopQuantity? {
        guard let isf = (try? await latestDetermination())?.insulinSensitivity else { return nil }
        return LoopQuantity(unit: .milligramsPerDeciliterPerInternationalUnit, doubleValue: isf)
    }

    /// The target the latest determination used, including any override or temp target.
    func smartwatchManagerCorrectionRange(_: SmartwatchManager) async -> ClosedRange<LoopQuantity>? {
        guard let target = (try? await latestDetermination())?.target else { return nil }
        let quantity = LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: target)
        return quantity ... quantity
    }

    /// The low and high Trio's statistics and Home screen use, not alarm thresholds.
    func smartwatchManagerGlucoseDisplayLimits(_: SmartwatchManager) async -> ClosedRange<LoopQuantity>? {
        Self.displayLimits(low: settingsManager.settings.low, high: settingsManager.settings.high)
    }

    static func displayLimits(low: Decimal, high: Decimal) -> ClosedRange<LoopQuantity>? {
        guard low < high else {
            return nil
        }
        return LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(truncating: low as NSNumber))
            ... LoopQuantity(unit: .milligramsPerDeciliter, doubleValue: Double(truncating: high as NSNumber))
    }

    func smartwatchManagerOverridePresets(_ manager: SmartwatchManager) async -> [TemporaryPreset] {
        do {
            return try await fetchOverridePresets()
        } catch {
            log(manager, .error, "Unable to read the override presets for the watch: \(error)")
            return []
        }
    }

    func smartwatchManagerActiveOverride(_ manager: SmartwatchManager) async -> TemporaryScheduleOverride? {
        do {
            return try await fetchActiveOverride()
        } catch {
            log(manager, .error, "Unable to read the active override for the watch: \(error)")
            return nil
        }
    }

    /// Empty, not nil, when the user has none: Trio has temp targets.
    func smartwatchManagerTempTargetPresets(_ manager: SmartwatchManager) async -> [TemporaryPreset]? {
        do {
            return try await fetchTempTargetPresets()
        } catch {
            log(manager, .error, "Unable to read the temp target presets for the watch: \(error)")
            return []
        }
    }

    func smartwatchManagerActiveTempTarget(_ manager: SmartwatchManager) async -> TemporaryScheduleOverride? {
        do {
            return try await fetchActiveTempTarget()
        } catch {
            log(manager, .error, "Unable to read the active temp target for the watch: \(error)")
            return nil
        }
    }

    /// When Trio's snooze ends, as every snooze surface stores it.
    func smartwatchManagerAlertMuteEnd(_: SmartwatchManager) async -> Date? {
        guard let end = UserDefaults.standard.object(forKey: "UserNotificationsManager.snoozeUntilDate") as? Date,
              end > Date()
        else { return nil }
        return end
    }

    func smartwatchManagerMaximumBolus(_: SmartwatchManager) async -> Double? {
        Double(truncating: settingsManager.pumpSettings.maxBolus as NSNumber)
    }

    func smartwatchManagerMaximumCarbEntry(_: SmartwatchManager) async -> Double? {
        Double(truncating: settingsManager.settings.maxCarbs as NSNumber)
    }

    func smartwatchManagerSupportedBolusVolumes(_: SmartwatchManager) async -> [Double] {
        deviceDataManager.pumpManager?.supportedBolusVolumes ?? []
    }

    // No per-entry carb absorption in Trio, so the default absorption times stay nil.
}

// MARK: - DeviceManagerDelegate: the plugin's log and alerts

extension BaseSmartwatchHost {
    nonisolated func deviceManager(
        _ manager: DeviceManager,
        logEventForDeviceIdentifier deviceIdentifier: String?,
        type: DeviceLogEntryType,
        message: String,
        completion: ((Error?) -> Void)?
    ) {
        deviceLogStore.log(
            managerIdentifier: manager.pluginIdentifier,
            deviceIdentifier: deviceIdentifier,
            type: type,
            message: message,
            completion: completion
        )
    }

    /// Issues the plugin's alert, capped by `watchPluginAlert`.
    nonisolated func issueAlert(_ alert: Alert) {
        guard let manager = smartwatchManager else { return }
        let watchAlert = Self.watchPluginAlert(alert, from: manager.pluginIdentifier)
        let content = watchAlert.foregroundContent ?? watchAlert.backgroundContent
        var note = "Watch plugin alert: \(content.title): \(content.body)"
        if alert.interruptionLevel != watchAlert.interruptionLevel {
            note += " (critical lowered to time-sensitive)"
        }
        if alert.identifier != watchAlert.identifier {
            note += " (issued as \(watchAlert.identifier.value), not \(alert.identifier.value))"
        }
        log(manager, .error, note)
        trioAlertManager.issueAlert(watchAlert)
    }

    nonisolated func retractAlert(identifier: Alert.Identifier) {
        guard let manager = smartwatchManager else { return }
        trioAlertManager.retractAlert(identifier: Self.watchPluginAlertIdentifier(identifier, from: manager.pluginIdentifier))
    }

    // Trio's alert manager keeps its own history, as for the pump.

    func doesIssuedAlertExist(identifier _: Alert.Identifier) async throws -> Bool { false }

    func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }

    func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }

    func recordRetractedAlert(_: Alert, at _: Date) async throws {}
}

// MARK: - Watch manager setup

extension BaseSmartwatchHost {
    /// Keeps the watch manager the plugin's setup created, and starts sending to it.
    @MainActor func smartwatchManagerCreated(_ manager: SmartwatchManagerUI) {
        debug(.watch, "Watch manager \(manager.pluginIdentifier) created")
        smartwatchManager = manager
        refresh()
    }
}

/// Change signals for the watch manager, sent as one `hostDataDidChange` per run loop turn.
final class SmartwatchChangeBatch {
    private let manager: @MainActor() -> SmartwatchManager?
    @MainActor private var pending: SmartwatchHostDataChange = []

    init(manager: @escaping @MainActor() -> SmartwatchManager?) {
        self.manager = manager
    }

    @MainActor func signal(_ changes: SmartwatchHostDataChange) {
        guard manager() != nil else { return }
        let isScheduled = !pending.isEmpty
        pending.formUnion(changes)
        guard !isScheduled else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.send() }
        }
    }

    /// Drops what is pending: the watch manager is being told everything changed.
    @MainActor func discardPending() {
        pending = []
    }

    @MainActor private func send() {
        let changes = pending
        pending = []
        guard !changes.isEmpty, let manager = manager() else { return }
        manager.hostDataDidChange(changes)
    }
}

extension BloodGlucose.Direction {
    /// The trend arrow as LoopKit's `GlucoseTrend`.
    var glucoseTrend: GlucoseTrend? {
        switch self {
        case .doubleUp,
             .tripleUp: .upUpUp
        case .singleUp: .upUp
        case .fortyFiveUp: .up
        case .flat: .flat
        case .fortyFiveDown: .down
        case .singleDown: .downDown
        case .doubleDown,
             .tripleDown: .downDownDown
        case .none,
             .notComputable,
             .rateOutOfRange: nil
        }
    }
}
