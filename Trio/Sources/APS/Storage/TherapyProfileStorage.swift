import CoreData
import Foundation
import LoopKit

/// The active profile's values are the therapy settings oref and the app use.
struct StoredTherapyProfiles: Equatable, Sendable {
    /// Nil until the profiles are first stored; Default is active then.
    var activeProfileName: String?
    var inactiveProfiles: [TrioTherapyProfile]
    /// Nil until therapy settings are first stored; the bundled defaults apply then.
    var activeProfileValues: TrioTherapyProfile?
    var scheduledSwitches: [ScheduledProfileSwitch] = []
    /// Occurrences of the scheduled switches up to this instant are done with. Kept with the active profile.
    var scheduledSwitchesSettledAt: Date?

    static let empty = StoredTherapyProfiles(activeProfileName: nil, inactiveProfiles: [])

    /// The active profile under its name, nil until therapy settings are first stored.
    var activeProfile: TrioTherapyProfile? {
        activeProfileValues?.renamed(activeProfileName ?? TrioTherapyProfile.defaultName)
    }

    /// The therapy settings in use: the active profile, or the bundled defaults until therapy settings are first stored.
    var liveSettings: TrioTherapyProfile {
        activeProfile ?? TrioTherapyProfile.bundledDefaults.renamed(activeProfileName ?? TrioTherapyProfile.defaultName)
    }
}

/// A switch to another profile, kept until it is uploaded to Nightscout.
struct TherapyProfileSwitch: Equatable, Sendable {
    enum Trigger: String, Sendable {
        case local
        case remote
        case scheduled
    }

    let name: String
    let date: Date
    var trigger: Trigger?
}

extension TherapyProfileSwitch.Trigger {
    /// The `notes` of the Profile Switch treatment; a local switch has none.
    var nightscoutNote: String? {
        switch self {
        case .local: return nil
        case .remote: return "Remote"
        case .scheduled: return "Scheduled"
        }
    }
}

enum TherapyProfileStorageError: Error, LocalizedError, Equatable {
    case duplicateName
    case valueOutOfRange(String)
    case noActiveProfile
    /// The therapy settings of an earlier version could not be taken over, so the stored ones are not to be used.
    case legacyImportFailed(String)
    /// The therapy settings of an earlier version are read but the user has not confirmed them yet, so neither they nor
    /// the stored ones are to be used.
    case legacyImportUnconfirmed
    case incompleteSettings
    /// The settings files did not read back as written, so neither they nor Core Data were changed.
    case settingsFilesNotWritten

    var errorDescription: String? {
        switch self {
        case .duplicateName:
            return String(localized: "A therapy profile with this name already exists.")
        case let .valueOutOfRange(value):
            return String(localized: "A therapy setting is out of range (\(value)).")
        case .noActiveProfile:
            return String(localized: "No therapy profile is active.")
        case let .legacyImportFailed(cause):
            return String(localized: "Therapy settings could not be imported (\(cause)).")
        case .legacyImportUnconfirmed:
            return String(localized: "The therapy settings of the previous version are not confirmed yet.")
        case .incompleteSettings:
            return String(localized: "The therapy settings are incomplete.")
        case .settingsFilesNotWritten:
            return String(localized: "The therapy settings files could not be written.")
        }
    }
}

