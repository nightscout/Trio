import Foundation
import Testing

@testable import Trio

@Suite("Algorithm settings export") struct AlgorithmSettingsExportTests {
    private func groups(
        dia: Decimal = 10,
        _ configure: (inout Preferences) -> Void = { _ in }
    ) -> [Stat.StateModel.AlgorithmSettingsGroup] {
        var preferences = Preferences()
        configure(&preferences)
        return Stat.StateModel.algorithmSettingsGroups(preferences: preferences, insulinActionCurve: dia, units: .mgdL)
    }

    private func labels(_ groups: [Stat.StateModel.AlgorithmSettingsGroup], at index: Int) -> [String] {
        groups[index].rows.map(\.label)
    }

    @Test("Defaults show four groups and no Additionals") func defaults() {
        let result = groups()
        #expect(result.count == 4)
        #expect(labels(result, at: 2) == ["Dynamic ISF"])
        #expect(!labels(result, at: 1).contains("Max UAM Basal Minutes"))
    }

    @Test("SMB Always hides the conditional SMB toggles") func smbAlways() {
        let result = groups { $0.enableSMBAlways = true }
        #expect(!labels(result, at: 1).contains("Enable SMB With COB"))
        #expect(labels(result, at: 1).contains("Allow SMB With High Temptarget"))
    }

    @Test("Dynamic ISF shows the factor for the selected formula") func dynamic() {
        let sigmoid = groups {
            $0.useNewFormula = true
            $0.sigmoid = true
        }
        #expect(labels(sigmoid, at: 2).contains("Sigmoid Adjustment Factor"))
        let logarithmic = groups { $0.useNewFormula = true }
        #expect(labels(logarithmic, at: 2).contains("Adjustment Factor (AF)"))
    }

    @Test("Additionals list only settings changed from default") func additionals() throws {
        let result = groups(dia: 8) {
            $0.smbDeliveryRatio = 0.6
            $0.useCustomPeakTime = true
        }
        let additionals = try #require(result.last)
        #expect(result.count == 5)
        #expect(additionals.rows.map(\.label) == ["Duration of Insulin Action", "Use Custom Peak Time", "SMB Delivery Ratio"])
    }
}
