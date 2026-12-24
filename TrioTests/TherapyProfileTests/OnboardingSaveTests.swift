import Foundation
import Testing
@testable import Trio

/// Completing onboarding: the other settings are applied before the therapy settings are stored, and put back if that fails.
@Suite("Onboarding Save Tests", .serialized) @MainActor struct OnboardingSaveTests {
    private func makeState(_ context: TherapyProfileTestContext) -> Onboarding.StateModel {
        let state = Onboarding.StateModel()
        state.resolver = context.resolver
        state.units = .mmolL
        state.maxIOB = 7
        state.maxBolus = 6
        state.maxBasal = 3
        return state
    }

    private func pumpSettings(_ context: TherapyProfileTestContext) -> PumpSettings? {
        context.fileStorage.retrieve(OpenAPS.Settings.settings, as: PumpSettings.self)
    }

    @Test("A failed save reports why and applies none of the other settings") func saveFails() async throws {
        let context = try await TherapyProfileTestContext.make()
        let state = makeState(context)
        let settingsManager = try #require(state.settingsManager)
        let unitsBefore = settingsManager.settings.units
        let maxIOBBefore = settingsManager.preferences.maxIOB
        let filesBefore = context.fileStorage.files
        let liveBefore = context.liveSettings
        context.profileStorage.failsToStore = true

        let saved = await state.saveOnboardingData()

        #expect(!saved)
        #expect(state.saveErrorMessage == TherapyProfileError.storageFailed.errorDescription)
        #expect(!state.isSavingOnboardingData)
        #expect(context.liveSettings == liveBefore)
        #expect(settingsManager.settings.units == unitsBefore)
        #expect(settingsManager.preferences.maxIOB == maxIOBBefore)
        #expect(context.fileStorage.sameContents(as: filesBefore))
    }

    @Test("A save stores the therapy settings and applies the other settings") func saveSucceeds() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        let state = makeState(context)
        let settingsManager = try #require(state.settingsManager)
        #expect(context.profileStorage.storedLiveSettings == nil)

        let saved = await state.saveOnboardingData()

        #expect(saved)
        #expect(state.saveErrorMessage == nil)
        #expect(!state.isSavingOnboardingData)
        #expect(context.profileStorage.storedLiveSettings != nil)
        #expect(settingsManager.settings.units == .mmolL)
        #expect(settingsManager.preferences.maxIOB == 7)
        #expect(pumpSettings(context)?.maxBolus == 6)
        #expect(pumpSettings(context)?.maxBasal == 3)
    }

    @Test("The new limits are already applied when the therapy settings are stored") func limitsBeforeStore() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        let state = makeState(context)
        let settingsManager = try #require(state.settingsManager)
        var maxIOBAtStore: Decimal?
        var maxBolusAtStore: Decimal?
        var maxBasalAtStore: Decimal?
        context.profileStorage.beforeStore = {
            maxIOBAtStore = settingsManager.preferences.maxIOB
            maxBolusAtStore = self.pumpSettings(context)?.maxBolus
            maxBasalAtStore = self.pumpSettings(context)?.maxBasal
        }

        #expect(await state.saveOnboardingData())

        #expect(maxIOBAtStore == 7)
        #expect(maxBolusAtStore == 6)
        #expect(maxBasalAtStore == 3)
    }

    @Test("The new limits are applied before the legacy import's block is lifted") func limitsBeforeBlockIsLifted() async throws {
        let context = try await TherapyProfileTestContext.make(live: nil)
        context.profileStorage.blockProfiles(.legacyImportFailed("invalid file"))
        let state = makeState(context)
        // The blocked save needs all four schedules
        state.basalProfileItems = [BasalProfileEditor.Item(rateIndex: 1, timeIndex: 0)]
        state.carbRatioItems = [CarbRatioEditor.Item(rateIndex: 1, timeIndex: 0)]
        state.isfItems = [ISFEditor.Item(rateIndex: 1, timeIndex: 0)]
        state.targetItems = [TargetsEditor.Item(lowIndex: 1, highIndex: 1, timeIndex: 0)]
        let settingsManager = try #require(state.settingsManager)
        var blockedAtStore: Bool?
        var maxIOBAtStore: Decimal?
        context.profileStorage.beforeStore = {
            blockedAtStore = context.profileStorage.blockedBy != nil
            maxIOBAtStore = settingsManager.preferences.maxIOB
        }

        #expect(await state.saveOnboardingData())

        #expect(blockedAtStore == true)
        #expect(maxIOBAtStore == 7)
        #expect(!context.manager.isBlockedByLegacyImport)
    }

    @Test("A second save while one is running stores nothing") func saveWhileSaving() async throws {
        let context = try await TherapyProfileTestContext.make()
        let state = makeState(context)
        let gate = AsyncGate()
        var stores = 0
        context.profileStorage.beforeStore = { stores += 1 }
        context.profileStorage.storeGate = { await gate.wait() }

        let first = Task { @MainActor in await state.saveOnboardingData() }
        while stores == 0 {
            await Task.yield()
        }
        #expect(state.isSavingOnboardingData)

        let second = await state.saveOnboardingData()
        #expect(!second)
        #expect(state.saveErrorMessage == nil)

        await gate.open()
        #expect(await first.value)
        #expect(stores == 1)
        #expect(!state.isSavingOnboardingData)
    }
}
