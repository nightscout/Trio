import Foundation
import Observation
import Swinject

/// The schedules left after a failed legacy import, for the user to complete and confirm.
@MainActor @Observable final class TherapySettingsRecoveryModel {
    enum Kind: CaseIterable, Identifiable {
        case basal
        case carbRatio
        case sensitivity
        case target

        var id: Self { self }
    }

    enum Origin: Equatable {
        case legacyFile
        case stored
        case entered
    }

    struct Schedule: Equatable {
        var items: [TherapySettingItem]
        var origin: Origin
    }

    private let manager: TherapyProfileManager
    let units: GlucoseUnits
    private let basalRates: [Decimal]

    /// Without an entry for a kind, its schedule is missing.
    private(set) var schedules: [Kind: Schedule] = [:]
    private var isLoaded = false
    private(set) var isSaving = false
    /// True once the settings are stored and the block is lifted.
    private(set) var isRecovered = false
    var errorMessage: String?

    init(manager: TherapyProfileManager, units: GlucoseUnits, basalRates: [Decimal]) {
        self.manager = manager
        self.units = units
        self.basalRates = basalRates
    }

    convenience init(resolver: Resolver) {
        let settingsManager = resolver.resolve(SettingsManager.self)
        let pumpRates = resolver.resolve(DeviceDataManager.self)?.pumpManager
            .map { BasalProfileEditor.Provider.editorRates($0.supportedBasalRates) }
        let rates = pumpRates ?? stride(from: 5.0, to: 1001.0, by: 5.0).map { ($0.decimal ?? .zero) / 100 }
        // Only offer rates up to max basal, higher ones are refused when saving
        let maxBasal = settingsManager?.pumpSettings.maxBasal
        self.init(
            manager: resolver.resolve(TherapyProfileManager.self)!,
            units: settingsManager?.settings.units ?? .mgdL,
            basalRates: Self.rates(rates, upTo: maxBasal)
        )
    }

    static func rates(_ rates: [Decimal], upTo maxBasal: Decimal?) -> [Decimal] {
        guard let maxBasal else { return rates }
        return rates.filter { $0 <= maxBasal + TherapyBasalLimits.tolerance }
    }

    var isComplete: Bool {
        Kind.allCases.allSatisfy { schedules[$0]?.items.isEmpty == false }
    }

    /// Loads once: the view asks again each time it comes back from an editor, which must not undo what was entered.
    func load() async {
        guard !isLoaded else { return }
        isLoaded = true
        let recoverable = await manager.recoverableLiveSettings()

        func origin(_ source: RecoverableTherapySettings.Source) -> Origin {
            source == .legacyFile ? .legacyFile : .stored
        }
        func schedule(_ recovered: RecoverableTherapySettings.Schedule<TherapyScheduleEntry>?) -> Schedule? {
            recovered.map { schedule in
                Schedule(
                    items: schedule.entries.map { TherapySettingItem(time: TimeInterval($0.seconds), value: $0.value) },
                    origin: origin(schedule.source)
                )
            }
        }

        schedules[.basal] = schedule(recoverable.basal)
        schedules[.carbRatio] = schedule(recoverable.carbRatio)
        schedules[.sensitivity] = schedule(recoverable.sensitivity)
        schedules[.target] = recoverable.target.map { target in
            Schedule(
                items: target.entries.map { TherapySettingItem(time: TimeInterval($0.seconds), value: $0.low) },
                origin: origin(target.source)
            )
        }
    }

    // MARK: - Editing

    /// The editor's start times: every half hour, and the times the schedule already has.
    func timeOptions(for kind: Kind) -> [TimeInterval] {
        let grid = stride(from: 0.0, to: 24 * 3600, by: 1800).map { $0 }
        return Set(grid).union(schedules[kind]?.items.map(\.time) ?? []).sorted()
    }

    /// The editor's values, in mg/dL for glucose: the values the settings editors offer, and the ones the schedule already
    /// has, so that opening the editor changes none of them.
    func valueOptions(for kind: Kind) -> [Decimal] {
        let offered: [Decimal]
        switch kind {
        case .basal:
            offered = basalRates
        case .carbRatio:
            offered = stride(from: 10.0, to: 501.0, by: 1.0).map { ($0.decimal ?? .zero) / 10 }
        case .sensitivity:
            offered = PickerSettingsProvider.shared.generatePickerValues(
                from: PickerSetting(value: 100, step: 1, min: 9, max: 540, type: .glucose),
                units: units
            )
        case .target:
            offered = PickerSettingsProvider.shared.generatePickerValues(
                from: PickerSetting(value: 110, step: 1, min: 72, max: 180, type: .glucose),
                units: units
            )
        }
        return Set(offered).union(schedules[kind]?.items.map(\.value) ?? []).sorted()
    }

    /// What the editor opens with: the schedule, or a single placeholder entry when it is missing.
    func draft(for kind: Kind) -> [TherapySettingItem] {
        if let items = schedules[kind]?.items, !items.isEmpty { return items }
        let defaults = TrioTherapyProfile.bundledDefaults
        let value: Decimal?
        switch kind {
        case .basal: value = defaults.basal.first?.value
        case .carbRatio: value = defaults.carbRatio.first?.value
        case .sensitivity: value = defaults.sensitivity.first?.value
        case .target: value = defaults.target.first?.low
        }
        return [TherapySettingItem(time: 0, value: value ?? valueOptions(for: kind).first ?? 0)]
    }

    /// Takes the editor's entries as the schedule: in time order, one per start time, the first at midnight, each value
    /// the nearest one the editor offers.
    func setEntries(_ items: [TherapySettingItem], for kind: Kind) {
        let options = valueOptions(for: kind)
        var seen = Set<TimeInterval>()
        var entries = items.sorted { $0.time < $1.time }
            .filter { seen.insert($0.time).inserted }
            .map { item in
                TherapySettingItem(
                    time: item.time,
                    value: options.min { abs($0 - item.value) < abs($1 - item.value) } ?? item.value
                )
            }
        guard !entries.isEmpty else { return }
        entries[0].time = 0
        guard entries != schedules[kind]?.items else { return }
        schedules[kind] = Schedule(items: entries, origin: .entered)
    }

    // MARK: - Confirming

    /// The schedules as therapy settings, nil while one is missing.
    var settings: TrioTherapyProfile? {
        guard isComplete else { return nil }
        func entries(_ kind: Kind) -> [TherapyScheduleEntry] {
            (schedules[kind]?.items ?? []).map { TherapyScheduleEntry(seconds: Int($0.time), value: $0.value) }
        }
        return TrioTherapyProfile(
            name: manager.activeProfileName,
            basal: entries(.basal),
            carbRatio: entries(.carbRatio),
            sensitivity: entries(.sensitivity),
            target: (schedules[.target]?.items ?? []).map {
                TherapyTargetEntry(seconds: Int($0.time), low: $0.value, high: $0.value)
            }
        )
    }

    func confirm() async {
        guard let settings, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await manager.recoverLiveSettings(settings)
            isRecovered = true
        } catch TherapyProfileError.pumpSuspended {
            // Nothing was saved, the screen stays open so the user can retry
            errorMessage = String(
                localized: "Insulin delivery is suspended, so the basal rates cannot be sent to the pump. Your therapy settings are not saved and Trio is still not looping. Resume delivery and try again."
            )
        } catch let error as TherapyProfileError {
            guard case .pumpSyncFailed = error else {
                errorMessage = error.localizedDescription
                return
            }
            errorMessage = error.localizedDescription + "\n\n" + String(
                localized: "Your therapy settings are not saved and Trio is still not looping. Make sure the pump is nearby and try again."
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
