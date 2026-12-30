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

    @Test("Dose string: short form has no insulin name, full form has it") func doseString() {
        #expect(StateModel.externalDoseString(amount: 2, insulinType: .humalog, shouldIncludeInsulinName: false) == "2 U")
        #expect(StateModel.externalDoseString(amount: 2, insulinType: .humalog, shouldIncludeInsulinName: true) == "2 U Humalog")
        #expect(StateModel.externalDoseString(amount: 2, insulinType: nil, shouldIncludeInsulinName: true) == "2 U")
    }
}