protocol TherapyProfileStorage {
    /// The stored profiles, read from Core Data on first use and kept in memory from then on. Every change goes through
    /// this storage, so the copy in memory is current. Safe to call from any thread. Throws when the store cannot be read,
    /// and while the profiles are blocked.
    func storedProfiles() throws -> StoredTherapyProfiles
    /// Calls `handler` when `storedProfiles` reads the store after a read of it failed. Readers got the bundled defaults
    /// for display in between, so they have to be told that the stored values are there now.
    func onReadableAgain(_ handler: @escaping @Sendable() -> Void)
    /// Makes `storedProfiles` and every change throw `error` until the app restarts.
    func blockProfiles(_ error: TherapyProfileStorageError)
    /// What the profiles are blocked by, nil when they are not blocked.
    var blockedBy: TherapyProfileStorageError? { get }
    /// The way out of blocked profiles: stores `profiles` as `storeProfiles` does and lifts the block once they are saved.
    /// Throws `incompleteSettings` without changing anything when the active profile lacks one of its four schedules.
    func storeProfilesLiftingBlock(_ profiles: StoredTherapyProfiles, switchDate: Date?) async throws
    /// Reads the profiles from Core Data.
    func fetchProfiles() async throws -> StoredTherapyProfiles
    /// Replaces every stored profile and scheduled switch in one save. With `switchDate`, the same save records that
    /// `profiles.activeProfileName` became active then. Throws without changing anything when two profiles have the same
    /// name ignoring case, a value is out of range, or there is no active profile for the active values, the scheduled
    /// switches or the settled instant.
    func storeProfiles(
        _ profiles: StoredTherapyProfiles,
        switchDate: Date?,
        switchTrigger: TherapyProfileSwitch.Trigger?
    ) async throws
    /// Stores only the settled instant of the scheduled switches. Throws `noActiveProfile` before the profiles are stored.
    func settleScheduledSwitches(at date: Date) async throws
    /// True when the stored profiles or scheduled switches changed after they were last uploaded to Nightscout.
    func profilesNotYetUploaded() async throws -> Bool
    /// Marks the stored profiles and scheduled switches uploaded, unless they changed from `profiles` since.
    func markProfilesUploaded(_ profiles: StoredTherapyProfiles) async throws
    /// Profile switches not yet uploaded to Nightscout, oldest first.
    func profileSwitchesNotYetUploaded() async throws -> [TherapyProfileSwitch]
    func markSwitchUploaded(_ profileSwitch: TherapyProfileSwitch) async throws
}

extension TherapyProfileStorage {
    func storeProfiles(_ profiles: StoredTherapyProfiles) async throws {
        try await storeProfiles(profiles, switchDate: nil, switchTrigger: nil)
    }

    func storeProfilesLiftingBlock(_ profiles: StoredTherapyProfiles) async throws {
        try await storeProfilesLiftingBlock(profiles, switchDate: nil)
    }

    /// The therapy settings oref doses with. Throws rather than fall back to other values when they cannot be read.
    func requireLiveSettings() throws -> TrioTherapyProfile {
        try storedProfiles().liveSettings
    }

    /// The therapy settings for display. The bundled defaults when the stored ones cannot be read, which is logged
    /// where it starts rather than on every read.
    var liveSettings: TrioTherapyProfile {
        do {
            return try requireLiveSettings()
        } catch {
            return TrioTherapyProfile.bundledDefaults
        }
    }

    /// Nil until therapy settings are first stored, and when they cannot be read.
    var storedLiveSettings: TrioTherapyProfile? {
        (try? storedProfiles())?.activeProfile
    }

    /// The basal schedule a pump is set up with. Throws rather than hand the pump other rates than the ones in use when
    /// the therapy settings cannot be read, and `incompleteSettings` when they hold no basal rates.
    func requireBasalRateSchedule() throws -> BasalRateSchedule {
        let items = try requireLiveSettings().basalProfileEntries.map {
            RepeatingScheduleValue(
                startTime: TimeInterval($0.minutes * 60),
                value: Double($0.rate).roundedDouble(toPlaces: 3)
            )
        }
        guard let schedule = BasalRateSchedule(dailyItems: items) else {
            throw TherapyProfileStorageError.incompleteSettings
        }
        return schedule
    }
}

final class BaseTherapyProfileStorage: TherapyProfileStorage {
    /// One context for all operations, so each replace of the stored profiles runs in order with every other read and write.
    private let context: NSManagedObjectContext
    /// The settings files every store of the active profile's values writes as well as Core Data, so that a downgrade to
    /// an earlier version, which reads them, finds the settings in use. Nothing reads the settings in use from them; the
    /// launch check compares them with Core Data. Without it, only Core Data is written.
    private let fileStorage: FileStorage?
    private let lock = NSLock()
    private var cachedProfiles: StoredTherapyProfiles?
    private var blockedError: TherapyProfileStorageError?
    private var readFailed = false
    private var readableAgainHandler: (@Sendable() -> Void)?

