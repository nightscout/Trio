import Foundation
import Testing
@testable import Trio

@Suite("Therapy Settings Recovery Model Tests", .serialized) @MainActor struct TherapySettingsRecoveryModelTests {
    private let basalRates = (1 ... 600).map { Decimal($0) * 5 / 100 }

    /// A fresh store whose import failed on the carb ratios file; the other three files are readable.
    private func blockedContext() async throws -> TherapyProfileTestContext {
        let context = try await TherapyProfileTestContext.make(live: nil)
        context.fileStorage.save(
            #"[{"start": "00:00:00", "minutes": 0, "rate": 0.85}, {"start": "06:10:00", "minutes": 370, "rate": 1.05}]"#,
            as: OpenAPS.Settings.basalProfile
        )
        context.fileStorage.save("{", as: OpenAPS.Settings.carbRatios)
        context.fileStorage.save(
            #"{"units": "mg/dL", "user_preferred_units": "mg/dL", "sensitivities": [{"sensitivity": 42.5, "offset": 0, "start": "00:00:00"}]}"#,
            as: OpenAPS.Settings.insulinSensitivities
        )
        context.fileStorage.save(
            #"{"units": "mg/dL", "user_preferred_units": "mg/dL", "targets": [{"low": 100, "high": 100, "start": "00:00:00", "offset": 0}]}"#,
            as: OpenAPS.Settings.bgTargets
        )
        context.profileStorage.blockProfiles(.legacyImportFailed("invalid file"))
        return context
    }

    private func model(_ context: TherapyProfileTestContext) async -> TherapySettingsRecoveryModel {
        let model = TherapySettingsRecoveryModel(manager: context.manager, units: .mgdL, basalRates: basalRates)
        await model.load()
        return model
    }

    @Test("The readable schedules are offered as they are and the unreadable one is missing") func load() async throws {
        let model = await model(try await blockedContext())

        #expect(model.schedules[.basal]?.origin == .legacyFile)
        #expect(model.schedules[.basal]?.items.map(\.time) == [0, 22200])
        #expect(model.schedules[.carbRatio] == nil)
        #expect(!model.isComplete)
        #expect(model.settings == nil)
    }

    @Test("The editor offers the values and times a schedule already has, so opening it changes nothing") func options() async throws {
        let model = await model(try await blockedContext())

        // 06:10 is off the half-hour grid and 42.5 mg/dL is off the editor's steps.
        #expect(model.timeOptions(for: .basal).contains(22200))
        #expect(model.valueOptions(for: .sensitivity).contains(TherapyProfileFixtures.decimal(42.5)))

        let before = model.schedules[.sensitivity]
        model.setEntries(model.draft(for: .sensitivity), for: .sensitivity)
        #expect(model.schedules[.sensitivity] == before)
    }

    @Test("Entered entries are put in time order with the first at midnight") func setEntries() async throws {
        let model = await model(try await blockedContext())

        model.setEntries(
            [
                TherapySettingItem(time: 3600 * 11, value: 12),
                TherapySettingItem(time: 1800, value: 8),
                TherapySettingItem(time: 3600 * 11, value: 20)
            ],
            for: .carbRatio
        )

        #expect(model.schedules[.carbRatio]?.origin == .entered)
        #expect(model.schedules[.carbRatio]?.items.map(\.time) == [0, 39600])
        #expect(model.schedules[.carbRatio]?.items.map(\.value) == [8, 12])
        #expect(model.isComplete)
    }

    @Test("Loading again, as when the view comes back from an editor, keeps what was entered") func loadAgain() async throws {
        let model = await model(try await blockedContext())
        model.setEntries([TherapySettingItem(time: 0, value: 8)], for: .carbRatio)
        model.setEntries([TherapySettingItem(time: 0, value: 0.5)], for: .basal)

        await model.load()

        #expect(model.schedules[.carbRatio]?.items.map(\.value) == [8])
        #expect(model.schedules[.basal]?.origin == .entered)
        #expect(model.draft(for: .carbRatio).map(\.value) == [8])
    }

    @Test("Confirming stores the reviewed settings and lifts the block") func confirm() async throws {
        let context = try await blockedContext()
        let model = await model(context)
        await model.confirm()
        #expect(!model.isRecovered)

        model.setEntries([TherapySettingItem(time: 0, value: 8)], for: .carbRatio)
        await model.confirm()

        #expect(model.isRecovered)
        #expect(model.errorMessage == nil)
        #expect(!context.manager.isBlockedByLegacyImport)
        let live = try context.profileStorage.requireLiveSettings()
        // The start time off the half hour and the ISF off the editor's steps were in use before and are kept
        #expect(live.basal.map(\.seconds) == [0, 22200])
        #expect(live.basal.map(\.value) == [0.85, 1.05].map(TherapyProfileFixtures.decimal))
        #expect(live.carbRatio.map(\.value) == [8])
        #expect(live.sensitivity.map(\.value) == [TherapyProfileFixtures.decimal(42.5)])
        #expect(live.target.map(\.low) == [100])
    }

    @Test("The basal picker only offers rates up to max basal") func basalRatesUpToMaxBasal() {
        let offered = TherapySettingsRecoveryModel.rates(basalRates, upTo: 2)
        #expect(offered.max() == 2)
        #expect(offered.count == 40)
        #expect(TherapySettingsRecoveryModel.rates(basalRates, upTo: nil) == basalRates)
    }

    @Test("A value outside its range is refused with the reason, and can be corrected") func invalidValueRefused() async throws {
        let context = try await blockedContext()
        let model = await model(context)
        model.setEntries([TherapySettingItem(time: 0, value: 8)], for: .carbRatio)
        // 3.5 U/hr is above the test context's max basal of 3 U/hr
        model.setEntries([TherapySettingItem(time: 0, value: TherapyProfileFixtures.decimal(3.5))], for: .basal)

        await model.confirm()

        #expect(!model.isRecovered)
        #expect(model.errorMessage?.isEmpty == false)
        #expect(context.manager.isBlockedByLegacyImport)
        model.errorMessage = nil

        model.setEntries([TherapySettingItem(time: 0, value: 1)], for: .basal)
        await model.confirm()

        #expect(model.isRecovered)
        #expect(!context.manager.isBlockedByLegacyImport)
    }
}
