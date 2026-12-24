import Foundation
import Testing
@testable import Trio

/// The therapy settings in use are written to the settings files as well as Core Data, so that a downgrade to an earlier
/// version finds them. They are read from Core Data; the launch check compares the files with it.
@Suite("Therapy Settings Dual Write Tests", .serialized) struct TherapySettingsDualWriteTests {
    private let sport = TherapyProfileFixtures.profile("Sport", basal: [(0, 0.5)], sens: [(0, 70)], target: [(0, 120, 120)])

    private func fromFiles(_ context: TherapyProfileTestContext) throws -> TrioTherapyProfile {
        try TherapySettingsFiles.read(
            from: context.fileStorage,
            present: Set(TherapySettingsFiles.names),
            fallback: .bundledDefaults
        )
    }

    private func importer(_ context: TherapyProfileTestContext) -> LegacyTherapySettingsImporter {
        LegacyTherapySettingsImporter(fileStorage: context.fileStorage, profileStorage: context.profileStorage)
    }

    @Test("Storing the active profile's values writes all four files with them") func storeWritesFiles() async throws {
        let context = try await TherapyProfileTestContext.make()

        let stored = try #require(try await context.profileStorage.fetchProfiles().activeProfileValues)
        #expect(TherapySettingsFiles.names.allSatisfy { context.fileStorage.exists($0) })
        #expect(try fromFiles(context).hasSameValues(as: stored))
        #expect(try context.profileStorage.requireLiveSettings() == stored)
    }

