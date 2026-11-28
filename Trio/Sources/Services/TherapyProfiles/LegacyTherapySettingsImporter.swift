import Foundation

enum LegacyTherapySettingsImportError: Error, LocalizedError, Equatable {
    case unreadableFile(String)
    case invalidFile(String)
    case notStoredAsRead
    case fileNotRemoved(String)

    var errorDescription: String? {
        switch self {
        case let .unreadableFile(name):
            return "The therapy settings file \(name) is there but could not be read."
        case let .invalidFile(name):
            return "The therapy settings file \(name) does not hold valid therapy settings."
        case .notStoredAsRead:
            return "The therapy settings did not read back from the database as they were stored."
        case let .fileNotRemoved(name):
            return "The therapy settings file \(name) could not be moved aside after it was imported."
        }
    }
}

/// Where the import of an earlier version's therapy settings stands after launch.
enum LegacyTherapySettingsImportState: Equatable {
    /// Nothing to import, or the values are stored.
    case done
    /// The files are read; the user has to confirm their values before they are stored.
    case unconfirmed
    /// The files could not be imported, for the reason given.
    case failed(String)
}

/// What is left of the therapy settings after a failed import, for the user to complete and confirm.
struct RecoverableTherapySettings: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// Read from the settings file of the earlier version.
        case legacyFile
        /// Stored with the active profile in Core Data.
        case stored
    }

    struct Schedule<Entry: Equatable & Sendable>: Equatable, Sendable {
        let entries: [Entry]
        let source: Source
    }

    /// Nil when neither the settings file nor Core Data holds the schedule.
    var basal: Schedule<TherapyScheduleEntry>?
    var carbRatio: Schedule<TherapyScheduleEntry>?
    var sensitivity: Schedule<TherapyScheduleEntry>?
    var target: Schedule<TherapyTargetEntry>?
}

/// Earlier versions kept the basal rates, carb ratios, insulin sensitivities and glucose targets in use in settings files.
/// This takes them over as the active profile's values in Core Data, once, and moves the files aside.
struct LegacyTherapySettingsImporter {
    static let files = [
        OpenAPS.Settings.basalProfile,
        OpenAPS.Settings.carbRatios,
        OpenAPS.Settings.insulinSensitivities,
        OpenAPS.Settings.bgTargets
    ]

    let fileStorage: FileStorage
    let profileStorage: TherapyProfileStorage
    var now: () -> Date = { Date() }

    /// `settings/basal_profile.json` becomes `settings/basal_profile.migrated.json`.
    static func migratedName(_ name: String) -> String {
        name.hasSuffix(".json") ? String(name.dropLast(".json".count)) + ".migrated.json" : name + ".migrated"
    }

    /// `settings/basal_profile.json` becomes `settings/basal_profile.failed.json`.
    static func failedName(_ name: String) -> String {
        name.hasSuffix(".json") ? String(name.dropLast(".json".count)) + ".failed.json" : name + ".failed"
    }

    /// True when settings files are there whose values are not the stored active profile's yet. The user confirms such
    /// values before they are stored. Throws as `importIfNeeded` does when a file cannot be read.
    func needsConfirmation() async throws -> Bool {
        let present = Self.files.filter { fileStorage.exists($0) }
        guard !present.isEmpty else { return false }
        let stored = try await profileStorage.fetchProfiles()
        let read = try legacySettings(present: Set(present), fallback: stored.liveSettings)
        return stored.activeProfileValues?.hasSameValues(as: read) != true
    }