    var blockedBy: TherapyProfileStorageError? { lock.withLock { blockedError } }

    init(contextProvider: (() -> NSManagedObjectContext)? = nil, fileStorage: FileStorage? = nil) {
        context = contextProvider?() ?? CoreDataStack.shared.newTaskContext()
        context.name = "therapyProfileStorage"
        self.fileStorage = fileStorage
    }

    func storedProfiles() throws -> StoredTherapyProfiles {
        let (cached, blockedBy) = lock.withLock { (cachedProfiles, blockedError) }
        if let blockedBy { throw blockedBy }
        if let cached { return cached }
        // Runs after the changes already queued on the context, so the result is current.
        let fetched: StoredTherapyProfiles
        do {
            fetched = try context.performAndWait { [context] in try Self.fetch(in: context) }
        } catch {
            let firstFailure = lock.withLock { () -> Bool in
                defer { readFailed = true }
                return !readFailed
            }
            if firstFailure {
                warning(.storage, "Therapy profiles could not be read, displays use the defaults", error: error)
            }
            throw error
        }
        let (profiles, readableAgain) = lock.withLock { () -> (StoredTherapyProfiles, (@Sendable() -> Void)?) in
            let handler = readFailed ? readableAgainHandler : nil
            readFailed = false
            if let cachedProfiles { return (cachedProfiles, handler) }
            cachedProfiles = fetched
            return (fetched, handler)
        }
        readableAgain?()
        return profiles
    }

    func onReadableAgain(_ handler: @escaping @Sendable() -> Void) {
        lock.withLock { readableAgainHandler = handler }
    }

    func blockProfiles(_ error: TherapyProfileStorageError) {
        lock.withLock { blockedError = error }
    }

    private func checkNotBlocked() throws {
        if let blockedBy { throw blockedBy }
    }

    func fetchProfiles() async throws -> StoredTherapyProfiles {
        try await context.perform { [context] in try Self.fetch(in: context) }
    }

    private static func fetch(in context: NSManagedObjectContext) throws -> StoredTherapyProfiles {
        profiles(
            in: try context.fetch(TherapyProfileStored.fetchRequest()),
            switches: try context.fetch(ScheduledProfileSwitchStored.fetchRequest())
        )
    }

    private static func profiles(
        in rows: [TherapyProfileStored],
        switches: [ScheduledProfileSwitchStored]
    ) -> StoredTherapyProfiles {
        let activeRow = rows.first(where: \.isActive)
        return StoredTherapyProfiles(
            activeProfileName: activeRow?.name,
            inactiveProfiles: rows.filter { !$0.isActive }.compactMap(\.therapyProfile).sorted { $0.name < $1.name },
            activeProfileValues: (activeRow?.entries?.count ?? 0) > 0 ? activeRow?.therapyProfile : nil,
            scheduledSwitches: switches.compactMap(\.scheduledProfileSwitch).sortedByWeek,
            scheduledSwitchesSettledAt: activeRow?.scheduledSwitchesSettledAt
        )
    }

    func storeProfiles(
        _ profiles: StoredTherapyProfiles,
        switchDate: Date?,
        switchTrigger: TherapyProfileSwitch.Trigger?
    ) async throws {
        try await store(profiles, switchDate: switchDate, switchTrigger: switchTrigger, liftingBlock: false)
    }

    func storeProfilesLiftingBlock(_ profiles: StoredTherapyProfiles, switchDate: Date?) async throws {
        try await store(profiles, switchDate: switchDate, switchTrigger: nil, liftingBlock: true)
    }

