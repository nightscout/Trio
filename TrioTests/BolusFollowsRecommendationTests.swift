import Foundation
import Testing
@testable import Trio

@Suite("Bolus follows the recommendation") @MainActor struct BolusFollowsRecommendationTests {
    private func accepted(follows: Bool = true) -> Treatments.StateModel {
        let state = Treatments.StateModel()
        state.bolusFollowsRecommendation = follows
        state.insulinCalculated = 5
        state.amount = 5
        return state
    }

    @Test("Waits for the keyboard, then takes the latest value") func waitsForKeyboard() {
        let state = accepted()
        state.isKeyboardVisible = true
        state.holdAcceptedRecommendation()
        state.applyRecommendation(0)
        #expect(state.amount == 5)
        #expect(state.isBolusUpdatePending)

        state.isKeyboardVisible = false
        state.applyRecommendation(3)
        #expect(state.amount == 3)
        #expect(!state.isBolusUpdatePending)
    }

    @Test("A typed bolus stays") func typedBolusStays() {
        let state = accepted()
        state.isKeyboardVisible = true
        state.holdAcceptedRecommendation()
        state.amount = 4
        state.isKeyboardVisible = false
        state.applyRecommendation(3)
        #expect(state.amount == 4)
    }

    @Test("Off, the bolus never changes by itself") func off() {
        let state = accepted(follows: false)
        state.holdAcceptedRecommendation()
        state.applyRecommendation(3)
        #expect(state.amount == 5)
        #expect(!state.isBolusUpdatePending)
    }
}