    /// Returns true when settings files were there and are imported. The files are moved aside only after their values
    /// read back from Core Data; a throw leaves the files that were not moved yet in place, so the next launch tries again.
    /// With `confirmed`, the values the user confirmed are stored in place of the ones read, and the block the profiles
    /// were under while unconfirmed is lifted with the save.
    @discardableResult func importIfNeeded(confirmed: TrioTherapyProfile? = nil) async throws -> Bool {
        let present = Self.files.filter { fileStorage.exists($0) }
        guard !present.isEmpty else {
            debug(.storage, "No legacy therapy settings to import")
            return false
        }

        let stored = try await profileStorage.fetchProfiles()
        let read = try legacySettings(present: Set(present), fallback: stored.liveSettings)
        let live = confirmed ?? read

        var imported = stored
        var activeName = stored.activeProfileName ?? TrioTherapyProfile.defaultName
        var switchDate: Date?
        // When the files differ from the values stored with the active profile and equal another stored profile's, a
        // switch wrote the files and stopped before storing the profiles: that profile is active, and the stored values
        // belong to the previously active one.
        if let storedValues = stored.activeProfileValues, !storedValues.hasSameValues(as: read),
           let index = imported.inactiveProfiles.firstIndex(where: { $0.hasSameValues(as: read) })
        {
            let switchedTo = imported.inactiveProfiles.remove(at: index)
            imported.inactiveProfiles.append(storedValues.renamed(activeName))
            activeName = switchedTo.name
            switchDate = now()
            imported.scheduledSwitchesSettledAt = switchDate
            warning(.storage, "A therapy profile switch was interrupted and is completed with the import")
        }
        imported.activeProfileName = activeName
        imported.activeProfileValues = live.renamed(activeName)

        if confirmed != nil {
            try await profileStorage.storeProfilesLiftingBlock(imported, switchDate: switchDate)
        } else if imported != stored {
            try await profileStorage.storeProfiles(imported, switchDate: switchDate, switchTrigger: nil)
        }
        let readBack = try await profileStorage.fetchProfiles()
        guard readBack.activeProfileName == activeName, readBack.activeProfileValues?.hasSameValues(as: live) == true else {
            throw LegacyTherapySettingsImportError.notStoredAsRead
        }

        for name in present {
            let migratedName = Self.migratedName(name)
            if fileStorage.exists(migratedName) {
                fileStorage.remove(migratedName)
            }
            fileStorage.rename(name, to: migratedName)
            // A file left in place would replace later edits on the next launch.
            if fileStorage.exists(name) {
                fileStorage.remove(name)
            }
            guard !fileStorage.exists(name) else {
                throw LegacyTherapySettingsImportError.fileNotRemoved(name)
            }
        }
        info(.storage, "Imported legacy therapy settings from \(present.count) files")
        return true
    }

    // MARK: - Recovery after a failed import

    /// Each schedule from its settings file when that can be read and holds entries within the day, otherwise from the
    /// stored active profile, otherwise nil.
    func recoverableSettings() async -> RecoverableTherapySettings {
        let stored = (try? await profileStorage.fetchProfiles())?.activeProfile
        let day = 0 ..< 24 * 3600

        func schedule<Entry: Equatable & Sendable>(
            _ name: String,
            _ entries: KeyPath<TrioTherapyProfile, [Entry]>,
            seconds: KeyPath<Entry, Int>
        ) -> RecoverableTherapySettings.Schedule<Entry>? {
            if fileStorage.exists(name),
               let fromFile = (try? legacySettings(present: [name], fallback: .bundledDefaults))?[keyPath: entries],
               !fromFile.isEmpty, fromFile.allSatisfy({ day.contains($0[keyPath: seconds]) })
            {
                return .init(entries: fromFile, source: .legacyFile)
            }
            if let fromStore = stored?[keyPath: entries], !fromStore.isEmpty {
                return .init(entries: fromStore, source: .stored)
            }
            return nil
        }

        return RecoverableTherapySettings(
            basal: schedule(OpenAPS.Settings.basalProfile, \.basal, seconds: \.seconds),
            carbRatio: schedule(OpenAPS.Settings.carbRatios, \.carbRatio, seconds: \.seconds),
            sensitivity: schedule(OpenAPS.Settings.insulinSensitivities, \.sensitivity, seconds: \.seconds),
            target: schedule(OpenAPS.Settings.bgTargets, \.target, seconds: \.seconds)
        )
    }