    private func store(
        _ profiles: StoredTherapyProfiles,
        switchDate: Date?,
        switchTrigger: TherapyProfileSwitch.Trigger?,
        liftingBlock: Bool
    ) async throws {
        do {
            if liftingBlock {
                guard let values = profiles.activeProfileValues, !values.basal.isEmpty, !values.carbRatio.isEmpty,
                      !values.sensitivity.isEmpty, !values.target.isEmpty
                else { throw TherapyProfileStorageError.incompleteSettings }
            } else {
                try checkNotBlocked()
            }
            try Self.validate(profiles)
        } catch {
            warning(.storage, "Therapy profiles not saved", error: error)
            throw error
        }
        try await context.perform { [context, lock, fileStorage] in
            // The files are written first, on the context's queue so that stores run one at a time, and put back as they
            // were when the save fails, so that they and Core Data hold the same values.
            var filesSnapshot: [String: RawJSON?]?
            do {
                if let fileStorage, let activeProfileName = profiles.activeProfileName,
                   let values = profiles.activeProfileValues
                {
                    filesSnapshot = TherapySettingsFiles.snapshot(of: fileStorage)
                    try TherapySettingsFiles.write(values.renamed(activeProfileName), to: fileStorage)
                }
                for row in try context.fetch(TherapyProfileStored.fetchRequest()) {
                    context.delete(row)
                }
                for row in try context.fetch(ScheduledProfileSwitchStored.fetchRequest()) {
                    context.delete(row)
                }
                if let activeProfileName = profiles.activeProfileName {
                    let row = profiles.activeProfileValues.map {
                        TherapyProfileStored.insert($0.renamed(activeProfileName), into: context)
                    } ?? TherapyProfileStored(context: context)
                    row.name = activeProfileName
                    row.isActive = true
                    row.scheduledSwitchesSettledAt = profiles.scheduledSwitchesSettledAt
                    if let switchDate {
                        let profileSwitch = TherapyProfileSwitchStored(context: context)
                        profileSwitch.name = activeProfileName
                        profileSwitch.date = switchDate
                        profileSwitch.trigger = switchTrigger?.rawValue
                    }
                }
                for profile in profiles.inactiveProfiles {
                    TherapyProfileStored.insert(profile, into: context)
                }
                for entry in profiles.scheduledSwitches {
                    ScheduledProfileSwitchStored.insert(entry, into: context)
                }
                // As a fetch returns them, so the copy in memory equals the next launch's. Fetched before the save, with
                // the pending changes, so that nothing can fail once the profiles are saved.
                let stored = try Self.fetch(in: context)
                try context.save()
                lock.withLock {
                    self.cachedProfiles = stored
                    // The caller of a store notifies the observers itself.
                    self.readFailed = false
                    if liftingBlock { self.blockedError = nil }
                }
            } catch {
                context.rollback()
                if let fileStorage, let filesSnapshot {
                    TherapySettingsFiles.restore(filesSnapshot, to: fileStorage)
                }
                warning(.storage, "Saving therapy profiles failed", error: error)
                throw error
            }
        }
    }

    func settleScheduledSwitches(at date: Date) async throws {
        try checkNotBlocked()
        try await context.perform { [context, lock] in
            do {
                let request = TherapyProfileStored.fetchRequest()
                request.predicate = NSPredicate(format: "isActive == %@", true as NSNumber)
                let rows = try context.fetch(request)
                guard !rows.isEmpty else { throw TherapyProfileStorageError.noActiveProfile }
                rows.forEach { $0.scheduledSwitchesSettledAt = date }
                try context.save()
                lock.withLock { self.cachedProfiles?.scheduledSwitchesSettledAt = date }
            } catch {
                context.rollback()
                warning(.storage, "Saving the settled instant of the scheduled profile switches failed", error: error)
                throw error
            }
        }
    }

    func profilesNotYetUploaded() async throws -> Bool {
        try await context.perform { [context] in
            let predicate = NSPredicate(format: "isUploadedToNS == %@", false as NSNumber)
            let profiles = TherapyProfileStored.fetchRequest()
            profiles.predicate = predicate
            let switches = ScheduledProfileSwitchStored.fetchRequest()
            switches.predicate = predicate
            return try context.count(for: profiles) > 0 || context.count(for: switches) > 0
        }
    }

