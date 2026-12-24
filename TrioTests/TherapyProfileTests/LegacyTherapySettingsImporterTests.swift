import Foundation
import LoopKit
import Testing
@testable import Trio

@Suite("Legacy Therapy Settings Importer Tests", .serialized) struct LegacyTherapySettingsImporterTests {
    private let sport = TherapyProfileFixtures.profile("Sport", basal: [(0, 0.5)], sens: [(0, 70)], target: [(0, 120, 120)])
    private let importDate = Date(timeIntervalSince1970: 1_800_000_500)

    /// Settings files as earlier versions wrote them.
    private enum LegacyFiles {
        static let basal = """
        [
          {"start": "00:00:00", "minutes": 0, "rate": 0.85},
          {"start": "06:00:00", "minutes": 360, "rate": 1.05},
          {"start": "22:30:00", "minutes": 1350, "rate": 0.7}
        ]
        """
        static let carbRatios = """
        {"units": "grams", "schedule": [
          {"start": "00:00:00", "offset": 0, "ratio": 7.5},
          {"start": "11:00:00", "offset": 660, "ratio": 12}
        ]}
        """
        static let sensitivities = """
        {"units": "mg/dL", "user_preferred_units": "mg/dL", "sensitivities": [
          {"sensitivity": 42.5, "offset": 0, "start": "00:00:00"},
          {"sensitivity": 55, "offset": 480, "start": "08:00:00"}
        ]}
        """
        static let targets = """
        {"units": "mg/dL", "user_preferred_units": "mg/dL", "targets": [
          {"low": 100, "high": 100, "start": "00:00:00", "offset": 0},
          {"low": 110, "high": 110, "start": "21:00:00", "offset": 1260}
        ]}
        """
        static let sensitivitiesMmol = """
        {"units": "mmol/L", "user_preferred_units": "mmol/L", "sensitivities": [
          {"sensitivity": 2.5, "offset": 0, "start": "00:00:00"},
          {"sensitivity": 3, "offset": 480, "start": "08:00:00"}
        ]}
        """
        static let targetsMmol = """
        {"units": "mmol/L", "user_preferred_units": "mmol/L", "targets": [
          {"low": 5.5, "high": 5.5, "start": "00:00:00", "offset": 0},
          {"low": 6, "high": 6, "start": "21:00:00", "offset": 1260}
        ]}
        """
    }

    private func write(
        _ fileStorage: InMemoryFileStorage,
        basal: String? = LegacyFiles.basal,
        carbRatios: String? = LegacyFiles.carbRatios,
        sensitivities: String? = LegacyFiles.sensitivities,
        targets: String? = LegacyFiles.targets
    ) {
        if let basal { fileStorage.save(basal, as: OpenAPS.Settings.basalProfile) }
        if let carbRatios { fileStorage.save(carbRatios, as: OpenAPS.Settings.carbRatios) }
        if let sensitivities { fileStorage.save(sensitivities, as: OpenAPS.Settings.insulinSensitivities) }
        if let targets { fileStorage.save(targets, as: OpenAPS.Settings.bgTargets) }
    }

    /// Writes the files a version before this one kept for `profile`.
    private func write(_ fileStorage: InMemoryFileStorage, _ profile: TrioTherapyProfile) {
        fileStorage.save(profile.basalProfileEntries, as: OpenAPS.Settings.basalProfile)
        fileStorage.save(profile.carbRatios, as: OpenAPS.Settings.carbRatios)
        fileStorage.save(profile.insulinSensitivities, as: OpenAPS.Settings.insulinSensitivities)
        fileStorage.save(profile.bgTargets, as: OpenAPS.Settings.bgTargets)
    }

    private func importer(_ context: TherapyProfileTestContext) -> LegacyTherapySettingsImporter {
        let importDate = importDate
        return LegacyTherapySettingsImporter(
            fileStorage: context.fileStorage,
            profileStorage: context.profileStorage,
            now: { importDate }
        )
    }

    /// The therapy settings files; other services keep their own files in the same storage.
    private func therapyFiles(_ context: TherapyProfileTestContext) -> [String: Data] {
        context.fileStorage.files.filter { settingsFiles.contains($0.key) }
    }

    private func remainingFiles(_ context: TherapyProfileTestContext) -> Set<String> {
        Set(therapyFiles(context).keys)
    }

    /// Not valid UTF-8, so the file storage cannot read it as text.
    private let unreadableData = Data([0xFF, 0xFE, 0xFD])

    private let settingsFiles = Set(LegacyTherapySettingsImporter.files)

