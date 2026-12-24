import Foundation
import LoopKit
import Testing
@testable import Trio

@Suite("Algorithm Suggested Bolus") struct AlgorithmSuggestedBolusTests {
    private func suggestion(insulinRequired: Decimal, fraction: Decimal = 0.8, maxBolus: Decimal = 10) -> Decimal {
        let state = Treatments.StateModel()
        state.insulinRequired = insulinRequired
        state.fraction = fraction
        state.maxBolus = maxBolus
        return state.algorithmSuggestedBolus
    }

    @Test("Discounted by the Recommended Bolus Percentage") func appliesFraction() {
        #expect(suggestion(insulinRequired: 2) == 1.6)
        #expect(suggestion(insulinRequired: 2, fraction: 0.5) == 1)
    }

    @Test("Capped at Max Bolus") func respectsMaxBolus() {
        #expect(suggestion(insulinRequired: 100, maxBolus: 6) == 6)
    }

    @Test("Nothing to suggest when the algorithm wants no insulin") func nonPositiveRequirement() {
        #expect(suggestion(insulinRequired: 0) == 0)
        // oref returns a negative requirement when it wants basal reduced, which is not a bolus.
        #expect(suggestion(insulinRequired: -1.5) == 0)
    }
}

@Suite("External Insulin Type Default") struct ExternalInsulinTypeDefaultTests {
    typealias StateModel = Treatments.StateModel

    @Test("Remembered type wins over the pump type") func remembered() {
        #expect(StateModel.defaultExternalInsulinType(remembered: InsulinType.fiasp.identifier, pump: .humalog) == .fiasp)
    }

    @Test("Pump type is used when nothing is remembered") func pumpType() {
        #expect(StateModel.defaultExternalInsulinType(remembered: nil, pump: .lyumjev) == .lyumjev)
        #expect(StateModel.defaultExternalInsulinType(remembered: nil, pump: nil) == nil)
    }

    @Test("Every listed type round-trips through its identifier") func identifierRoundTrip() {
        for type in StateModel.externalInsulinTypes {
            #expect(StateModel.defaultExternalInsulinType(remembered: type.identifier, pump: nil) == type)
        }
        #expect(StateModel.externalInsulinTypes.last == .afrezza)
    }

    @Test("The bolus Shortcut offers every subcutaneous insulin, each with a name") func shortcutTypes() {
        let offered = ExternalInsulinType.allCases.compactMap(\.insulinType)
        #expect(offered.count == ExternalInsulinType.allCases.count)
        #expect(Set(offered) == Set(DeviceCatalog.defaultAllowedInsulinTypes))
        #expect(ExternalInsulinType.allCases.allSatisfy { ExternalInsulinType.caseDisplayRepresentations[$0] != nil })
    }

    @Test("A value stored as LoopKit's raw Int, or unknown text, is ignored") func legacyValue() {
        #expect(StateModel.defaultExternalInsulinType(remembered: "3", pump: nil) == nil)
        #expect(StateModel.defaultExternalInsulinType(remembered: "unknown", pump: .novolog) == .novolog)
    }

    @Test("Afrezza counts half its labelled dose, other insulins count in full") func countedInsulin() {
        #expect(StateModel.countedInsulin(amount: 8, insulinType: .afrezza) == 8 * IobCalculation.Afrezza.potency)
        #expect(StateModel.countedInsulin(amount: 8, insulinType: .afrezza) == 4)
        #expect(StateModel.countedInsulin(amount: 8, insulinType: .fiasp) == 8)
        #expect(StateModel.countedInsulin(amount: 8, insulinType: nil) == 8)
    }

    @Test("Dose resets when entering or leaving Afrezza") func doseReset() {
        #expect(StateModel.amount(afterAfrezzaEntryChangedFrom: false, to: true, current: 3.3) == 4)
        #expect(StateModel.amount(afterAfrezzaEntryChangedFrom: true, to: false, current: 12) == 0)
        #expect(StateModel.amount(afterAfrezzaEntryChangedFrom: false, to: false, current: 3.3) == 3.3)
        #expect(StateModel.amount(afterAfrezzaEntryChangedFrom: true, to: true, current: 12) == 12)
    }