    /// The settled instant is not part of the profile document, so it is not compared.
    func markProfilesUploaded(_ profiles: StoredTherapyProfiles) async throws {
        try await context.perform { [context] in
            let rows = try context.fetch(TherapyProfileStored.fetchRequest())
            let switches = try context.fetch(ScheduledProfileSwitchStored.fetchRequest())
            var uploaded = profiles
            uploaded.inactiveProfiles.sort { $0.name < $1.name }
            uploaded.scheduledSwitches = uploaded.scheduledSwitches.sortedByWeek
            var current = Self.profiles(in: rows, switches: switches)
            current.scheduledSwitchesSettledAt = uploaded.scheduledSwitchesSettledAt
            guard current == uploaded else { return }
            rows.forEach { $0.isUploadedToNS = true }
            switches.forEach { $0.isUploadedToNS = true }
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    func profileSwitchesNotYetUploaded() async throws -> [TherapyProfileSwitch] {
        try await context.perform { [context] in
            let request = TherapyProfileSwitchStored.fetchRequest()
            request.predicate = NSPredicate(format: "isUploadedToNS == %@", false as NSNumber)
            request.sortDescriptors = [NSSortDescriptor(keyPath: \TherapyProfileSwitchStored.date, ascending: true)]
            return try context.fetch(request).compactMap { row in
                guard let name = row.name, let date = row.date else { return nil }
                return TherapyProfileSwitch(
                    name: name,
                    date: date,
                    trigger: row.trigger.flatMap(TherapyProfileSwitch.Trigger.init)
                )
            }
        }
    }

    func markSwitchUploaded(_ profileSwitch: TherapyProfileSwitch) async throws {
        try await context.perform { [context] in
            let request = TherapyProfileSwitchStored.fetchRequest()
            request.predicate = NSPredicate(
                format: "name == %@ AND date == %@",
                profileSwitch.name,
                profileSwitch.date as NSDate
            )
            try context.fetch(request).forEach { $0.isUploadedToNS = true }
            do {
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    private static func validate(_ profiles: StoredTherapyProfiles) throws {
        let hasActiveProfileState = profiles.activeProfileValues != nil || !profiles.scheduledSwitches.isEmpty ||
            profiles.scheduledSwitchesSettledAt != nil
        if profiles.activeProfileName == nil, hasActiveProfileState {
            throw TherapyProfileStorageError.noActiveProfile
        }

        var names = Set<String>()
        for name in profiles.inactiveProfiles.map(\.name) + [profiles.activeProfileName].compactMap({ $0 }) {
            guard names.insert(name.folding(options: .caseInsensitive, locale: nil)).inserted else {
                throw TherapyProfileStorageError.duplicateName
            }
        }

        let day = 0 ..< 24 * 3600
        for profile in profiles.inactiveProfiles + [profiles.activeProfileValues].compactMap({ $0 }) {
            let offsets = (profile.basal + profile.carbRatio + profile.sensitivity).map(\.seconds) + profile.target.map(\.seconds)
            if let offset = offsets.first(where: { !day.contains($0) }) {
                throw TherapyProfileStorageError.valueOutOfRange("schedule offset \(offset)")
            }
            // Two entries with the same start time have no defined order when read back
            let schedules = [profile.basal, profile.carbRatio, profile.sensitivity].map { $0.map(\.seconds) } +
                [profile.target.map(\.seconds)]
            for starts in schedules {
                var seen = Set<Int>()
                if let duplicate = starts.first(where: { !seen.insert($0).inserted }) {
                    throw TherapyProfileStorageError.valueOutOfRange("duplicate start time \(duplicate)")
                }
            }
        }
        for entry in profiles.scheduledSwitches {
            guard (1 ... 7).contains(entry.weekday) else {
                throw TherapyProfileStorageError.valueOutOfRange("weekday \(entry.weekday)")
            }
            guard day.contains(entry.time), entry.time % 60 == 0 else {
                throw TherapyProfileStorageError.valueOutOfRange("time \(entry.time)")
            }
        }
    }
}