    /// The way out after a failed import: stores `settings`, which the user confirmed, as the active profile's values,
    /// lifts the block and moves the settings files aside so that the next launch does not import them. The other stored
    /// profiles and the scheduled switches stay as they are. A throw before the save leaves the profiles blocked.
    func recover(with settings: TrioTherapyProfile) async throws {
        var recovered = try await profileStorage.fetchProfiles()
        let activeName = recovered.activeProfileName ?? TrioTherapyProfile.defaultName
        recovered.activeProfileName = activeName
        recovered.activeProfileValues = settings.renamed(activeName)

        try await profileStorage.storeProfilesLiftingBlock(recovered)
        info(.storage, "Therapy settings confirmed after a failed legacy import")

        for name in Self.files where fileStorage.exists(name) {
            let failedName = Self.failedName(name)
            if fileStorage.exists(failedName) {
                fileStorage.remove(failedName)
            }
            fileStorage.rename(name, to: failedName)
            // A file left in place would be imported on the next launch.
            if fileStorage.exists(name) {
                fileStorage.remove(name)
            }
            guard !fileStorage.exists(name) else {
                throw LegacyTherapySettingsImportError.fileNotRemoved(name)
            }
        }
    }

    /// The settings as the files hold them, glucose values in mg/dL. A file that is not there takes `fallback`'s values.
    private func legacySettings(present: Set<String>, fallback: TrioTherapyProfile) throws -> TrioTherapyProfile {
        func read<Value: JSON>(_ name: String, as type: Value.Type) throws -> Value? {
            guard present.contains(name) else { return nil }
            guard fileStorage.retrieveRaw(name) != nil else {
                throw LegacyTherapySettingsImportError.unreadableFile(name)
            }
            guard let value = fileStorage.retrieve(name, as: type) else {
                throw LegacyTherapySettingsImportError.invalidFile(name)
            }
            return value
        }

        var sensitivities = try read(OpenAPS.Settings.insulinSensitivities, as: InsulinSensitivities.self)
        if let read = sensitivities, read.units == .mmolL || read.userPreferredUnits == .mmolL {
            info(.storage, "Converting legacy insulin sensitivities from mmol/L to mg/dL")
            sensitivities = InsulinSensitivities(
                units: .mgdL,
                userPreferredUnits: .mgdL,
                sensitivities: read.sensitivities.map {
                    InsulinSensitivityEntry(
                        sensitivity: fileStorage.parseSettingIfMmolL(value: $0.sensitivity),
                        offset: $0.offset,
                        start: $0.start
                    )
                }
            )
        }

        var targets = try read(OpenAPS.Settings.bgTargets, as: BGTargets.self)
        if let read = targets, read.units == .mmolL || read.userPreferredUnits == .mmolL {
            info(.storage, "Converting legacy glucose targets from mmol/L to mg/dL")
            targets = BGTargets(
                units: .mgdL,
                userPreferredUnits: .mgdL,
                targets: read.targets.map {
                    BGTargetEntry(
                        low: fileStorage.parseSettingIfMmolL(value: $0.low),
                        high: fileStorage.parseSettingIfMmolL(value: $0.high),
                        start: $0.start,
                        offset: $0.offset
                    )
                }
            )
        }

        let settings = fallback.replacing(
            basalProfile: try read(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self),
            carbRatios: try read(OpenAPS.Settings.carbRatios, as: CarbRatios.self),
            insulinSensitivities: sensitivities,
            bgTargets: targets
        )
        // In time order, as Core Data returns them; otherwise a file with entries out of order never reads back as stored.
        return TrioTherapyProfile(
            name: settings.name,
            basal: settings.basal.sorted { $0.seconds < $1.seconds },
            carbRatio: settings.carbRatio.sorted { $0.seconds < $1.seconds },
            sensitivity: settings.sensitivity.sorted { $0.seconds < $1.seconds },
            target: settings.target.sorted { $0.seconds < $1.seconds }
        )
    }
}