    @Test("Only multiples of 4 U from 4 U are valid Afrezza doses") func validDose() {
        for dose: Decimal in [4, 8, 12, 48, 52] { #expect(StateModel.isValidAfrezzaDose(dose)) }
        for dose: Decimal in [0, 2, 3.3, 6, 13] { #expect(!StateModel.isValidAfrezzaDose(dose)) }
    }

    @Test("Above 48 U warns, 48 U does not, other insulins never") func largeDose() {
        let state = StateModel()
        state.externalInsulin = true
        state.externalInsulinType = .afrezza
        state.amount = 48
        #expect(!state.shouldWarnAboutLargeAfrezzaDose)
        state.amount = 52
        #expect(state.shouldWarnAboutLargeAfrezzaDose)
        state.externalInsulinType = .fiasp
        #expect(!state.shouldWarnAboutLargeAfrezzaDose)
    }

    @Test("The external cap applies to the counted amount for Afrezza") func externalCap() {
        let state = StateModel()
        state.maxBolus = 10
        state.externalInsulin = true
        state.externalInsulinType = .afrezza
        state.amount = 60
        #expect(state.countedExternalAmount == 30)
        #expect(!(state.countedExternalAmount > state.maxExternal))
        state.amount = 64
        #expect(state.countedExternalAmount > state.maxExternal)
        state.externalInsulinType = .fiasp
        state.amount = 64
        #expect(state.countedExternalAmount == 64)
    }

    @Test("Afrezza entry needs External Insulin on and Afrezza selected") func isAfrezzaEntry() {
        let state = StateModel()
        state.externalInsulinType = .afrezza
        #expect(!state.isAfrezzaEntry)
        state.externalInsulin = true
        #expect(state.isAfrezzaEntry)
    }

    @Test("The dose resets where the selection is set, not one render later") func resetOnSelection() {
        let state = StateModel()
        state.externalInsulinType = .fiasp
        state.externalInsulin = true
        state.amount = 3.3
        state.externalInsulinType = .afrezza
        #expect(state.amount == 4)
        state.externalInsulinType = .humalog
        #expect(state.amount == 0)
        state.amount = 2
        state.externalInsulinType = .fiasp
        #expect(state.amount == 2)
        state.externalInsulinType = .afrezza
        state.externalInsulin = false
        #expect(state.amount == 0)
        state.amount = 5
        state.externalInsulin = true
        #expect(state.amount == 4)
    }

    /// The Recommendation row and its two toggles are hidden for an Afrezza entry; nothing they
    /// feed may reach the dose that is logged or forecast.
    @Test("Toggles left on before switching cannot change the Afrezza dose") func hiddenTogglesDoNotReachTheDose() {
        let state = StateModel()
        state.useSuperBolus = true
        state.useFattyMealCorrectionFactor = true
        state.insulinCalculated = 3.2
        state.amount = 3.2
        state.externalInsulin = true
        state.externalInsulinType = .afrezza

        #expect(state.amount == 4)
        #expect(state.countedExternalAmount == 2)
        state.useSuperBolus = false
        state.insulinCalculated = 7.5
        #expect(state.amount == 4, "Only the stepper writes an Afrezza dose")
    }

    @Test("Dose string: short form has no insulin name, full form has it") func doseString() {
        #expect(StateModel.externalDoseString(amount: 2, insulinType: .humalog, shouldIncludeInsulinName: false) == "2 U")
        #expect(StateModel.externalDoseString(amount: 2, insulinType: .humalog, shouldIncludeInsulinName: true) == "2 U Humalog")
        #expect(StateModel.externalDoseString(amount: 2, insulinType: nil, shouldIncludeInsulinName: true) == "2 U")
    }
}
