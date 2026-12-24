import Foundation

enum LegacyTherapySettingsImportError: Error, LocalizedError, Equatable {
    case unreadableFile(String)
    case invalidFile(String)
    case notStoredAsRead

    /// For the user: names the schedule in plain words. The file's path goes to the log where the error is thrown.
    var errorDescription: String? {
        switch self {
        case let .unreadableFile(name):
            return String(localized: "Your saved \(Self.scheduleName(forFile: name)) could not be read.")
        case let .invalidFile(name):
            return String(localized: "Your saved \(Self.scheduleName(forFile: name)) are not valid.")
        case .notStoredAsRead:
            return String(localized: "The therapy settings could not be saved correctly.")
        }
    }

    static func scheduleName(forFile name: String) -> String {
        switch name {
        case OpenAPS.Settings.basalProfile: return String(localized: "basal rates")
        case OpenAPS.Settings.carbRatios: return String(localized: "carb ratios")
        case OpenAPS.Settings.insulinSensitivities: return String(localized: "insulin sensitivities")
        case OpenAPS.Settings.bgTargets: return String(localized: "glucose targets")
        default: return String(localized: "therapy settings")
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

/// The settings files that earlier versions read the therapy settings in use from: the basal rates, carb ratios, insulin
/// sensitivities and glucose targets. This version reads them from Core Data. Every store of the active profile's values
/// writes the files as well, so that a downgrade to an earlier version finds the settings in use rather than falling back
/// to the bundled defaults.
enum TherapySettingsFiles {
    static let names = [
        OpenAPS.Settings.basalProfile,
        OpenAPS.Settings.carbRatios,
        OpenAPS.Settings.insulinSensitivities,
        OpenAPS.Settings.bgTargets
    ]

    /// The settings as the files in `present` hold them, glucose values in mg/dL, entries in time order. A file not in
    /// `present` takes `fallback`'s values. Throws when a file in `present` cannot be read or does not hold valid settings.
    static func read(
        from fileStorage: FileStorage,
        present: Set<String>,
        fallback: TrioTherapyProfile
    ) throws -> TrioTherapyProfile {
        func read<Value: JSON>(_ name: String, as type: Value.Type) throws -> Value? {
            guard present.contains(name) else { return nil }
            guard fileStorage.retrieveRaw(name) != nil else {
                warning(.storage, "Therapy settings file \(name) is there but could not be read")
                throw LegacyTherapySettingsImportError.unreadableFile(name)
            }
            guard let value = fileStorage.retrieve(name, as: type) else {
                warning(.storage, "Therapy settings file \(name) does not hold valid therapy settings")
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

        return sortedByTime(fallback.replacing(
            basalProfile: try read(OpenAPS.Settings.basalProfile, as: [BasalProfileEntry].self),
            carbRatios: try read(OpenAPS.Settings.carbRatios, as: CarbRatios.self),
            insulinSensitivities: sensitivities,
            bgTargets: targets
        ))
    }

    /// True when `read` takes the file: it can be read and holds valid settings of its kind.
    static func isReadable(_ name: String, in fileStorage: FileStorage) -> Bool {
        guard fileStorage.retrieveRaw(name) != nil else { return false }
        switch name {
        case OpenAPS.Settings.basalProfile: return fileStorage.retrieve(name, as: [BasalProfileEntry].self) != nil
        case OpenAPS.Settings.carbRatios: return fileStorage.retrieve(name, as: CarbRatios.self) != nil
        case OpenAPS.Settings.insulinSensitivities: return fileStorage.retrieve(name, as: InsulinSensitivities.self) != nil
        case OpenAPS.Settings.bgTargets: return fileStorage.retrieve(name, as: BGTargets.self) != nil
        default: return false
        }
    }

    /// Writes all four files from `settings`, glucose values in mg/dL, and reads them back. Throws
    /// `settingsFilesNotWritten` when they do not read back as `settings`; the files may then be partly written.
    static func write(_ settings: TrioTherapyProfile, to fileStorage: FileStorage) throws {
        fileStorage.save(settings.basalProfileEntries, as: OpenAPS.Settings.basalProfile)
        fileStorage.save(settings.carbRatios, as: OpenAPS.Settings.carbRatios)
        fileStorage.save(settings.insulinSensitivities, as: OpenAPS.Settings.insulinSensitivities)
        fileStorage.save(settings.bgTargets, as: OpenAPS.Settings.bgTargets)

        let readBack: TrioTherapyProfile
        do {
            readBack = try read(from: fileStorage, present: Set(names), fallback: settings)
        } catch {
            warning(.storage, "The therapy settings files could not be read back after they were written", error: error)
            throw TherapyProfileStorageError.settingsFilesNotWritten
        }
        guard sameValues(readBack, settings) else {
            warning(.storage, "The therapy settings files did not read back as they were written")
            throw TherapyProfileStorageError.settingsFilesNotWritten
        }
    }

    /// The files' contents as they are, to put back with `restore` when a store fails after the files were written.
    /// Nil for a file that is not there. A file that is there but cannot be read is left out, so it is not restored.
    static func snapshot(of fileStorage: FileStorage) -> [String: RawJSON?] {
        var snapshot: [String: RawJSON?] = [:]
        for name in names {
            if !fileStorage.exists(name) {
                snapshot[name] = .some(nil)
            } else if let contents = fileStorage.retrieveRaw(name) {
                snapshot[name] = .some(contents)
            }
        }
        return snapshot
    }

    static func restore(_ snapshot: [String: RawJSON?], to fileStorage: FileStorage) {
        for (name, contents) in snapshot {
            if let contents {
                fileStorage.save(contents, as: name)
            } else if fileStorage.exists(name) {
                fileStorage.remove(name)
            }
        }
    }

    /// True when `a` and `b` have the same schedules at the precision the files keep: a file holds each value as a JSON
    /// number read as a Double, so a value with more digits, as a division can give, does not read back digit for digit.
    static func sameValues(_ a: TrioTherapyProfile, _ b: TrioTherapyProfile) -> Bool {
        let tolerance = Decimal(sign: .plus, exponent: -9, significand: 1)
        func same(_ x: Decimal, _ y: Decimal) -> Bool { abs(x - y) < tolerance }
        func same(_ x: [TherapyScheduleEntry], _ y: [TherapyScheduleEntry]) -> Bool {
            x.count == y.count && zip(x, y).allSatisfy { $0.seconds == $1.seconds && same($0.value, $1.value) }
        }
        let a = sortedByTime(a), b = sortedByTime(b)
        return same(a.basal, b.basal) && same(a.carbRatio, b.carbRatio) && same(a.sensitivity, b.sensitivity) &&
            a.target.count == b.target.count &&
            zip(a.target, b.target).allSatisfy { $0.seconds == $1.seconds && same($0.low, $1.low) }
    }

    /// In time order, as Core Data returns them; otherwise a file with entries out of order never reads back as stored.
    static func sortedByTime(_ settings: TrioTherapyProfile) -> TrioTherapyProfile {
        TrioTherapyProfile(
            name: settings.name,
            basal: settings.basal.sorted { $0.seconds < $1.seconds },
            carbRatio: settings.carbRatio.sorted { $0.seconds < $1.seconds },
            sensitivity: settings.sensitivity.sorted { $0.seconds < $1.seconds },
            target: settings.target.sorted { $0.seconds < $1.seconds }
        )
    }
}

/// Earlier versions kept the basal rates, carb ratios, insulin sensitivities and glucose targets in use only in the
/// settings files. This takes them over as the active profile's values in Core Data, which the therapy settings in use
/// are read from. The files stay in place: they are what an earlier version reads after a downgrade.
struct LegacyTherapySettingsImporter {
    static let files = TherapySettingsFiles.names

    let fileStorage: FileStorage
    let profileStorage: TherapyProfileStorage
    var now: () -> Date = { Date() }

    /// `settings/basal_profile.json` becomes `settings/basal_profile.failed.json`.
    static func failedName(_ name: String) -> String {
        name.hasSuffix(".json") ? String(name.dropLast(".json".count)) + ".failed.json" : name + ".failed"
    }

    /// With the active profile's values stored, a settings file that cannot be read or does not hold valid settings is
    /// only a broken copy of them: it is moved to its failed name, and `importIfNeeded` writes it again from the stored
    /// values. Without stored values the files are the only source, so they stay and the import fails.
    func setAsideBrokenFiles() async throws {
        guard try await profileStorage.fetchProfiles().activeProfileValues != nil else { return }
        for name in Self.files where fileStorage.exists(name) && !TherapySettingsFiles.isReadable(name, in: fileStorage) {
            let failedName = Self.failedName(name)
            if fileStorage.exists(failedName) {
                fileStorage.remove(failedName)
            }
            fileStorage.rename(name, to: failedName)
            warning(.storage, "Therapy settings file \(name) could not be read and is written again from the stored values")
        }
    }

    /// True when settings files are there whose values are not the stored active profile's: after an upgrade from an
    /// earlier version, or when an earlier version changed them after a downgrade. The user confirms such values before
    /// they are stored. Throws as `importIfNeeded` does when a file cannot be read.
    /// Files that hold the values of another stored profile need no confirmation: a profile switch wrote them and was
    /// interrupted before the profiles were stored. `importIfNeeded` completes that switch.
    func needsConfirmation() async throws -> Bool {
        let present = Self.files.filter { fileStorage.exists($0) }
        guard !present.isEmpty else { return false }
        let stored = try await profileStorage.fetchProfiles()
        let read = try TherapySettingsFiles.read(from: fileStorage, present: Set(present), fallback: stored.liveSettings)
        guard let storedValues = stored.activeProfileValues else { return true }
        if TherapySettingsFiles.sameValues(storedValues, read) { return false }
        return !stored.inactiveProfiles.contains { TherapySettingsFiles.sameValues($0, read) }
    }

    /// Returns true when settings files were there whose values had to be stored. The files stay in place, and every
    /// file that was missing is written from the stored values, so that all four hold the settings in use. When none is
    /// there but the active profile's values are stored, the files are written from the stored values.
    /// With `confirmed`, the values the user confirmed are stored in place of the ones read, written to the files, and the
    /// block the profiles were under while unconfirmed is lifted with the save.
    @discardableResult func importIfNeeded(confirmed: TrioTherapyProfile? = nil) async throws -> Bool {
        let present = Self.files.filter { fileStorage.exists($0) }
        let stored = try await profileStorage.fetchProfiles()
        guard !present.isEmpty else {
            if let active = stored.activeProfile {
                if rewriteFiles(active) {
                    info(.storage, "Therapy settings files written from the stored active profile")
                }
            } else {
                debug(.storage, "No legacy therapy settings to import")
            }
            return false
        }

        let fromFiles = try TherapySettingsFiles.read(
            from: fileStorage,
            present: Set(present),
            fallback: stored.liveSettings
        )
        // Files that hold the stored values, at the precision the files keep, hold them as stored.
        var read = fromFiles
        if let storedValues = stored.activeProfileValues, TherapySettingsFiles.sameValues(storedValues, fromFiles) {
            read = storedValues
        }

        var imported = stored
        var activeName = stored.activeProfileName ?? TrioTherapyProfile.defaultName
        var switchDate: Date?
        // When the files differ from the values stored with the active profile and equal another stored profile's, a
        // switch wrote the files and stopped before storing the profiles: that profile is active, and the stored values
        // belong to the previously active one.
        if let storedValues = stored.activeProfileValues, !storedValues.hasSameValues(as: read),
           let index = imported.inactiveProfiles.firstIndex(where: { TherapySettingsFiles.sameValues($0, read) })
        {
            let switchedTo = imported.inactiveProfiles.remove(at: index)
            imported.inactiveProfiles.append(storedValues.renamed(activeName))
            activeName = switchedTo.name
            read = switchedTo
            switchDate = now()
            imported.scheduledSwitchesSettledAt = switchDate
            warning(.storage, "A therapy profile switch was interrupted and is completed with the import")
        }
        let live = confirmed ?? read
        imported.activeProfileName = activeName
        imported.activeProfileValues = live.renamed(activeName)

        let storesValues = confirmed != nil || imported != stored
        if confirmed != nil {
            try await profileStorage.storeProfilesLiftingBlock(imported, switchDate: switchDate)
        } else if storesValues {
            try await profileStorage.storeProfiles(imported, switchDate: switchDate, switchTrigger: nil)
        }
        let readBack = try await profileStorage.fetchProfiles()
        guard readBack.activeProfileName == activeName, readBack.activeProfileValues?.hasSameValues(as: live) == true else {
            throw LegacyTherapySettingsImportError.notStoredAsRead
        }

        // A missing file, or one that holds other values than the confirmed ones, is written from the stored values.
        if present.count < Self.files.count || !TherapySettingsFiles.sameValues(fromFiles, live) {
            rewriteFiles(live.renamed(activeName))
        }
        if storesValues {
            info(.storage, "Imported legacy therapy settings from \(present.count) files")
        }
        return storesValues
    }

    /// Writes the settings files from the stored values. Returns false if they could not be written.
    /// The files are only the copy an earlier version reads after a downgrade, the values in use are in Core Data.
    /// So a failed write (e.g. disk full) is logged and does not stop the launch. The next launch writes them again.
    @discardableResult private func rewriteFiles(_ settings: TrioTherapyProfile) -> Bool {
        do {
            try TherapySettingsFiles.write(settings, to: fileStorage)
            return true
        } catch {
            warning(.storage, "Therapy settings files could not be written from the stored values", error: error)
            return false
        }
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
               let fromFile = (try? TherapySettingsFiles.read(from: fileStorage, present: [name], fallback: .bundledDefaults))?[
                   keyPath: entries
               ],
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
    /// lifts the block and writes them to the settings files. Each file that was there is kept under its failed name. The
    /// other stored profiles and the scheduled switches stay as they are. A throw before the save leaves the profiles
    /// blocked and the files as they were.
    func recover(with settings: TrioTherapyProfile) async throws {
        var recovered = try await profileStorage.fetchProfiles()
        let activeName = recovered.activeProfileName ?? TrioTherapyProfile.defaultName
        recovered.activeProfileName = activeName
        recovered.activeProfileValues = settings.renamed(activeName)

        // The save writes the files, so a file that can be read is kept in memory and copied aside once it is saved. One
        // that cannot be read is moved aside now, and moved back if the save fails.
        var contents: [String: RawJSON] = [:]
        var movedAside: [String] = []
        for name in Self.files where fileStorage.exists(name) {
            if let read = fileStorage.retrieveRaw(name) {
                contents[name] = read
            } else {
                let failedName = Self.failedName(name)
                if fileStorage.exists(failedName) {
                    fileStorage.remove(failedName)
                }
                fileStorage.rename(name, to: failedName)
                movedAside.append(name)
            }
        }

        do {
            try await profileStorage.storeProfilesLiftingBlock(recovered)
        } catch {
            for name in movedAside where !fileStorage.exists(name) {
                fileStorage.rename(Self.failedName(name), to: name)
            }
            throw error
        }
        info(.storage, "Therapy settings confirmed after a failed legacy import")

        for (name, read) in contents {
            fileStorage.save(read, as: Self.failedName(name))
        }
        try TherapySettingsFiles.write(settings.renamed(activeName), to: fileStorage)
    }
}