    @Test("The settings files are the four an earlier version reads") func fileNames() {
        #expect(Set(LegacyTherapySettingsImporter.files) == [
            "settings/basal_profile.json",
            "settings/carb_ratios.json",
            "settings/insulin_sensitivities.json",
            "settings/bg_targets.json"
        ])
    }

    @Test("Settings files become the Default profile's values and stay in place") func importsFiles() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)

        #expect(try await importer(context).importIfNeeded())

        let stored = try await context.profileStorage.fetchProfiles()
        #expect(stored.activeProfileName == "Default")
        #expect(stored.inactiveProfiles.isEmpty)
        let live = try context.profileStorage.requireLiveSettings()
        #expect(live.basal.map(\.seconds) == [0, 21600, 81000])
        #expect(live.basal.map(\.value) == [0.85, 1.05, 0.7].map(TherapyProfileFixtures.decimal))
        #expect(live.carbRatio.map(\.value) == [TherapyProfileFixtures.decimal(7.5), 12])
        #expect(live.sensitivity.map(\.value) == [TherapyProfileFixtures.decimal(42.5), 55])
        #expect(live.target.map(\.low) == [100, 110])
        #expect(remainingFiles(context) == settingsFiles)
        #expect(try await context.profileStorage.profileSwitchesNotYetUploaded().isEmpty)
        #expect(try context.relaunched().profileStorage.requireLiveSettings() == live)

        // The next launch finds the files holding the stored values and leaves them alone.
        #expect(try await !importer(context).importIfNeeded())
        #expect(try await context.profileStorage.fetchProfiles() == stored)
    }

    @Test("A file with entries out of time order is imported in time order") func unsortedFile() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(
            context.fileStorage,
            basal: """
            [
              {"start": "06:00:00", "minutes": 360, "rate": 1.05},
              {"start": "22:30:00", "minutes": 1350, "rate": 0.7},
              {"start": "00:00:00", "minutes": 0, "rate": 0.85}
            ]
            """,
            targets: """
            {"units": "mg/dL", "user_preferred_units": "mg/dL", "targets": [
              {"low": 110, "high": 110, "start": "21:00:00", "offset": 1260},
              {"low": 100, "high": 100, "start": "00:00:00", "offset": 0}
            ]}
            """
        )

        #expect(try await importer(context).importIfNeeded())

        let live = try context.profileStorage.requireLiveSettings()
        #expect(live.basal.map(\.seconds) == [0, 21600, 81000])
        #expect(live.basal.map(\.value) == [0.85, 1.05, 0.7].map(TherapyProfileFixtures.decimal))
        #expect(live.target.map(\.low) == [100, 110])
        #expect(remainingFiles(context) == settingsFiles)
        #expect(try context.relaunched().profileStorage.requireLiveSettings() == live)
    }

    @Test("oref gets the same schedules from Core Data as it got from the settings files") func sameOrefInputs() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        let basalBefore = try JSONBridge.basalProfile(from: LegacyFiles.basal)
        let carbRatiosBefore = try JSONBridge.carbRatios(from: LegacyFiles.carbRatios)
        let sensitivitiesBefore = try JSONBridge.insulinSensitivities(from: LegacyFiles.sensitivities)
        let targetsBefore = try JSONBridge.bgTargets(from: LegacyFiles.targets)

        try await importer(context).importIfNeeded()
        // As oref reads them after a launch.
        let after = try context.relaunched().profileStorage.requireLiveSettings()

        #expect(after.basalProfileEntries == basalBefore)
        #expect(after.carbRatios.units == carbRatiosBefore.units)
        #expect(after.carbRatios.schedule.map(\.start) == carbRatiosBefore.schedule.map(\.start))
        #expect(after.carbRatios.schedule.map(\.offset) == carbRatiosBefore.schedule.map(\.offset))
        #expect(after.carbRatios.schedule.map(\.ratio) == carbRatiosBefore.schedule.map(\.ratio))
        #expect(after.insulinSensitivities.units == sensitivitiesBefore.units)
        #expect(after.insulinSensitivities.userPreferredUnits == sensitivitiesBefore.userPreferredUnits)
        #expect(after.insulinSensitivities.sensitivities.map(\.start) == sensitivitiesBefore.sensitivities.map(\.start))
        #expect(after.insulinSensitivities.sensitivities.map(\.offset) == sensitivitiesBefore.sensitivities.map(\.offset))
        #expect(
            after.insulinSensitivities.sensitivities.map(\.sensitivity) == sensitivitiesBefore.sensitivities.map(\.sensitivity)
        )
        #expect(after.bgTargets.units == targetsBefore.units)
        #expect(after.bgTargets.userPreferredUnits == targetsBefore.userPreferredUnits)
        #expect(after.bgTargets.targets.map(\.start) == targetsBefore.targets.map(\.start))
        #expect(after.bgTargets.targets.map(\.offset) == targetsBefore.targets.map(\.offset))
        #expect(after.bgTargets.targets.map(\.low) == targetsBefore.targets.map(\.low))
        #expect(after.bgTargets.targets.map(\.high) == targetsBefore.targets.map(\.high))
    }

    @Test("Basal rates are kept at three decimal places and a target's high value is its low value") func normalizes() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(
            context.fileStorage,
            basal: #"[{"start": "00:00:00", "minutes": 0, "rate": 0.07000000000000001}]"#,
            targets: """
            {"units": "mg/dL", "user_preferred_units": "mg/dL", "targets": [
              {"low": 100, "high": 120, "start": "00:00:00", "offset": 0}
            ]}
            """
        )

        try await importer(context).importIfNeeded()

        let live = try context.profileStorage.requireLiveSettings()
        #expect(live.basal.map(\.value) == [TherapyProfileFixtures.decimal(0.07)])
        #expect(live.target.map(\.low) == [100])
        #expect(live.target.map(\.high) == [100])
    }

    @Test("Insulin sensitivities and glucose targets in mmol/L are stored in mg/dL") func importsMmol() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, sensitivities: LegacyFiles.sensitivitiesMmol, targets: LegacyFiles.targetsMmol)

        try await importer(context).importIfNeeded()

        let live = try context.profileStorage.requireLiveSettings()
        func mgdL(_ value: Double) -> Decimal {
            context.fileStorage.parseSettingIfMmolL(value: TherapyProfileFixtures.decimal(value))
        }
        #expect(live.sensitivity.map(\.value) == [mgdL(2.5), mgdL(3)])
        #expect(live.target.map(\.low) == [mgdL(5.5), mgdL(6)])
        #expect(live.sensitivity.allSatisfy { $0.value >= 39 })
        #expect(live.target.allSatisfy { $0.low >= 39 })
        #expect(live.insulinSensitivities.units == .mgdL)
        #expect(live.bgTargets.units == .mgdL)
        #expect(live.basal.map(\.value) == [0.85, 1.05, 0.7].map(TherapyProfileFixtures.decimal))
        #expect(remainingFiles(context) == settingsFiles)
    }

    @Test("Without settings files nothing is stored and the bundled defaults stay in use") func noFiles() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)

        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == .empty)
        #expect(try context.profileStorage.requireLiveSettings() == TrioTherapyProfile.bundledDefaults)
        #expect(remainingFiles(context).isEmpty)
    }

    @Test("Files that differ from the values stored with the active profile replace them") func filesReplaceStoredValues() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        let edited = TherapyProfileFixtures.profile("Default", carbratio: [(0, 7)])
        write(context.fileStorage, edited)

        try await importer(context).importIfNeeded()

        let relaunched = try context.relaunched()
        #expect(relaunched.manager.activeProfileName == "Default")
        #expect(relaunched.liveSettings == edited)
        #expect(relaunched.manager.profile(named: "Sport") == sport)
        #expect(try await relaunched.profileStorage.profileSwitchesNotYetUploaded().isEmpty)
    }

    @Test("A switch that wrote the files and stopped before storing the profiles is completed") func interruptedSwitch() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        try await context.manager.saveScheduledSwitches(
            [ScheduledProfileSwitch(profileName: "Sport", weekday: 2, time: 21600)],
            baseFingerprint: nil
        )
        let defaultValues = context.manager.activeProfile()
        write(context.fileStorage, sport)

        try await importer(context).importIfNeeded()

        let stored = try await context.profileStorage.fetchProfiles()
        #expect(stored.activeProfileName == "Sport")
        #expect(stored.activeProfileValues == sport)
        #expect(stored.inactiveProfiles == [defaultValues])
        #expect(stored.scheduledSwitches.map(\.profileName) == ["Sport"])
        #expect(stored.scheduledSwitchesSettledAt == importDate)
        #expect(try await context.profileStorage.profileSwitchesNotYetUploaded() == [
            TherapyProfileSwitch(name: "Sport", date: importDate)
        ])
        let relaunched = try context.relaunched()
        #expect(relaunched.manager.activeProfileName == "Sport")
        #expect(relaunched.liveSettings == sport)
        #expect(remainingFiles(context) == settingsFiles)
    }

    @Test("A failed save leaves the files and the stored profiles as they were") func failedSave() async throws {
        let context = try await TherapyProfileTestContext.make()
        let before = try await context.profileStorage.fetchProfiles()
        write(context.fileStorage)
        let files = therapyFiles(context)
        context.profileStorage.failsToStore = true

        await #expect(throws: TherapyProfileError.storageFailed) { try await importer(context).importIfNeeded() }

        #expect(therapyFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == before)

        // The next launch imports them.
        context.profileStorage.failsToStore = false
        #expect(try await importer(context).importIfNeeded())
        #expect(context.liveSettings.carbRatio.map(\.value) == [TherapyProfileFixtures.decimal(7.5), 12])
        #expect(remainingFiles(context) == settingsFiles)
    }

    @Test("A file with invalid contents stops the import instead of taking the defaults") func invalidFile() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        let files = therapyFiles(context)

        await #expect(throws: LegacyTherapySettingsImportError.invalidFile(OpenAPS.Settings.carbRatios)) {
            try await importer(context).importIfNeeded()
        }

        #expect(therapyFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    @Test("A file that is there but cannot be read stops the import instead of counting as missing") func unreadableFile(
    ) async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        context.fileStorage.write(unreadableData, as: OpenAPS.Settings.carbRatios)
        let files = therapyFiles(context)

        await #expect(throws: LegacyTherapySettingsImportError.unreadableFile(OpenAPS.Settings.carbRatios)) {
            try await importer(context).importIfNeeded()
        }

        #expect(therapyFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    @Test("Files that are all there but cannot be read do not count as nothing to import") func allFilesUnreadable() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        for name in LegacyTherapySettingsImporter.files {
            context.fileStorage.write(unreadableData, as: name)
        }
        let files = therapyFiles(context)

        await #expect(throws: LegacyTherapySettingsImportError.self) { try await importer(context).importIfNeeded() }

        #expect(therapyFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    @Test("A schedule offset outside the day stops the import") func invalidOffset() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, basal: #"[{"start": "24:00:00", "minutes": 1440, "rate": 1}]"#)
        let files = therapyFiles(context)

        await #expect(throws: TherapyProfileStorageError.self) { try await importer(context).importIfNeeded() }

        #expect(therapyFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    @Test("Missing files take the stored values and are written from them") func missingFilesWritten() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await importer(context).importIfNeeded()
        let imported = try await context.profileStorage.fetchProfiles()

        context.fileStorage.remove(OpenAPS.Settings.basalProfile)
        context.fileStorage.remove(OpenAPS.Settings.carbRatios)

        #expect(try await !importer(context).importIfNeeded())
        #expect(try await context.profileStorage.fetchProfiles() == imported)
        #expect(remainingFiles(context) == settingsFiles)
        #expect(try context.relaunched().profileStorage.requireLiveSettings() == imported.activeProfile)
    }

    @Test("Without any file, all four are written from the stored values") func filesRestored() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await importer(context).importIfNeeded()
        let imported = try await context.profileStorage.fetchProfiles()
        for name in LegacyTherapySettingsImporter.files {
            context.fileStorage.remove(name)
        }

        #expect(try await !importer(context).importIfNeeded())

        #expect(try await context.profileStorage.fetchProfiles() == imported)
        #expect(Set(context.fileStorage.files.keys).isSuperset(of: settingsFiles))
        let fromFiles = try TherapySettingsFiles.read(
            from: context.fileStorage,
            present: settingsFiles,
            fallback: .bundledDefaults
        )
        #expect(imported.activeProfileValues?.hasSameValues(as: fromFiles) == true)
        #expect(try await !importer(context).needsConfirmation())
    }

    @Test("Without a file for a setting on a fresh store, that setting takes the bundled default") func missingFile() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: nil)

        try await importer(context).importIfNeeded()

        let live = try context.profileStorage.requireLiveSettings()
        #expect(live.carbRatio == TrioTherapyProfile.bundledDefaults.carbRatio)
        #expect(live.basal.map(\.value) == [0.85, 1.05, 0.7].map(TherapyProfileFixtures.decimal))
    }

    @Test("Files written again by an earlier version are imported again") func importedAgain() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await importer(context).importIfNeeded()

        let edited = TherapyProfileFixtures.profile("Default", carbratio: [(0, 9)])
        write(context.fileStorage, edited)
        #expect(try await importer(context).importIfNeeded())

        #expect(try context.relaunched().liveSettings == edited)
        #expect(remainingFiles(context) == settingsFiles)
        #expect(context.fileStorage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self)?.schedule.map(\.ratio) == [9])
    }

    // MARK: - Recovery after a failed import

    private let failedFiles = Set(LegacyTherapySettingsImporter.files.map(LegacyTherapySettingsImporter.failedName))

    private func existingFiles(_ context: TherapyProfileTestContext) -> Set<String> {
        Set(context.fileStorage.files.keys).intersection(
            Set(LegacyTherapySettingsImporter.files).union(failedFiles)
        )
    }

    /// As the app does when the import throws.
    private func failImport(_ context: TherapyProfileTestContext) async {
        do {
            try await importer(context).importIfNeeded()
            Issue.record("The import did not fail")
        } catch {
            context.profileStorage.blockProfiles(.legacyImportFailed(error.localizedDescription))
        }
    }

    @Test("After a failed import, the readable files are offered and the unreadable setting is missing") func recoverableFromFiles(
    ) async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)

        let recoverable = await importer(context).recoverableSettings()

        #expect(recoverable.basal?.source == .legacyFile)
        #expect(recoverable.basal?.entries.map(\.value) == [0.85, 1.05, 0.7].map(TherapyProfileFixtures.decimal))
        #expect(recoverable.carbRatio == nil)
        #expect(recoverable.sensitivity?.source == .legacyFile)
        #expect(recoverable.sensitivity?.entries.map(\.value) == [TherapyProfileFixtures.decimal(42.5), 55])
        #expect(recoverable.target?.source == .legacyFile)
        #expect(recoverable.target?.entries.map(\.low) == [100, 110])
    }

    @Test("After a failed import, a setting without a readable file is offered from the stored profile") func recoverableFromStore(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        write(context.fileStorage, basal: nil, carbRatios: "{")
        // The store wrote the stored values to the files; without a basal file they are offered from the store.
        context.fileStorage.remove(OpenAPS.Settings.basalProfile)
        await failImport(context)

        let recoverable = await importer(context).recoverableSettings()

        #expect(recoverable.basal?.source == .stored)
        #expect(recoverable.basal?.entries.map(\.value) == [TherapyProfileFixtures.decimal(0.85), 1])
        #expect(recoverable.carbRatio?.source == .stored)
        #expect(recoverable.carbRatio?.entries.map(\.value) == [10])
        #expect(recoverable.sensitivity?.source == .legacyFile)
        #expect(recoverable.target?.source == .legacyFile)
    }

    @Test("Confirmed settings lift the block, are stored and written to the files, and the old files are kept aside") func recover(
    ) async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let confirmed = TherapyProfileFixtures.profile("Any", basal: [(0, 0.7)], carbratio: [(0, 8)])

        try await importer(context).recover(with: confirmed)

        #expect(context.profileStorage.blockedBy == nil)
        #expect(try context.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
        #expect(existingFiles(context) == settingsFiles.union(failedFiles))
        #expect(context.fileStorage.retrieveRaw(LegacyTherapySettingsImporter.failedName(OpenAPS.Settings.carbRatios)) == "{")
        #expect(context.fileStorage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self)?.schedule.map(\.ratio) == [8])

        // The next launch has nothing to import and reads the confirmed settings.
        let relaunched = try context.relaunched()
        #expect(try await !importer(relaunched).importIfNeeded())
        #expect(try relaunched.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
    }

    @Test("Incomplete settings do not lift the block") func recoverIncomplete() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let files = existingFiles(context)

        await #expect(throws: TherapyProfileStorageError.incompleteSettings) {
            try await importer(context).recover(with: TherapyProfileFixtures.profile("Any", carbratio: []))
        }

        #expect(context.profileStorage.blockedBy != nil)
        #expect(throws: TherapyProfileStorageError.self) { try context.profileStorage.requireLiveSettings() }
        #expect(existingFiles(context) == files)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    @Test("A failed save leaves the profiles blocked and the files in place") func recoverStoreFails() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let files = existingFiles(context)
        context.profileStorage.failsToStore = true

        await #expect(throws: TherapyProfileError.storageFailed) {
            try await importer(context).recover(with: TherapyProfileFixtures.profile("Any"))
        }

        #expect(context.profileStorage.blockedBy != nil)
        #expect(existingFiles(context) == files)
    }

    @Test("Recovering keeps the other stored profiles and the active profile's name") func recoverKeepsProfiles() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        try await context.manager.activate("Sport", expectedFingerprint: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let confirmed = TherapyProfileFixtures.profile("Any", carbratio: [(0, 8)])

        try await importer(context).recover(with: confirmed)

        let stored = try await context.profileStorage.fetchProfiles()
        #expect(stored.activeProfileName == "Sport")
        #expect(stored.activeProfileValues == confirmed.renamed("Sport"))
        #expect(stored.inactiveProfiles.map(\.name) == ["Default"])
    }

    @Test("The manager's recovery lifts the block and recomputes with the confirmed settings") func managerRecovers() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        #expect(context.manager.isBlockedByLegacyImport)
        let confirmed = TherapyProfileFixtures.profile("Any", basal: [(0, 0.7)], carbratio: [(0, 8)])
        context.recorder.events = []

        try await context.manager.recoverLiveSettings(confirmed)

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(context.manager.activeProfile() == confirmed.renamed("Default"))
        #expect(context.recorder.events.contains(.liveChanged))
        #expect(context.recorder.events.contains(.recompute))
        // The basal schedule was sent to the pump before anything else
        #expect(context.recorder.pumpWrites == 1)
        if case let .pump(rates, _) = context.recorder.events.first {
            #expect(rates == confirmed.basal.map(\.value))
        } else {
            Issue.record("The pump write did not come first")
        }
        #expect(existingFiles(context) == settingsFiles.union(failedFiles))
    }

    @Test(
        "A pump that does not take the basal schedule leaves nothing stored, and a second try stores it"
    ) func pumpNotReachedThenRetry() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        let files = therapyFiles(context)
        let confirmed = TherapyProfileFixtures.profile("Any", basal: [(0, 0.7), (21600, 0.9)])
        context.recorder.pumpError = PumpFailure()
        context.recorder.events = []

        await #expect(throws: TherapyProfileError.pumpSyncFailed(PumpFailure().localizedDescription)) {
            try await context.manager.recoverLiveSettings(confirmed)
        }

        #expect(context.manager.isBlockedByLegacyImport)
        #expect(context.profileStorage.blockedBy == .legacyImportUnconfirmed)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
        #expect(therapyFiles(context) == files)
        #expect(!context.recorder.events.contains(.liveChanged))

        context.recorder.pumpError = nil
        try await context.manager.recoverLiveSettings(confirmed)

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(context.manager.activeProfile() == confirmed.renamed("Default"))
        #expect(context.recorder.pumpWrites == 2)
    }

    @Test("A suspended pump leaves nothing stored and the profiles blocked") func pumpSuspendedOnConfirm() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        context.recorder.pumpSuspended = true

        await #expect(throws: TherapyProfileError.pumpSuspended) {
            try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any"))
        }

        #expect(context.manager.isBlockedByLegacyImport)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
        #expect(context.recorder.pumpWrites == 0)
    }

    @Test("Without a pump set up, the confirmed settings are stored as they are") func confirmWithoutPump() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        let confirmed = TherapyProfileFixtures.profile("Any", basal: [(0, 0.7)])
        context.recorder.pumpError = TherapyProfileError.noPump

        try await context.manager.recoverLiveSettings(confirmed)

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(context.manager.activeProfile() == confirmed.renamed("Default"))
    }

    @Test(
        "Settings that do not pass the validator are refused, nothing is stored and the pump gets nothing",
        arguments: [
            TherapyProfileFixtures.profile("Any", basal: [(0, 99)]),
            TherapyProfileFixtures.profile("Any", basal: [(0, 0)]),
            TherapyProfileFixtures.profile("Any", carbratio: [(0, 0)]),
            TherapyProfileFixtures.profile("Any", sens: [(0, 1)]),
            TherapyProfileFixtures.profile("Any", target: [(0, 30, 30)]),
            TherapyProfileFixtures.profile("Any", basal: [(0, 0.5), (3600, 0.6), (3600, 0.7)]),
            TherapyProfileFixtures.profile("Any", basal: [(3600, 0.5)])
        ]
    ) func invalidValuesRefused(settings: TrioTherapyProfile) async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        let files = therapyFiles(context)

        do {
            try await context.manager.recoverLiveSettings(settings)
            Issue.record("Invalid settings were stored")
        } catch let TherapyProfileError.invalidValues(reason) {
            #expect(!reason.isEmpty)
        }

        #expect(context.manager.isBlockedByLegacyImport)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
        #expect(therapyFiles(context) == files)
        #expect(context.recorder.pumpWrites == 0)
    }

    @Test("Without a block, confirming settings is refused and does not block the profiles") func confirmWithoutBlock() async throws {
        let context = try await TherapyProfileTestContext.make(live: sport)
        let before = try await context.profileStorage.fetchProfiles()
        context.recorder.events = []

        await #expect(throws: TherapyProfileError.storageFailed) {
            try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any", basal: [(0, 0.7)]))
        }

        #expect(context.profileStorage.blockedBy == nil)
        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(try await context.profileStorage.fetchProfiles() == before)
        #expect(try context.profileStorage.requireLiveSettings() == before.activeProfile)
        #expect(context.recorder.pumpWrites == 0)
    }

    @Test("Confirming twice stores once, the second call is refused and leaves the profiles usable") func confirmTwice() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let confirmed = TherapyProfileFixtures.profile("Any", basal: [(0, 0.7)], carbratio: [(0, 8)])

        try await context.manager.recoverLiveSettings(confirmed)
        await #expect(throws: TherapyProfileError.storageFailed) {
            try await context.manager.recoverLiveSettings(confirmed)
        }

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(try context.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
    }

    @Test("Incomplete settings are refused before the pump gets anything") func incompleteBeforePump() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)

        await #expect(throws: TherapyProfileError.incompleteSettings) {
            try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any", sens: []))
        }

        #expect(context.recorder.pumpWrites == 0)
        #expect(context.manager.isBlockedByLegacyImport)
    }

    @Test("Onboarding's save is the way out while a failed import blocks the profiles") func onboardingSaveRecovers() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)
        let confirmed = TherapyProfileFixtures.profile("Any", carbratio: [(0, 8)])

        try await context.manager.storeLiveSettings(confirmed)

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(try context.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
    }

    @Test("The manager refuses incomplete settings and stays blocked") func managerRecoverIncomplete() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")
        await failImport(context)

        await #expect(throws: TherapyProfileError.incompleteSettings) {
            try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any", sens: []))
        }

        #expect(context.manager.isBlockedByLegacyImport)
    }

    // MARK: - Confirming before the values are stored

    /// As the app does when the files hold values that are not stored yet.
    private func awaitConfirmation(_ context: TherapyProfileTestContext) async throws {
        #expect(try await importer(context).needsConfirmation())
        context.profileStorage.blockProfiles(.legacyImportUnconfirmed)
    }

    @Test("Files with values that are not stored yet need the user's confirmation") func needsConfirmation() async throws {
        let fresh = try await TherapyProfileTestContext.make(live: nil)
        #expect(try await !importer(fresh).needsConfirmation())
        write(fresh.fileStorage)
        #expect(try await importer(fresh).needsConfirmation())
        // Nothing is stored or moved before the user confirms.
        #expect(try await fresh.profileStorage.fetchProfiles() == .empty)
        #expect(existingFiles(fresh) == settingsFiles)

        // Files left over with the values that are stored already need none.
        try await importer(fresh).importIfNeeded()
        write(fresh.fileStorage, basal: nil, carbRatios: nil)
        #expect(try await !importer(fresh).needsConfirmation())
    }

    @Test("A file that cannot be read fails rather than wait for confirmation") func needsConfirmationUnreadable() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage, carbRatios: "{")

        await #expect(throws: LegacyTherapySettingsImportError.invalidFile(OpenAPS.Settings.carbRatios)) {
            try await importer(context).needsConfirmation()
        }
    }

    @Test("Unconfirmed values block the profiles, and confirming stores them and writes them to the files") func confirm() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        #expect(throws: TherapyProfileStorageError.legacyImportUnconfirmed) { try context.profileStorage.requireLiveSettings() }
        #expect(context.manager.isBlockedByLegacyImport)
        let offered = await context.manager.recoverableLiveSettings()
        #expect(offered.basal?.source == .legacyFile)
        context.recorder.events = []

        // The user corrected the carb ratio before confirming.
        let confirmed = TherapyProfileFixtures.profile(
            "Any",
            basal: [(0, 0.85), (21600, 1.05), (81000, 0.7)],
            carbratio: [(0, 9)]
        )
        try await context.manager.recoverLiveSettings(confirmed)

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(try context.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
        #expect(existingFiles(context) == settingsFiles)
        #expect(context.fileStorage.retrieve(OpenAPS.Settings.carbRatios, as: CarbRatios.self)?.schedule.map(\.ratio) == [9])
        #expect(context.recorder.events.contains(.recompute))
        #expect(context.recorder.pumpWrites == 1)

        let relaunched = try context.relaunched()
        #expect(try await !importer(relaunched).needsConfirmation())
        #expect(try relaunched.profileStorage.requireLiveSettings() == confirmed.renamed("Default"))
    }

    @Test(
        "A switch that wrote the files and stopped before storing the profiles is completed without confirmation"
    ) func interruptedSwitchNeedsNoConfirmation(
    ) async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        let defaultValues = context.manager.activeProfile()
        write(context.fileStorage, sport)

        #expect(try await !importer(context).needsConfirmation())
        try await importer(context).importIfNeeded()

        #expect(!context.manager.isBlockedByLegacyImport)
        let stored = try await context.profileStorage.fetchProfiles()
        #expect(stored.activeProfileName == "Sport")
        #expect(stored.activeProfileValues == sport)
        #expect(stored.inactiveProfiles == [defaultValues])
        #expect(existingFiles(context) == settingsFiles)
    }

    @Test("Files with values of no stored profile still need confirmation") func unknownValuesNeedConfirmation() async throws {
        let context = try await TherapyProfileTestContext.make()
        try await context.manager.save(sport, originalName: nil, baseFingerprint: nil)
        write(context.fileStorage, TherapyProfileFixtures.profile("Other", basal: [(0, 1.3)]))

        #expect(try await importer(context).needsConfirmation())
    }

    @Test("A failed save of confirmed values leaves the profiles blocked and the files in place") func confirmStoreFails() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)
        context.profileStorage.failsToStore = true

        await #expect(throws: TherapyProfileError.storageFailed) {
            try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any"))
        }

        #expect(context.manager.isBlockedByLegacyImport)
        #expect(existingFiles(context) == settingsFiles)
        #expect(try await context.profileStorage.fetchProfiles() == .empty)
    }

    // MARK: - Alert while the import blocks the profiles

    private func blockedAlerts(_ context: TherapyProfileTestContext) -> [Alert] {
        context.recorder.alerts.issuedAlerts.filter { $0.identifier.alertIdentifier == "legacyImport.blocked" }
    }

    private func isImmediate(_ trigger: Alert.Trigger) -> Bool {
        if case .immediate = trigger { return true } else { return false }
    }

    @Test(
        "While the values wait for confirmation the user is told at once, and confirming takes the alert back"
    ) func alertWhileUnconfirmed() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        write(context.fileStorage)
        try await awaitConfirmation(context)

        context.manager.alertIfBlockedByLegacyImport()

        let alert = try #require(blockedAlerts(context).last)
        #expect(blockedAlerts(context).count == 1)
        #expect(alert.identifier.managerIdentifier == "trio.therapyProfiles")
        #expect(isImmediate(alert.trigger))
        #expect(alert.interruptionLevel == .timeSensitive)
        // No foreground content, the confirmation screen is shown instead
        #expect(alert.foregroundContent == nil)
        #expect(!alert.backgroundContent.body.isEmpty)

        try await context.manager.recoverLiveSettings(TherapyProfileFixtures.profile("Any"))

        #expect(!context.manager.isBlockedByLegacyImport)
        #expect(context.recorder.alerts.retractedIdentifiers.last == alert.identifier)
    }

    @Test("After a failed import the user is told with another text") func alertAfterFailedImport() async throws {
        let unconfirmed = try await TherapyProfileTestContext.make(live: nil)
        write(unconfirmed.fileStorage)
        try await awaitConfirmation(unconfirmed)
        unconfirmed.manager.alertIfBlockedByLegacyImport()

        let failed = try await TherapyProfileTestContext.make(live: nil)
        write(failed.fileStorage, carbRatios: "{")
        await failImport(failed)
        failed.manager.alertIfBlockedByLegacyImport()

        let failedBody = try #require(blockedAlerts(failed).last?.backgroundContent.body)
        #expect(failedBody != blockedAlerts(unconfirmed).last?.backgroundContent.body)
        #expect(!failedBody.contains(".json"))
    }

    @Test("Without a block there is no alert") func noAlertWithoutBlock() async throws {
        let context = try await TherapyProfileTestContext.make(live: sport)

        context.manager.alertIfBlockedByLegacyImport()

        #expect(blockedAlerts(context).isEmpty)
    }

    @Test("The user's error text names the schedule in plain words, not the file") func errorTextWithoutFilePath() {
        for name in TherapySettingsFiles.names {
            for error in [LegacyTherapySettingsImportError.unreadableFile(name), .invalidFile(name)] {
                let text = error.localizedDescription
                #expect(!text.contains(name))
                #expect(!text.contains(".json"))
                #expect(!text.contains("/"))
                #expect(text.contains(LegacyTherapySettingsImportError.scheduleName(forFile: name)))
            }
        }
        #expect(
            Set(TherapySettingsFiles.names.map(LegacyTherapySettingsImportError.scheduleName(forFile:))).count ==
                TherapySettingsFiles.names.count
        )
    }
}