    @Test("Switching profiles writes the new active profile's values to the files") func switchWritesFiles() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)

        try await context.manager.activate("Sport", expectedFingerprint: nil)

        #expect(try fromFiles(context).hasSameValues(as: sport))
        #expect(try context.profileStorage.requireLiveSettings() == sport)
    }

    @Test("Saving an inactive profile keeps the active values in the files") func inactiveSaveKeepsFiles() async throws {
        let context = try await TherapyProfileTestContext.make()
        let before = try fromFiles(context)

        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)

        #expect(try fromFiles(context).hasSameValues(as: before))
    }

    @Test("Settings in use are read from Core Data; a file an earlier version changed is caught at launch") func readsCoreData(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try #require(try await context.profileStorage.fetchProfiles().activeProfile)
        // As when an earlier version changed the carb ratio after a downgrade.
        context.fileStorage.save(
            CarbRatios(units: .grams, schedule: [CarbRatioEntry(start: "00:00:00", offset: 0, ratio: 7)]),
            as: OpenAPS.Settings.carbRatios
        )

        #expect(try context.profileStorage.requireLiveSettings() == stored)
        // The next launch asks the user to confirm the values from the files before storing them.
        #expect(try await importer(context).needsConfirmation())
    }

    @Test("A missing file does not change the settings in use, and the launch writes it again") func missingFile() async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try #require(try await context.profileStorage.fetchProfiles().activeProfile)
        context.fileStorage.remove(OpenAPS.Settings.basalProfile)

        #expect(try context.profileStorage.requireLiveSettings() == stored)
        #expect(try await !importer(context).needsConfirmation())

        try await importer(context).importIfNeeded()

        #expect(context.fileStorage.exists(OpenAPS.Settings.basalProfile))
        #expect(try fromFiles(context).hasSameValues(as: stored))
    }

    @Test("Without files or stored settings the bundled defaults are in use") func noFilesNoStore() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)

        #expect(context.profileStorage.storedLiveSettings == nil)
        #expect(try context.profileStorage.requireLiveSettings() == TrioTherapyProfile.bundledDefaults)
    }

    @Test("A file that cannot be read stops the launch check, not the settings in use") func unreadableFile() async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try #require(try await context.profileStorage.fetchProfiles().activeProfile)
        context.fileStorage.write(Data([0xFF, 0xFE, 0xFD]), as: OpenAPS.Settings.insulinSensitivities)

        #expect(try context.profileStorage.requireLiveSettings() == stored)
        await #expect(throws: LegacyTherapySettingsImportError.unreadableFile(OpenAPS.Settings.insulinSensitivities)) {
            try await importer(context).needsConfirmation()
        }
    }

    private let unreadableData = Data([0xFF, 0xFE, 0xFD])

    private func failedName(_ name: String) -> String { LegacyTherapySettingsImporter.failedName(name) }

    @Test("Broken files are set aside and written again from the stored values, without blocking") func brokenFilesRewritten(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try await context.profileStorage.fetchProfiles()
        context.fileStorage.write(unreadableData, as: OpenAPS.Settings.insulinSensitivities)
        context.fileStorage.save("{", as: OpenAPS.Settings.carbRatios)

        try await importer(context).setAsideBrokenFiles()
        #expect(try await !importer(context).needsConfirmation())
        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == stored)
        #expect(try fromFiles(context).hasSameValues(as: try #require(stored.activeProfileValues)))
        #expect(context.fileStorage.files[failedName(OpenAPS.Settings.insulinSensitivities)] == unreadableData)
        #expect(context.fileStorage.retrieveRaw(failedName(OpenAPS.Settings.carbRatios)) == "{")
        #expect(!context.fileStorage.exists(failedName(OpenAPS.Settings.basalProfile)))
    }

    @Test("When all four files are broken they are written again from the stored values") func allFilesBroken() async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try await context.profileStorage.fetchProfiles()
        for name in TherapySettingsFiles.names {
            context.fileStorage.write(unreadableData, as: name)
        }

        try await importer(context).setAsideBrokenFiles()
        #expect(try await !importer(context).needsConfirmation())
        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == stored)
        #expect(try fromFiles(context).hasSameValues(as: try #require(stored.activeProfileValues)))
    }

    @Test("A broken file beside one an earlier version changed still asks for confirmation") func brokenBesideChanged() async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try await context.profileStorage.fetchProfiles()
        context.fileStorage.write(unreadableData, as: OpenAPS.Settings.insulinSensitivities)
        context.fileStorage.save(sport.basalProfileEntries, as: OpenAPS.Settings.basalProfile)
        let changedBasal = context.fileStorage.files[OpenAPS.Settings.basalProfile]

        try await importer(context).setAsideBrokenFiles()

        #expect(try await importer(context).needsConfirmation())
        #expect(try await context.profileStorage.fetchProfiles() == stored)
        #expect(context.fileStorage.files[OpenAPS.Settings.basalProfile] == changedBasal)
        #expect(!context.fileStorage.exists(OpenAPS.Settings.insulinSensitivities))
    }

    @Test("Without stored values a broken file stays in place and stops the import") func brokenFileNothingStored() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        context.fileStorage.write(unreadableData, as: OpenAPS.Settings.insulinSensitivities)
        let files = context.fileStorage.files

        try await importer(context).setAsideBrokenFiles()

        #expect(context.fileStorage.files == files)
        await #expect(throws: LegacyTherapySettingsImportError.unreadableFile(OpenAPS.Settings.insulinSensitivities)) {
            try await importer(context).needsConfirmation()
        }
    }

    @Test("While the profiles are blocked the settings in use cannot be read") func blockedThrows() async throws {
        let context = try await TherapyProfileTestContext.make()
        context.profileStorage.blockProfiles(.legacyImportUnconfirmed)

        #expect(throws: TherapyProfileStorageError.legacyImportUnconfirmed) {
            try context.profileStorage.requireLiveSettings()
        }
    }

    @Test("A file that cannot be written again at launch does not block the stored settings") func rewriteFailsAtLaunch(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try await context.profileStorage.fetchProfiles()
        context.fileStorage.remove(OpenAPS.Settings.basalProfile)
        context.fileStorage.failingWrites = [OpenAPS.Settings.basalProfile]

        #expect(try await !importer(context).needsConfirmation())
        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == stored)
        #expect(try context.profileStorage.requireLiveSettings() == stored.activeProfile)
        #expect(!context.fileStorage.exists(OpenAPS.Settings.basalProfile))

        // The next launch writes the file once it can be written
        context.fileStorage.failingWrites = []
        #expect(try await !importer(context).importIfNeeded())
        #expect(context.fileStorage.exists(OpenAPS.Settings.basalProfile))
        #expect(try fromFiles(context).hasSameValues(as: try #require(stored.activeProfileValues)))
    }

    @Test("Without any file, a failed write at launch does not block the stored settings") func writeAllFailsAtLaunch() async throws {
        let context = try await TherapyProfileTestContext.make()
        let stored = try await context.profileStorage.fetchProfiles()
        for name in TherapySettingsFiles.names {
            context.fileStorage.remove(name)
        }
        context.fileStorage.failingWrites = [OpenAPS.Settings.carbRatios]

        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == stored)
        #expect(try context.profileStorage.requireLiveSettings() == stored.activeProfile)
    }

    @Test("A file that cannot be written stops the save and leaves the files and Core Data as they were") func failedWrite(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        let before = try await context.profileStorage.fetchProfiles()
        let filesBefore = context.fileStorage.files
        context.fileStorage.failingWrites = [OpenAPS.Settings.carbRatios]
        var edited = before
        edited.activeProfileValues = TherapyProfileFixtures.profile("Default", basal: [(0, 0.6)], carbratio: [(0, 8)])

        await #expect(throws: TherapyProfileStorageError.settingsFilesNotWritten) {
            try await context.profileStorage.storeProfiles(edited)
        }

        #expect(try await context.profileStorage.fetchProfiles() == before)
        #expect(context.fileStorage.sameContents(as: filesBefore))
        #expect(try context.profileStorage.requireLiveSettings() == before.activeProfile)
    }

    @Test("Values with more digits than the files keep are read as stored") func precision() async throws {
        let third = Decimal(1) / Decimal(3)
        let context = try await TherapyProfileTestContext.make()
        var profiles = try await context.profileStorage.fetchProfiles()
        let values = try #require(profiles.activeProfileValues)
        profiles.activeProfileValues = TrioTherapyProfile(
            name: values.name,
            basal: values.basal,
            carbRatio: [TherapyScheduleEntry(seconds: 0, value: 10 + third)],
            sensitivity: values.sensitivity,
            target: values.target
        )

        try await context.profileStorage.storeProfiles(profiles)

        let stored = try #require(try await context.profileStorage.fetchProfiles().activeProfile)
        #expect(try context.profileStorage.requireLiveSettings() == stored)
        #expect(try await !importer(context).needsConfirmation())
        #expect(try await !importer(context).importIfNeeded())
    }
}
